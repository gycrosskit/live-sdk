package io.github.gycrosskit.livesdk

import kotlin.test.*

class LiveDiagnosticTest {
    @Test fun reentrantBindingKeepsUnavailableWithItsOriginalOutput() {
        val events = mutableListOf<LiveDiagnosticEvent>()
        lateinit var emitter: LiveDiagnosticEmitter
        emitter = LiveDiagnosticEmitter { object : LiveDiagnosticObserver {
            override fun onLiveDiagnostic(event: LiveDiagnosticEvent) {
                events += event
                if (event.kind == LiveDiagnosticKind.RENDER_BOUND && event.generation == 1L)
                    emitter.bound(LiveDiagnosticSource.ANDROID_ATOMIC_LIVE_VIEW)
            }
        } }
        emitter.bound(LiveDiagnosticSource.ANDROID_ATOMIC_LIVE_VIEW)
        assertEquals(listOf(1L, 2L, 2L, 1L), events.map { it.generation })
        assertTrue(events.filter { it.kind == LiveDiagnosticKind.FIRST_FRAME }.all { it.state == LiveDiagnosticState.UNAVAILABLE })
    }

    @Test fun operationResultUsesCapturedOutputEvenAfterAnotherBinding() {
        val events = mutableListOf<LiveDiagnosticEvent>()
        val target = object : LiveDiagnosticObserver { override fun onLiveDiagnostic(event: LiveDiagnosticEvent) { events += event } }
        val emitter = LiveDiagnosticEmitter { target }
        emitter.bound(LiveDiagnosticSource.IOS_UIKIT_MOUNT)
        val operation = emitter.operationId("barrage:11111111-1111-1111-1111-111111111111")
        val output = emitter.generation
        emitter.bound(LiveDiagnosticSource.IOS_UIKIT_MOUNT)
        emitter.emit(LiveDiagnosticKind.BARRAGE_RESULT, LiveDiagnosticState.FAILED, LiveDiagnosticSource.IOS_BARRAGE_STORE,
            10001, operation, output)
        assertEquals(1L, events.last().generation)
        assertEquals(operation, events.last().operationId)
        assertEquals(10001, events.last().code)
    }

    @Test fun noObserverSkipsOperationsAndObserverFailureCannotEscape() {
        val emitter = LiveDiagnosticEmitter { null }
        assertNull(emitter.operationId(null))
        emitter.bound(LiveDiagnosticSource.IOS_UIKIT_MOUNT)
        LiveDiagnosticEmitter { object : LiveDiagnosticObserver {
            override fun onLiveDiagnostic(event: LiveDiagnosticEvent) { error("observer failed") }
        } }.bound(LiveDiagnosticSource.IOS_UIKIT_MOUNT)
    }

    @Test fun connectionCyclesKeepRealResultsWithOneListenerIdentity() {
        val events = mutableListOf<LiveDiagnosticEvent>()
        val emitter = LiveDiagnosticEmitter { object : LiveDiagnosticObserver {
            override fun onLiveDiagnostic(event: LiveDiagnosticEvent) { events += event }
        } }
        emitter.connection(LiveDiagnosticState.CONNECTING, LiveDiagnosticSource.ANDROID_IM_SDK)
        emitter.connection(LiveDiagnosticState.FAILED, LiveDiagnosticSource.ANDROID_IM_SDK, 6012)
        emitter.connection(LiveDiagnosticState.CONNECTING, LiveDiagnosticSource.ANDROID_IM_SDK)
        emitter.connection(LiveDiagnosticState.CONNECTED, LiveDiagnosticSource.ANDROID_IM_SDK)
        assertEquals(listOf(1L, 1L, 2L, 2L), events.map { it.generation })
        assertEquals(1, events.map { it.instanceId }.toSet().size)
        assertEquals(6012, events[1].code)
    }
}
