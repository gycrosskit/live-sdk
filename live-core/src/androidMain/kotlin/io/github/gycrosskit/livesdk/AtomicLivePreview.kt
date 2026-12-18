package io.github.gycrosskit.livesdk

import android.content.Context
import android.view.View
import android.widget.FrameLayout
import io.trtc.tuikit.atomicxcore.api.live.AtomicPlayer
import io.trtc.tuikit.atomicxcore.api.live.PlayerPlaybackStatus
import io.trtc.tuikit.atomicxcore.api.view.AtomicLiveView
import io.trtc.tuikit.atomicxcore.api.view.AtomicLiveViewType
import io.trtc.tuikit.atomicxcore.engine.EngineBridge
import org.json.JSONException
import org.json.JSONObject

/** 原生消息先按房间匹配，派发到 Main 时还须是同一次观看或预览。 */
internal class AndroidAtomicPlayerEvents {
    @Volatile private var current: Observer? = null

    fun observe(
        liveId: String,
        onStatus: ((PlayerPlaybackStatus) -> Unit)? = null,
        onReady: (() -> Unit)? = null,
        onEvent: (JSONObject) -> Unit,
    ): () -> Unit {
        val observer = Observer(liveId, onStatus, onReady, onEvent)
        current = observer
        return { if (current === observer) current = null }
    }

    fun dispatch(liveId: String, payload: String) = deliver(liveId, payload, state = false)

    fun dispatchState(liveId: String, payload: String) = deliver(liveId, payload, state = true)

    /** TRTC 首帧与播放器通知可能在 Main 排队。只采信当前观察者收到的本房事件。 */
    val ready: Boolean get() = current?.ready == true

    private fun deliver(liveId: String, payload: String, state: Boolean) {
        val observer = current ?: return
        if (observer.liveId != liveId) return
        if (state && (observer.onReady == null || observer.ready) &&
            (observer.onStatus == null || "playbackStatus" !in payload)) return
        val event = try {
            JSONObject(payload)
        } catch (_: JSONException) {
            return
        }
        if (!state) {
            AtomicMainThread.post { if (current === observer) observer.onEvent(event) }
            return
        }
        val status = when (event.optString("property")) {
            "playbackStatus" -> {
                val value = event.optInt("playbackStatus", -1)
                PlayerPlaybackStatus.entries.firstOrNull { it.value == value } ?: return
            }
            "statistics" -> {
                if ((event.optJSONObject("statistics")?.optInt("videoFps", 0) ?: 0) <= 0) return
                null
            }
            else -> return
        }
        if (observer.onReady != null && !observer.ready && (status == null || status == PlayerPlaybackStatus.PLAYING)) {
            observer.ready = true
            AtomicMainThread.post { if (current === observer) observer.onReady.invoke() }
        }
        if (status != null && observer.onStatus != null) {
            AtomicMainThread.post { if (current === observer) observer.onStatus.invoke(status) }
        }
    }

    private class Observer(
        val liveId: String,
        val onStatus: ((PlayerPlaybackStatus) -> Unit)?,
        val onReady: (() -> Unit)?,
        val onEvent: (JSONObject) -> Unit,
    ) {
        @Volatile var ready = false
    }
}

/** setView 会立即订阅当前房间布局，即使视图未挂载。串行会话只在容器间移交同一个渲染视图。 */
internal class AndroidAtomicRenderer(private val create: (Context) -> View) {
    private var view: View? = null

    fun attach(container: FrameLayout, listener: View.OnAttachStateChangeListener? = null) {
        val child = view ?: create(container.context.applicationContext).also { view = it }
        check(child.parent == null) { "AtomicPlayer 渲染视图仍由上一场会话持有" }
        listener?.let(child::addOnAttachStateChangeListener)
        container.addView(child)
    }

    fun detach(container: FrameLayout, listener: View.OnAttachStateChangeListener? = null) {
        val child = view ?: return
        if (child.parent !== container) return
        listener?.let(child::removeOnAttachStateChangeListener)
        container.removeView(child)
    }
}

internal object AndroidAtomicPlayback {
    // 屏幕切换复用串行播放器，避免旧实例析构时按 liveId 清理新房间的 Store。
    val player by lazy { AtomicPlayer() }
    val renderer = AndroidAtomicRenderer { context ->
        AtomicLiveView(context, viewType = AtomicLiveViewType.PLAY_VIEW).also(player::setView)
    }
    // 公开 PlayerListener 和 playbackStatus 都丢失了来源房间 ID。
    val events by lazy {
        AndroidAtomicPlayerEvents().also {
            EngineBridge.subscribe("AtomicPlayer.event", it::dispatch)
            EngineBridge.subscribe("AtomicPlayer.stateChanged", it::dispatchState)
        }
    }
}

/**
 * Android Main 静音预览实现；容器和 Store 生命周期由预览控制器成对管理。
 *
 * @param context 当前页面 Context，在实例存活期间持有。
 * @param liveId 当前实例的腾讯房间 ID，不跨房间复用。
 */
class AtomicLiveCorePreviewPlayback(
    context: Context,
    private val liveId: String,
) : AtomicLivePreviewPlayback {
    /** 宿主挂载的容器；每次激活重新挂载本次静音预览的渲染视图。 */
    val container = FrameLayout(context)
    private var stopObserving: (() -> Unit)? = null

    override fun start(liveId: String, callback: AtomicLivePreviewPlayback.Callback) {
        check(liveId == this.liveId)
        if (stopObserving != null) return
        val player = AndroidAtomicPlayback.player
        val events = AndroidAtomicPlayback.events
        AndroidAtomicPlayback.renderer.attach(container)
        val stop = events.observe(liveId, onStatus = { status ->
            when (status) {
                PlayerPlaybackStatus.PLAYING -> callback.onPlaying()
                PlayerPlaybackStatus.IDLE, PlayerPlaybackStatus.LOADING -> callback.onLoading()
            }
        }) { event ->
            when (event.optString("type")) {
                "onPlayerError" -> callback.onFailure(event.optInt("code", -1), event.optString("message"))
                "onLiveEnded", "onKickedOut" -> callback.onFailure(event.optInt("reason", -1), event.optString("message"))
            }
        }
        stopObserving = stop
        player.setVolume(0)
        player.startPlay("livekit://liveid=$liveId")
        // startPlay 绑定当前直播 ID，再确认该频道的预览音量。
        if (stopObserving === stop) player.setVolume(0)
    }

    override fun stopAndDetach(liveId: String) {
        val stop = stopObserving ?: return
        stopObserving = null
        stop()
        try {
            AndroidAtomicPlayback.player.stopPlay()
        } finally {
            AndroidAtomicPlayback.renderer.detach(container)
        }
    }
}
