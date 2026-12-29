package io.github.gycrosskit.livesdk

import com.tencent.kuikly.core.nvi.serialization.json.JSONObject
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Job
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.launch

internal sealed interface KuiklyAudienceDelta {
    data class State(val snapshot: LiveAudienceContentSnapshot) : KuiklyAudienceDelta
    data class Count(val count: Int) : KuiklyAudienceDelta
    data class Audience(val requestId: Long, val users: List<LiveAudienceUserSnapshot>) : KuiklyAudienceDelta
    data class MemberChanged(val event: LiveMemberChanged) : KuiklyAudienceDelta
    data class Messages(val messages: List<LiveAudienceMessageSnapshot>, val replace: Boolean) : KuiklyAudienceDelta

    fun fields(): Map<String, Any> = when (this) {
        is State -> snapshot.toKuiklySnapshotEventMap(delta = true)
        is Count -> mapOf("type" to "audienceCount", "count" to count)
        is Audience -> mapOf("type" to "audienceList", "requestId" to requestId,
            "audience" to users.map { it.toKuiklyUserFields() })
        is MemberChanged -> mapOf("type" to "memberChanged", "eventId" to event.eventId,
            "userId" to event.userId, "nickname" to event.nickname, "joined" to event.joined,
            "avatarUrl" to event.avatarUrl)
        is Messages -> mapOf("type" to "messageBatch", "replace" to replace,
            "messages" to messages.map { it.toKuiklyMessageFields() })
    }

    fun json(): JSONObject = when (this) {
        is State -> snapshot.toKuiklySnapshotEventJson(delta = true)
        is Count, is MemberChanged -> kuiklyJsonObject(fields())
        is Audience -> JSONObject().put("type", "audienceList").put("requestId", requestId)
            .put("audience", kuiklyJsonArray(users.map { kuiklyJsonObject(it.toKuiklyUserFields()) }))
        is Messages -> JSONObject().put("type", "messageBatch").put("replace", replace)
            .put("messages", kuiklyJsonArray(messages.map { kuiklyJsonObject(it.toKuiklyMessageFields()) }))
    }
}

internal fun JSONObject.audienceRequestId(): Long? =
    optLong("requestId").takeIf { opt("enabled") == true && it > 0 }

internal suspend fun StateFlow<LiveAudienceContentSnapshot>.collectKuiklyAudienceEvents(
    room: KuiklyLiveRoom,
    memberChanged: Flow<LiveMemberChanged>,
    audienceRequest: StateFlow<Long?>,
    audienceListResults: StateFlow<LiveAudienceListResult?>,
    emitSnapshot: suspend (LiveAudienceContentSnapshot) -> Unit,
    emitLike: suspend (Long) -> Unit,
    emitDelta: suspend (KuiklyAudienceDelta) -> Boolean,
) = coroutineScope {
    // 与快照共用节点生命周期。成员事件只尝试一次，不阻塞评论恢复。
    launch(start = CoroutineStart.UNDISPATCHED) {
        memberChanged.collect { emitDelta(KuiklyAudienceDelta.MemberChanged(it)) }
    }
    if (room.deltaAudienceEvents) {
        collectKuiklyAudienceDeltas(audienceRequest, audienceListResults, emitDelta, emitLike)
    } else {
        collectKuiklyAudienceEvents(room.lightweightAudienceEvents, emitSnapshot, emitLike)
    }
}

internal suspend fun StateFlow<LiveAudienceContentSnapshot>.collectKuiklyAudienceDeltas(
    audienceRequest: StateFlow<Long?>,
    audienceListResults: StateFlow<LiveAudienceListResult?>,
    emit: suspend (KuiklyAudienceDelta) -> Boolean,
    emitLike: suspend (Long) -> Unit,
) = coroutineScope {
    var latest = value
    var lastState: LiveAudienceContentSnapshot? = null
    var lastCount: Int? = null
    var lastAudienceRequest: Long? = null
    var sentMessages: List<LiveAudienceMessageSnapshot>? = null
    var sentLike = latest.likeEffectSequence
    var messageJob: Job? = null
    var likeJob: Job? = null

    suspend fun flushMessages(window: List<LiveAudienceMessageSnapshot>): Boolean {
        val previous = sentMessages
        if (previous == window) {
            sentMessages = window
            return true
        }
        val previousTail = previous?.lastOrNull()
        val overlap = if (previousTail == null) -1 else window.indexOfLast { it == previousTail }
        val added = if (overlap >= 0) window.drop(overlap + 1) else window
        // StateFlow 和这一个合批任务只保留最新有界窗口，跨桥积压后不尝试重放已经淘汰的消息。
        val replace = previous == null || (previous.isNotEmpty() && overlap < 0) || added.size > MAX_MESSAGE_BATCH
        val delivered = (!replace && added.isEmpty()) ||
            emit(KuiklyAudienceDelta.Messages(if (replace) window else added, replace))
        sentMessages = window.takeIf { delivered }
        return delivered
    }

    fun scheduleMessages() {
        messageJob = launch {
            var interval = COMMENT_REFRESH_MILLIS
            while (true) {
                delay(interval)
                val window = this@collectKuiklyAudienceDeltas.value.messages
                val delivered = flushMessages(window)
                if (delivered && window === this@collectKuiklyAudienceDeltas.value.messages) break
                // 失败后只重试最新窗口，即使这段时间没有新消息也能恢复。
                interval = if (delivered) COMMENT_REFRESH_MILLIS else MESSAGE_RECOVERY_DELAY_MILLIS
            }
            messageJob = null
        }
    }

    combine(this@collectKuiklyAudienceDeltas, audienceRequest, audienceListResults, ::Triple)
        .collect { (next, request, result) ->
            latest = next
            val presentation = next.copy(messages = emptyList(), audience = emptyList(),
                audienceCount = 0, likeEffectSequence = 0)
            if (lastState != presentation) {
                if (emit(KuiklyAudienceDelta.State(presentation.copy(audienceCount = next.audienceCount, likeEffectSequence = sentLike)))) {
                    lastState = presentation
                }
            }
            if (lastCount != next.audienceCount) {
                if (emit(KuiklyAudienceDelta.Count(next.audienceCount))) lastCount = next.audienceCount
            }
            if (request != null && request != lastAudienceRequest &&
                audienceRequest.value == request && result?.requestId == request) {
                if (emit(KuiklyAudienceDelta.Audience(request, result.users))) lastAudienceRequest = request
            }
            if (messageJob == null && sentMessages == null) {
                if (!flushMessages(next.messages)) scheduleMessages()
            } else if (messageJob == null && sentMessages !== next.messages) {
                scheduleMessages()
            }
            if (!next.interactionReady) {
                likeJob?.cancel()
                likeJob = null
            } else if (next.likeEffectSequence != sentLike && likeJob == null) {
                likeJob = launch {
                    do {
                        delay(LIKE_REFRESH_MILLIS)
                        sentLike = latest.likeEffectSequence
                        emitLike(sentLike)
                    } while (sentLike != latest.likeEffectSequence)
                    likeJob = null
                }
            }
        }
}

private const val MAX_MESSAGE_BATCH = 64
private const val MESSAGE_RECOVERY_DELAY_MILLIS = 100L
