import AtomicXCore
import Combine
import UIKit

/**
 * 管理列表中唯一的 AtomicX 静音预览会话。
 *
 * 预览只拉流，不加入频道。所有方法在 MainActor 调用。
 */
final class AtomicXPreviewSession {
    /// 当前仍由 Compose/UIKitView 展示的预览 View；弱引用避免延长页面生命周期。
    private weak var activeView: AtomicLiveView?
    private var activePlayer: AtomicPlayer?
    private var cancellables = Set<AnyCancellable>()

    /// 创建新的静音预览；创建前幂等停止上一条预览流。
    @MainActor
    func makeView(liveID: String, observer: GycLivePreviewObserver) -> UIView {
        stop()

        let coreView = AtomicLiveView(viewType: .playView)
        let player = AtomicPlayer()
        coreView.backgroundColor = .black
        // 列表点击由宿主 UI 处理，SDK View 只负责绘制媒体内容。
        coreView.isUserInteractionEnabled = false
        coreView.clipsToBounds = true
        activeView = coreView
        activePlayer = player
        player.setView(coreView)
        player.state.subscribe(StatePublisherSelector(keyPath: \PlayerState.playbackStatus))
            .receive(on: RunLoop.main)
            .sink { [weak self, weak player] state in
                guard let self, self.activePlayer != nil, self.activePlayer === player else { return }
                switch state {
                case .LOADING: observer.onLoading()
                case .PLAYING: observer.onPlaying()
                case .IDLE: break
                @unknown default: break
                }
            }
            .store(in: &cancellables)
        player.playerEvent
            .receive(on: RunLoop.main)
            .sink { [weak self, weak player] event in
                guard let self, self.activePlayer != nil, self.activePlayer === player else { return }
                switch event {
                case .playerError(let code, let message):
                    observer.onFailed(code: Int32(clamping: code.rawValue), message: message)
                case .liveEnded:
                    observer.onFailed(code: -1, message: "直播已结束")
                case .kickedOut(_, let message):
                    observer.onFailed(code: -1, message: message)
                case .seiReceived:
                    break
                @unknown default:
                    break
                }
            }
            .store(in: &cancellables)
        DispatchQueue.main.async { [weak self, weak player] in
            guard let self, self.activePlayer != nil, self.activePlayer === player else { return }
            observer.onLoading()
        }
        player.setVolume(0)
        player.startPlay(url: "livekit://liveid=\(liveID)")
        // startPlay 会将播放器关联到直播 ID，确保该频道的预览音量也是 0。
        player.setVolume(0)
        return coreView
    }

    /// 仅当传入 View 仍属于当前会话时停止，避免迟到的 Compose dispose 误停新预览。
    @MainActor
    func release(view: UIView) {
        guard activeView === view else { return }
        stop()
    }

    /// 幂等停止当前预览流并清空全部会话引用。
    @MainActor
    func stop() {
        let player = activePlayer
        activeView = nil
        activePlayer = nil
        cancellables.removeAll()
        player?.stopPlay()
    }
}
