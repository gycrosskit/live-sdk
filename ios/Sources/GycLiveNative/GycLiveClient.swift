import AtomicXCore
import ImSDK_Plus
import UIKit

/**
 * 腾讯 AtomicXCore 的 iOS 原生适配器。
 *
 * 本类是 UIKit / Swift 可见的稳定门面，负责账号、完整观看会话、IM 和 PiP；列表预览与观众互动分别委托给
 * 独立会话对象。业务 UserSig 获取、页面状态、提示及直播扩展仍由宿主负责。
 * 所有 SDK 调用统一切到 MainActor，避免 Kotlin 协程线程直接访问 UIKit/AtomicX 状态。
 */
public final class GycLiveClient: NSObject {
    /// AtomicX Store 与 IM 账号是进程级对象，宿主共用同一个原生实例。
    public static let shared = GycLiveClient()

    var preparedLiveIdentity: LiveSdkIdentity?
    var ownsTencentRuntime = false
    var accountOperationSerial = 0

    private override init() {
        super.init()
    }

    // MARK: - 子会话

    /// 管理列表中唯一的静音预览，不参与完整直播间的 join/leave 生命周期。
    let previewSession = AtomicXPreviewSession()
    /// 管理单场直播的弹幕、点赞与观众 Store，离房时统一 reset。
    private let interactionSession = AtomicXAudienceInteractionSession()

    // MARK: - 完整直播间状态

    /// 当前唯一完整观看容器，切换媒体来源时保持同一实例。
    weak var activeAudienceView: UIView?
    /// 当前完整观看会话的腾讯直播 ID；回调另外校验 View 身份或会话代次。
    var activeLiveID: String?
    /// 把 AtomicX 播放、互动和 PiP 事件转换给 live-sdk 的观察者。
    var audienceObserver: GycAudiencePlayerObserver?
    /// 真正进房时才创建播放器，旧进房请求结算前不能被排队中的新 View 替换。
    private var activeAudiencePlayer: AtomicPlayer?
    private var sharedPlayback: LiveSharedPlayback?
    private var liveEventSubscription: LivePlayerEvents?
    private weak var releasingAudienceView: UIView?
    private var releasingAudienceGeneration: Int?
    private lazy var roomTransition = LiveAudienceRoomTransition { [weak self] complete in
        if let shared = self?.sharedPlayback {
            self?.sharedPlayback = nil
            shared.stop()
            if shared.endedAfterJoin {
                complete(nil, nil)
                return
            }
            LiveListStore.shared.leaveLive { result in
                switch result {
                case .success: complete(nil, nil)
                case .failure(let error): complete(error.code, error.message)
                }
            }
        } else {
            let player = self?.activeAudiencePlayer
            self?.activeAudiencePlayer = nil
            player?.stopPlay()
            player?.leaveChannel()
            complete(nil, nil)
        }
    }

    // MARK: - 业务 IM 与系统 PiP

    /// 当前路由允许接收的 IM 群组 ID，由宿主传入已校验的群组。
    var liveImGroupIDs = Set<String>()
    /// 把 V2TIM 原始群事件转交 shared 协议解析器的观察者。
    var liveImObserver: GycLiveImObserver?
    /// 当前独占的 V2TIM Listener，同时注册群事件与账号事件。
    var liveImListener: LiveImListener?
    /// AtomicXCore 当前是否可能持有系统 PiP；请求发出后即先置位，
    /// 便于退出时补发关闭命令。
    var pictureInPictureEnabled = false
    /// PiP 请求代次；只接受最后一次异步实验接口响应。
    var pictureInPictureRequestSerial = 0

    /// 同房重连也必须撤销旧 Store 订阅，不能只以 liveID 判定归属。
    var audienceGeneration = 0
    private var logger: ((GycLiveLogLevel, String) -> Void)?

    /// Main 替换日志出口，回调内不执行阻塞任务或记录凭据。
    /// - Parameter logger: 宿主日志出口，Main 调用；勿阻塞或输出账号凭据。
    public func setLogger(_ logger: @escaping (GycLiveLogLevel, String) -> Void) {
        onMain { [weak self] in self?.logger = logger }
    }

    @MainActor
    func log(_ level: GycLiveLogLevel, _ message: String) { logger?(level, message) }

    // MARK: - 列表静音预览

