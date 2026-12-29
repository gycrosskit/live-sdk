@file:OptIn(kotlinx.cinterop.ExperimentalForeignApi::class, kotlinx.coroutines.ExperimentalCoroutinesApi::class)
package io.github.gycrosskit.livesdk

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.*
import platform.UIKit.UIView
import kotlin.test.*

class IosAudienceCommandOwnershipTest {
    @Test fun explicitModeCannotSilentlyUseLegacyBridge() = runTest {
        Dispatchers.setMain(UnconfinedTestDispatcher(testScheduler))
        val bridge = RecordingAudienceBridge()
        val failures = mutableListOf<Int>()
        val callbacks = LivePlaybackCallbacks(onJoinFailed = { code, _ -> failures += code })
        val view = IosAtomicAudienceView(bridge, "A", LivePlaybackCallbackListener { callbacks },
            LiveLikeReporter.None, LivePlaybackMode.TRTC)
        try {
            view.mount(UIView())
            assertEquals(listOf(ERROR_ATOMIC_JOIN_INVOCATION), failures)
            assertTrue(bridge.created.isEmpty())
        } finally {
            view.release()
            Dispatchers.resetMain()
        }
    }

    @Test fun onlyJoinedIosViewForwardsRealtimeMemberChanges() = runTest {
        Dispatchers.setMain(UnconfinedTestDispatcher(testScheduler))
        val bridge = RecordingAudienceBridge()
        val view = IosAtomicAudienceView(bridge, "A", LivePlaybackCallbackListener { LivePlaybackCallbacks() },
            LiveLikeReporter.None)
        try {
            view.mount(UIView())
            val observer = bridge.observers.getValue("A")
            val changes = mutableListOf<LiveMemberChanged>()
            backgroundScope.launch { view.memberChanged.toList(changes) }
            runCurrent()
            observer.onMemberChanged(true, "before", "Before", "", 1.0)
            runCurrent()
            observer.onJoinSucceeded()
            observer.onMemberChanged(true, "viewer", "Viewer", "join.png", 2.0)
            observer.onMemberChanged(false, "viewer", "Viewer", "leave.png", 2.5)
            runCurrent()
            view.release()
            observer.onMemberChanged(true, "late", "Late", "", 3.0)
            runCurrent()
            assertEquals(
                listOf(
                    LiveMemberChanged(1, "viewer", "Viewer", true, "join.png"),
                    LiveMemberChanged(2, "viewer", "Viewer", false, "leave.png"),
                ),
                changes,
            )
            assertTrue(view.snapshot.messages.isEmpty())
        } finally {
            view.release()
            bridge.completeLeave()
            Dispatchers.resetMain()
        }
    }

    @Test fun sameRoomModeChangeAwaitsNativeReleaseAndForwardsMode() = runTest {
        Dispatchers.setMain(UnconfinedTestDispatcher(testScheduler))
        val bridge = ModeAudienceBridge()
        val listener = LivePlaybackCallbackListener { LivePlaybackCallbacks() }
        val unmounted = IosAtomicAudienceView(bridge, "A", listener, LiveLikeReporter.None)
        unmounted.release()
        val first = IosAtomicAudienceView(bridge, "A", listener, LiveLikeReporter.None)
        first.mount(UIView())
        bridge.observers.getValue("A").onJoinSucceeded()
        val second = IosAtomicAudienceView(bridge, "A", listener, LiveLikeReporter.None, LivePlaybackMode.ATOMIC_PLAYER)
        second.mount(UIView())
        try {
            first.release()
            advanceTimeBy(ATOMIC_LEAVE_TIMEOUT_MILLIS + 1)
            assertEquals(listOf(LivePlaybackMode.AUTO), bridge.modes)
            bridge.completeLeave()
            assertEquals(listOf(LivePlaybackMode.AUTO, LivePlaybackMode.ATOMIC_PLAYER), bridge.modes)
            bridge.observers.getValue("A").onJoinSucceeded()
        } finally {
            first.release()
            second.release()
            bridge.completeLeave()
            Dispatchers.resetMain()
        }
    }

