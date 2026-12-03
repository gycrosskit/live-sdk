package io.github.gycrosskit.livesdk

import com.tencent.kuikly.core.nvi.serialization.json.JSONObject

internal fun kuiklyLiveCallbacks(emit: (Map<String, Any>) -> Unit) = LivePlaybackCallbacks(
    onJoinStarted = { emit(liveEventFields("joinStarted")) },
    onJoinSucceeded = { emit(liveEventFields("joinSucceeded")) },
    onJoinFailed = { code, message -> emit(liveEventFields("joinFailed", code, message)) },
    onLiveUnavailable = { emit(liveEventFields("liveUnavailable", message = it)) },
    onKickedOut = { emit(liveEventFields("kickedOut")) },
    onLiveEnded = { emit(liveEventFields("liveEnded")) },
    onCurrentUserMessageDisabled = { emit(mapOf("type" to "messageDisabled", "disabled" to it)) },
    onPictureInPictureChanged = { emit(mapOf("type" to "pictureInPictureChanged", "enabled" to it)) },
)

internal fun liveEventFields(type: String, code: Int = 0, message: String = ""): Map<String, Any> =
    mapOf("type" to type, "code" to code, "message" to message)

internal data class KuiklyLiveRoom(
    val liveId: String,
    val preview: Boolean,
    val active: Boolean,
    val lightweightAudienceEvents: Boolean = false,
    val deltaAudienceEvents: Boolean = false,
) {
    fun matchesSession(other: KuiklyLiveRoom): Boolean =
        liveId == other.liveId && preview == other.preview && lightweightAudienceEvents == other.lightweightAudienceEvents &&
            deltaAudienceEvents == other.deltaAudienceEvents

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
                json.optString("audienceDeltaProtocol") == "delta-v1")
        }
    }
}
