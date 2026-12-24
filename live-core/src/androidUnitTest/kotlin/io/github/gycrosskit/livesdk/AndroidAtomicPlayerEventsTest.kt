package io.github.gycrosskit.livesdk

import android.os.Looper
import android.view.ContextThemeWrapper
import android.view.View
import android.widget.FrameLayout
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNull
import kotlin.test.assertSame
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.RuntimeEnvironment
import org.robolectric.Shadows.shadowOf
import org.robolectric.annotation.Config
import org.robolectric.annotation.LooperMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28], manifest = Config.NONE)
@LooperMode(LooperMode.Mode.PAUSED)
class AndroidAtomicPlayerEventsTest {
    private val events = AndroidAtomicPlayerEvents()
    private val received = mutableListOf<String>()

    @Test
    fun autoSlowSignalDoesNotSelectARouteAndFinishStopsStatisticsAndWarnings() {
        val main = shadowOf(Looper.getMainLooper())
        val probe = AndroidPlaybackProbe { received += "slow" }
        probe.start("owner")
        main.idleFor(20, java.util.concurrent.TimeUnit.SECONDS)
        assertEquals(listOf("slow"), received)
        assertEquals("owner", probe.owner)
        probe.finish()
        assertNull(probe.owner)
        val released = AndroidPlaybackProbe { received += "stale" }
        released.start("other")
        released.finish()
        main.idleFor(20, java.util.concurrent.TimeUnit.SECONDS)
        assertEquals(listOf("slow"), received)
        assertNull(released.owner)
    }

    @Test
    fun playerStopRetriesOnlyWithinCurrentProbeAndDoesNotSelectWithoutEvidence() {
        val probe = AndroidPlaybackProbe { received += "slow" }
        probe.start("owner")
        var attempts = 0
        assertEquals(true, probe.stopPlayer {
            if (++attempts == 1) error("transient")
        })
        assertEquals(2, attempts)
        // 播放器错误也能触发停播；没有 TRTC 首帧时必须保留探测。
        assertEquals("owner", probe.owner)
        assertEquals(false, probe.failed)
        probe.finish()
        shadowOf(Looper.getMainLooper()).idleFor(20, java.util.concurrent.TimeUnit.SECONDS)
        assertEquals(2, attempts)
        assertEquals(emptyList(), received)
    }

    @Test
    fun repeatedStopFailureEndsProbeAndCloseDoesNotScheduleFurtherRetries() {
        val probe = AndroidPlaybackProbe { received += "slow" }
        probe.start("owner")
        var attempts = 0
        val stop = { attempts++; error("stop failed") }
        if (probe.stopPlayer(stop)) received += "TRTC audio"
        assertEquals(true, probe.failed)
        assertNull(probe.owner)
        assertEquals(2, attempts)
        probe.finish()
        assertEquals(false, probe.stopPlayer(stop))
        shadowOf(Looper.getMainLooper()).idleFor(20, java.util.concurrent.TimeUnit.SECONDS)
        assertEquals(3, attempts)
        assertEquals(emptyList(), received)
    }

    @Test
    fun queuedPreviewTerminalCannotEndSameRoomAfterEnteringFullPlayback() {
        val stopPreview = events.observe("a") { received += "preview" }
        events.dispatch("a", """{"type":"onLiveEnded"}""")
        events.observe("a") { received += it.getString("type") }
        stopPreview()
        events.dispatch("a", """{"type":"onKickedOut"}""")
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(listOf("onKickedOut"), received)
    }

    @Test
    fun rejectsForeignRoomsAndMalformedJsonWithoutLosingCurrentEvents() {
        events.observe("b") { received += it.getString("type") }
        events.dispatch("a", """{"type":"onKickedOut"}""")
        events.dispatch("", """{"type":"onLiveEnded"}""")
        events.dispatch("b", "{")
        events.dispatch("b", """{"type":"onPlayerError"}""")
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(listOf("onPlayerError"), received)
    }

    @Test
    fun releaseRejectsBothQueuedAndLateEvents() {
        val stop = events.observe("a") { received += it.getString("type") }
        events.dispatch("a", """{"type":"onLiveEnded"}""")
        stop()
        events.dispatch("a", """{"type":"onKickedOut"}""")
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(emptyList(), received)
    }

    @Test
    fun previewStatusRequiresCurrentRoomAndGenerationIncludingFirstPlaying() {
        val playing = """{"property":"playbackStatus","playbackStatus":2}"""
        val stop = events.observe("a", onStatus = { received += "old" }) {}
        events.dispatchState("a", playing)
        events.observe("b", onStatus = { received += it.name }) {}
        stop()
        events.dispatchState("a", playing)
        events.dispatchState("b", """{"property":"other","playbackStatus":1}""")
        events.dispatchState("b", """{"property":"playbackStatus","playbackStatus":-1}""")
        events.dispatchState("b", playing)
        events.dispatchState("a", """{"property":"playbackStatus","playbackStatus":0}""")
        events.dispatchState("b", """{"property":"playbackStatus","playbackStatus":1}""")
        events.dispatchState("b", """{"property":"playbackStatus","playbackStatus":0}""")
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(listOf("PLAYING", "LOADING", "IDLE"), received)
    }

    @Test
    fun autoRequiresPlaybackEvidenceFromThisRoomAndObserver() {
        val playing = """{"property":"playbackStatus","playbackStatus":2}"""
        val fps = """{"property":"statistics","statistics":{"videoFps":12}}"""
        events.observe("a", onReady = { received += "old" }) {}
        events.dispatchState("a", fps)
        events.observe("a", onReady = { received += "new" }) {}
        events.dispatchState("other", fps)
        events.dispatchState("other", playing)
        events.dispatchState("a", """{"property":"statistics","statistics":{"videoFps":0}}""")
        events.dispatchState("a", """{"property":"playbackStatus","playbackStatus":1}""")
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(false, events.ready)
        assertEquals(emptyList(), received)
        events.dispatchState("a", fps)
        assertEquals(true, events.ready)
        events.dispatchState("a", playing)
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(listOf("new"), received)
        val stop = events.observe("b", onReady = { received += "playing" }) {}
        events.dispatchState("b", playing)
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(listOf("new", "playing"), received)
        stop()
        assertEquals(false, events.ready)
    }

    @Test
    fun onlyCurrentPlayerErrorReachesSameRoomAfterReentry() {
        events.observe("a") { received += "old" }
        events.dispatch("a", """{"type":"onPlayerError","code":1}""")
        events.observe("a") { received += it.getInt("code").toString() }
        events.dispatch("b", """{"type":"onPlayerError","code":2}""")
        events.dispatch("a", """{"type":"onPlayerError","code":3}""")
        shadowOf(Looper.getMainLooper()).idle()
        assertEquals(listOf("3"), received)
    }

    @Test
    fun unmountedPreviewReturnsSingleRendererAndLateReleaseCannotDetachNextOwner() {
        val app = RuntimeEnvironment.getApplication()
        val preview = FrameLayout(ContextThemeWrapper(app, android.R.style.Theme))
        val audience = FrameLayout(ContextThemeWrapper(app, android.R.style.Theme))
        val renderer = AndroidAtomicRenderer { View(it) }
        renderer.attach(preview)
        val child = preview.getChildAt(0)
        assertSame(app, child.context)
        assertFailsWith<IllegalStateException> { renderer.attach(audience) }
        renderer.detach(preview)
        assertNull(child.parent)
        renderer.attach(audience)
        renderer.detach(preview)
        assertSame(child, audience.getChildAt(0))
        renderer.detach(audience)
        assertNull(child.parent)
    }
}
