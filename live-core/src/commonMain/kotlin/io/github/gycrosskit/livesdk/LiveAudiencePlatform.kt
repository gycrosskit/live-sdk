package io.github.gycrosskit.livesdk

/** ArkTS 等无法直接调用 Kotlin 类型的平台边界；全部操作与回调在 Main 串行执行。 */
interface LiveAudiencePlatform : LiveHostFollowGateway {
    /** 仅在取得公共会话令牌后调用；结果异步交给 observer。 */
    fun join(liveId: String, observer: LiveAudiencePlatformObserver)
    /** 完成本地释放及 SDK 离房调用后通知结果。平台须隔离旧会话和迟到事件。 */
    fun leave(onFinished: (Boolean, Int, String) -> Unit)
    fun sendBarrage(message: String, onFinished: (Boolean, String) -> Unit)
    fun sendLike(count: Int, onFinished: (Boolean) -> Unit)
    fun refreshAudience()
}

/** 可选操作关联，不改变旧平台/业务回执签名。 */
interface LiveBarrageOperationPlatform {
    fun sendBarrage(message: String, operationId: String, onFinished: (Boolean, String) -> Unit)
}

/** 平台只转换 SDK 数据；列表去重、消息上限和最终快照由 commonMain 维护。 */
interface LiveAudiencePlatformObserver {
    fun joined(host: LiveAudienceHostSnapshot, introduction: String)
    fun joinFailed(code: Int, message: String)
    fun liveEnded()
    fun kickedOut()
    fun messages(values: List<LiveAudienceMessageSnapshot>)
    /** 仅真实 SDK 成员事件；默认忽略以兼容只消费已有快照的 observer。 */
    fun memberChanged(user: LiveAudienceUserSnapshot, joined: Boolean, timestampSeconds: Double) {}
    fun audienceCount(count: Int) {}
    fun audienceList(users: List<LiveAudienceUserSnapshot>) {}
    fun audience(users: List<LiveAudienceUserSnapshot>, count: Int)
    fun likes(count: Int)
    fun pictureInPictureChanged(enabled: Boolean) {}
    fun messageDisabled(disabled: Boolean)
}

