package io.github.gycrosskit.livesdk

import com.tencent.kuikly.core.nvi.serialization.json.JSONObject

internal fun kuiklyLiveCallbacks(diagnostics: () -> Boolean = { false }, emit: (Map<String, Any>) -> Unit) = LivePlaybackCallbacks(
    onJoinStarted = { emit(liveEventFields("joinStarted")) },
    onJoinSucceeded = { emit(liveEventFields("joinSucceeded")) },
    onJoinFailed = { code, message -> emit(liveEventFields("joinFailed", code, message)) },
    onLiveUnavailable = { emit(liveEventFields("liveUnavailable", message = it)) },
    onKickedOut = { emit(liveEventFields("kickedOut")) },
    onLiveEnded = { emit(liveEventFields("liveEnded")) },
    onCurrentUserMessageDisabled = { emit(mapOf("type" to "messageDisabled", "disabled" to it)) },
    onPictureInPictureChanged = { emit(mapOf("type" to "pictureInPictureChanged", "enabled" to it)) },
).apply {
    onPlaybackError = { code -> emit(liveEventFields("playbackError", code)) }
    diagnosticObserver = object : LiveDiagnosticObserver {
        override val liveDiagnosticsEnabled: Boolean get() = diagnostics()
        override fun onLiveDiagnostic(event: LiveDiagnosticEvent) { if (diagnostics()) emit(event.toLiveDiagnosticFields()) }
    }
}

internal fun LiveDiagnosticEvent.toLiveDiagnosticFields(): Map<String, Any> = buildMap {
    put("type", "diagnostic"); put("diagnosticKind", kind.name); put("diagnosticState", state.name)
    put("diagnosticSource", source.name); put("instanceId", instanceId); put("diagnosticGeneration", generation)
    code?.let { put("code", it) }; operationId?.let { put("operationId", it) }
}

internal fun JSONObject.toLiveDiagnosticOrNull(): LiveDiagnosticEvent? {
    val kind = LiveDiagnosticKind.entries.firstOrNull { it.name == optString("diagnosticKind") } ?: return null
    val state = LiveDiagnosticState.entries.firstOrNull { it.name == optString("diagnosticState") } ?: return null
    val source = LiveDiagnosticSource.entries.firstOrNull { it.name == optString("diagnosticSource") } ?: return null
    val instance = optString("instanceId").takeIf { Regex("[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}").matches(it) } ?: return null
    val token = (opt("diagnosticGeneration") as? Number)?.toDouble()?.takeIf { it.isFinite() && it >= 0 && it <= 9007199254740991.0 && it % 1.0 == 0.0 }?.toLong() ?: return null
    val code = (opt("code") as? Number)?.toDouble()?.takeIf { it.isFinite() && it >= Int.MIN_VALUE && it <= Int.MAX_VALUE && it % 1.0 == 0.0 }?.toInt()
    return runCatching { LiveDiagnosticEvent(kind, state, source, instance, token, code, optString("operationId")) }.getOrNull()
}

internal fun liveEventFields(type: String, code: Int = 0, message: String = ""): Map<String, Any> =
    mapOf("type" to type, "code" to code, "message" to message)

internal data class KuiklyLiveRoom(
    val liveId: String,
    val preview: Boolean,
    val active: Boolean,
    val lightweightAudienceEvents: Boolean = false,
    val deltaAudienceEvents: Boolean = false,
    val diagnostics: Boolean = false,
    val playbackMode: LivePlaybackMode = LivePlaybackMode.AUTO,
) {
    fun matchesSession(other: KuiklyLiveRoom): Boolean =
        liveId == other.liveId && preview == other.preview && lightweightAudienceEvents == other.lightweightAudienceEvents &&
            deltaAudienceEvents == other.deltaAudienceEvents && (preview || playbackMode == other.playbackMode)

    companion object {
        fun parse(value: String): KuiklyLiveRoom {
            val json = JSONObject(value)
            require(json.opt("liveId") is String &&
                (json.opt("preview") == null || json.opt("preview") is Boolean) &&
                (json.opt("active") == null || json.opt("active") is Boolean)) { "Invalid room configuration" }
            val liveId = json.optString("liveId")
            require(liveId.isNotBlank()) { "liveId must not be blank" }
            return KuiklyLiveRoom(liveId, json.optBoolean("preview"), json.optBoolean("active", true),
                json.optString("audienceEventProtocol") == "lightweight-v1",
                json.optString("audienceDeltaProtocol") == "delta-v1", json.optString("diagnosticProtocol") == "diagnostic-v1",
                LivePlaybackMode.entries.firstOrNull { it.name == json.optString("playbackMode") } ?: LivePlaybackMode.AUTO,
            )
        }
    }
}
