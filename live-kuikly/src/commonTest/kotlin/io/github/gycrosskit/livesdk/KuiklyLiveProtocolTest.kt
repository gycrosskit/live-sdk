package io.github.gycrosskit.livesdk

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFails
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import com.tencent.kuikly.core.nvi.serialization.json.JSONObject

class KuiklyLiveProtocolTest {
    @Test fun roomConfigurationIsAtomicAndRejectsBlankId() {
        assertEquals(KuiklyLiveRoom("room", true, false), KuiklyLiveRoom.parse("{\"liveId\":\"room\",\"preview\":true,\"active\":false}"))
        assertFails { KuiklyLiveRoom.parse("{\"liveId\":\" \"}") }
    }

    @Test fun lightweightEventProtocolIsExplicitAndKeepsLongSequence() {
        assertTrue(KuiklyLiveRoom.parse("""{"liveId":"room","audienceEventProtocol":"lightweight-v1"}""").lightweightAudienceEvents)
        assertFalse(KuiklyLiveRoom.parse("""{"liveId":"room","audienceEventProtocol":"future-version"}""").lightweightAudienceEvents)
        val sequence = Int.MAX_VALUE.toLong() + 1
        val event = JSONObject(sequence.kuiklyLikeEffectJson().toString())
        assertEquals(sequence.kuiklyLikeEffectFields()["type"], event.optString("type"))
        assertEquals(sequence, event.optLong("sequence"))
        assertFalse(event.has("snapshot"))
    }

    @Test fun snapshotKeepsTheExistingMessageAndHostContract() {
        val snapshot = LiveAudienceContentSnapshot.Empty.copy(
            messages = listOf(LiveAudienceMessageSnapshot(7L, 3.5, "u", "name", "avatar", "a\"b", "biz", "payload", LiveAudienceMessageKind.MEMBER_LEFT)),
            host = LiveAudienceContentSnapshot.Empty.host.copy(roomId = "room", followed = true),
        )
        val json = JSONObject(snapshot.toKuiklySnapshotEventJson().toString()).optJSONObject("snapshot")!!
        assertTrue(json.optJSONObject("host")!!.optBoolean("followed"))
        assertFalse(json.optJSONObject("host")!!.has("owner"))
        assertEquals("a\"b", json.optJSONArray("messages")!!.optJSONObject(0)!!.optString("content"))
        assertEquals("MEMBER_LEFT", json.optJSONArray("messages")!!.optJSONObject(0)!!.optString("kind"))
    }
}
