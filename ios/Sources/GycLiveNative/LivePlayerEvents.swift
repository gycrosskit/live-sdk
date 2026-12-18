import AtomicXCore
import Foundation

/// 公开 PlayerEvent 不含来源房间。先按引擎的房间 ID 过滤，再在主线程确认订阅仍有效。
final class LivePlayerEvents {
    enum Event {
        case ended, kicked, failed(Int, String)
    }

    private var token: AtomicXCore.SubscriptionToken?

    private var stateToken: AtomicXCore.SubscriptionToken?
    private let lock = NSLock()
    private var ready = false

    var isReady: Bool {
        lock.lock()
        defer { lock.unlock() }
        return ready
    }

    @MainActor
    init(liveID: String, onReady: (@MainActor () -> Void)? = nil, receive: @escaping @MainActor (Event) -> Void) {
        // 5.4.1 的 player.state 合并所有来源。只接受本房的引擎事件，并在排到
        // Main 之前记住就绪，让同期的 TRTC 首帧可以复核，不读取无来源的缓存。
        if let onReady {
            stateToken = EngineBridge.subscribe(event: "AtomicPlayer.stateChanged") { [weak self] source, json in
                guard source == liveID, let self, !self.isReady,
                      let event = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return }
                switch event["property"] as? String {
                case "playbackStatus":
                    guard event["playbackStatus"] as? Int == PlayerPlaybackStatus.PLAYING.rawValue else { return }
                case "statistics":
                    guard let stats = event["statistics"] as? [String: Any],
                          let fps = stats["videoFps"] as? Int, fps > 0 else { return }
                default: return
                }
                self.lock.lock()
                self.ready = true
                self.lock.unlock()
                DispatchQueue.main.async { [weak self] in
                    if self != nil { onReady() }
                }
            }
        }
        token = EngineBridge.subscribe(event: "AtomicPlayer.event") { [weak self] source, json in
            guard !source.isEmpty, source == liveID else { return }
            DispatchQueue.main.async { [weak self] in
                guard self != nil,
                      let event = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
                      let type = event["type"] as? String else { return }
                switch type {
                case "onLiveEnded": receive(.ended)
                case "onKickedOut": receive(.kicked)
                case "onPlayerError":
                    guard let code = event["code"] as? Int else { return }
                    receive(.failed(code, event["message"] as? String ?? ""))
                default: break
                }
            }
        }
    }

    deinit {
        if let token { EngineBridge.unsubscribe(token) }
        if let stateToken { EngineBridge.unsubscribe(stateToken) }
    }
}
