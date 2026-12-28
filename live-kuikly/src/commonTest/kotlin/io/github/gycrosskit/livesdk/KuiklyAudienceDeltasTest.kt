package io.github.gycrosskit.livesdk

import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

@OptIn(ExperimentalCoroutinesApi::class)
class KuiklyAudienceDeltasTest {
    @Test
    fun memberChangesAreLiveOnlyAndFailedDeliveryDoesNotRetryOrRefreshComments() = runTest {
        val changes = kotlinx.coroutines.flow.MutableSharedFlow<LiveMemberChanged>()
        val state = MutableStateFlow(LiveAudienceContentSnapshot.Empty)
        val events = mutableListOf<KuiklyAudienceDelta>()
        val room = KuiklyLiveRoom("live", false, true, deltaAudienceEvents = true)
        fun subscribe() = backgroundScope.launch {
            state.collectKuiklyAudienceEvents(room, changes, MutableStateFlow(null), MutableStateFlow(null),
                {}, {}, { events += it; it !is KuiklyAudienceDelta.MemberChanged })
        }
        val job = subscribe()
        runCurrent()
        val first = LiveMemberChanged(1, "u", "观众", joined = true)
        changes.emit(first)
        state.value = state.value.copy(audienceCount = 1)
        advanceTimeBy(200)
        assertEquals(1, events.filterIsInstance<KuiklyAudienceDelta.Messages>().size)
        job.cancel()
        runCurrent()
        changes.emit(first.copy(eventId = 2))
        subscribe()
        runCurrent()
        changes.emit(first.copy(eventId = 3, joined = false))
        runCurrent()
        assertEquals(listOf(1L, 3L), events.filterIsInstance<KuiklyAudienceDelta.MemberChanged>().map { it.event.eventId })
    }

    private val user = LiveAudienceUserSnapshot("user", "观众", "avatar")

    @Test
    fun countAndRosterRemainIndependentAndAReopenUsesANewRequest() = runTest {
        val snapshots = MutableStateFlow(LiveAudienceContentSnapshot.Empty.copy(audience = listOf(user)))
        val subscription = MutableStateFlow<Long?>(null)
        val audienceListResults = MutableStateFlow<LiveAudienceListResult?>(null)
        val events = mutableListOf<KuiklyAudienceDelta>()
        backgroundScope.launch { snapshots.collectKuiklyAudienceDeltas(subscription, audienceListResults, { events += it; true }, {}) }
        runCurrent()
        val state = events.filterIsInstance<KuiklyAudienceDelta.State>().single().json()
        assertTrue(state.optBoolean("delta"))
        val body = state.optJSONObject("snapshot")
        assertNull(body?.opt("audience"))
        assertNull(body?.opt("messages"))
        assertTrue(events.none { it is KuiklyAudienceDelta.Audience })

        snapshots.value = snapshots.value.copy(audienceCount = 17)
        runCurrent()
        assertEquals(KuiklyAudienceDelta.Count(17), events.last())
        subscription.value = 4
        runCurrent()
        assertTrue(events.none { it is KuiklyAudienceDelta.Audience })
        audienceListResults.value = LiveAudienceListResult(4, listOf(user))
        runCurrent()
        assertEquals(KuiklyAudienceDelta.Audience(4, listOf(user)), events.last())
        assertEquals(listOf(user), events.last().json().toLiveAudienceList())
        subscription.value = null
        runCurrent()
        val other = user.copy(id = "other")
        snapshots.value = snapshots.value.copy(audience = listOf(other))
        runCurrent()
        assertEquals(1, events.filterIsInstance<KuiklyAudienceDelta.Audience>().size)
        subscription.value = 6
        runCurrent()
        audienceListResults.value = LiveAudienceListResult(4, listOf(other))
        runCurrent()
        assertEquals(1, events.filterIsInstance<KuiklyAudienceDelta.Audience>().size)
        audienceListResults.value = LiveAudienceListResult(6, emptyList())
        runCurrent()
        assertEquals(KuiklyAudienceDelta.Audience(6, emptyList()), events.last())
        snapshots.value = snapshots.value.copy(audience = listOf(user))
        runCurrent()
        assertEquals(2, events.filterIsInstance<KuiklyAudienceDelta.Audience>().size)
    }

