import Foundation

@MainActor
final class GycLiveClient {
    var liveImListener: LiveImListener?
    var liveImObserver: GycLiveImObserver?
    var liveImGroupIDs: Set<String> = []
    func actualTencentUser() -> String? { "self" }
    nonisolated func onMainSync<T>(_ action: @escaping @MainActor () -> T) -> T { LiveMainThread.syncOnMainActor(action) }
}
