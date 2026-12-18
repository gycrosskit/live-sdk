package io.github.gycrosskit.livesdk

import android.os.Bundle
import android.view.View
import android.widget.FrameLayout
import com.tencent.rtmp.ui.TXCloudVideoView
import com.tencent.trtc.TRTCCloud
import com.tencent.trtc.TRTCCloudDef.TRTC_VIDEO_STREAM_TYPE_BIG
import com.tencent.trtc.TRTCCloudListener
import com.tencent.trtc.TRTCStatistics

/** 复用 joinLive 的主 TRTC。探测期间只有播放器出声，确定来源后不再反复切换。 */
internal class AndroidSharedPlayback(
    private val container: FrameLayout,
    private val attachment: View.OnAttachStateChangeListener,
    mode: LivePlaybackMode,
    private val onBound: (LiveDiagnosticSource) -> Unit,
    private val onPlayerError: (Int) -> Unit,
) : TRTCCloudListener() {
    private val cloud = TRTCCloud.sharedInstance(container.context.applicationContext)
    private val video = TXCloudVideoView(container.context)
    private val videos = mutableSetOf<String>()
    private val audios = mutableSetOf<String>()
    private var owner = ""
    private var selected = mode
    private var closed = false
    private var audioSubscribed = false
    private var generation = 0
    @Volatile private var binding = 0
    private var stopObserving: (() -> Unit)? = null

    fun prepare() {
        // 进房回执可能晚于可用事件。先记录发布者，拿到房主后才允许订阅。
        video.addOnLayoutChangeListener { _, _, _, _, _, _, _, _, _ -> updateStreams() }
        container.addView(video)
        cloud.addListener(this)
        cloud.setDefaultStreamRecvMode(false, false)
    }

    fun start(liveId: String, ownerId: String) {
        owner = ownerId
        if (selected == LivePlaybackMode.AUTO) {
            AndroidAtomicPlayback.renderer.attach(container, attachment)
            if (closed) {
                AndroidAtomicPlayback.renderer.detach(container, attachment)
                return
            }
            stopObserving = AndroidAtomicPlayback.events.observe(liveId, onReady = ::selectAtomic) { event ->
                // 房间终态由 LiveListStore 负责，未选中路径的失败不会终止仍可用的主播流。
                if (event.optString("type") == "onPlayerError") {
                    if (selected == LivePlaybackMode.ATOMIC_PLAYER) onPlayerError(event.optInt("code", -1))
                    else stopPlayer()
                }
            }
            val player = AndroidAtomicPlayback.player
            player.setVolume(100)
            player.startPlay("livekit://liveid=$liveId")
            // startPlay 才绑定本次 liveId，覆盖同房预览的静音设置。
            player.setVolume(100)
        }
        updateStreams()
    }

    override fun onError(code: Int, message: String?, data: Bundle?) {
        AtomicMainThread.post { if (!closed && selected == LivePlaybackMode.TRTC) onPlayerError(code) }
    }

    override fun onUserVideoAvailable(userId: String, available: Boolean) = available(videos, userId, available)
    override fun onUserAudioAvailable(userId: String, available: Boolean) = available(audios, userId, available)

    private fun available(users: MutableSet<String>, id: String, enabled: Boolean) {
        AtomicMainThread.post {
            if (closed || selected == LivePlaybackMode.ATOMIC_PLAYER) return@post
            if (enabled) users.add(id) else users.remove(id)
            updateStreams()
        }
    }

    private fun updateStreams() {
        if (closed || selected == LivePlaybackMode.ATOMIC_PLAYER || owner.isBlank()) return
        if (owner !in videos) {
            stopVideo()
        } else if (binding == 0 && video.isAttachedToWindow && video.width > 0 && video.height > 0) {
            binding = ++generation
            cloud.startRemoteView(owner, TRTC_VIDEO_STREAM_TYPE_BIG, video)
            onBound(LiveDiagnosticSource.ANDROID_TRTC)
        }
        val enableAudio = !closed && selected == LivePlaybackMode.TRTC && owner in audios
        if (enableAudio != audioSubscribed) {
            audioSubscribed = enableAudio
            cloud.muteRemoteAudio(owner, !enableAudio)
        }
    }

    override fun onFirstVideoFrame(id: String?, stream: Int, width: Int, height: Int) {
        val epoch = binding
        if (epoch != 0 && stream == TRTC_VIDEO_STREAM_TYPE_BIG && width > 0 && height > 0) confirm(epoch, id)
    }

    override fun onStatistics(statistics: TRTCStatistics) {
        val epoch = binding
        if (epoch == 0) return
        statistics.remoteArray?.forEach {
            if (it.streamType == TRTC_VIDEO_STREAM_TYPE_BIG && it.frameRate > 0) confirm(epoch, it.userId)
        }
    }

    private fun confirm(epoch: Int, id: String?) {
        AtomicMainThread.post {
            if (closed || selected != LivePlaybackMode.AUTO || binding != epoch || owner != id) return@post
            if (stopObserving != null && AndroidAtomicPlayback.events.ready) {
                selectAtomic()
                return@post
            }
            selected = LivePlaybackMode.TRTC
            stopPlayer()
            AtomicAudienceRuntimeRegistry.info("AUTO 已选择 TRTC 主播主流")
            updateStreams()
        }
    }

    private fun selectAtomic() {
        if (closed || selected != LivePlaybackMode.AUTO) return
        selected = LivePlaybackMode.ATOMIC_PLAYER
        AtomicAudienceRuntimeRegistry.info("AUTO 已选择 AtomicPlayer")
        stopVideo()
        container.removeView(video)
    }

    private fun stopVideo() {
        if (binding == 0) return
        binding = 0
        cloud.stopRemoteView(owner, TRTC_VIDEO_STREAM_TYPE_BIG)
    }

    private fun stopPlayer() {
        val stop = stopObserving ?: return
        stopObserving = null
        stop()
        try {
            AndroidAtomicPlayback.player.setVolume(0)
            AndroidAtomicPlayback.player.stopPlay()
        } finally {
            AndroidAtomicPlayback.renderer.detach(container, attachment)
        }
    }

    fun close() {
        if (closed) return
        closed = true
        cloud.removeListener(this)
        stopPlayer()
        stopVideo()
        if (audioSubscribed) cloud.muteRemoteAudio(owner, true)
        cloud.setDefaultStreamRecvMode(true, true)
        container.removeView(video)
    }
}
