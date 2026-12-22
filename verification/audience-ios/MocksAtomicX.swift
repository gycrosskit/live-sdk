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
    public func subscribe() -> AnyPublisher<State, Never> { subject.eraseToAnyPublisher() }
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
public enum BarrageType: Equatable { case text, custom }
public struct Barrage: Equatable {
    public let sequence = 0
    public let timestampInSecond = 0.0
    public let sender = LiveUserInfo("sender")
    public var textContent: String
    public init(_ text: String = "") { textContent = text }
    public var liveID = ""
    public var businessID = ""
    public var messageType = BarrageType.text
}
public struct BarrageState { public var messageList: [Barrage] = [] }
public final class BarrageStore {
    public let state = StoreState(BarrageState())
    public static weak var latest: BarrageStore?
    private let liveID: String
    private init(liveID: String) { self.liveID = liveID }
    public static func create(liveID: String) -> BarrageStore {
        let store = BarrageStore(liveID: liveID)
        latest = store
        return store
    }
    public func appendLocalTip(message: Barrage) {
        assert(message.liveID == liveID && message.messageType == .custom && message.textContent.isEmpty)
        assert(message.businessID == "gycrosskit.local.barrage.init")
        state.value.messageList.append(message)
    }
    public func receive(_ text: String) {
        guard state.value.messageList.contains(where: { $0.messageType == .custom }) else { return }
        state.value.messageList.append(Barrage(text))
    }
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

public struct SubscriptionToken { let id = UUID() }
public enum EngineBridge {
    public static var handlers = [UUID: (String, String) -> Void]()
    public static var states = [UUID: (String, String) -> Void]()
    public static func subscribe(event: String, handler: @escaping (String, String) -> Void) -> SubscriptionToken {
        let token = SubscriptionToken()
        switch event {
        case "AtomicPlayer.event": handlers[token.id] = handler
        case "AtomicPlayer.stateChanged": states[token.id] = handler
        default: preconditionFailure(event)
        }
        return token
    }
    public static func unsubscribe(_ token: SubscriptionToken) {
        handlers[token.id] = nil
        states[token.id] = nil
    }
}

import UIKit

public final class AtomicLiveView: UIView {
    public enum ViewType { case playView }
    public init(viewType: ViewType) { super.init() }
}
public enum PlayerPlaybackStatus: Int { case IDLE, LOADING, PLAYING }
public struct PlayerStatistics { public var videoFps = 0 }
public struct PlayerState {
    public var playbackStatus = PlayerPlaybackStatus.IDLE
    public var statistics = PlayerStatistics()
}
public final class AtomicPlayer {
    public static var pendingJoin: CompletionClosure?
    public static var operations: [String] = []
    public let state = StoreState(PlayerState())
    public static weak var latest: AtomicPlayer?
    public init() { Self.latest = self }
    public func setView(_ view: AtomicLiveView) {}
    public func joinChannel(liveID: String, completion: CompletionClosure?) {
        Self.operations.append("join \(liveID)")
        Self.pendingJoin = completion
    }
    public func setVolume(_ volume: Int) { Self.operations.append("volume \(volume)") }
    public func startPlay(url: String) { Self.operations.append("play \(url)") }
    public func stopPlay() { Self.operations.append("stop") }
    public func leaveChannel() { Self.operations.append("leave") }
}
public struct LiveInfo {
    public let liveID: String
    public init(liveID: String) { self.liveID = liveID }
    public let liveOwner = LiveUserInfo("owner")
    public let liveName = "name"
    public let notice = "notice"
}
public enum LiveListEvent {
    case onLiveEnded(String, Int, String), onKickedOutOfLive(String, Int, String)
}
public final class LiveListStore {
    public let liveListEventPublisher = PassthroughSubject<LiveListEvent, Never>()
    public var operations = [String]()
    public var pendingJoin: ((Result<LiveInfo, ErrorInfo>) -> Void)?
    public var pendingLeave: CompletionClosure?
    public func joinLive(liveID: String, completion: ((Result<LiveInfo, ErrorInfo>) -> Void)?) {
        operations.append("join \(liveID)")
        pendingJoin = completion
    }
    public func leaveLive(completion: CompletionClosure?) {
        operations.append("leave")
        pendingLeave = completion
    }
    public static let shared = LiveListStore()
    public func fetchLiveInfo(liveID: String, completion: (Result<LiveInfo, ErrorInfo>) -> Void) {
        completion(.success(LiveInfo(liveID: liveID)))
    }
}
