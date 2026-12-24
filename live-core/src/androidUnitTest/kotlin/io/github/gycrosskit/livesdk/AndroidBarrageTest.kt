package io.github.gycrosskit.livesdk

import io.trtc.tuikit.atomicxcore.api.barrage.Barrage
import io.trtc.tuikit.atomicxcore.api.barrage.BarrageType
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertSame

class AndroidBarrageTest {
    @Test
    fun localInitializationNeverAppearsInTheCommentWindow() {
        val tip = localBarrageTip("room")
        assertEquals("room", tip.liveID)
        assertEquals("", tip.textContent)
        assertNull(tip.audienceIdentity(null))

        val text = Barrage(messageType = BarrageType.TEXT, textContent = "hello")
        val custom = Barrage(messageType = BarrageType.CUSTOM, businessID = "notice", data = "update")
        val previous = text.audienceIdentity(null)
        assertSame(previous, text.audienceIdentity(previous))
        assertEquals(custom.toAudienceMessageSnapshot().identityKey, custom.audienceIdentity(previous))
        val store = LiveAudienceSnapshotStore("room")
        val messages = listOf(tip, text, custom)
        assertEquals(2, store.appendBarrageSnapshot(messages, Barrage::audienceIdentity, Barrage::toAudienceMessageSnapshot))
        assertEquals(0, store.appendBarrageSnapshot(messages, Barrage::audienceIdentity, Barrage::toAudienceMessageSnapshot))
        assertEquals("hello", store.snapshot().messages.first().content)
        assertEquals("update", store.snapshot().messages.last().data)
    }
}
