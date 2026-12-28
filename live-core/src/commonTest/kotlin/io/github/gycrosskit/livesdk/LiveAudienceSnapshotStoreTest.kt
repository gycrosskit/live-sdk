package io.github.gycrosskit.livesdk

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotSame
import kotlin.test.assertSame
import kotlin.test.assertTrue
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.flow.take
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.yield

class LiveAudienceSnapshotStoreTest {
    @Test
    fun `cumulative updates only convert additions even across reloads`() {
        val store = LiveAudienceSnapshotStore("room")
        var conversions = 0
        fun push(list: List<LiveAudienceMessageSnapshot>) =
            store.appendBarrageSnapshot(list, { item, _ -> item.identityKey }) { conversions++; it }
        val items = (1L..201L).map { message(sequence = it) }
        for (count in 1..200) assertEquals(1, push(items.take(count)))
        assertEquals(200, conversions)
        val replacement = items[10].copy(content = "edited")
        val changed = items.toMutableList().apply { set(10, replacement) }
        assertEquals(2, push(changed))
        assertEquals(0, push(changed.reversed()))
        assertEquals(0, push(changed.drop(10)))
        assertEquals(1, push(listOf(items.first(), items.first())))
        assertEquals(203, conversions)
    }

    @Test
    fun `repeated history keeps the fast path but a missing key still resets the prefix`() {
        val store = LiveAudienceSnapshotStore("room")
        val (a, b, c, d) = (1L..4L).map { message(sequence = it) }
        var reads = 0
        fun push(items: List<LiveAudienceMessageSnapshot>) = store.appendBarrageSnapshot(
            items, { item, _ -> reads++; item.identityKey }, { it },
        )
        assertEquals(2, push(listOf(a, b)))
        reads = 0
        assertEquals(1, push(listOf(a, a, b, c)))
        assertEquals(4, reads)
        assertEquals(1, push(listOf(c, a, d)))
        assertEquals(0, push(listOf(c, a, d)))
        assertEquals(listOf(a, b, c, d), store.snapshot().messages)
    }

    @Test
    fun `two renderers observe the same native snapshot flow`() = runTest {
        val store = LiveAudienceSnapshotStore("live-1")
        val first = mutableListOf<LiveAudienceContentSnapshot>()
        val second = mutableListOf<LiveAudienceContentSnapshot>()
        val firstJob = launch(start = CoroutineStart.UNDISPATCHED) { store.snapshots.take(3).toList(first) }
        val secondJob = launch(start = CoroutineStart.UNDISPATCHED) { store.snapshots.take(3).toList(second) }
        store.updateLoading(false)
        yield()
        store.updateIntroduction("notice")
        firstJob.join()
        secondJob.join()
        assertEquals(first, second)
        assertFalse(first[1].loading)
        assertEquals("notice", first.last().introduction)
    }

    @Test
    fun `message identity does not collide when payload contains separators`() {
        val store = LiveAudienceSnapshotStore("live-1")
        val first = message(content = "x|y", businessId = "", data = "z")
        val second = message(content = "x", businessId = "y|", data = "z")

        assertTrue(store.appendMessage(first))
        assertTrue(store.appendMessage(second))
        assertEquals(listOf(first, second), store.snapshot().messages)
    }

    @Test
    fun `batch append publishes only new messages`() {
        val store = LiveAudienceSnapshotStore("live-1")
        val first = message(sequence = 1)
        val second = message(sequence = 2)

        assertEquals(2, store.appendMessages(listOf(first, second, first)))
        assertEquals(0, store.appendMessages(listOf(first, second)))
        assertEquals(listOf(first, second), store.snapshot().messages)
    }

