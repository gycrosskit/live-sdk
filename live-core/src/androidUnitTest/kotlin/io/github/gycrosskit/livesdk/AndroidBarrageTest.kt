package io.github.gycrosskit.livesdk

import io.trtc.tuikit.atomicxcore.api.barrage.Barrage
import io.trtc.tuikit.atomicxcore.api.barrage.BarrageType
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

class AndroidBarrageTest {
    @Test
    fun localInitializationNeverAppearsInTheCommentWindow() {
        val tip = localBarrageTip("room")
        assertEquals("room", tip.liveID)
        assertEquals("", tip.textContent)
        assertNull(tip.toAudienceMessageSnapshot())

        val text = Barrage(messageType = BarrageType.TEXT, textContent = "hello")
        val custom = Barrage(messageType = BarrageType.CUSTOM, businessID = "notice", data = "update")
        val store = LiveAudienceSnapshotStore("room")
        val messages = listOf(tip, text, custom).mapNotNull(Barrage::toAudienceMessageSnapshot)
        assertEquals(2, store.appendBarrageSnapshot(messages))
        assertEquals(0, store.appendBarrageSnapshot(messages))
        assertEquals("hello", store.snapshot().messages.first().content)
        assertEquals("update", store.snapshot().messages.last().data)
    }
}
