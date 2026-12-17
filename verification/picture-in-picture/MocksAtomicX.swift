public final class LiveListStore {
    public static let shared = LiveListStore()
    public var replies: [(Int, String, String) -> Void] = []
    public var requests: [String] = []
    public func callExperimentalAPI(jsonStr: String, callback: @escaping (Int, String, String) -> Void) {
        requests.append(jsonStr)
        replies.append(callback)
    }
}