    /// 创建当前唯一静音预览 View；新预览会先释放旧预览，但不会调用 joinChannel。
    /// - Parameter liveId: 当前实例的腾讯直播间 ID。
    /// - Parameter observer: 当前会话事件观察者，回执调度到 Main；换会话后旧绑定失效。
    public func makePreviewView(liveId: String, observer: GycLivePreviewObserver) -> UIView {
        onMainSync {
            self.previewSession.makeView(liveID: liveId, observer: observer)
        }
    }

    /// 只在传入 View 仍是当前预览时释放，避免迟到的 Compose dispose 停掉新卡片。
    /// - Parameter view: 待释放 UIView，以对象身份核验当前实例归属。
    public func releasePreviewView(view: UIView) {
        onMain { [weak self] in
            self?.previewSession.release(view: view)
        }
    }

    /// 进完整直播间、页面失活或根会话退出时幂等停止当前预览。
    public func stopPreview() {
        onMain { [weak self] in
            self?.previewSession.stop()
        }
    }

    // MARK: - 直播互动命令

    /// 首次调用启用按需名单；true 为本次打开查询一次，false 撤销结果资格，人数仍独立更新。
    /// 偏好跨进离房保留；未调用时保持旧版全量监听。新会话绑定前应先设置 false。
    public func setAudienceListSubscribed(_ subscribed: Bool) {
        onMain { [weak self] in
            self?.interactionSession.setAudienceListSubscribed(subscribed)
        }
    }

    /// 为后续旧协议会话恢复默认全量名单；普通离房不会清除显式偏好。
    public func resetAudienceListSubscription() {
        onMain { [weak self] in
            self?.interactionSession.resetAudienceListSubscription()
        }
    }

    /// 通过当前 BarrageStore 发送原始文本；表情 Token 编码由 shared 完成。
    /// - Parameter message: 原始弹幕文本，组件不改写业务编码。
    /// - Parameter callback: Main 交付当前操作结果或平台错误。
    public func sendBarrage(message: String, callback: GycLiveOperationCallback) {
        onMain { [weak self] in
            self?.interactionSession.sendBarrage(message: message, callback: callback)
        }
    }

    /// 通过当前 LikeStore 发送已由 common 合并后的点赞计数。
    /// - Parameter count: SDK 计数，单位为次。
    /// - Parameter callback: Main 交付当前操作结果或平台错误。
    public func sendLike(count: Int32, callback: GycLiveOperationCallback) {
        onMain { [weak self] in
            self?.interactionSession.sendLike(count: count, callback: callback)
        }
    }

    // MARK: - 完整直播 View

    /// 创建唯一完整直播 View 并加入观看会话；进房成功后才绑定互动 Store。
    /// - Parameter liveId: 当前实例的腾讯直播间 ID。
    /// - Parameter observer: 当前会话事件观察者，回执调度到 Main；换会话后旧绑定失效。
    public func makeAudienceView(liveId: String, observer: GycAudiencePlayerObserver) -> UIView {
        makeAudienceView(liveId: liveId, playbackMode: .auto, observer: observer)
    }

    /// 创建固定模式的完整观看会话，切换模式需释放旧 View 后重新创建。
    public func makeAudienceView(liveId: String, playbackMode: GycLivePlaybackMode,
                                 observer: GycAudiencePlayerObserver) -> UIView {
        onMainSync {
            self.previewSession.stop()
            self.releaseActiveAudience(leaveRoom: true)

            let coreView: UIView = playbackMode == .atomicPlayer ? AtomicLiveView(viewType: .playView) : UIView()
            coreView.backgroundColor = .black
            // 直播间清屏、连击点赞等手势统一由宿主 UI 处理，原生层不得抢占触摸。
            coreView.isUserInteractionEnabled = false
            coreView.clipsToBounds = true
            self.activeAudienceView = coreView
            self.activeLiveID = liveId
            self.audienceObserver = observer

            let generation = self.audienceGeneration
            self.roomTransition.join(generation: generation, sharedStore: playbackMode != .atomicPlayer, start: { [weak self = self] in
                if let playerView = coreView as? AtomicLiveView {
                    self?.joinAudience(liveId: liveId, view: playerView, generation: generation)
                } else {
                    self?.joinShared(liveId: liveId, view: coreView, generation: generation, mode: playbackMode)
                }
            }, fail: { code, message in
                // transition 只交付一次超时。即使此时注销，也须让原观察者结算在途请求。
                observer.onJoinFailed(code: Int32(clamping: code), message: message)
            })
            return coreView
        }
    }

