import Combine
import Foundation

public struct ErrorInfo: Error {
    public let code: Int
    public let message: String
    public init(code: Int, message: String) { self.code = code; self.message = message }
}
public typealias CompletionClosure = (Result<Void, ErrorInfo>) -> Void
public struct StatePublisherSelector<State, Value> {
    let keyPath: KeyPath<State, Value>
    public init(keyPath: KeyPath<State, Value>) { self.keyPath = keyPath }
}
public final class StoreState<State> {
    private let subject: CurrentValueSubject<State, Never>
    public init(_ value: State) { subject = CurrentValueSubject(value) }
    public var value: State { get { subject.value } set { subject.send(newValue) } }
    public func subscribe<Value: Equatable>(_ selector: StatePublisherSelector<State, Value>) -> AnyPublisher<Value, Never> {
        subject.map { $0[keyPath: selector.keyPath] }.removeDuplicates().eraseToAnyPublisher()
    }
}
public struct LiveUserInfo: Equatable {
    public let userID: String
    public let userName = "name"
    public let avatarURL = "avatar"
    public init(_ userID: String) { self.userID = userID }
}
public enum MessageType: Equatable { case text }
public struct Barrage: Equatable {
    public let sequence = 0
    public let timestampInSecond = 0.0
    public let sender = LiveUserInfo("sender")
    public let textContent = ""
    public let messageType = MessageType.text
}
public struct BarrageState { public var messageList: [Barrage] = [] }
public final class BarrageStore {
    public let state = StoreState(BarrageState())
    public static func create(liveID: String) -> BarrageStore { BarrageStore() }
    public func sendTextMessage(text: String, extensionInfo: String?, completion: (Result<Void, ErrorInfo>) -> Void) { completion(.success(())) }
}
public enum LikeEvent { case onReceiveLikesMessage(String, UInt, LiveUserInfo) }
public final class LikeStore {
    public let likeEventPublisher = PassthroughSubject<LikeEvent, Never>()
    public static func create(liveID: String) -> LikeStore { LikeStore() }
    public func sendLike(count: UInt, completion: (Result<Void, ErrorInfo>) -> Void) { completion(.success(())) }
}
public struct LiveAudienceState {
    public var audienceList: [LiveUserInfo] = []
    public var audienceCount: UInt = 0
}
public enum LiveAudienceEvent {
    case onOwnerJoined(LiveUserInfo), onAdminJoined(LiveUserInfo), onAudienceJoined(LiveUserInfo)
    case onOwnerLeft(LiveUserInfo), onAdminLeft(LiveUserInfo), onAudienceLeft(LiveUserInfo)
    case onAudienceMessageDisabled(LiveUserInfo, Bool)
}
public final class LiveAudienceStore {
    public static var stores: [String: LiveAudienceStore] = [:]
    public let state = StoreState(LiveAudienceState())
    public let liveAudienceEventPublisher = PassthroughSubject<LiveAudienceEvent, Never>()
    public var fetches = 0
    public var fetchReplies: [(Result<Void, ErrorInfo>) -> Void] = []
    public static func create(liveID: String) -> LiveAudienceStore {
        if let existing = stores[liveID] { return existing }
        let store = LiveAudienceStore(); stores[liveID] = store; return store
    }
    public func fetchAudienceList(completion: CompletionClosure?) {
        fetches += 1
        fetchReplies.append(completion ?? { _ in })
    }
    public func completeFetch(users: [LiveUserInfo]? = nil, result: Result<Void, ErrorInfo> = .success(())) {
        if let users { state.value.audienceList = users }
        fetchReplies.removeFirst()(result)
    }
}
