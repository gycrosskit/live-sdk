package io.github.gycrosskit.livesdk

import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlin.test.Test
import kotlin.test.assertEquals

@OptIn(ExperimentalCoroutinesApi::class)
class AtomicAudienceSessionTest {
    @Test
    fun `shared store stays reserved until a late leave success or failure has settled`() = runTest {
        for (success in listOf(true, false)) {
            val gate = ImmediateGate()
            var leaveFinished: ((Boolean, Int, String) -> Unit)? = null
            val current = AtomicAudienceSession(
                liveId = "old-room",
                messages = AtomicAudienceSessionMessages("queue", "join", "invoke"),
                events = RecordingEvents(),
                join = {},
                leave = { leaveFinished = it },
                gate = gate,
                scope = CoroutineScope(coroutineContext + SupervisorJob()),
                awaitStoreCallbackAfterTimeout = true,
            )
            current.joined()
            current.release()
            advanceTimeBy(ATOMIC_LEAVE_TIMEOUT_MILLIS)
            runCurrent()
            assertEquals(0, gate.releaseCount, "The next room must not join while the old SDK callback can mutate the Store")

            val result = requireNotNull(leaveFinished)
            result(success, if (success) 0 else -1, "")
            result(success, if (success) 0 else -1, "")
            assertEquals(1, gate.releaseCount)
        }
    }

    @Test
    fun `timed out shared store join is settled before scheduling leave`() = runTest {
        val gate = ImmediateGate()
        val events = RecordingEvents()
        var leaveCount = 0
        val old = AtomicAudienceSession(
            liveId = "old-room",
            messages = AtomicAudienceSessionMessages("queue", "join", "invoke"),
            events = events,
            join = {},
            leave = { finished -> leaveCount++; finished(true, 0, "") },
            gate = gate,
            scope = CoroutineScope(coroutineContext + SupervisorJob()),
            awaitStoreCallbackAfterTimeout = true,
        )
        advanceTimeBy(ATOMIC_JOIN_TIMEOUT_MILLIS)
        runCurrent()
        assertEquals(1, events.joinFailed)
        assertEquals(0, leaveCount)
        assertEquals(0, gate.releaseCount)

        old.joined { error("A timed out room cannot update the page") }
        assertEquals(0, events.joinSucceeded)
        assertEquals(1, leaveCount)
        assertEquals(1, gate.releaseCount)
    }

    @Test
    fun `terminal callback during join still times out and releases the gate`() = runTest {
        for (ended in listOf(true, false)) {
            val gate = ImmediateGate()
            val events = RecordingEvents()
            var leaveCount = 0
            val session = AtomicAudienceSession(
                liveId = "live-terminal",
                messages = AtomicAudienceSessionMessages("queue", "join", "invoke"),
                events = events,
                join = {},
                leave = { leaveCount++ },
                gate = gate,
                scope = CoroutineScope(coroutineContext + SupervisorJob()),
            )
            runCurrent()
            if (ended) session.liveEnded() else session.liveUnavailable("unavailable")
            session.release()
            advanceTimeBy(ATOMIC_JOIN_TIMEOUT_MILLIS)
            runCurrent()
            assertEquals(1, leaveCount)
            // 清理开始后的迟到 join 不能恢复观看或重新开启一次 leave。
            session.joined()
            assertEquals(0, events.joinSucceeded)
            advanceTimeBy(ATOMIC_LEAVE_TIMEOUT_MILLIS)
            runCurrent()
            assertEquals(1, gate.releaseCount)
        }
    }

    @Test
    fun `release during join waits for sdk callback before leaving`() {
        val gate = ImmediateGate()
        val events = RecordingEvents()
        var leaveCount = 0
        var leaveFinished: ((Boolean, Int, String) -> Unit)? = null
        val session = session(
            gate = gate,
            events = events,
            leave = { callback ->
                leaveCount += 1
                leaveFinished = callback
            },
        )

        session.release()
        assertEquals(0, leaveCount)

        var hostUpdates = 0
        session.joined { hostUpdates++ }
        assertEquals(1, leaveCount)
        assertEquals(0, events.joinSucceeded)
        assertEquals(0, hostUpdates)

        leaveFinished?.invoke(true, 0, "")
        assertEquals(1, gate.releaseCount)
    }

