package io.github.gycrosskit.livesdk

import android.content.Context
import android.widget.FrameLayout
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.findViewTreeLifecycleOwner
import com.tencent.kuikly.core.render.android.export.IKuiklyRenderViewExport
import com.tencent.kuikly.core.render.android.export.KuiklyRenderCallback
import com.tencent.kuikly.core.nvi.serialization.json.JSONObject
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch

/**
 * Native 视频层直接复用 live-core 的会话和 Store，不创建独立 UI 根节点或登录。
 *
 * @param context 当前页面 Context，在实例存活期间持有。
 */
class GycLiveView(context: Context) : FrameLayout(context), IKuiklyRenderViewExport {
    private var room: KuiklyLiveRoom? = null
    private var event: KuiklyRenderCallback? = null
    private var audience: AndroidLiveAudienceSession? = null
    private var preview: AndroidLivePreviewSession? = null
    private var scope: CoroutineScope? = null
    private var snapshotJob: Job? = null
    private var lifecycle: Lifecycle? = null
    private var explicitRelease = false
    private var destroyed = false
    private var playbackReady = false
    private var generation = 0L
    private val pendingEvents = ArrayDeque<Map<String, Any>>()
    private val observer = LifecycleEventObserver { _, _ -> reconcile() }
    private val applyRoom = Runnable {
        if (!destroyed && isAttachedToWindow) {
            playbackReady = true
            reconcile()
        }
    }

    /** 业务点赞上报使用宿主注入的 reporter。 */
    var likeReporter: LiveLikeReporter = LiveLikeReporter.None

    override fun setProp(propKey: String, propValue: Any): Boolean {
        if (destroyed) return true
        return when (propKey) {
            "liveEvent" -> {
                event = propValue as KuiklyRenderCallback
                while (pendingEvents.isNotEmpty()) emit(pendingEvents.removeFirst())
                true
            }
            "room" -> {
                try {
                    val next = KuiklyLiveRoom.parse(propValue as String)
                    if (room?.matchesSession(next) != true) stop()
                    room = next
                    explicitRelease = false
                    schedulePlayback()
                } catch (_: Exception) { emit(liveEventJson("joinFailed", -1, "Invalid room configuration")) }
                true
            }
            // Render 从 0×0 开始，FRAME/透明度等通用属性必须交还 SDK 的 CSS 实现。
            else -> super<IKuiklyRenderViewExport>.setProp(propKey, propValue)
        }
    }

    override fun call(method: String, params: String?, callback: KuiklyRenderCallback?): Any? {
        when (method) {
            "release" -> {
                explicitRelease = true
                playbackReady = false
                removeCallbacks(applyRoom)
                stop()
            }
            "like" -> audience?.like()
            "toggleFollow" -> audience?.toggleFollow()
            "refreshAudience" -> audience?.refreshAudience()
            "enterPictureInPicture" -> {
                val wide = try { JSONObject(params ?: "{}").opt("wideContent") as? Boolean } catch (_: Exception) { null }
                callback?.invoke(mapOf("accepted" to (wide != null && audience?.enterPictureInPicture(wide) == true)))
            }
            "updatePictureInPicture" -> {
                val enabled = try { JSONObject(params ?: "{}").opt("enabled") as? Boolean } catch (_: Exception) { null }
                if (enabled != null) audience?.updatePictureInPicture(enabled)
            }
            "sendBarrage" -> {
                val message = try { JSONObject(params ?: "{}").optString("message") } catch (_: Exception) { "" }
                val player = audience
                if (player == null || message.isBlank()) callback?.invoke(mapOf("success" to false, "message" to "Not ready"))
                else {
                    val token = generation
                    player.sendBarrage(message) { success, description ->
                        callback?.invoke(mapOf("success" to (success && token == generation), "message" to if (token == generation) description else "Released"))
                    }
                }
            }
        }
        return null
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        if (destroyed || scope != null) return
        // STARTED 的 owner 在 addObserver 内同步回调，必须先准备快照订阅的 scope。
        scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
        lifecycle = findViewTreeLifecycleOwner()?.lifecycle
        lifecycle?.addObserver(observer)
        scope?.launch { AndroidLiveSdkRuntime.sessionReadyFlow.collect { reconcile() } }
        schedulePlayback()
    }

    override fun onDetachedFromWindow() {
        releaseAttachedSession()
        super.onDetachedFromWindow()
    }

    override fun onDestroy() {
        if (destroyed) return
        destroyed = true
        releaseAttachedSession()
        room = null
        event = null
        super<IKuiklyRenderViewExport>.onDestroy()
    }

    private fun releaseAttachedSession() {
        playbackReady = false
        removeCallbacks(applyRoom)
        lifecycle?.removeObserver(observer)
        lifecycle = null
        stop()
        scope?.cancel()
        scope = null
    }

    private fun schedulePlayback() {
        playbackReady = false
        removeCallbacks(applyRoom)
        // 父 View 的 onAttached 先于子渲染目标；同步 Lifecycle/ready 回调也必须等完整 attach 派发结束。
        if (isAttachedToWindow) post(applyRoom)
    }

    private fun reconcile() {
        val request = room ?: return
        if (destroyed || !isAttachedToWindow || explicitRelease) return
        if (!AndroidLiveSdkRuntime.isSessionReady) { stop(); return }
        if (!playbackReady) return
        if (request.preview) {
            if (preview == null) {
                val player = AndroidLivePreviewSession(context, request.liveId) { state ->
                    emit(JSONObject().put("type", "previewState").put("state", state.name).toString())
                }
                preview = player
                addView(player.view, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
            }
            // 无 LifecycleOwner 时保持 COVER，宿主必须提供正常页面生命周期。
            preview?.update(request.active, lifecycle?.currentState?.isAtLeast(Lifecycle.State.STARTED) == true)
        } else if (audience == null && request.active) {
            val token = ++generation
            val player = AndroidLiveAudienceSession(context, request.liveId, kuiklyLiveCallbacks { if (token == generation) emit(it) }, likeReporter)
            audience = player
            addView(player.view, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
            snapshotJob = scope?.launch {
                player.snapshots.collectKuiklyAudienceEvents(request.lightweightAudienceEvents,
                    emitSnapshot = { emit(it.toKuiklySnapshotEventMap()) },
                    emitLike = { emit(it.kuiklyLikeEffectFields()) })
            }
        } else if (!request.active) stop()
    }

    private fun stop() {
        generation++
        pendingEvents.clear()
        snapshotJob?.cancel(); snapshotJob = null
        preview?.release(); preview = null
        audience?.release(); audience = null
        removeAllViews()
    }

    private fun emit(value: String) {
        if (!destroyed) emit(org.json.JSONObject(value).toMap())
    }

    private fun emit(value: Map<String, Any>) {
        if (destroyed) return
        val callback = event
        if (callback != null) callback.invoke(value)
        else {
            if (pendingEvents.size == 16) pendingEvents.removeFirst()
            pendingEvents.addLast(value)
        }
    }
}

private fun org.json.JSONObject.toMap(): Map<String, Any> = keys().asSequence().associateWith { key ->
    when (val value = get(key)) {
        is org.json.JSONObject -> value.toMap()
        is org.json.JSONArray -> (0 until value.length()).map { index ->
            val item = value.get(index)
            if (item is org.json.JSONObject) item.toMap() else item
        }
        else -> value
    }
}
