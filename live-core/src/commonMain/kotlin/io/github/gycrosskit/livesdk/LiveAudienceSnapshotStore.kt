package io.github.gycrosskit.livesdk

import kotlinx.coroutines.channels.BufferOverflow
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.filterNotNull

/**
 * 三端共用观看状态及进场提示，所有写入在主线程串行执行。
 *
 * 平台层只把 SDK 回调转换为中立模型；弹幕去重、有界列表、加载、PiP、主播和观众快照的
 * 状态更新规则只在 commonMain 维护一份。
 */
internal class LiveAudienceSnapshotStore(
    liveId: String,
    initialIntroduction: String = "",
) {
    // 内部去重队列不直接暴露给 UI，只发布不可变快照。
    private val messages = ArrayDeque<LiveAudienceMessageSnapshot>()
    private val knownMessageKeys = linkedSetOf<LiveAudienceMessageIdentity>()
    private var barrageKeys = linkedSetOf<LiveAudienceMessageIdentity>()
    private var joinSequence = 0L
    private var lastJoinedUserId: String? = null
    // 无订阅时不重放。跨桥繁忙时只保留最新待发项，null 仅用于撤销该项。
    private val arrivals = MutableSharedFlow<LiveMemberJoined?>(
        extraBufferCapacity = 1,
        onBufferOverflow = BufferOverflow.DROP_OLDEST,
    )
    val memberJoined = arrivals.filterNotNull()

    val snapshots = MutableStateFlow(
        LiveAudienceContentSnapshot.Empty.copy(
            introduction = initialIntroduction,
            host = emptyLiveAudienceHost(liveId),
        ),
    )
    val audienceListResults = MutableStateFlow<LiveAudienceListResult?>(null)

    /** 读取已发布快照；后续回调通过 copy 更新，不会原地改写旧快照。 */
    fun snapshot() = snapshots.value

    fun updateIntroduction(value: String) {
        snapshots.value = snapshot().copy(introduction = value)
    }

    fun updateInteractionReady(ready: Boolean) {
        snapshots.value = snapshot().copy(interactionReady = ready)
    }

    fun updateLoading(visible: Boolean) {
        snapshots.value = snapshot().copy(loading = visible)
    }

    fun updatePictureInPicture(enabled: Boolean) {
        snapshots.value = snapshot().copy(pictureInPicture = enabled)
    }

    fun emitLikeEffect() {
        val current = snapshot()
        snapshots.value = current.copy(likeEffectSequence = current.likeEffectSequence + 1)
    }

    fun updateHost(value: LiveAudienceHostSnapshot) {
        snapshots.value = snapshot().copy(host = value)
    }

    fun updateFollowState(
        visible: Boolean,
        followed: Boolean,
        requestRunning: Boolean,
        fansCount: Long,
    ) {
        val current = snapshot()
        snapshots.value = current.copy(host = current.host.copy(
            followVisible = visible,
            followed = followed,
            followRequestRunning = requestRunning,
            fansCount = fansCount,
        ))
    }

    fun updateAudience(users: List<LiveAudienceUserSnapshot>, count: Int) {
        snapshots.value = snapshot().copy(audience = users.toList(), audienceCount = maxOf(count, users.size))
    }

    fun updateAudienceList(users: List<LiveAudienceUserSnapshot>) {
        snapshots.value = snapshot().copy(audience = users.toList())
    }

    fun updateAudienceCount(count: Int) {
        snapshots.value = snapshot().copy(audienceCount = count.coerceAtLeast(0))
    }

    /** SDK 累计列表独立去重，不能因 UI 的 200 条窗口淘汰而重放旧弹幕。 */
    fun <T> appendBarrageSnapshot(
        incoming: List<T>,
        identity: (T, LiveAudienceMessageIdentity?) -> LiveAudienceMessageIdentity?,
        convert: (T) -> LiveAudienceMessageSnapshot,
    ): Int {
        // SDK 只提供累计列表。完整比对旧前缀，不能仅凭末项或长度推断中间没有替换。
        val previous = barrageKeys.iterator()
        var expected = if (previous.hasNext()) previous.next() else null
        val added = mutableListOf<LiveAudienceMessageSnapshot>()
        for (item in incoming) {
            val key = identity(item, expected) ?: continue
            if (expected != null) {
                // SDK 的累计列表可能重复投递旧项。跳过已知项后仍须匹配完整前缀，否则回退重建。
                if (expected != key) {
                    if (key in barrageKeys) continue
                    return reconcileBarrages(incoming, identity, convert)
                }
                expected = if (previous.hasNext()) previous.next() else null
                continue
            }
            if (barrageKeys.add(key)) added.add(convert(item))
        }
        if (expected != null) return reconcileBarrages(incoming, identity, convert)
        return appendMessages(added)
    }

    private fun <T> reconcileBarrages(
        incoming: List<T>,
        identity: (T, LiveAudienceMessageIdentity?) -> LiveAudienceMessageIdentity?,
        convert: (T) -> LiveAudienceMessageSnapshot,
    ): Int {
        val current = linkedSetOf<LiveAudienceMessageIdentity>()
        val added = mutableListOf<LiveAudienceMessageSnapshot>()
        for (item in incoming) {
            val key = identity(item, null) ?: continue
            if (current.add(key) && key !in barrageKeys) added.add(convert(item))
        }
        barrageKeys = current
        return appendMessages(added)
    }

    /**
     * 批量追加一次 SDK 状态更新中的新增消息，只发布一次快照。
     * 同一 SDK sequence 可能在重连后复用，因此稳定键同时包含发送者、时间和内容。
     */
    fun appendMessages(incoming: Iterable<LiveAudienceMessageSnapshot>): Int {
        var appended = 0
        incoming.forEach { message ->
            if (knownMessageKeys.add(message.identityKey)) {
                messages.addLast(message)
                appended++
            }
        }
        if (appended == 0) return 0
        while (messages.size > MAX_MESSAGE_COUNT) {
            knownMessageKeys.remove(messages.removeFirst().identityKey)
        }
        snapshots.value = snapshot().copy(messages = messages.toList())
        return appended
    }

    fun appendMessage(message: LiveAudienceMessageSnapshot): Boolean =
        appendMessages(listOf(message)) > 0

    fun memberChanged(userId: String, nickname: String, joined: Boolean) {
        if (joined) {
            if (arrivals.subscriptionCount.value == 0) return
            lastJoinedUserId = userId
            arrivals.tryEmit(LiveMemberJoined(++joinSequence, userId, nickname))
        } else if (lastJoinedUserId == userId) {
            clearMemberJoin()
        }
    }

    fun clearMemberJoin() {
        lastJoinedUserId = null
        arrivals.tryEmit(null)
    }
}

/** 使用结构化键避免字段内容包含分隔符时产生误判，同时保留重连后的综合去重语义。 */
internal data class LiveAudienceMessageIdentity(
    val senderId: String,
    val sequence: Long,
    val timestampSeconds: Double,
    val content: String,
    val businessId: String,
    val data: String,
)

internal val LiveAudienceMessageSnapshot.identityKey: LiveAudienceMessageIdentity
    get() = LiveAudienceMessageIdentity(
        senderId = senderId,
        sequence = sequence,
        timestampSeconds = timestampSeconds,
        content = content,
        businessId = businessId,
        data = data,
    )

private fun emptyLiveAudienceHost(liveId: String) = LiveAudienceHostSnapshot(
    roomId = liveId,
    roomName = "",
    owner = null,
    followVisible = false,
    followed = false,
    followRequestRunning = false,
    fansCount = 0,
)

private const val MAX_MESSAGE_COUNT = 200