    @Test fun logoutCancellationWhileReleasingWaitsForNativeCleanupAndUnblocksNextJoin() = runTest {
        Dispatchers.setMain(UnconfinedTestDispatcher(testScheduler))
        val bridge = ModeAudienceBridge()
        val listener = LivePlaybackCallbackListener { LivePlaybackCallbacks(onJoinFailed = { _, _ -> fail("Old join escaped release") }) }
        val first = IosAtomicAudienceView(bridge, "A", listener, LiveLikeReporter.None)
        first.mount(UIView())
        val old = bridge.observers.getValue("A")
        val next = IosAtomicAudienceView(bridge, "B", listener, LiveLikeReporter.None)
        next.mount(UIView())
        try {
            first.release()
            old.onJoinFailed(-20_004, "Live join cancelled")
            assertTrue(bridge.isLeaving)
            assertEquals(listOf("A"), bridge.created)
            bridge.completeLeave()
            old.onJoinSucceeded()
            assertEquals(listOf("A", "B"), bridge.created)
            bridge.observers.getValue("B").onJoinSucceeded()
        } finally {
            first.release()
            next.release()
            bridge.completeLeave()
            Dispatchers.resetMain()
        }
    }

    @Test fun lateJoinReleasesSynchronouslyAndOnlyCurrentPlaybackReportsErrors() = runTest {
        Dispatchers.setMain(UnconfinedTestDispatcher(testScheduler))
        val bridge = RecordingAudienceBridge()
        val errors = mutableListOf<Int>()
        var joins = 0
        val callbacks = LivePlaybackCallbacks(onJoinSucceeded = { joins++ }).apply {
            onPlaybackError = { errors += it }
        }
        val listener = LivePlaybackCallbackListener { callbacks }
        val first = IosAtomicAudienceView(bridge, "A", listener, LiveLikeReporter.None)
        first.mount(UIView())
        val oldObserver = bridge.observers.getValue("A")
        val second = IosAtomicAudienceView(bridge, "A", listener, LiveLikeReporter.None)
        second.mount(UIView())
        try {
            first.release()
            assertFalse(bridge.isLeaving)
            oldObserver.onJoinSucceeded()
            assertTrue(bridge.isLeaving, "Swift must see release before onJoinSucceeded returns")
            assertEquals(0, joins)
            advanceTimeBy(ATOMIC_LEAVE_TIMEOUT_MILLIS + 1)
            assertEquals(listOf("A"), bridge.created)
            bridge.completeLeave()
            assertEquals(listOf("A", "A"), bridge.created)

            val current = bridge.observers.getValue("A")
            val playback = current as AtomicPlaybackErrorObserver
            playback.onPlaybackError(-1)
            current.onJoinSucceeded()
            (oldObserver as AtomicPlaybackErrorObserver).onPlaybackError(-2)
            playback.onPlaybackError(-3)
            assertEquals(1, joins)
            assertFalse(bridge.isLeaving)
            second.release()
            playback.onPlaybackError(-4)
            assertEquals(listOf(-3), errors)
        } finally {
            first.release()
            second.release()
            bridge.completeLeave()
            Dispatchers.resetMain()
        }
    }