    @Test
    fun `accepted join prepares host before delivering success`() {
        val events = RecordingEvents()
        val session = session(ImmediateGate(), events, leave = { it(true, 0, "") })
        var hostUpdates = 0

        session.joined {
            assertEquals(0, events.joinSucceeded)
            hostUpdates++
        }
        session.joined { hostUpdates++ }

        assertEquals(1, hostUpdates)
        assertEquals(1, events.joinSucceeded)
        session.release()
    }

    @Test
    fun `terminal callbacks after release do not notify or start another leave`() {
        for (joined in listOf(false, true)) {
            val gate = ImmediateGate()
            val events = RecordingEvents()
            var leaveCount = 0
            var leaveFinished: ((Boolean, Int, String) -> Unit)? = null
            val session = session(gate, events, leave = { callback ->
                leaveCount++
                leaveFinished = callback
            })
            if (joined) session.joined()
            session.release()
            session.liveEnded("late")
            session.liveUnavailable("late")
            if (!joined) session.joined { error("Released join cannot update host") }

            assertEquals(0, events.liveEnded)
            assertEquals(0, events.liveUnavailable)
            assertEquals(1, leaveCount)
            leaveFinished?.invoke(true, 0, "")
            assertEquals(1, gate.releaseCount)
        }
    }

    @Test
    fun `live ended is delivered once and late callbacks are ignored`() {
        val gate = ImmediateGate()
        val events = RecordingEvents()
        var leaveFinished: ((Boolean, Int, String) -> Unit)? = null
        val session = session(
            gate = gate,
            events = events,
            leave = { callback -> leaveFinished = callback },
        )
        session.joined()

        session.liveEnded("ended")
        session.liveEnded("duplicate")
        session.joinFailed(10, "late")

        assertEquals(1, events.joinSucceeded)
        assertEquals(1, events.liveEnded)
        assertEquals(0, events.joinFailed)
        leaveFinished?.invoke(true, 0, "")
        assertEquals(1, gate.releaseCount)
    }

    @Test
    fun `join failure releases gate once and ignores late success`() {
        val gate = ImmediateGate()
        val events = RecordingEvents()
        var leaveFinished: ((Boolean, Int, String) -> Unit)? = null
        val session = session(
            gate = gate,
            events = events,
            leave = { callback -> leaveFinished = callback },
        )

        session.joinFailed(7, "failed")
        session.joined()
        leaveFinished?.invoke(false, 8, "leave failed")

        assertEquals(1, events.joinFailed)
        assertEquals(0, events.joinSucceeded)
        assertEquals(1, gate.releaseCount)
    }

    private fun session(
        gate: AtomicAudienceSessionGate,
        events: AtomicAudienceSessionEvents,
        leave: ((Boolean, Int, String) -> Unit) -> Unit,
    ) = AtomicAudienceSession(
        liveId = "live-1",
        messages = AtomicAudienceSessionMessages("queue", "join", "invoke"),
        events = events,
        join = {},
        leave = leave,
        gate = gate,
        scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined),
    )

    private class ImmediateGate : AtomicAudienceSessionGate {
        var releaseCount = 0

        override fun acquire(
            token: Any,
            liveId: String,
            onTimeout: () -> Unit,
            start: () -> Unit,
        ) = start()

        override fun release(token: Any) {
            releaseCount += 1
        }
    }

    private class RecordingEvents : AtomicAudienceSessionEvents {
        var joinSucceeded = 0
        var joinFailed = 0
        var liveEnded = 0
        var liveUnavailable = 0

        override fun onJoinStarted() = Unit
        override fun onJoinSucceeded() {
            joinSucceeded += 1
        }

        override fun onJoinFailed(code: Int, message: String) {
            joinFailed += 1
        }

        override fun onLiveUnavailable(message: String) {
            liveUnavailable++
        }
        override fun onLiveEnded() {
            liveEnded += 1
        }
    }
}
