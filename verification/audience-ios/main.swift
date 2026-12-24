import AtomicXCore
import TXLiteAVSDK_Professional
import Foundation
import UIKit

class LegacyObserver: GycAudiencePlayerObserver {
    var lists: [[String]] = []
    var listCounts: [Int32] = []
    var members = 0
    var comments: [String] = []
    var joined: (() -> Void)?
    var ended: (() -> Void)?
    var failed: (() -> Void)?
    var events: [String] = []
    func onJoinSucceeded() { events.append("joined"); joined?() }
    func onPlaybackError(code: Int32) { events.append("error \(code)") }
    func onLiveInfo(roomId: String, liveName: String, notice: String, ownerId: String, ownerName: String, ownerAvatarUrl: String) {}
    func onJoinFailed(code: Int32, message: String) { events.append("join failed \(code)"); failed?() }
    func onLiveEnded() { events.append("ended"); ended?() }
    func onKickedOut() { events.append("kicked") }
    func onInteractionReady() { events.append("ready") }
    func onBarrageReceived(sequence: Int64, timestampSeconds: Double, senderId: String, senderName: String, senderAvatarUrl: String, content: String) { comments.append(content) }
    func onLikesReceived(count: Int32) {}
    func onAudienceChanged(userIds: [String], userNames: [String], userAvatarUrls: [String], count: Int32) {
        lists.append(userIds); listCounts.append(count)
    }
    func onMemberChanged(joined: Bool, userId: String, userName: String, userAvatarUrl: String, timestampSeconds: Double) { members += 1 }
    func onAudienceMessageDisabled(userId: String, disabled: Bool) {}
    func onPictureInPictureChanged(enabled: Bool) {}
}
final class CountObserver: LegacyObserver, GycAudienceCountObserver {
    var counts: [Int32] = []
    func onAudienceCountChanged(count: Int32) { counts.append(count) }
}
func drain() { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
MainActor.assumeIsolated {
    var warnings = 0
    GycLiveClient.shared.setLogger { level, message in
        if level == .warning && message.contains("AUTO") { warnings += 1 }
    }
    let probe = LivePlaybackProbe()
    probe.start(owner: "owner", delay: 0)
    drain()
    assert(warnings == 1 && probe.owner == "owner")
    probe.finish()
    assert(probe.owner == nil)
    let released = LivePlaybackProbe()
    released.start(owner: "other", delay: 0)
    released.finish()
    drain()
    assert(warnings == 1 && released.owner == nil)
    GycLiveClient.shared.setLogger { _, _ in }
    print("AUTO: delayed signal still accepted and pending warning cancelled on release: PASS")
}

MainActor.assumeIsolated {
    let legacy = AtomicXAudienceInteractionSession(), oldObserver = LegacyObserver()
    legacy.bind(liveID: "legacy", observer: oldObserver)
    drain()
    let oldStore = LiveAudienceStore.stores["legacy"]!
    assert(oldStore.fetches == 1 && !oldObserver.lists.isEmpty)
    oldStore.state.value.audienceCount = 4
    drain()
    assert(oldObserver.listCounts.last == 4, "Legacy count/list callbacks stay combined")
    oldStore.completeFetch(users: [LiveUserInfo("old-a"), LiveUserInfo("old-b"), LiveUserInfo("old-c")])
    oldStore.state.value.audienceCount = 1
    drain()
    assert(oldObserver.listCounts.last == 3, "Legacy count retains the loaded-list fallback")
    legacy.refreshAudience()
    assert(oldStore.fetches == 2)
    oldStore.completeFetch(users: [LiveUserInfo("legacy-refresh")])
    drain()
    assert(oldObserver.lists.last == ["legacy-refresh"])

    let countSession = AtomicXAudienceInteractionSession(), countObserver = CountObserver()
    countSession.setAudienceListSubscribed(false)
    countSession.bind(liveID: "count-regression", observer: countObserver)
    let countStore = LiveAudienceStore.stores["count-regression"]!
    assert(countStore.fetches == 1, "A zero initial count must prime the store once")
    countSession.refreshAudience()
    countSession.setAudienceListSubscribed(false)
    countStore.state.value.audienceCount = 3
    drain()
    let beforeList = countObserver.counts.count
    countStore.state.value.audienceList = [LiveUserInfo("a"), LiveUserInfo("b"), LiveUserInfo("c")]
    drain()
    assert(countObserver.counts.count == beforeList && countObserver.lists.isEmpty)
    countStore.state.value.audienceCount = 1
    drain()
    assert(countObserver.counts.last == 1, "Independent count ignores the old cached roster")
    countSession.setAudienceListSubscribed(true)
    assert(countStore.fetches == 1, "Opening waits for the initial fetch")
    countStore.completeFetch(users: [LiveUserInfo("bootstrap")])
    assert(countStore.fetches == 2 && countObserver.lists.isEmpty)
    countStore.completeFetch(users: [LiveUserInfo("opened")])
    assert(countObserver.lists == [["opened"]])
    countSession.reset()

    let session = AtomicXAudienceInteractionSession(), observer = CountObserver()
    session.setAudienceListSubscribed(false)
    let store = LiveAudienceStore.create(liveID: "A")
    store.state.value.audienceCount = 10
    session.bind(liveID: "A", observer: observer)
    store.state.value.audienceList = [LiveUserInfo("cached")]
    store.liveAudienceEventPublisher.send(.onAudienceJoined(LiveUserInfo("member")))
    drain()
    assert(store.fetches == 0 && observer.lists.isEmpty && observer.counts.last == 10 && observer.members == 1)
    session.refreshAudience()
    assert(store.fetches == 0, "A closed roster must not fetch")
    session.setAudienceListSubscribed(true)
    session.setAudienceListSubscribed(true)
    session.refreshAudience()
    assert(store.fetches == 1 && observer.lists.isEmpty, "Opening must query once and never publish old cache")
    store.state.value.audienceList = [LiveUserInfo("unsolicited")]
    drain()
    assert(observer.lists.isEmpty, "On-demand mode does not observe roster updates")
    store.completeFetch(users: [LiveUserInfo("fresh")])
    assert(observer.lists == [["fresh"]])
    store.state.value.audienceList = [LiveUserInfo("push-after-result")]
    store.state.value.audienceCount = 11
    drain()
    assert(observer.lists == [["fresh"]] && observer.counts.last == 11,
           "After one result only the scalar count remains live")

    session.setAudienceListSubscribed(false)
    session.setAudienceListSubscribed(true)
    assert(store.fetches == 2 && observer.lists.count == 1)
    let staleReply = store.fetchReplies.first!
    session.setAudienceListSubscribed(false)
    session.setAudienceListSubscribed(true)
    assert(store.fetches == 2, "Reopening waits for the previous fetch to finish writing shared state")
    store.completeFetch(users: [LiveUserInfo("stale-query")])
    assert(store.fetches == 3 && observer.lists == [["fresh"]], "The previous result is not the reopened request")
    staleReply(.success(()))
    assert(store.fetches == 3 && observer.lists.count == 1)
    store.completeFetch(users: [LiveUserInfo("reopened")])
    assert(observer.lists == [["fresh"], ["reopened"]])

    session.setAudienceListSubscribed(false)
    session.setAudienceListSubscribed(true)
    store.completeFetch(result: .failure(ErrorInfo(code: -42, message: "query failed")))
    assert(observer.lists.count == 2, "A failed query must not publish shared cache as a successful result")
    session.setAudienceListSubscribed(false)
    session.setAudienceListSubscribed(true)
    store.completeFetch(users: [])
    assert(observer.lists.last == [], "A successful empty result is still delivered")

    session.setAudienceListSubscribed(false)
    session.setAudienceListSubscribed(true)
    let sameRoomFetches = store.fetches
    let sameRoomLists = observer.lists.count
    session.reset()
    session.bind(liveID: "A", observer: observer)
    assert(LiveAudienceStore.stores["A"] === store && store.fetches == sameRoomFetches)
    store.completeFetch(users: [LiveUserInfo("same-room-stale")])
    assert(observer.lists.count == sameRoomLists && store.fetches == sameRoomFetches + 1)
    store.completeFetch(users: [LiveUserInfo("same-room-new")])
    assert(observer.lists.last == ["same-room-new"], "Same-room rebind also serializes shared-store fetches")

    session.setAudienceListSubscribed(false)
    session.setAudienceListSubscribed(true)
    let beforeRebind = observer.lists.count
    session.reset()
    session.bind(liveID: "B", observer: observer)
    let newStore = LiveAudienceStore.stores["B"]!
    newStore.state.value.audienceCount = 20
    drain()
    assert(newStore.fetches == 0 && observer.counts.last == 20,
           "Rebinding preserves count updates while the previous fetch settles")
    store.completeFetch(users: [LiveUserInfo("old-room")])
    assert(observer.lists.count == beforeRebind && newStore.fetches == 1)
    newStore.completeFetch(users: [LiveUserInfo("new-room")])
    assert(observer.lists.last == ["new-room"])
    session.setAudienceListSubscribed(false)
    session.reset()
    let closedStore = LiveAudienceStore.create(liveID: "C")
    closedStore.state.value.audienceCount = 5
    session.bind(liveID: "C", observer: observer)
    assert(closedStore.fetches == 0, "Closed preference survives rebind")
    session.resetAudienceListSubscription()
    assert(closedStore.fetches == 1)
    closedStore.completeFetch(users: [LiveUserInfo("legacy-again")])
    drain()
    assert(observer.lists.last == ["legacy-again"])
    closedStore.state.value.audienceList = [LiveUserInfo("legacy-push")]
    drain()
    assert(observer.lists.last == ["legacy-push"], "Explicit legacy reset restores continuous roster callbacks")
}
print("Audience legacy, one-shot query, count-only, stale result, error and rebind contracts: PASS")

MainActor.assumeIsolated {
    var operations: [String] = []
    let transition = LiveAudienceRoomTransition { done in
        operations.append("stop and leave")
        done(nil, nil)
    }
    @MainActor func request(_ generation: Int) {
        transition.join(generation: generation, start: { operations.append("join \(generation)") },
            fail: { code, _ in operations.append("join \(generation) failed \(code)") })
    }

    request(1)
    transition.release { _, _ in operations.append("first release") }
    request(2)
    transition.waitForRelease { _, _ in operations.append("duplicate release") }
    assert(operations == ["join 1"], "Wait for the old in-flight join before leaving")
    assert(!transition.finishJoin(1), "An old join reply must not notify the replacement")
    assert(operations == ["join 1", "stop and leave", "first release", "duplicate release", "join 2"])
    assert(!transition.finishJoin(1) && transition.finishJoin(2))
    transition.release { _, _ in operations.append("released 2") }
    assert(operations.suffix(2) == ["stop and leave", "released 2"])
    transition.release()
    assert(operations.last == "released 2", "Do not stop an already released player")

    request(3)
    request(4)
    request(5)
    assert(!transition.finishJoin(3))
    assert(!operations.contains("join 4") && operations.last == "join 5")
    assert(!transition.finishJoin(3) && transition.owns(5))
    request(6)
    transition.release { _, _ in operations.append("cancel replacement") }
    assert(!transition.finishJoin(5))
    assert(operations.last == "cancel replacement" && !operations.contains("join 6"))

    var order: [String] = []
    var duringLeave: (() -> Void)?
    let reentrant = LiveAudienceRoomTransition { done in
        order.append("stop")
        duringLeave?()
        order.append("leave returned")
        done(nil, nil)
    }
    reentrant.join(generation: 6, start: {}, fail: { _, _ in assertionFailure() })
    assert(reentrant.finishJoin(6))
    duringLeave = {
        reentrant.join(generation: 7, start: { order.append("join 7") }, fail: { _, _ in assertionFailure() })
    }
    reentrant.release { _, _ in order.append("released") }
    duringLeave = nil
    assert(order == ["stop", "leave returned", "released", "join 7"],
           "A reentrant join must wait until the old player has returned from leaveChannel")
    assert(reentrant.finishJoin(7))
    reentrant.release()

    var timeoutErrors: [Int] = []
    var started: [Int] = []
    var leaveCalls = 0
    let slow = LiveAudienceRoomTransition(joinTimeout: 1_000_000) { done in leaveCalls += 1; done(nil, nil) }
    slow.join(generation: 8, start: { started.append(8) },
              fail: { code, _ in timeoutErrors.append(code) })
    drain()
    assert(timeoutErrors == [-20_002] && started == [8] && leaveCalls == 1)
    slow.join(generation: 9, start: { started.append(9) }, fail: { _, _ in assertionFailure() })
    assert(!slow.finishJoin(8) && leaveCalls == 1, "Late old join must not stop the new player")
    assert(started == [8, 9] && slow.finishJoin(9))
    slow.release()

    slow.join(generation: 10, start: { started.append(10) }, fail: { _, _ in assertionFailure() })
    var abandonedReleases = 0
    slow.release { _, _ in abandonedReleases += 1 }
    assert(abandonedReleases == 0)
    drain()
    assert(abandonedReleases == 1 && leaveCalls == 3 && !slow.finishJoin(10),
           "Abandoned join must complete local release even without a reply")

    request(11)
    transition.release { _, _ in operations.append("logout release") }
    request(12)
    transition.resetAfterLogout()
    assert(operations.last == "logout release")
    request(13)
    assert(!transition.finishJoin(11) && operations.last == "join 13" &&
           !operations.contains("join 12") && transition.finishJoin(13),
           "Trusted logout fences pending requests and late joins")
    transition.release()
}
print("Native audience release ordering, join timeout, replacement, late replies and logout: PASS")

MainActor.assumeIsolated {
    var received = [String]()
    var subscription: LivePlayerEvents? = LivePlayerEvents(liveID: "a") { _ in received.append("old") }
    let previous = EngineBridge.handlers.values.first!
    previous("a", #"{"type":"onLiveEnded"}"#)
    subscription = nil
    assert(EngineBridge.handlers.isEmpty)
    subscription = LivePlayerEvents(liveID: "b") { event in
        switch event {
        case .ended: received.append("ended")
        case .kicked: received.append("kicked")
        case .failed(let code, _): received.append("failed-\(code)")
        }
    }
    let current = EngineBridge.handlers.values.first!
    for id in ["a", "", "b"] {
        current(id, #"{"type":"onLiveEnded"}"#)
        current(id, #"{"type":"onKickedOut"}"#)
        current(id, #"{"type":"onPlayerError","code":123}"#)
    }
    previous("a", #"{"type":"onKickedOut"}"#)
    current("b", "malformed")
    withExtendedLifetime(subscription) { drain() }
    assert(received == ["ended", "kicked", "failed-123"])
    subscription = nil
    assert(EngineBridge.handlers.isEmpty)
    print("Player events: room filter, release and queued events passed")
}

final class LiveImListener {}
extension GycLiveClient {
    func releasePictureInPicture(notify: Bool) {}
}
final class ReleaseCallback: GycLiveOperationCallback {
    var completed = false
    func onSuccess() { completed = true }
    func onFailure(code: Int32, message: String) { assertionFailure(message) }
}
MainActor.assumeIsolated {
    let client = GycLiveClient.shared
    let abandoned = LegacyObserver(), callback = ReleaseCallback()
    let old = client.makeAudienceView(liveId: "late", playbackMode: .atomicPlayer, observer: abandoned)
    // 模拟 KMP 进房中退出，回执交给 session.joined() 后同步发起原生释放。
    abandoned.joined = { client.releaseAudienceView(view: old, callback: callback) }
    AtomicPlayer.pendingJoin?(.success(()))
    drain()
    assert(callback.completed && abandoned.events == ["joined"], "Abandoned room bound interactions")
    assert(AtomicPlayer.operations == ["join late", "stop", "leave"], "Abandoned room started playback")
    assert(LiveAudienceStore.stores["late"] == nil)

    let observer = LegacyObserver()
    let view = client.makeAudienceView(liveId: "current", playbackMode: .atomicPlayer, observer: observer)
    assert(BarrageStore.latest == nil, "Do not prime before joining")
    let event = EngineBridge.handlers.values.first!
    let failure = #"{"type":"onPlayerError","code":-43,"message":"private"}"#
    event("current", failure)
    drain()
    assert(observer.events.isEmpty, "Unjoined room received a playback error")
    AtomicPlayer.pendingJoin?(.success(()))
    drain()
    let barrages = BarrageStore.latest!
    assert(barrages.state.value.messageList.count == 1 && observer.comments.isEmpty)
    barrages.receive("first")
    drain()
    assert(observer.comments == ["first"])
    barrages.receive("second")
    drain()
    assert(observer.comments == ["first", "second"], "No local send or replay required")
    barrages.state.value.messageList = [Barrage("first"), Barrage("third"), Barrage("second"), Barrage("third")]
    drain()
    barrages.state.value.messageList = [Barrage("second")]
    drain()
    barrages.state.value.messageList.append(Barrage("first"))
    drain()
    assert(observer.comments == ["first", "second", "third", "first"], "Reload and append must use the latest source identities")
    assert(AtomicPlayer.operations.suffix(3) == ["join current", "play livekit://liveid=current", "volume 100"])
    event("other", failure)
    event("current", failure)
    drain()
    assert(observer.events == ["joined", "ready", "error -43"])
    event("current", failure)
    barrages.state.value.messageList.append(Barrage("late"))
    client.releaseAudienceView(view: view, callback: ReleaseCallback())
    drain()
    assert(observer.comments == ["first", "second", "third", "first"])
    assert(observer.events == ["joined", "ready", "error -43"], "Queued error escaped release")

    let rejected = LegacyObserver()
    let rejectedView = client.makeAudienceView(liveId: "rejected", playbackMode: .atomicPlayer, observer: rejected)
    let rejectedEvent = EngineBridge.handlers.values.first!
    AtomicPlayer.pendingJoin?(.failure(ErrorInfo(code: -3, message: "rejected")))
    drain()
    withExtendedLifetime(barrages) {
        assert(BarrageStore.latest === barrages, "Failed join must not create a barrage store")
    }
    rejectedEvent("rejected", failure)
    drain()
    assert(rejected.events == ["join failed -3"], "Failed join also delivered a playback error")
    client.releaseAudienceView(view: rejectedView, callback: ReleaseCallback())
    print("Native client: no late start or store binding, current joined error delivery passed")
}

@MainActor
func mountVideo(_ view: UIView) {
    let video = view.subviews[0]
    video.window = view
    video.didMoveToWindow()
    video.bounds = CGRect(x: 0, y: 0, width: 320, height: 180)
    video.layoutSubviews()
}

MainActor.assumeIsolated {
    let client = GycLiveClient.shared
    let store = LiveListStore.shared
    let cloud = TRTCCloud.sharedInstance()
    AtomicPlayer.operations = []
    let observer = LegacyObserver()
    let view = client.makeAudienceView(liveId: "auto", observer: observer)
    assert(store.operations == ["join auto"] && cloud.operations == ["mode false false"])
    mountVideo(view)
    let original = cloud.delegate!
    original.onUserAudioAvailable("owner", available: true)
    original.onUserVideoAvailable("other", available: true)
    original.onUserVideoAvailable("owner", available: true)
    original.onFirstVideoFrame("owner", streamType: .big, width: 360, height: 180)
    store.pendingJoin?(.success(LiveInfo(liveID: "auto")))
    drain()
    BarrageStore.latest!.receive("auto")
    drain()
    assert(observer.comments == ["auto"])
    let player = AtomicPlayer.latest!
    assert(view.subviews.count == 2 && observer.events == ["joined", "ready"])
    assert(AtomicPlayer.operations == ["play livekit://liveid=auto", "volume 100"])
    assert(cloud.operations == ["mode false false", "mute owner true", "start owner"])
    original.onFirstVideoFrame("other", streamType: .big, width: 360, height: 180)
    original.onFirstVideoFrame("owner", streamType: .sub, width: 360, height: 180)
    original.onFirstVideoFrame("owner", streamType: .big, width: 0, height: 180)
    original.onStatistics(TRTCStatistics([.init("owner", .big, 0), .init("other", .big, 25), .init("owner", .small, 20)]))
    drain()
    assert(view.subviews.count == 2 && cloud.operations.last == "start owner")
    cloud.audioEnabled = {
        assert(AtomicPlayer.operations.suffix(2) == ["volume 0", "stop"] && view.subviews.count == 1)
    }
    original.onFirstVideoFrame("owner", streamType: .big, width: 360, height: 180)
    drain()
    cloud.audioEnabled = nil
    assert(cloud.operations.last == "mute owner false" && store.operations.count == 1)
    player.state.value.playbackStatus = .PLAYING
    store.liveListEventPublisher.send(.onLiveEnded("stale", 0, ""))
    store.liveListEventPublisher.send(.onKickedOutOfLive("auto", 0, ""))
    drain()
    assert(cloud.operations.last == "mute owner false" && observer.events.last == "kicked")
    let completion = ReleaseCallback()
    client.releaseAudienceView(view: view, callback: completion)
    assert(!completion.completed && cloud.delegate == nil && store.operations == ["join auto", "leave"])
    assert(cloud.operations.suffix(3) == ["stop owner", "mute owner true", "mode true true"])
    let pending = store.pendingLeave!
    let forced = client.makeAudienceView(liveId: "auto", playbackMode: .trtc, observer: LegacyObserver())
    assert(store.operations.count == 2)
    pending(.success(()))
    drain()
    assert(completion.completed && store.operations == ["join auto", "leave", "join auto"])
    let count = AtomicPlayer.operations.count
    store.pendingJoin?(.success(LiveInfo(liveID: "auto")))
    original.onUserVideoAvailable("owner", available: true)
    pending(.success(()))
    drain()
    assert(cloud.operations.last == "mode false false" && AtomicPlayer.operations.count == count)
    cloud.delegate?.onUserAudioAvailable("owner", available: true)
    cloud.delegate?.onUserVideoAvailable("owner", available: true)
    drain()
    assert(cloud.operations.last == "mute owner false", "Zero-size view must wait for first layout")
    mountVideo(forced)
    assert(cloud.operations.suffix(2) == ["mute owner false", "start owner"])
    client.releaseAudienceView(view: forced, callback: ReleaseCallback())
    store.pendingLeave?(.success(()))
    drain()
    assert(AtomicPlayer.operations.count == count && cloud.delegate == nil)
    print("AUTO: early callbacks, owner big stream, no duplicate audio, late player and async leave; forced TRTC: PASS")
}

MainActor.assumeIsolated {
    let client = GycLiveClient.shared, store = LiveListStore.shared, cloud = TRTCCloud.sharedInstance()
    for path in ["atomicPlaying", "atomicFps", "trtcFps"] {
        AtomicPlayer.operations = []
        cloud.operations = []
        let observer = LegacyObserver()
        let view = client.makeAudienceView(liveId: path, playbackMode: .auto, observer: observer)
        mountVideo(view)
        store.pendingJoin?(.success(LiveInfo(liveID: path)))
        let delegate = cloud.delegate!
        delegate.onUserVideoAvailable("owner", available: true)
        drain()
        let state = EngineBridge.states.values.first!
        let event = EngineBridge.handlers.values.first!
        let playing = #"{"property":"playbackStatus","playbackStatus":2}"#
        let positive = #"{"property":"statistics","statistics":{"videoFps":20}}"#
        let failure = #"{"type":"onPlayerError","code":-43}"#
        // 模拟 5.4.1 的无归属 player.state 被其他房间写入。
        AtomicPlayer.latest!.state.value.playbackStatus = .PLAYING
        AtomicPlayer.latest!.state.value.statistics.videoFps = 20
        state("other", playing)
        state("", positive)
        state(path, #"{"property":"statistics","statistics":{"videoFps":0}}"#)
        state(path, #"{"property":"playbackStatus","playbackStatus":1}"#)
        event(path, failure)
        delegate.onError(.media, errMsg: nil, extInfo: nil)
        drain()
        assert(observer.events == ["joined", "ready"] && view.subviews.count == 2)
        delegate.onStatistics(TRTCStatistics([.init("owner", .big, 25)]))
        // 本房状态已到达，通知仍在 TRTC 回调后方排队。
        if path == "atomicPlaying" { state(path, playing) }
        if path == "atomicFps" { state(path, positive) }
        drain()
        delegate.onUserAudioAvailable("owner", available: true)
        delegate.onUserVideoAvailable("owner", available: true)
        drain()
        delegate.onError(.media, errMsg: nil, extInfo: nil)
        event(path, failure)
        state(path, playing)
        drain()
        assert(observer.events == ["joined", "ready", path == "trtcFps" ? "error -1" : "error -43"])
        if path == "trtcFps" {
            assert(AtomicPlayer.latest != nil, "Do not remove interaction stores on source switch")
            assert(AtomicPlayer.operations.last == "stop" && cloud.operations.last == "mute owner false")
        } else {
            assert(cloud.operations.last == "stop owner" && AtomicPlayer.operations.count == 2)
        }
        client.releaseAudienceView(view: view, callback: ReleaseCallback())
        store.pendingLeave?(.success(()))
        drain()
        delegate.onError(.media, errMsg: nil, extInfo: nil)
        event(path, failure)
        drain()
        assert(observer.events.count == 3)
        assert(EngineBridge.states.isEmpty && AtomicPlayer.latest == nil)
        assert(AtomicPlayer.operations.filter { $0 == "stop" }.count == 1)
        assert(!AtomicPlayer.operations.contains("leave"))
    }
    print("AUTO: Atomic PLAYING / FPS priority and TRTC FPS with late audio: PASS")
}

MainActor.assumeIsolated {
    let client = GycLiveClient.shared, store = LiveListStore.shared
    let abandoned = LegacyObserver(), completion = ReleaseCallback()
    let view = client.makeAudienceView(liveId: "abandoned", observer: abandoned)
    abandoned.joined = { client.releaseAudienceView(view: view, callback: completion) }
    AtomicPlayer.operations = []
    store.pendingJoin?(.success(LiveInfo(liveID: "abandoned")))
    drain()
    assert(!completion.completed && abandoned.events == ["joined"] && AtomicPlayer.operations.isEmpty)
    store.pendingLeave?(.success(()))
    drain()
    assert(completion.completed)
    let rejected = LegacyObserver()
    let failed = client.makeAudienceView(liveId: "bad", playbackMode: .trtc, observer: rejected)
    store.pendingJoin?(.failure(ErrorInfo(code: -5, message: "test")))
    drain()
    assert(rejected.events == ["join failed -5"] && TRTCCloud.sharedInstance().delegate == nil)
    client.releaseAudienceView(view: failed, callback: ReleaseCallback())
    store.pendingLeave?(.success(()))
    drain()
    assert(AtomicPlayer.operations.isEmpty)
    print("Shared join: reentrant release and rejected entry do not start playback: PASS")
}

MainActor.assumeIsolated {
    var callbacks: [LiveAudienceRoomTransition.Completion] = []
    let transition = LiveAudienceRoomTransition(joinTimeout: 1_000_000) { callbacks.append($0) }
    var results: [Int] = []
    var started: [Int] = []
    transition.join(generation: 1, sharedStore: true, start: { started.append(1) },
                    fail: { code, _ in results.append(code) })
    drain()
    assert(results == [-20_002] && callbacks.isEmpty && transition.owns(1))
    transition.release { code, _ in results.append(code ?? 0) }
    transition.join(generation: 2, sharedStore: true, start: { started.append(2) }, fail: { _, _ in assertionFailure() })
    assert(!transition.finishJoin(1) && callbacks.count == 1)
    transition.waitForRelease { code, _ in results.append(code ?? 0) }
    drain()
    assert(started == [1] && results == [-20_002] && transition.owns(1))
    callbacks[0](-9, "failed")
    assert(results == [-20_002, -9, -9] && started == [1, 2] && transition.finishJoin(2))
    transition.release { code, _ in results.append(code ?? 0) }
    callbacks[0](nil, nil)
    assert(transition.owns(2) && results.count == 3)
    transition.resetAfterLogout()
    transition.join(generation: 3, sharedStore: true, start: { started.append(3) }, fail: { _, _ in assertionFailure() })
    callbacks[1](nil, nil)
    assert(transition.finishJoin(3) && results == [-20_002, -9, -9, 0])
    print("Shared join timeout and leave: wait for SDK settlement, duplicate release and logout isolation: PASS")
}

MainActor.assumeIsolated {
    let client = GycLiveClient.shared, store = LiveListStore.shared
    for path in ["borrowed", "owned", "ended", "kicked"] {
        let observer = LegacyObserver(), completion = ReleaseCallback()
        let view = client.makeAudienceView(liveId: path, observer: observer)
        let join = store.pendingJoin!
        AtomicPlayer.operations = []
        // KMP 先 release，收到取消回执后用旧 View 请求实际清理。
        observer.failed = { client.releaseAudienceView(view: view, callback: completion) }
        switch path {
        case "ended": store.liveListEventPublisher.send(.onLiveEnded(path, 0, ""))
        case "kicked": store.liveListEventPublisher.send(.onKickedOutOfLive(path, 0, ""))
        default:
            client.releaseActiveAudience(leaveRoom: true)
            if path == "owned" { client.resetAudienceAfterLogout() }
        }
        drain()
        let expected = ["ended", "kicked"].contains(path) ? [path, "join failed -20004"] : ["join failed -20004"]
        assert(observer.events == expected && completion.completed == (path == "owned"))
        join(.success(LiveInfo(liveID: path)))
        drain()
        if path != "owned" {
            assert(!completion.completed && store.operations.last == "leave")
            store.pendingLeave?(.success(()))
            drain()
        }
        join(.failure(ErrorInfo(code: -1, message: "")))
        drain()
        assert(completion.completed && observer.events == expected && AtomicPlayer.operations.isEmpty)
    }
    print("Pending join: logout, cancellation, room termination and late replies: PASS")
}

MainActor.assumeIsolated {
    let client = GycLiveClient.shared, store = LiveListStore.shared, cloud = TRTCCloud.sharedInstance()
    for mode in [GycLivePlaybackMode.auto, .trtc] {
        store.operations = []
        let observer = LegacyObserver(), completion = ReleaseCallback()
        let view = client.makeAudienceView(liveId: "host-ended", playbackMode: mode, observer: observer)
        store.pendingJoin?(.success(LiveInfo(liveID: "host-ended")))
        drain()
        // KMP 可在终态回调内同步释放，必须先确定当前房间已由 Store 自动清理。
        observer.ended = { client.releaseAudienceView(view: view, callback: completion) }
        store.liveListEventPublisher.send(.onLiveEnded("host-ended", 0, ""))
        drain()
        assert(observer.events == ["joined", "ready", "ended"])
        assert(completion.completed && store.operations == ["join host-ended"])
        assert(cloud.delegate == nil && cloud.operations.last == "mode true true")
        let next = client.makeAudienceView(liveId: "next", playbackMode: mode, observer: LegacyObserver())
        store.pendingJoin?(.success(LiveInfo(liveID: "next")))
        drain()
        let normal = ReleaseCallback()
        client.releaseAudienceView(view: next, callback: normal)
        assert(!normal.completed && store.operations == ["join host-ended", "join next", "leave"])
        store.pendingLeave?(.success(()))
        drain()
        assert(normal.completed)
    }
    print("Host end releases joined shared playback without duplicate leave and preserves next exit: PASS")
}
