@file:OptIn(kotlinx.cinterop.ExperimentalForeignApi::class)

package io.github.gycrosskit.livesdk

import com.tencent.kuikly.core.nvi.serialization.json.JSONObject
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import platform.UIKit.UIView

/**
 * Swift KuiklyView 的薄控制器；观看会话仍由 live-core 和宿主 IosLiveSdkBridge 持有。
 *
 * 仍在 Main 向宿主交付事件；JSON 和展示字段在后台构造。
 */
class IosKuiklyLiveController private constructor(
    private val onEvent: ((String) -> Unit)?,
    private val onFields: ((Map<String, Any>) -> Unit)?,
) {
    constructor(onEvent: (String) -> Unit) : this(onEvent, null)

    companion object {
        /** Renderer 直接接收字段，省去 JSON 编码和再次解析。 */
        fun withEventFields(onFields: (Map<String, Any>) -> Unit) = IosKuiklyLiveController(null, onFields)
    }

    /** Swift Main 上挂载的容器，与本控制器生命周期一致。 */
    val view = UIView()
    /** 成功点赞批次的宿主上报；创建观看会话前设置。 */
    var likeReporter: LiveLikeReporter = LiveLikeReporter.None
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var room: KuiklyLiveRoom? = null
    private val audienceRequest = MutableStateFlow<Long?>(null)
    private var audience: IosLiveAudienceSession? = null
    private var preview: IosLivePreviewSession? = null
    private var snapshots: Job? = null
    private var visible = false
    private var explicitRelease = false
    private var released = false
    private var generation = 0L

    init { scope.launch { IosLiveSdkRuntime.sessionReadyFlow.collect { reconcile() } } }

    /**
     * Main 接收完整房间 JSON；换房或切模式先停止旧会话，无效输入发送 joinFailed。
     *
     * @param value 完整房间 JSON，包含 liveId、preview、active、playbackMode。
     */
    fun configure(value: String) {
        if (released) return
        try {
            val next = KuiklyLiveRoom.parse(value)
            if (room?.matchesSession(next) != true) { audienceRequest.value = null; stop() }
            room = next
            explicitRelease = false
            reconcile()
        } catch (_: Exception) { publish(liveEventFields("joinFailed", -1, "Invalid room configuration")) }
    }

    /**
     * Main 同步窗口/应用可见性，失活时停止预览。
     *
     * @param value 宿主窗口或应用可见性。
     */
    fun setVisible(value: Boolean) {
        visible = value
        reconcile()
    }

    /**
     * Main 执行原生观看命令；弹幕迟到结果不允许跨代次报成功。
     *
     * @param method 互动、释放、弹幕或 PiP 命令名称。
     * @param params 命令 JSON：message、wideContent 或 enabled，布尔值必须是真实 Boolean。
     * @param callback sendBarrage 返回 success/message；enterPictureInPicture 返回 accepted（不代表浮窗可见）。
     */
    fun command(method: String, params: String, callback: (String) -> Unit) {
        when (method) {
            "like" -> audience?.like()
            "toggleFollow" -> audience?.toggleFollow()
            "refreshAudience" -> audience?.refreshAudience()
            "setAudienceSubscribed" -> if (room?.deltaAudienceEvents == true) {
                val requestId = try { JSONObject(params).audienceRequestId() } catch (_: Exception) { null }
                audienceRequest.value = requestId
                audience?.setAudienceListRequest(requestId)
            }
            "enterPictureInPicture" -> {
                val wide = try { JSONObject(params).opt("wideContent") as? Boolean } catch (_: Exception) { null }
                callback(JSONObject().put("accepted", wide != null && !released && audience?.enterPictureInPicture(wide) == true).toString())
            }
            "updatePictureInPicture" -> {
                val enabled = try { JSONObject(params).opt("enabled") as? Boolean } catch (_: Exception) { null }
                if (enabled != null && !released) audience?.updatePictureInPicture(enabled)
            }
            // 页面命令退出当前房间；节点销毁才永久 release 本控制器。
            "release" -> { explicitRelease = true; stop() }
            "sendBarrage" -> {
                val message = try { JSONObject(params).optString("message") } catch (_: Exception) { "" }
                val player = audience
                if (player == null || message.isBlank()) callback(JSONObject().put("success", false).put("message", "Not ready").toString())
                else {
                    val token = generation
                    player.sendBarrage(message, runCatching { JSONObject(params).optString("operationId") }.getOrDefault("")) { success, description ->
                        callback(JSONObject().put("success", success && token == generation)
                            .put("message", if (token == generation) description else "Released").toString())
                    }
                }
            }
        }
    }

    /** Main 幂等销毁；撤销状态订阅和当前观看/预览实例。 */
    fun release() {
        if (released) return
        released = true
        stop()
        scope.cancel()
    }

    private fun reconcile() {
        if (released || explicitRelease) return
        val request = room ?: return
        if (!IosLiveSdkRuntime.isSessionReady) { stop(); return }
        if (request.preview) {
            if (preview == null && visible) {
                try {
                    val player = IosLivePreviewSession(request.liveId) { state ->
                        publish(mapOf("type" to "previewState", "state" to state.name))
                    }
                    preview = player
                    mount(player.view)
                } catch (_: Exception) { publish(liveEventFields("joinFailed", -1, "iOS live bridge is not installed")) }
            }
            preview?.update(request.active, visible)
        } else if (audience == null && request.active && visible) {
            try {
                val token = ++generation
                val player = IosLiveAudienceSession(request.liveId,
                    kuiklyLiveCallbacks({ room?.diagnostics == true }) { publish(it, token) },
                    likeReporter, request.deltaAudienceEvents, request.playbackMode)
                if (request.deltaAudienceEvents) player.setAudienceListRequest(audienceRequest.value)
                audience = player
                mount(player.view)
                snapshots = scope.launch {
                    player.snapshots.collectKuiklyAudienceEvents(request, player.memberChanged, audienceRequest, player.audienceListResults,
                        emitSnapshot = { snapshot ->
                            publishDisplay(token, { snapshot.toKuiklySnapshotEventMap() }, { snapshot.toKuiklySnapshotEventJson() })
                        },
                        emitLike = { sequence -> publishDisplay(token, sequence::kuiklyLikeEffectFields, sequence::kuiklyLikeEffectJson) },
                        emitDelta = { delta ->
                            if (delta is KuiklyAudienceDelta.MemberChanged) {
                                if (onFields != null) onFields.invoke(delta.fields())
                                else onEvent?.invoke(delta.json().toString())
                                true
                            } else publishDisplay(token, delta::fields, delta::json)
                        })
                }
            } catch (_: Exception) { publish(liveEventFields("joinFailed", -1, "iOS live bridge is not installed")) }
        } else if (!request.active) stop()
    }

    private fun publish(fields: Map<String, Any>, token: Long = generation) {
        if (released || token != generation) return
        // 终态与播放事件独立于名单和弹幕编码。
        if (onFields != null) onFields.invoke(fields)
        else scope.launch {
            val payload = withContext(liveNotificationEncoder) { kuiklyJsonObject(fields).toString() }
            if (!released && token == generation) onEvent?.invoke(payload)
        }
    }

    private suspend fun publishDisplay(
        token: Long,
        fields: () -> Map<String, Any>,
        json: () -> JSONObject,
    ): Boolean {
        if (onFields != null) {
            val payload = withContext(liveDisplayEncoder) { fields() }
            if (released || token != generation) return false
            onFields.invoke(payload)
        } else {
            val payload = withContext(liveDisplayEncoder) { json().toString() }
            if (released || token != generation) return false
            onEvent?.invoke(payload)
        }
        return true
    }

    private fun mount(child: UIView) {
        child.setFrame(view.bounds)
        child.autoresizingMask = platform.UIKit.UIViewAutoresizingFlexibleWidth or platform.UIKit.UIViewAutoresizingFlexibleHeight
        view.addSubview(child)
    }

    private fun stop() {
        generation++
        snapshots?.cancel(); snapshots = null
        preview?.release(); preview = null
        audience?.release(); audience = null
        view.subviews.filterIsInstance<UIView>().forEach { it.removeFromSuperview() }
    }
}
