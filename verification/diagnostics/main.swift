import Foundation
import ImSDK_Plus

final class Observer: GycLiveImObserver, GycLiveImConnectionObserver {
    var events: [(String, Int64, String, Int32?)] = []
    var terminal = 0
    func onLiveImConnection(instanceId: String, generation: Int64, state: String, code: Int32?) {
        events.append((instanceId, generation, state, code))
    }
    func onRestCustomData(groupId: String, payload: String) {}
    func onCurrentUserRemoved(groupId: String, operatorUserId: String) {}
    func onGroupDismissed(groupId: String) {}
    func onKickedOffline() { terminal += 1 }
    func onUserSigExpired() { terminal += 1 }
}

MainActor.assumeIsolated {
    let client = GycLiveClient(), first = Observer(), next = Observer()
    client.connectLiveIm(groupIds: ["room"], observer: first)
    let old = V2TIMManager.shared.accounts[0]
    old.onConnecting(); old.onConnectFailed(6012, err: "secret-token")
    old.onConnecting(); old.onConnectSuccess()
    precondition(first.events.map { $0.1 } == [1, 1, 2, 2])
    precondition(first.events[1].3 == 6012 && Set(first.events.map { $0.0 }).count == 1)
    client.connectLiveIm(groupIds: ["room"], observer: next)
    old.onConnectSuccess(); old.onKickedOffline()
    precondition(first.events.count == 4 && next.events.isEmpty && first.terminal == 0)
    let current = V2TIMManager.shared.accounts[0]
    current.onConnectSuccess()
    precondition(next.events[0].0 != first.events[0].0 && next.events[0].1 == 1)
    client.disconnectLiveIm(); current.onConnectFailed(1, err: "late-secret")
    precondition(next.events.count == 1 && V2TIMManager.shared.accounts.isEmpty && V2TIMManager.shared.groups.isEmpty)
}
print("PASS Swift IM diagnostics: real listener, connection generations, old-owner rejection and cleanup")
