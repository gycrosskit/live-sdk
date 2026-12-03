import AtomicXCore
import Foundation

class LegacyObserver: GycAudiencePlayerObserver {
    var lists: [[String]] = []
    var listCounts: [Int32] = []
    var members = 0
    func onJoinSucceeded() {}
    func onLiveInfo(roomId: String, liveName: String, notice: String, ownerId: String, ownerName: String, ownerAvatarUrl: String) {}
    func onJoinFailed(code: Int32, message: String) {}
    func onLiveEnded() {}
    func onKickedOut() {}
    func onInteractionReady() {}
    func onBarrageReceived(sequence: Int64, timestampSeconds: Double, senderId: String, senderName: String, senderAvatarUrl: String, content: String) {}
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
    countStore.state.value.audienceCount = 3
    drain()
    let beforeList = countObserver.counts.count
    countStore.state.value.audienceList = [LiveUserInfo("a"), LiveUserInfo("b"), LiveUserInfo("c")]
    drain()
    assert(countObserver.counts.count == beforeList && countObserver.lists.isEmpty)
    countStore.state.value.audienceCount = 1
    drain()
    assert(countObserver.counts.last == 1, "Independent count ignores the old cached roster")
    countSession.reset()

    let session = AtomicXAudienceInteractionSession(), observer = CountObserver()
    session.setAudienceListSubscribed(false)
    session.bind(liveID: "A", observer: observer)
    let store = LiveAudienceStore.stores["A"]!
    store.state.value.audienceList = [LiveUserInfo("cached")]
    store.state.value.audienceCount = 10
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
    session.bind(liveID: "C", observer: observer)
    let closedStore = LiveAudienceStore.stores["C"]!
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
    var leaveReplies: [LiveAudienceRoomTransition.Completion] = []
    let transition = LiveAudienceRoomTransition { reply in
        operations.append("leave")
        leaveReplies.append(reply)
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
    assert(operations == ["join 1", "leave"], "Do not join the replacement until leave completes")
    leaveReplies.removeFirst()(nil, nil)
    assert(operations == ["join 1", "leave", "first release", "duplicate release", "join 2"])
    assert(!transition.finishJoin(1) && transition.finishJoin(2))

    transition.release()
    request(3)
    request(4)
    assert(operations.last == "leave")
    leaveReplies.removeFirst()(nil, nil)
    assert(!operations.contains("join 3") && operations.last == "join 4")
    assert(transition.finishJoin(4))

    var releaseErrors: [Int] = []
    transition.release { code, _ in releaseErrors.append(code ?? 0) }
    transition.waitForRelease { code, _ in releaseErrors.append(code ?? 0) }
    request(5)
    let failedLeave = leaveReplies.removeFirst()
    failedLeave(-42, "Leave failed")
    assert(releaseErrors == [-42, -42], "Every old release receives the real leave error")
    assert(operations.last == "join 5" && !operations.contains("join 5 failed -42"),
           "A failed old leave must not fail or reauthenticate the new room")
    failedLeave(nil, nil)
    assert(transition.owns(5), "A duplicate old leave reply cannot finish the new join")
    request(6)
    let beforeOldJoin = operations.count
    assert(!transition.finishJoin(4) && operations.count == beforeOldJoin,
           "An old join callback must not trigger another global leave")
    assert(!transition.finishJoin(5))
    assert(operations.last == "leave")
    leaveReplies.removeFirst()(nil, nil)
    assert(operations.last == "join 6" && transition.finishJoin(6))

    transition.release()
    request(7)
    transition.release { _, _ in operations.append("cancel replacement") }
    leaveReplies.removeFirst()(nil, nil)
    assert(operations.last == "cancel replacement" && !operations.contains("join 7"))

    var slowLeave: LiveAudienceRoomTransition.Completion?
    var timeoutErrors: [Int] = []
    var started: [Int] = []
    var leaveCalls = 0
    let slow = LiveAudienceRoomTransition(joinTimeout: 1_000_000, leaveTimeout: 1_000_000_000) {
        leaveCalls += 1
        slowLeave = $0
    }
    @MainActor func requestSlow(_ generation: Int) {
        slow.join(generation: generation, start: { started.append(generation) },
            fail: { code, _ in timeoutErrors.append(code) })
    }
    requestSlow(8)
    requestSlow(9)
    drain()
    assert(timeoutErrors == [-20_002] && started == [8] && leaveCalls == 1,
           "Join timeout attempts one bounded cleanup before the pending next room")
    assert(!slow.finishJoin(8) && leaveCalls == 1, "Late old join must not repeat global leave")
    slowLeave?(-43, "cleanup failed")
    assert(started == [8, 9] && slow.finishJoin(9), "Cleanup failure cannot fail the waiting room")
    slow.resetAfterLogout()

    var abandonedStarts: [Int] = []
    var abandonedRelease: Int?
    var abandonedLeaveCalls = 0
    let abandoned = LiveAudienceRoomTransition(joinTimeout: 1_000_000, leaveTimeout: 1_000_000) { _ in
        abandonedLeaveCalls += 1
    }
    abandoned.join(generation: 20, start: { abandonedStarts.append(20) }, fail: { _, _ in })
    abandoned.release { code, _ in abandonedRelease = code }
    drain()
    assert(abandonedRelease == -1 && abandonedLeaveCalls == 1)
    abandoned.join(generation: 21, start: { abandonedStarts.append(21) }, fail: { _, _ in })
    assert(abandonedStarts == [20, 21] && abandoned.finishJoin(21),
           "Missing join and leave receipts must recover without account logout")
    assert(!abandoned.finishJoin(20) && abandonedLeaveCalls == 1)
    abandoned.resetAfterLogout()

    var lostReplies: [LiveAudienceRoomTransition.Completion] = []
    var lostReleases: [Int] = []
    var recovered: [Int] = []
    let lost = LiveAudienceRoomTransition(joinTimeout: 1_000_000_000, leaveTimeout: 1_000_000) {
        lostReplies.append($0)
    }
    @MainActor func requestLost(_ generation: Int) {
        lost.join(generation: generation, start: { recovered.append(generation) },
            fail: { _, _ in assertionFailure("A previous leave timeout must not fail this room") })
    }
    requestLost(10)
    assert(lost.finishJoin(10))
    lost.release { code, _ in lostReleases.append(code ?? 0) }
    requestLost(11)
    drain()
    assert(lostReleases == [-1] && recovered == [10, 11], "Lost leave receipt must not permanently block the next room")
    lostReplies.removeFirst()(nil, nil)
    assert(lost.finishJoin(11), "A late leave receipt cannot settle the replacement join")
    lost.release()
    requestLost(12)
    lost.resetAfterLogout()
    requestLost(13)
    lostReplies.removeFirst()(nil, nil)
    assert(recovered == [10, 11, 13] && lost.finishJoin(13), "Trusted logout fences pending requests and late leaves")
    lost.resetAfterLogout()
}
print("Native audience normal release, leave error isolation, bounded timeout, late reply and logout contracts: PASS")