    @Test
    fun `member churn leaves the full cumulative window and deduplication intact`() = runTest {
        val store = LiveAudienceSnapshotStore("live-1")
        val changes = mutableListOf<LiveMemberChanged>()
        backgroundScope.launch(start = CoroutineStart.UNDISPATCHED) {
            store.memberChanged.toList(changes)
        }
        val incoming = (1L..200L).map { message(sequence = it) }
        assertEquals(200, store.appendBarrageSnapshot(incoming))
        val before = store.snapshot()
        repeat(150) {
            store.emitMemberChanged("id-$it", "viewer", true)
            store.emitMemberChanged("id-$it", "viewer", false)
            yield()
        }
        assertEquals(300, changes.size)
        assertEquals(0, store.appendBarrageSnapshot(incoming))
        assertSame(before, store.snapshot())
        val next = message(sequence = 201)
        assertEquals(1, store.appendBarrageSnapshot(incoming + listOf(next, next)))
        assertEquals(incoming.drop(1) + next, store.snapshot().messages)
        store.appendBarrageSnapshot(emptyList())
        assertEquals(1, store.appendBarrageSnapshot(listOf(incoming.first())))
        assertEquals(incoming.first(), store.snapshot().messages.last())
    }

    @Test
    fun `member changes preserve order and give each reentry a distinct id`() = runTest {
        val store = LiveAudienceSnapshotStore("room")
        val changes = mutableListOf<LiveMemberChanged>()
        val collector = launch(start = CoroutineStart.UNDISPATCHED) {
            store.memberChanged.take(3).toList(changes)
        }
        store.emitMemberChanged("A", "Alice", true)
        store.emitMemberChanged("A", "", false)
        store.emitMemberChanged("A", "Alice", true)
        collector.join()
        assertEquals(
            listOf(
                LiveMemberChanged(1, "A", "Alice", true),
                LiveMemberChanged(2, "A", "", false),
                LiveMemberChanged(3, "A", "Alice", true),
            ),
            changes,
        )
        assertTrue(store.snapshot().messages.isEmpty())
    }

    @Test
    fun `busy collector gets only the last 64 pending member changes in order`() = runTest {
        val store = LiveAudienceSnapshotStore("room")
        val changes = mutableListOf<LiveMemberChanged>()
        val firstSend = CompletableDeferred<Unit>()
        backgroundScope.launch(start = CoroutineStart.UNDISPATCHED) {
            store.memberChanged.collect {
                changes += it
                firstSend.await()
            }
        }
        store.emitMemberChanged("first", "First", true)
        yield()
        assertEquals(listOf(LiveMemberChanged(1, "first", "First", true)), changes)
        repeat(150) { store.emitMemberChanged("id-$it", "name", it % 2 == 0) }
        firstSend.complete(Unit)
        yield()
        assertEquals(
            (86..149).map { LiveMemberChanged(it + 2L, "id-$it", "name", it % 2 == 0) },
            changes.drop(1),
        )
        assertTrue(store.snapshot().messages.isEmpty())
    }

    @Test
    fun `unobserved joins and leaves never replay`() = runTest {
        val store = LiveAudienceSnapshotStore("room")
        val changes = mutableListOf<LiveMemberChanged>()
        store.emitMemberChanged("A", "first", true)
        repeat(2) {
            val collector = launch(start = CoroutineStart.UNDISPATCHED) {
                store.memberChanged.take(1).toList(changes)
            }
            yield()
            assertEquals(it, changes.size)
            store.emitMemberChanged("A", "current", true)
            collector.join()
            store.emitMemberChanged("A", "current", false)
        }
        assertEquals(listOf("current", "current"), changes.map { it.nickname })
        assertTrue(changes.last().eventId > changes.first().eventId)
    }

    @Test
    fun `barrage snapshot preserves composite identity and source reset on reconnect`() {
        val store = LiveAudienceSnapshotStore("live-1")
        val first = message(sequence = 1)
        val changed = listOf(
            first.copy(senderId = "other"), first.copy(timestampSeconds = 2.0),
            first.copy(content = "changed"), first.copy(businessId = "business|id"), first.copy(data = "payload|data"),
        )
        assertEquals(1, store.appendBarrageSnapshot(listOf(first)))
        assertEquals(changed.size, store.appendBarrageSnapshot(listOf(first) + changed))
        assertEquals(0, store.appendBarrageSnapshot(emptyList()))
        val reconnected = first.copy(timestampSeconds = 3.0)
        assertEquals(1, store.appendBarrageSnapshot(listOf(reconnected)))
        assertEquals(reconnected, store.snapshot().messages.last())
    }

