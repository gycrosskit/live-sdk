import AtomicXCore
import Combine
import Foundation
import TXLiteAVSDK_Professional
import UIKit

/// KMP 可能先建零尺寸容器，再挂到窗口。可用事件不保证会在布局后重发。
private final class RemoteVideoView: UIView {
    var onLayout: (@MainActor () -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        onLayout?()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }
}

/// 回调线程只读取待探测的房主。选路后直接丢弃统计，避免每次扫描整房并切到 Main。
final class LivePlaybackProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var target: String?
    @MainActor private var warning: DispatchWorkItem?

    var owner: String? {
        lock.lock()
        defer { lock.unlock() }
        return target
    }

    @MainActor func start(owner: String, delay: TimeInterval = 10) {
        lock.lock()
        target = owner
        lock.unlock()
        let work = DispatchWorkItem { [weak self] in
            guard self?.owner != nil else { return }
            GycLiveClient.shared.log(.warning, "AUTO 等待媒体信号已达 10 秒")
        }
        warning = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    @MainActor func finish() {
        lock.lock()
        target = nil
        lock.unlock()
        warning?.cancel()
        warning = nil
    }
}

/// joinLive 的共享媒体实例。每次进房独占一份回调和渲染视图，不另进 TRTC 房或播放器频道。
@MainActor
final class LiveSharedPlayback: NSObject, TRTCCloudDelegate {
    private enum Source { case probing, atomic, trtc, stopped }

    nonisolated private let probe = LivePlaybackProbe()
    private let cloud = TRTCCloud.sharedInstance()
    private weak var container: UIView?
    private let video = RemoteVideoView()
    private let liveID: String
    private let receive: (LivePlayerEvents.Event) -> Void
    private var source: Source
    var endedAfterJoin = false
    private var owner = ""
    private var videos = Set<String>()
    private var audios = Set<String>()
    private var boundAt: TimeInterval?
    private var audioSubscribed = false
    private var player: AtomicPlayer?
    private var playerView: AtomicLiveView?
    private var playerEvents: LivePlayerEvents?
    private var roomEvents: AnyCancellable?