    @Test fun queuedAndReleasedCommandsNeverReachAnotherRoom() = runTest {
        Dispatchers.setMain(UnconfinedTestDispatcher(testScheduler))
        val bridge = RecordingAudienceBridge()
        val first = IosAtomicAudienceView(bridge, "A", LivePlaybackCallbackListener { LivePlaybackCallbacks() }, LiveLikeReporter.None)
        first.mount(UIView())
        bridge.observers.getValue("A").onJoinSucceeded()
        val second = IosAtomicAudienceView(bridge, "B", LivePlaybackCallbackListener { LivePlaybackCallbacks() }, LiveLikeReporter.None)
        second.mount(UIView())
        try {
            assertEquals(listOf("A"), bridge.created)
            var queuedResult: Boolean? = null
            second.sendBarrage("queued B") { success, _ -> queuedResult = success }
            second.like()
            second.refreshAudience()
            assertEquals(false, queuedResult)
            assertTrue(bridge.writes.isEmpty())
            assertTrue(bridge.refreshes.isEmpty())

            var lateResult: Boolean? = null
            first.sendBarrage("owned A") { success, _ -> lateResult = success }
            first.like()
            first.like() // 待发尾批次只能在 A 仍持有令牌时 flush。
            first.release()
            assertEquals(listOf("barrage:A:owned A", "like:A:1", "like:A:1"), bridge.writes)
            first.sendBarrage("released A") { success, _ -> assertFalse(success) }
            first.like()
            first.refreshAudience()
            assertEquals(listOf("A"), bridge.created)
            bridge.completeLeave()
            assertEquals(listOf("A", "B"), bridge.created)
            bridge.observers.getValue("B").onJoinSucceeded()
            bridge.pendingBarrage!!.onSuccess()
            assertEquals(false, lateResult)
            advanceTimeBy(6_001)
            runCurrent()
            assertEquals(3, bridge.writes.size)
            second.sendBarrage("owned B") { _, _ -> }
            second.like()
            assertEquals(listOf("barrage:B:owned B", "like:B:1"), bridge.writes.takeLast(2))
            second.release()
            second.sendBarrage("released B") { success, _ -> assertFalse(success) }
            second.like()
            assertEquals(5, bridge.writes.size)
        } finally {
            first.release(); second.release(); bridge.completeLeave()
            Dispatchers.resetMain()
        }
    }
}

private class ModeAudienceBridge : RecordingAudienceBridge(), IosLivePlaybackModeBridge {
    val modes = mutableListOf<LivePlaybackMode>()
    override fun makeAudienceView(liveId: String, playbackMode: LivePlaybackMode, observer: IosAudiencePlayerObserver): UIView {
        modes += playbackMode
        return makeAudienceView(liveId, observer)
    }
}

private open class RecordingAudienceBridge : IosLiveSdkBridge {
    val created = mutableListOf<String>()
    val observers = mutableMapOf<String, IosAudiencePlayerObserver>()
    val writes = mutableListOf<String>()
    val refreshes = mutableListOf<String>()
    private var current = ""
    private var leaving: IosLiveOperationCallback? = null
    val isLeaving get() = leaving != null
    var pendingBarrage: IosLiveOperationCallback? = null
    fun completeLeave() { val callback = leaving; leaving = null; current = ""; callback?.onSuccess() }
    override fun makeAudienceView(liveId: String, observer: IosAudiencePlayerObserver): UIView {
        current = liveId; created += liveId; observers[liveId] = observer; return UIView()
    }
    override fun releaseAudienceView(view: UIView, callback: IosLiveOperationCallback) { leaving = callback }
    override fun sendBarrage(message: String, callback: IosLiveOperationCallback) { writes += "barrage:$current:$message"; pendingBarrage = callback }
    override fun sendLike(count: Int, callback: IosLiveOperationCallback) { writes += "like:$current:$count"; callback.onSuccess() }
    override fun refreshAudience() { refreshes += current }
    override fun currentUserId() = "viewer"
    override fun isLoggedInAs(userId: String) = true
    override fun updateProfile(userId: String, nickname: String, avatarUrl: String) = Unit
    override fun login(sdkAppId: Int, userId: String, userSig: String, nickname: String, avatarUrl: String, callback: IosLiveOperationCallback) = Unit
    override fun logout(callback: IosLiveOperationCallback) = Unit
    override fun makePreviewView(liveId: String, observer: IosLivePreviewObserver) = UIView()
    override fun releasePreviewView(view: UIView) = Unit
    override fun stopPreview() = Unit
    override fun connectLiveIm(groupIds: List<String>, observer: IosLiveImObserver) = Unit
    override fun disconnectLiveIm() = Unit
    override fun checkFollowed(userId: String, callback: IosLiveBooleanCallback) = Unit
    override fun updateFollow(userId: String, followed: Boolean, callback: IosLiveOperationCallback) = Unit
    override fun fetchFans(userId: String, callback: IosLiveLongCallback) = Unit
    override fun enterPictureInPicture(wideContent: Boolean) = false
}