    @MainActor
    private func joinShared(liveId: String, view: UIView, generation: Int, mode: GycLivePlaybackMode) {
        let playback = LiveSharedPlayback(view: view, liveID: liveId, mode: mode) { [weak self] event in
            guard let self, self.audienceGeneration == generation, self.activeLiveID == liveId,
                  let shared = self.sharedPlayback else { return }
            switch event {
            case .ended, .kicked:
                // AtomicX 5.4.1 在分发关播后自行清房。先标记再通知，防止观察者同步释放时重复离房。
                // 在途 join 仍可能重新写入房间，须等回执后正常退出。
                if case .ended = event, self.roomTransition.isJoined(generation) {
                    shared.endedAfterJoin = true
                }
                self.handleRoomTerminal(event, generation: generation)
            case .failed(let code, _):
                guard self.roomTransition.isJoined(generation) else { return }
                self.audienceObserver?.onPlaybackError(code: Int32(clamping: code))
            }
        }
        sharedPlayback = playback
        LiveListStore.shared.joinLive(liveID: liveId) { [weak self, weak view, weak playback] result in
            DispatchQueue.main.async {
                // 旧 View 已释放时也要结算 join，再由 transition 发起对应的 leaveLive。
                guard let self, self.roomTransition.finishJoin(generation),
                      let playback, self.sharedPlayback === playback, let view, self.activeAudienceView === view,
                      self.audienceGeneration == generation, let observer = self.audienceObserver else { return }
                switch result {
                case .failure(let error):
                    playback.stop()
                    observer.onJoinFailed(code: Int32(clamping: error.code), message: error.message)
                case .success(let info):
                    guard info.liveID == liveId, !info.liveOwner.userID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        playback.stop()
                        observer.onJoinFailed(code: -20_003, message: "Invalid live room or owner")
                        return
                    }
                    observer.onJoinSucceeded()
                    guard self.audienceGeneration == generation, self.sharedPlayback === playback else { return }
                    playback.start(owner: info.liveOwner.userID)
                    self.interactionSession.bind(liveID: liveId, observer: observer)
                    guard self.audienceGeneration == generation else { return }
                    self.publishLiveInfo(info)
                }
            }
        }
    }

    @MainActor
    private func joinAudience(liveId: String, view: AtomicLiveView, generation: Int) {
        let player = AtomicPlayer()
        activeAudiencePlayer = player
        player.setView(view)
        observeLiveEvents(liveID: liveId, generation: generation)
        player.joinChannel(liveID: liveId) { [weak self, weak view, weak player] result in
            // 同步 SDK 回执也应在宿主保存返回的 View 后交付。
            DispatchQueue.main.async {
                guard let self, self.roomTransition.finishJoin(generation) else { return }
                guard let view, self.activeAudienceView === view,
                      self.activeAudiencePlayer != nil, self.activeAudiencePlayer === player,
                      self.audienceGeneration == generation, self.activeLiveID == liveId,
                      let observer = self.audienceObserver else { return }
                switch result {
                case .success:
                    // KMP 收到进房回执才会结算提前退出。回调可同步释放并重进同房，不能跨回调强持有旧播放器。
                    observer.onJoinSucceeded()
                    guard self.audienceGeneration == generation, self.activeAudiencePlayer != nil,
                          self.activeAudiencePlayer === player else { return }
                    player?.startPlay(url: "livekit://liveid=\(liveId)")
                    player?.setVolume(100)
                    self.interactionSession.bind(liveID: liveId, observer: observer)
                    guard self.audienceGeneration == generation else { return }
                    self.fetchAudienceLiveInfo(liveID: liveId, generation: generation)
                case .failure(let error):
                    // 原生调用方可能稍后才释放视图，进房失败后不再接收该频道的播放事件。
                    self.liveEventSubscription = nil
                    observer.onJoinFailed(code: Int32(clamping: error.code), message: error.message)
                }
            }
        }
    }

    /// 只释放当前观看 View。共享模式由关播自动清房，主动退出等待离房回执或已确认的注销，独立播放器等待本地离频道调用返回。
    /// - Parameter view: 待释放 UIView，以对象身份核验当前实例归属。
    /// - Parameter callback: Main 通知本地释放完成。
    public func releaseAudienceView(view: UIView, callback: GycLiveOperationCallback) {
        // 调用方可能在移除视图后立即释放最后一个强引用，保留到 Main 核验归属并提交清理。
        onMain {
            let complete: LiveAudienceRoomTransition.Completion = { code, message in
                if let code {
                    callback.onFailure(code: Int32(clamping: code), message: message ?? "")
                } else {
                    callback.onSuccess()
                }
            }
            if self.activeAudienceView === view {
                self.releaseActiveAudience(leaveRoom: true, completion: complete)
            } else if self.releasingAudienceView === view,
                      let generation = self.releasingAudienceGeneration,
                      self.roomTransition.owns(generation) {
                self.roomTransition.waitForRelease(complete)
            } else {
                callback.onSuccess()
            }
        }
    }

    /// 房间资料独立于进房结果；失败时仍可观看并使用互动。
    @MainActor
    private func fetchAudienceLiveInfo(liveID: String, generation: Int) {
        LiveListStore.shared.fetchLiveInfo(liveID: liveID) { [weak self] result in
            self?.onMain {
                guard let self, self.audienceGeneration == generation,
                      self.activeLiveID == liveID else { return }
                switch result {
                case .success(let liveInfo): self.publishLiveInfo(liveInfo)
                case .failure(let error):
                    self.log(.warning, "iOS AtomicX 获取直播间信息失败，liveID=\(liveID), code=\(error.code)")
                }
            }
        }
    }

    @MainActor
    private func publishLiveInfo(_ info: LiveInfo) {
        let owner = info.liveOwner
        audienceObserver?.onLiveInfo(roomId: info.liveID, liveName: info.liveName, notice: info.notice,
                                     ownerId: owner.userID, ownerName: owner.userName, ownerAvatarUrl: owner.avatarURL)
    }

    @MainActor
    private func observeLiveEvents(liveID: String, generation: Int) {
        liveEventSubscription = LivePlayerEvents(liveID: liveID) { [weak self] event in
            guard let self, activeLiveID == liveID, activeAudiencePlayer != nil,
                  audienceGeneration == generation else { return }
            switch event {
            case .ended, .kicked:
                handleRoomTerminal(event, generation: generation)
            case .failed(let code, _):
                guard roomTransition.isJoined(generation) else { return }
                audienceObserver?.onPlaybackError(code: Int32(clamping: code))
                log(.warning, "iOS AtomicX 播放失败，liveID=\(liveID), code=\(code)")
            }
        }
    }

    @MainActor
    private func handleRoomTerminal(_ event: LivePlayerEvents.Event, generation: Int) {
        if case .ended = event { audienceObserver?.onLiveEnded() }
        else { audienceObserver?.onKickedOut() }
        // 终态早于进房回执时，纯 Swift 观察者也可能没有同步释放 View。
        if generation == audienceGeneration && roomTransition.isPending(generation) {
            releaseActiveAudience(leaveRoom: true)
        }
    }

    /// 旧协议显式刷新观众列表；按需协议每次打开只查一次，不在此重复请求。
    public func refreshAudience() {
        onMain { [weak self] in
            self?.interactionSession.refreshAudience()
        }
    }

    /// 查询主播关注状态；共用状态机负责重试和过期回执过滤，此处只转换 IM 单用户结果。
    /// - Parameter userId: 主播腾讯账号 ID。
    /// - Parameter callback: Main 返回已确认关注状态或平台错误。
    public func checkFollowed(userId: String, callback: GycLiveBooleanCallback) {
        onMain { [weak self] in
            V2TIMManager.sharedInstance().checkFollowType(userIDList: [userId]) { [weak self] results in
                self?.onMain {
                    guard let item = results?.first, item.resultCode == 0 else {
                        let item = results?.first
                        callback.onFailure(
                            code: Int32(clamping: item?.resultCode ?? -1),
                            message: item?.resultInfo ?? "检查关注状态失败"
                        )
                        return
                    }
                    let followed = item.followType == .FOLLOW_TYPE_IN_BOTH_FOLLOWERS_LIST ||
                        item.followType == .FOLLOW_TYPE_IN_MY_FOLLOWING_LIST
                    callback.onSuccess(value: followed)
                }
            } fail: { code, message in
                self?.onMain {
                    callback.onFailure(code: code, message: message ?? "")
                }
            }
        }
    }

    /// 根据 shared 的目标状态调用关注或取消关注，并转换单用户操作结果。
    /// - Parameter userId: 腾讯账号 ID，按原值匹配。
    /// - Parameter followed: 明确关注目标，true 关注，false 取消。
    /// - Parameter callback: Main 交付当前操作结果或平台错误。
    public func updateFollow(
        userId: String,
        followed: Bool,
        callback: GycLiveOperationCallback
    ) {
        onMain { [weak self] in
            let success: ([V2TIMFollowOperationResult]?) -> Void = { [weak self] results in
                self?.onMain {
                    guard let item = results?.first, item.resultCode == 0 else {
                        let item = results?.first
                        callback.onFailure(
                            code: Int32(clamping: item?.resultCode ?? -1),
                            message: item?.resultInfo ?? "关注操作失败"
                        )
                        return
                    }
                    callback.onSuccess()
                }
            }
            let failure: V2TIMFail = { [weak self] code, message in
                self?.onMain {
                    callback.onFailure(code: code, message: message ?? "")
                }
            }
            if followed {
                V2TIMManager.sharedInstance().followUser(
                    userIDList: [userId], succ: success, fail: failure
                )
            } else {
                V2TIMManager.sharedInstance().unfollowUser(
                    userIDList: [userId], succ: success, fail: failure
                )
            }
        }
    }

    /// 查询主播粉丝数并收敛为不含 V2TIM 类型的 Long 结果。
    /// - Parameter userId: 腾讯账号 ID，按原值匹配。
    /// - Parameter callback: Main 交付当前操作结果或平台错误。
    public func fetchFans(userId: String, callback: GycLiveLongCallback) {
        onMain { [weak self] in
            V2TIMManager.sharedInstance().getUserFollowInfo(userIDList: [userId]) { [weak self] values in
                self?.onMain {
                    guard let item = values?.first, item.resultCode == 0 else {
                        let item = values?.first
                        callback.onFailure(
                            code: Int32(clamping: item?.resultCode ?? -1),
                            message: item?.resultInfo ?? "获取粉丝数失败"
                        )
                        return
                    }
                    callback.onSuccess(value: Int64(clamping: item.followersCount))
                }
            } fail: { code, message in
                self?.onMain {
                    callback.onFailure(code: code, message: message ?? "")
                }
            }
        }
    }

    /**
     * 释放完整观看会话的所有本地状态，进房尚未完成时由 roomTransition 等待回执后再离房。
     *
     * 先清空 activeLiveID 和观察者可形成终态门禁，使迟到 Store/Combine 回调无法写回新页面。
     */
    @MainActor
    func releaseActiveAudience(
        leaveRoom: Bool,
        completion: LiveAudienceRoomTransition.Completion? = nil
    ) {
        if activeAudienceView != nil || activeLiveID != nil {
            if roomTransition.owns(audienceGeneration) {
                releasingAudienceView = activeAudienceView
                releasingAudienceGeneration = audienceGeneration
            }
            // KMP 释放中仍等 join 回执才能调用 releaseAudienceView。注销、替换或终态
            // 取消进房时，通知原观察者结算，实际清理仍由 transition 等待 SDK 回执。
            if roomTransition.isPending(audienceGeneration), let observer = audienceObserver {
                DispatchQueue.main.async {
                    observer.onJoinFailed(code: -20_004, message: "Live join cancelled")
                }
            }
            releasePictureInPicture(notify: true)
            audienceGeneration += 1
            liveEventSubscription = nil
            interactionSession.reset()
            activeAudienceView = nil
            activeLiveID = nil
            audienceObserver = nil
        }

        if leaveRoom {
            roomTransition.release(completion)
        }
    }

    @MainActor
    func resetAudienceAfterLogout() {
        releaseActiveAudience(leaveRoom: false)
        releasingAudienceView = nil
        releasingAudienceGeneration = nil
        activeAudiencePlayer = nil
        sharedPlayback?.stop()
        sharedPlayback = nil
        roomTransition.resetAfterLogout()
    }

    /// 将异步 SDK 回调切到 MainActor；调用方不应在闭包中执行阻塞任务。
    func onMain(_ block: @escaping @MainActor () -> Void) {
        LiveMainThread.run(block)
    }

    /**
     * 同步读取或创建 UIKit/AtomicX 对象。
     *
     * 仅用于协议要求同步返回值的方法，主线程外调用会短暂阻塞等待 MainActor，
     * 闭包必须保持轻量。
     */
    func onMainSync<T>(_ block: @escaping @MainActor () -> T) -> T {
        LiveMainThread.syncOnMainActor(block)
    }
}
