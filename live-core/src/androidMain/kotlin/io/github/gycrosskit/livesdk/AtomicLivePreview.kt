package io.github.gycrosskit.livesdk

import android.content.Context
import android.view.ViewGroup
import android.widget.FrameLayout
import io.trtc.tuikit.atomicxcore.api.live.AtomicPlayer
import io.trtc.tuikit.atomicxcore.api.live.PlayerPlaybackStatus
import io.trtc.tuikit.atomicxcore.api.view.AtomicLiveView
import io.trtc.tuikit.atomicxcore.api.view.AtomicLiveViewType
import io.trtc.tuikit.atomicxcore.engine.EngineBridge
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.drop
import kotlinx.coroutines.launch
import org.json.JSONObject

internal object AndroidAtomicPlayback {
    // 5.3.6.22 在播放器析构时按 liveId 清理 Store。屏幕切换期间复用实例，避免旧实例清理同一房间。
    val player by lazy { AtomicPlayer() }
    private var idleView: AtomicLiveView? = null
    @Volatile private var eventObserver: RoomObserver? = null
    // SDK 的事件表由原生线程读取。保持一个订阅，换房只切换应用自己的观察者。
    private val sdkSubscription by lazy {
        EngineBridge.subscribe("AtomicPlayer.event") { liveId, payload ->
            val observer = eventObserver
            if (observer != null && observer.liveId == liveId) {
                AtomicMainThread.post {
                    if (eventObserver === observer) {
                        runCatching { JSONObject(payload) }.getOrNull()?.let(observer.onEvent)
                    }
                }
            }
        }
    }

    fun releaseView(context: Context) {
        // setView 持有强引用。退出后只保留未挂载的 Application 视图，及时释放实际页面。
        val view = idleView ?: AtomicLiveView(context.applicationContext, viewType = AtomicLiveViewType.PLAY_VIEW)
            .also { idleView = it }
        player.setView(view)
    }

    // 5.3.6.22 的 PlayerListener 丢弃原生事件携带的直播间 ID。
    fun observe(liveId: String, onEvent: (JSONObject) -> Unit): () -> Unit {
        sdkSubscription
        val observer = RoomObserver(liveId, onEvent)
        eventObserver = observer
        return { if (eventObserver === observer) eventObserver = null }
    }

    private class RoomObserver(val liveId: String, val onEvent: (JSONObject) -> Unit)
}

/**
 * Android Main 静音预览实现；容器和 Store 生命周期由预览控制器成对管理。
 *
 * @param context 当前页面 Context，在实例存活期间持有。
 * @param liveId 当前实例的腾讯房间 ID，不跨房间复用。
 */
class AtomicLiveCorePreviewPlayback(
    private val context: Context,
    private val liveId: String,
) : AtomicLivePreviewPlayback {
    /** 宿主挂载的容器；每次激活的播放器和渲染视图只服务此次静音预览。 */
    val container = FrameLayout(context)
    private var preview: Preview? = null

    override fun start(liveId: String, callback: AtomicLivePreviewPlayback.Callback) {
        check(liveId == this.liveId)
        if (preview != null) return
        val player = AndroidAtomicPlayback.player
        val view = AtomicLiveView(context, viewType = AtomicLiveViewType.PLAY_VIEW)
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
        val stopObserving = AndroidAtomicPlayback.observe(liveId) { event ->
            if (preview?.view !== view) return@observe
            when (event.optString("type")) {
                "onPlayerError" -> callback.onFailure(event.optInt("code", -1), event.optString("message"))
                "onLiveEnded", "onKickedOut" -> callback.onFailure(event.optInt("reason", -1), event.optString("message"))
            }
        }
        preview = Preview(view, scope, stopObserving)
        container.addView(
            view,
            FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT),
        )
        player.setView(view)
        scope.launch {
            player.state.playbackStatus.drop(1).collect { status ->
                if (preview?.view === view) {
                    when (status) {
                        PlayerPlaybackStatus.PLAYING -> callback.onPlaying()
                        PlayerPlaybackStatus.IDLE, PlayerPlaybackStatus.LOADING -> callback.onLoading()
                    }
                }
            }
        }
        player.setVolume(0)
        player.startPlay("livekit://liveid=$liveId")
        // startPlay 绑定当前直播 ID，再确认该频道的预览音量。
        player.setVolume(0)
    }

    override fun stopAndDetach(liveId: String) {
        val current = preview ?: return
        preview = null
        current.scope.cancel()
        val player = AndroidAtomicPlayback.player
        try {
            current.stopObserving()
        } finally {
            try {
                player.stopPlay()
            } finally {
                try {
                    container.removeView(current.view)
                } finally {
                    AndroidAtomicPlayback.releaseView(context)
                }
            }
        }
    }

    private class Preview(
        val view: AtomicLiveView,
        val scope: CoroutineScope,
        val stopObserving: () -> Unit,
    )
}
