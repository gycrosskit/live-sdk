package io.github.gycrosskit.livesdk

import com.tencent.kuikly.core.nvi.serialization.json.JSONObject
import kotlin.test.*

class KuiklyLiveDiagnosticTest {
    private val instance = "11111111-1111-1111-1111-111111111111"
    private fun event() = JSONObject().put("type", "diagnostic").put("instanceId", instance)
        .put("diagnosticKind", "FIRST_FRAME").put("diagnosticState", "UNAVAILABLE")
        .put("diagnosticSource", "OHOS_ATOMIC_PLAYER").put("diagnosticGeneration", 1)

    @Test fun defaultCallbacksDoNotPublishDiagnosticsAndOptInDoes() {
        val events = mutableListOf<Map<String, Any>>()
        var enabled = false
        val callbacks = kuiklyLiveCallbacks({ enabled }) { events += it }
        val listener = LivePlaybackCallbackListener { callbacks }
        val diagnostic = LiveDiagnosticEvent(LiveDiagnosticKind.FIRST_FRAME, LiveDiagnosticState.UNAVAILABLE,
            LiveDiagnosticSource.OHOS_ATOMIC_PLAYER, instance, 1)
        if (listener.liveDiagnosticsEnabled) listener.onLiveDiagnostic(diagnostic)
        assertTrue(events.isEmpty())
        enabled = true; listener.onLiveDiagnostic(diagnostic)
        assertEquals("UNAVAILABLE", events.single()["diagnosticState"])
        enabled = false; listener.onLiveDiagnostic(diagnostic)
        assertEquals(1, events.size)
    }

    @Test fun decoderRejectsUncontrolledIdentityAndFalseFirstFrameClaims() {
        assertNotNull(event().toLiveDiagnosticOrNull())
        assertNull(event().put("instanceId", "account-secret").toLiveDiagnosticOrNull())
        assertNull(event().put("diagnosticState", "OBSERVED").toLiveDiagnosticOrNull())
        assertNull(event().put("diagnosticGeneration", 1.5).toLiveDiagnosticOrNull())
        val value = event().put("diagnosticKind", "BARRAGE_RESULT").put("diagnosticState", "FAILED")
            .put("diagnosticSource", "OHOS_BARRAGE_STORE").put("code", 10001)
            .put("operationId", "secret-content").put("message", "secret-content")
        val fields = requireNotNull(value.toLiveDiagnosticOrNull()).toLiveDiagnosticFields()
        assertEquals(10001, fields["code"])
        assertFalse(fields.toString().contains("secret-content"))
    }

    @Test fun diagnosticConsumerFailureDoesNotInterruptPlaybackDispatch() {
        val callbacks = LivePlaybackCallbacks().apply { diagnosticObserver = object : LiveDiagnosticObserver {
            override fun onLiveDiagnostic(event: LiveDiagnosticEvent) { error("consumer") }
        } }
        assertTrue(event().dispatchLivePlaybackEvent(callbacks))
        assertFalse(JSONObject().put("type", "unknown").dispatchLivePlaybackEvent(callbacks))
    }
}