    @Test
    fun `message list stays bounded and evicted identity can be received again`() {
        val store = LiveAudienceSnapshotStore("live-1")
        val first = message(sequence = 0)

        repeat(201) { sequence ->
            assertTrue(store.appendMessage(message(sequence = sequence.toLong())))
        }

        assertEquals(200, store.snapshot().messages.size)
        assertFalse(first in store.snapshot().messages)
        assertTrue(store.appendMessage(first))
        assertEquals(200, store.snapshot().messages.size)
        assertEquals(first, store.snapshot().messages.last())
    }

    @Test
    fun `audience count never falls below materialized users`() {
        val store = LiveAudienceSnapshotStore("live-1")
        val users = listOf(
            LiveAudienceUserSnapshot("user-1", "A", ""),
            LiveAudienceUserSnapshot("user-2", "B", ""),
        )

        store.updateAudience(users, count = 1)

        assertEquals(users, store.snapshot().audience)
        assertEquals(2, store.snapshot().audienceCount)
    }

    @Test
    fun `previous snapshot is not mutated by later sdk callbacks`() {
        val store = LiveAudienceSnapshotStore("live-1")
        val mutableAudience = mutableListOf(LiveAudienceUserSnapshot("user-1", "A", ""))
        store.appendMessage(message(sequence = 1))
        store.updateAudience(mutableAudience, count = 1)
        val previous = store.snapshot()

        store.appendMessage(message(sequence = 2))
        mutableAudience += LiveAudienceUserSnapshot("user-2", "B", "")

        assertEquals(listOf(message(sequence = 1)), previous.messages)
        assertEquals(1, previous.audience.size)
    }

    @Test
    fun `non message updates reuse immutable message snapshot`() {
        val store = LiveAudienceSnapshotStore("live-1")
        store.appendMessage(message(sequence = 1))
        val messages = store.snapshot().messages

        store.updateLoading(false)
        store.updateInteractionReady(true)

        assertSame(messages, store.snapshot().messages)
        store.appendMessage(message(sequence = 2))
        assertNotSame(messages, store.snapshot().messages)
    }

    @Test
    fun `interleaved callbacks preserve the other snapshot fields`() {
        val store = LiveAudienceSnapshotStore("live-1", "initial")
        val owner = LiveAudienceUserSnapshot("host", "Host", "avatar")
        store.updateHost(store.snapshot().host.copy(owner = owner))
        store.updateFollowState(true, true, false, 12)
        store.emitMemberChanged(owner.id, owner.name, joined = true)
        val previous = store.snapshot()
        store.updateIntroduction("notice")
        store.updateAudience(listOf(owner), count = 4)
        store.updateLoading(false)
        store.updateInteractionReady(true)
        store.updatePictureInPicture(true)
        store.emitLikeEffect()
        store.emitLikeEffect()
        store.emitMemberChanged(owner.id, owner.name, joined = false)

        val current = store.snapshot()
        assertEquals(previous.host, current.host)
        assertEquals("notice", current.introduction)
        assertEquals(4, current.audienceCount)
        assertFalse(current.loading)
        assertTrue(current.interactionReady && current.pictureInPicture)
        assertEquals(2L, current.likeEffectSequence)
        assertSame(previous.messages, current.messages)
        assertEquals("initial", previous.introduction)
        assertTrue(previous.messages.isEmpty())
    }

    private fun message(
        sequence: Long = 1,
        content: String = "content",
        businessId: String = "",
        data: String = "",
    ) = LiveAudienceMessageSnapshot(
        sequence = sequence,
        timestampSeconds = 1.0,
        senderId = "sender",
        senderName = "Sender",
        senderAvatarUrl = "",
        content = content,
        businessId = businessId,
        data = data,
    )
}

private fun LiveAudienceSnapshotStore.appendBarrageSnapshot(items: List<LiveAudienceMessageSnapshot>) =
    appendBarrageSnapshot(items, { item, _ -> item.identityKey }) { it }
