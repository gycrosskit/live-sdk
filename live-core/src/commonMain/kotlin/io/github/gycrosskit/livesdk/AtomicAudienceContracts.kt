package io.github.gycrosskit.livesdk

/** 完整观看的播放方式。AUTO 同时开始 AtomicPlayer 播放和主播主视频探测，预览忽略此项。 */
enum class LivePlaybackMode {
    AUTO,
    ATOMIC_PLAYER,
    TRTC,
}

/** 可选的进房后播放错误通知。只传错误码，不触发关播或离房。 */
interface AtomicPlaybackErrorObserver {
    fun onPlaybackError(code: Int)
}

/** 两端 AtomicX 观看会话向业务层上报的稳定终态，不暴露厂商错误或 Store 类型。 */
interface AtomicAudienceListener {
    /** 已获得共享会话执行权，开始加入腾讯直播频道。 */
    fun onJoinStarted()

    /** 腾讯确认进房成功，App 此后才可请求直播业务接口。 */
    fun onJoinSucceeded()

    /**
     * 进房调用失败或超时。
     *
     * @param code 平台错误码，组件自身失败可使用负值。
     * @param message 原始事件文本，展示与脱敏策略由宿主决定。
     */
    fun onJoinFailed(code: Int, message: String)

    /**
     * 直播不存在或已经结束，宿主应提示并退出。
     *
     * @param message 原始事件文本，展示与脱敏策略由宿主决定。
     */
    fun onLiveUnavailable(message: String = "")

    /** 观看期间被主播或管理员移出当前直播间。 */
    fun onKickedOut()

    /** 观看期间收到关播或解散事件。 */
    fun onLiveEnded()

    /**
     * 当前登录观众的弹幕权限变化。
     *
     * @param disabled true 表示该账号禁止发送弹幕。
     */
    fun onCurrentUserMessageDisabled(disabled: Boolean)

    /**
     * 平台 PiP 实际状态变化：Android 读取 Activity/宿主回报，iOS 由宿主生命周期同步；关闭会话时清理 false。请求 accepted/实验准备回执不更新此状态。
     *
     * @param enabled 平台 PiP 标记，不能单独证明浮窗可见。
     */
    fun onPictureInPictureChanged(enabled: Boolean) = Unit
}

/**
 * 脱离平台 SDK 类型的单条直播间消息快照。
 *
 * @property sequence SDK 消息序号；重连后可能复用，不得单独用于去重。
 * @property timestampSeconds 消息时间，Unix 时间戳，单位为秒。
 * @property senderId 发送者账号 ID。
 * @property senderName 发送者展示名，允许为空。
 * @property senderAvatarUrl 发送者头像 URL，允许为空。
 * @property content 评论原文，允许携带扩展字段的消息为空。
 * @property businessId SDK 自定义业务标识，无值时为空。
 * @property data SDK 自定义透传数据，无值时为空。
 */
data class LiveAudienceMessageSnapshot(
    val sequence: Long,
    val timestampSeconds: Double,
    val senderId: String,
    val senderName: String,
    val senderAvatarUrl: String,
    val content: String,
    val businessId: String = "",
    val data: String = "",
)

/**
 * 当前观看节点的实时成员进出事件，不进入评论快照。
 *
 * @property eventId 节点内递增的成员事件序号，同一用户重进时重新分配。
 * @property userId SDK 用户 ID。
 * @property nickname 事件发生时的展示名，允许为空。
 * @property joined true 为加入，false 为离开。
 * @property avatarUrl 本次 SDK 回调中的成员头像地址，缺失时为空字符串。
 */
data class LiveMemberChanged(
    val eventId: Long,
    val userId: String,
    val nickname: String,
    val joined: Boolean,
    val avatarUrl: String = "",
)

/** 一次观众名单查询的结果，requestId 由页面在每次打开时生成。 */
data class LiveAudienceListResult(val requestId: Long, val users: List<LiveAudienceUserSnapshot>)

/**
 * 直播间用户的最小跨端快照。
 *
 * @property id 平台账号 ID。
 * @property name 展示名，允许为空。
 * @property avatarUrl 头像 URL，允许为空。
 */
data class LiveAudienceUserSnapshot(
    val id: String,
    val name: String,
    val avatarUrl: String,
)

/**
 * 直播间与主播关系的跨端快照。
 *
 * @property roomId 直播间 ID。
 * @property roomName 直播间名称。
 * @property owner 主播资料；尚未获得 LiveInfo 时为 `null`。
 * @property followVisible 当前账号是否可对主播执行关注操作。
 * @property followed 当前账号是否已关注主播。
 * @property followRequestRunning 关注或取消关注请求是否正在执行。
 * @property fansCount 主播粉丝数，未获得时为 `0`。
 */
data class LiveAudienceHostSnapshot(
    val roomId: String,
    val roomName: String,
    val owner: LiveAudienceUserSnapshot?,
    val followVisible: Boolean,
    val followed: Boolean,
    val followRequestRunning: Boolean,
    val fansCount: Long,
)

/**
 * shared 操作层所需的完整只读快照；Android/iOS 原生 SDK 都必须收敛到本模型。
 *
 * @property messages 最新的有界消息列表，已由模块内部去重。
 * @property introduction 直播简介或公告。
 * @property interactionReady 弹幕等互动 Store 是否已可用。
 * @property loading 原生观看会话是否仍在进房。
 * @property pictureInPicture 平台 PiP 实际状态；Android 读取 Activity/宿主回报，iOS 由宿主生命周期同步，关闭会话清理 false；accepted 不更新此值。
 * @property likeEffectSequence 点赞动效事件序号，每次收到有效点赞时递增。
 * @property host 当前直播间和主播快照。
 * @property audience 当前已获得资料的在线观众。
 * @property audienceCount 在线总数。按需查询名单时，人数可先于 [audience] 更新。
 */
data class LiveAudienceContentSnapshot(
    val messages: List<LiveAudienceMessageSnapshot>,
    val introduction: String,
    val interactionReady: Boolean,
    val loading: Boolean,
    val pictureInPicture: Boolean,
    val likeEffectSequence: Long,
    val host: LiveAudienceHostSnapshot,
    val audience: List<LiveAudienceUserSnapshot>,
    val audienceCount: Int,
) {
    companion object {
        /** 原生观看控件尚未安装时提供稳定空状态，避免 shared 感知平台初始化时序。 */
        val Empty = LiveAudienceContentSnapshot(
            messages = emptyList(),
            introduction = "",
            interactionReady = false,
            loading = true,
            pictureInPicture = false,
            likeEffectSequence = 0L,
            host = LiveAudienceHostSnapshot(
                roomId = "",
                roomName = "",
                owner = null,
                followVisible = false,
                followed = false,
                followRequestRunning = false,
                fansCount = 0L,
            ),
            audience = emptyList(),
            audienceCount = 0,
        )
    }
}

/** 直播列表预览状态不包含平台 View 或厂商错误对象。 */
enum class LivePreviewState {
    /** 未激活、未就绪或停止后显示封面。 */
    COVER,
    /** 已请求播放，正在准备或缓冲。 */
    LOADING,
    /** SDK 确认预览流播放。 */
    PLAYING,
    /** 预览失败；后续生命周期重新激活可重试。 */
    FAILED,
}