    init(view: UIView, liveID: String, mode: GycLivePlaybackMode, receive: @escaping (LivePlayerEvents.Event) -> Void) {
        container = view
        self.liveID = liveID
        self.receive = receive
        source = mode == .trtc ? .trtc : .probing
        super.init()
        video.onLayout = { [weak self] in self?.updateStreams() }
        video.frame = view.bounds
        video.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(video)
        // 回调可能早于 joinLive 结果，先缓存可用发布者，确认房主后才订阅。
        cloud.addDelegate(self)
        cloud.setDefaultStreamRecvMode(false, video: false)
        roomEvents = LiveListStore.shared.liveListEventPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] event in
                guard let self, self.source != .stopped else { return }
                switch event {
                case .onLiveEnded(let id, _, _) where id == liveID: self.receive(.ended)
                case .onKickedOutOfLive(let id, _, _) where id == liveID: self.receive(.kicked)
                default: break
                }
            }
    }

    func start(owner: String) {
        guard self.owner.isEmpty, source != .stopped, let container else { return }
        self.owner = owner
        videos.formIntersection([owner])
        audios.formIntersection([owner])
        if source == .probing {
            probe.start(owner: owner)
            cloud.muteRemoteAudio(owner, mute: true)
            let overlay = AtomicLiveView(viewType: .playView)
            overlay.frame = container.bounds
            overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            container.addSubview(overlay)
            playerView = overlay
            let player = AtomicPlayer()
            self.player = player
            player.setView(overlay)
            playerEvents = LivePlayerEvents(liveID: liveID, onReady: { [weak self] in
                self?.checkPlayer()
            }) { [weak self] event in
                // 共享房间终态由 LiveListStore 确认，未选中播放器时不能误报整场播放失败。
                guard let self, case .failed = event, self.source == .atomic else { return }
                self.receive(event)
            }
            player.startPlay(url: "livekit://liveid=\(liveID)")
            // 5.4.1 在 startPlay 解析 URL 后才把 setVolume 关联到本房间。
            player.setVolume(100)
        }
        updateStreams()
    }

    private func updateStreams() {
        guard !owner.isEmpty, source == .probing || source == .trtc else { return }
        if videos.contains(owner) {
            if boundAt == nil, video.window != nil, !video.bounds.isEmpty {
                boundAt = ProcessInfo.processInfo.systemUptime
                cloud.startRemoteView(owner, streamType: .big, view: video)
            }
        } else {
            stopVideo()
        }
        if source == .trtc, playerView == nil, audios.contains(owner) != audioSubscribed {
            audioSubscribed = audios.contains(owner)
            cloud.muteRemoteAudio(owner, mute: !audioSubscribed)
        }
    }

    private func checkPlayer() {
        guard source == .probing, playerEvents?.isReady == true else { return }
        source = .atomic
        probe.finish()
        videos.removeAll()
        audios.removeAll()
        stopVideo()
        video.removeFromSuperview()
        GycLiveClient.shared.log(.info, "AUTO 已选择 AtomicPlayer")
    }

    private func confirmVideo(user: String, receivedAt: TimeInterval) {
        guard source == .probing, user == owner, let boundAt, receivedAt >= boundAt else { return }
        checkPlayer()
        guard source == .probing else { return }
        source = .trtc
        probe.finish()
        stopPlayer()
        updateStreams()
        GycLiveClient.shared.log(.info, "AUTO 已选择 TRTC 主播主流")
    }

    private func stopPlayer() {
        guard playerView != nil else { return }
        playerEvents = nil
        player?.setVolume(0)
        player?.stopPlay()
        playerView?.removeFromSuperview()
        playerView = nil
    }

    private func stopVideo() {
        guard boundAt != nil else { return }
        boundAt = nil
        cloud.stopRemoteView(owner, streamType: .big)
    }

    func stop() {
        guard source != .stopped else { return }
        source = .stopped
        probe.finish()
        roomEvents = nil
        cloud.removeDelegate(self)
        stopPlayer()
        // 5.4.1 的 AtomicPlayer 析构会按房间 ID 移除互动 Store。切 TRTC 时只停播，
        // 保留播放器到本场清理，避免在观看中销毁弹幕、点赞和观众 Store。
        player = nil
        stopVideo()
        if audioSubscribed { cloud.muteRemoteAudio(owner, mute: true) }
        cloud.setDefaultStreamRecvMode(true, video: true)
        video.removeFromSuperview()
    }

    nonisolated func onUserVideoAvailable(_ userId: String, available: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.source == .probing || self.source == .trtc,
                  self.owner.isEmpty || self.owner == userId else { return }
            if available { self.videos.insert(userId) } else { self.videos.remove(userId) }
            self.updateStreams()
        }
    }

    nonisolated func onUserAudioAvailable(_ userId: String, available: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.source == .probing || self.source == .trtc,
                  self.owner.isEmpty || self.owner == userId else { return }
            if available { self.audios.insert(userId) } else { self.audios.remove(userId) }
            self.updateStreams()
        }
    }

    nonisolated func onFirstVideoFrame(_ userId: String, streamType: TRTCVideoStreamType, width: Int32, height: Int32) {
        guard streamType == .big, width > 0, height > 0, probe.owner == userId else { return }
        let receivedAt = ProcessInfo.processInfo.systemUptime
        DispatchQueue.main.async { [weak self] in self?.confirmVideo(user: userId, receivedAt: receivedAt) }
    }

    nonisolated func onStatistics(_ statistics: TRTCStatistics) {
        let receivedAt = ProcessInfo.processInfo.systemUptime
        guard let owner = probe.owner, statistics.remoteStatistics?.contains(where: {
            $0.userId == owner && $0.streamType == .big && $0.frameRate > 0
        }) == true else { return }
        DispatchQueue.main.async { [weak self] in self?.confirmVideo(user: owner, receivedAt: receivedAt) }
    }

    nonisolated func onError(_ errCode: TXLiteAVError, errMsg: String?, extInfo: [AnyHashable: Any]?) {
        let code = Int(errCode.rawValue)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.source == .trtc else { return }
            self.receive(.failed(code, ""))
        }
    }
}
