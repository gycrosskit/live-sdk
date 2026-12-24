package io.github.gycrosskit.livesdk

import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.view.View
import android.widget.FrameLayout
import com.tencent.rtmp.ui.TXCloudVideoView
import com.tencent.trtc.TRTCCloud
import com.tencent.trtc.TRTCCloudDef.TRTC_VIDEO_STREAM_TYPE_BIG
import com.tencent.trtc.TRTCCloudListener
import com.tencent.trtc.TRTCStatistics

/** SDK 统计从任意线程到达。选路结束后不再扫描统计或向 Main 投递主流确认。 */
internal class AndroidPlaybackProbe(private val slow: () -> Unit) {
    private val main = Handler(Looper.getMainLooper())
    @Volatile var owner: String? = null
        private set
    private val warning = Runnable { if (owner != null) runCatching(slow) }

    fun start(ownerId: String) {
        owner = ownerId
        // 无媒体证据时仍可能收到迟到的发布或首帧，超时只记录一次。
        main.postDelayed(warning, 10_000L)
    }

    var failed = false
        private set

    /** 只有探测仍活跃时才原地重试，不能把旧播放器的停播任务排到下一场会话。 */
    fun stopPlayer(stop: () -> Unit): Boolean {
        cleanupAudienceResource("停止 AtomicPlayer") {
            stop()
            return true
        }
        if (owner == null) return false
        cleanupAudienceResource("重试停止 AtomicPlayer") {
            stop()
            return true
        }
        failed = true
        finish()
        return false
    }

    fun finish() {
        if (owner == null) return
        owner = null
        main.removeCallbacks(warning)
    }
}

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
    private val probe = AndroidPlaybackProbe { AtomicAudienceRuntimeRegistry.warning("AUTO 等待媒体信号已达 10 秒") }
    private var rendererAttached = false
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
        videos.retainAll(setOf(owner))
        audios.retainAll(setOf(owner))
        if (selected == LivePlaybackMode.AUTO) {
            probe.start(owner)
            rendererAttached = true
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
            if (closed || probe.failed || selected == LivePlaybackMode.ATOMIC_PLAYER || (owner.isNotEmpty() && id != owner)) return@post
            if (enabled) users.add(id) else users.remove(id)
            updateStreams()
        }
    }

    private fun updateStreams() {
        if (closed || probe.failed || selected == LivePlaybackMode.ATOMIC_PLAYER || owner.isBlank()) return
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
        if (epoch == 0 || id == null || id != probe.owner) return
        if (stream == TRTC_VIDEO_STREAM_TYPE_BIG && width > 0 && height > 0) confirm(epoch, id)
    }

    override fun onStatistics(statistics: TRTCStatistics) {
        val epoch = binding
        if (epoch == 0) return
        val target = probe.owner ?: return
        val samples = statistics.remoteArray ?: return
        if (samples.any { it.userId == target && it.streamType == TRTC_VIDEO_STREAM_TYPE_BIG && it.frameRate > 0 }) {
            confirm(epoch, target)
        }
    }

    private fun confirm(epoch: Int, id: String) {
        AtomicMainThread.post {
            if (closed || selected != LivePlaybackMode.AUTO || binding != epoch || probe.owner != id) return@post
            if (stopObserving != null && AndroidAtomicPlayback.events.ready) {
                selectAtomic()
                return@post
            }
            if (!stopPlayer() || closed) return@post
            probe.finish()
            selected = LivePlaybackMode.TRTC
            updateStreams()
            AtomicAudienceRuntimeRegistry.info("AUTO 已选择 TRTC 主播主流")
        }
    }

    private fun selectAtomic() {
        if (closed || probe.failed || selected != LivePlaybackMode.AUTO) return
        selected = LivePlaybackMode.ATOMIC_PLAYER
        probe.finish()
        videos.clear()
        audios.clear()
        cleanupAudienceResource("停止 TRTC 探测视频") { stopVideo() }
        cleanupAudienceResource("移除 TRTC 探测视图") { container.removeView(video) }
        AtomicAudienceRuntimeRegistry.info("AUTO 已选择 AtomicPlayer")
    }

    private fun stopVideo() {
        if (binding == 0) return
        cloud.stopRemoteView(owner, TRTC_VIDEO_STREAM_TYPE_BIG)
        binding = 0
    }

    private fun stopPlayer(): Boolean {
        stopObserving?.let { stop ->
            cleanupAudienceResource("取消播放器事件") { stop() }
            cleanupAudienceResource("静音 AtomicPlayer") { AndroidAtomicPlayback.player.setVolume(0) }
            if (probe.stopPlayer { AndroidAtomicPlayback.player.stopPlay() }) stopObserving = null
        }
        if (rendererAttached) cleanupAudienceResource("解绑 AtomicPlayer") {
            AndroidAtomicPlayback.renderer.detach(container, attachment)
            rendererAttached = false
        }
        // 保留 close 的最后清理机会。停播未确认时不能开启第二条音轨，也不继续拉取探测流。
        if (stopObserving != null && !closed) {
            cleanupAudienceResource("停止 TRTC 探测视频") { stopVideo() }
            cleanupAudienceResource("播放错误通知") { onPlayerError(-1) }
            return false
        }
        return stopObserving == null
    }

    fun close() {
        if (closed) return
        closed = true
        probe.finish()
        cleanupAudienceResource("移除 TRTC 监听") { cloud.removeListener(this) }
        stopPlayer()
        cleanupAudienceResource("停止 TRTC 视频") { stopVideo() }
        if (audioSubscribed) cleanupAudienceResource("静音 TRTC") { cloud.muteRemoteAudio(owner, true) }
        cleanupAudienceResource("恢复 TRTC 默认接收模式") { cloud.setDefaultStreamRecvMode(true, true) }
        cleanupAudienceResource("移除 TRTC 视图") { container.removeView(video) }
    }
}
