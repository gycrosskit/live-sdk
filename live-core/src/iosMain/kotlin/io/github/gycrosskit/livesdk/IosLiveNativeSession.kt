@file:OptIn(kotlinx.cinterop.ExperimentalForeignApi::class)

package io.github.gycrosskit.livesdk

import platform.UIKit.UIView

/** 当前页面的 Main 观看实例，复用共用 Store/会话；不执行账号登录。
 *
 * @param liveId 当前实例固定的腾讯房间 ID。
 * @param callbacks Main 上交付的观看事件，宿主负责业务路由与提示。
 * @param likeReporter 已确认的点赞批次上报，不能承担同步阻塞任务。
 * @param playbackMode 本轮固定的完整观看模式，旧构造使用 AUTO。
 */
class IosLiveAudienceSession(
    liveId: String,
    callbacks: LivePlaybackCallbacks,
    likeReporter: LiveLikeReporter = LiveLikeReporter.None,
    deltaAudienceEvents: Boolean = false,
    playbackMode: LivePlaybackMode,
) {
    constructor(liveId: String, callbacks: LivePlaybackCallbacks, likeReporter: LiveLikeReporter, deltaAudienceEvents: Boolean) :
        this(liveId, callbacks, likeReporter, deltaAudienceEvents, LivePlaybackMode.AUTO)

    constructor(liveId: String, callbacks: LivePlaybackCallbacks, likeReporter: LiveLikeReporter = LiveLikeReporter.None) :
        this(liveId, callbacks, likeReporter, false)

    private val bridge = requireNotNull(IosLiveSdkRuntime.bridge) { "iOS live bridge is not installed" }
    private val player = IosAtomicAudienceView(bridge, liveId, LivePlaybackCallbackListener { callbacks }, likeReporter, playbackMode)
        .apply { if (deltaAudienceEvents) audienceListSubscribed = false }
    /** 当前实例的原生视频容器，由宿主挂载；仅 Main 操作。 */
    val view = UIView().also(player::mount)
    /** 与底层观看会话共用的中立状态流。 */
    val snapshots get() = player.snapshots
    /** 当前节点实时成员进出事件，未订阅时不保留。 */
    val memberChanged get() = player.memberChanged
    val audienceListResults: kotlinx.coroutines.flow.StateFlow<LiveAudienceListResult?> get() = player.audienceListResults
    /** 当前已确认观看快照。 */
    val snapshot: LiveAudienceContentSnapshot get() = player.snapshot
    /**
     * 发送原始弹幕文本，完成回调在 Main 返回结果和错误描述。
     *
     * @param message 原始弹幕文本，编码和用户文案由宿主决定。
     * @param callback 当前操作的完成回执；Native 结果在 Main 交付。
     */
    fun sendBarrage(message: String, callback: (Boolean, String) -> Unit) = player.sendBarrage(message, callback)
    fun sendBarrage(message: String, operationId: String, callback: (Boolean, String) -> Unit) = player.sendBarrage(message, operationId, callback)
    /** 将一次本地点赞加入当前会话的合并批次。 */
    fun like() = player.like()
    /** 切换当前主播关注目标；在途操作不会重复发送。 */
    fun toggleFollow() = player.toggleFollow()
    /** 刷新在线观众，结果通过 snapshots 发布。 */
    fun refreshAudience() = player.refreshAudience()
    /** 查询当前打开代次的名单；关闭时传 null。 */
    fun setAudienceListRequest(requestId: Long?) = player.setAudienceListRequest(requestId)
    /** 返回值仅表示实验接口请求已提交，不证明系统浮窗可见。 */
    fun enterPictureInPicture(wideContent: Boolean): Boolean = player.enterPictureInPicture(wideContent)
    /** 透传宿主平台状态；SDK 实验接口回执与浮窗实际可见性须分别验收。 */
    fun updatePictureInPicture(enabled: Boolean) = player.updatePictureInPicture(enabled)
    /** Main 幂等释放当前会话；此实例不能重新使用。 */
    fun release() = player.release()
}

/**
 * Main 创建的固定房间静音预览；宿主必须同步列表 active 与页面可见性。
 *
 * @param liveId 当前实例的腾讯直播间 ID，实例不可跨房间复用。
 * @param onStateChanged Main 上交付预览状态变化。
 */
class IosLivePreviewSession(liveId: String, onStateChanged: (LivePreviewState) -> Unit) {
    /** 当前实例的原生视频容器，由宿主挂载；仅 Main 操作。 */
    val view = UIView()
    private val bridge = requireNotNull(IosLiveSdkRuntime.bridge) { "iOS live bridge is not installed" }
    private val playback = IosAtomicLivePreviewPlayback(bridge) { native ->
        if (native != null) {
            native.setFrame(view.bounds)
            native.autoresizingMask = platform.UIKit.UIViewAutoresizingFlexibleWidth or
                platform.UIKit.UIViewAutoresizingFlexibleHeight
            view.addSubview(native)
        }
    }
    private val controller = AtomicLivePreviewController(liveId, playback, onStateChanged, AtomicAudienceLivePreviewStartGate)
    /**
     * 只有 active 与 visible 同时为 true 才播放；任一失效立即停止。
     *
     * @param active 列表项或房间业务激活标记，false 停止播放。
     * @param visible 宿主窗口或页面是否可见，false 停止预览。
     */
    fun update(active: Boolean, visible: Boolean) {
        controller.setActive(active)
        controller.setLifecycleStarted(visible)
    }
    /** Main 幂等释放当前会话；此实例不能重新使用。 */
    fun release() = controller.release()
}