    @Test
    fun appendsOnlyNewMessagesAndRecoversWithBoundedWindowAfterOverflow() = runTest {
        val first = message(1)
        val snapshots = MutableStateFlow(LiveAudienceContentSnapshot.Empty.copy(messages = listOf(first)))
        val events = mutableListOf<KuiklyAudienceDelta.Messages>()
        backgroundScope.launch {
            snapshots.collectKuiklyAudienceDeltas(MutableStateFlow(null), MutableStateFlow(null), {
                if (it is KuiklyAudienceDelta.Messages) events += it
                true
            }, {})
        }
        runCurrent()
        assertEquals(KuiklyAudienceDelta.Messages(listOf(first), true), events.single())

        val second = message(2).copy(senderAvatarUrl = "avatar")
        val third = message(3)
        snapshots.value = snapshots.value.copy(messages = listOf(first, second))
        runCurrent()
        snapshots.value = snapshots.value.copy(messages = listOf(first, second, third))
        runCurrent()
        advanceTimeBy(COMMENT_REFRESH_MILLIS + 1)
        assertFalse(events.last().replace)
        assertEquals(listOf(second, third), events.last().json().toLiveAudienceMessages())

        val window = (100..299).map { message(it.toLong()) }
        snapshots.value = snapshots.value.copy(messages = window)
        runCurrent()
        advanceTimeBy(COMMENT_REFRESH_MILLIS + 1)
        assertEquals(KuiklyAudienceDelta.Messages(window, true), events.last())
    }

    @Test
    fun replaysLatestWindowAfterFailedBridgeDeliveryWithoutNewMessages() = runTest {
        val first = message(1)
        val next = message(2)
        val snapshots = MutableStateFlow(LiveAudienceContentSnapshot.Empty.copy(messages = listOf(first)))
        val events = mutableListOf<KuiklyAudienceDelta.Messages>()
        var failNext = false
        backgroundScope.launch {
            snapshots.collectKuiklyAudienceDeltas(MutableStateFlow(null), MutableStateFlow(null), {
                if (it !is KuiklyAudienceDelta.Messages) true else if (failNext) {
                    failNext = false
                    false
                } else {
                    events += it
                    true
                }
            }, {})
        }
        runCurrent()
        failNext = true
        snapshots.value = snapshots.value.copy(messages = listOf(first, next))
        runCurrent()
        advanceTimeBy(COMMENT_REFRESH_MILLIS + 1)
        assertEquals(1, events.size)
        advanceTimeBy(150)
        assertEquals(KuiklyAudienceDelta.Messages(listOf(first, next), true), events.last())
    }

    @Test
    fun slowLegacySnapshotEncodingCoalescesLaterCommentsWithoutDroppingTheFinalWindow() = runTest {
        val snapshots = MutableStateFlow(LiveAudienceContentSnapshot.Empty)
        val published = mutableListOf<List<LiveAudienceMessageSnapshot>>()
        val encoding = CompletableDeferred<Unit>()
        backgroundScope.launch {
            snapshots.collectKuiklyAudienceEvents(lightweight = true, emitSnapshot = { snapshot ->
                if (snapshot.messages.lastOrNull()?.sequence == 1L) encoding.await()
                published += snapshot.messages
            }, emitLike = {})
        }
        runCurrent()
        snapshots.value = snapshots.value.copy(messages = listOf(message(1)))
        runCurrent()
        advanceTimeBy(COMMENT_REFRESH_MILLIS + 1)
        snapshots.value = snapshots.value.copy(messages = listOf(message(1), message(2)))
        runCurrent()
        snapshots.value = snapshots.value.copy(messages = listOf(message(1), message(2), message(3)))
        advanceTimeBy(COMMENT_REFRESH_MILLIS * 2)
        assertEquals(listOf(emptyList()), published)

        encoding.complete(Unit)
        advanceTimeBy(COMMENT_REFRESH_MILLIS + 1)
        assertEquals(listOf(emptyList(), listOf(message(1)), snapshots.value.messages), published)
    }

    private fun message(sequence: Long) = LiveAudienceMessageSnapshot(sequence, 0.0, "user", "", "", "message")
}
