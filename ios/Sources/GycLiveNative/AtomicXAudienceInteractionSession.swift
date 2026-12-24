import AtomicXCore
import Combine
import Foundation

/**
 * 持有单场直播的弹幕、点赞和观众列表 Store。
 *
 * `bind` 与 `reset` 定义完整会话边界；所有 Combine 回调都校验 liveID 与绑定代次，
 * 防止上一场直播的迟到事件污染新的 shared 页面状态。
 */
final class AtomicXAudienceInteractionSession {
    private struct BarrageIdentity: Hashable {
        let sequence: Int
        let timestampSeconds: Double
        let senderID: String
        let content: String
    }

    /// 同房重连仍撤销旧回调的绑定代次。
    private var generation = 0
    /// 当前互动会话绑定的直播 ID；nil 表示尚未进房或已经离房。
    private var activeLiveID: String?
    /// 把 SDK 互动事件转换给 live-sdk 的当前观察者。
    private var observer: GycAudiencePlayerObserver?
    /// 当前直播间的弹幕命令与状态 Store。
    private var barrageStore: BarrageStore?
    /// 当前直播间的点赞命令与事件 Store。
    private var likeStore: LikeStore?
    /// 当前直播间的观众列表 Store。
    private var audienceStore: LiveAudienceStore?
    /// 当前会话的全部 Combine 订阅；reset 时统一取消。
    private var cancellables = Set<AnyCancellable>()
    /// 最近一次观众列表快照。
    private var audienceUsers: [LiveUserInfo] = []
    /// SDK 报告的观众总数，可能大于分页列表长度。
    private var audienceCount: UInt = 0
    /// nil 保持旧协议；显式偏好跨 reset/bind 保留，允许宿主在进房前关闭名单。
    private var audienceListSubscribed: Bool?
    private var audienceListCancellable: AnyCancellable?
    private var audienceListRequestGeneration = 0
    private var audienceListFetchSerial = 0
    private var audienceListFetchInFlight = false
    private var audienceListFetchPending = false
    /// SDK 发布的是累计列表；只把本次新增项跨 K/N Bridge 发送给 shared。
    private var barrageOrder: [BarrageIdentity] = []
    private var deliveredBarrageIdentities = Set<BarrageIdentity>()

    /// 进房成功后创建当前直播的互动 Store，并开始向观察者转发事件。
    @MainActor
    func bind(liveID: String, observer: GycAudiencePlayerObserver) {
        reset()
        let generation = self.generation
        activeLiveID = liveID
        self.observer = observer

        let barrageStore = BarrageStore.create(liveID: liveID)
        let likeStore = LikeStore.create(liveID: liveID)
        self.barrageStore = barrageStore
        self.likeStore = likeStore

        barrageStore.state.subscribe(
            StatePublisherSelector(keyPath: \BarrageState.messageList)
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] messages in
            guard let self, self.activeLiveID == liveID, self.generation == generation else { return }
            let additions = self.newComments(messages)
            for barrage in additions {
                guard self.activeLiveID == liveID, self.generation == generation else { return }
                self.observer?.onBarrageReceived(
                    sequence: Int64(barrage.sequence),
                    timestampSeconds: barrage.timestampInSecond,
                    senderId: barrage.sender.userID,
                    senderName: barrage.sender.userName,
                    senderAvatarUrl: barrage.sender.avatarURL,
                    content: barrage.textContent
                )
            }
        }
        .store(in: &cancellables)

        // AtomicX 5.4.1 冷启动只订阅状态可能收不到首批评论。用本地提示激活弹幕模块，
        // 不发送群消息或修改禁言状态；自定义空内容不会通过上面的文字过滤。
        var marker = Barrage()
        marker.liveID = liveID
        marker.messageType = .custom
        marker.businessID = "gycrosskit.local.barrage.init"
        marker.textContent = ""
        barrageStore.appendLocalTip(message: marker)

        likeStore.likeEventPublisher
            .receive(on: RunLoop.main)
            .sink { [weak self] event in
                guard let self, self.activeLiveID == liveID, self.generation == generation else { return }
                if case .onReceiveLikesMessage(let eventLiveID, let count, _) = event,
                   eventLiveID == liveID {
                    self.observer?.onLikesReceived(count: Int32(clamping: count))
                }
            }
            .store(in: &cancellables)

        let audienceStore = LiveAudienceStore.create(liveID: liveID)
        self.audienceStore = audienceStore
        subscribeLegacyAudienceList()
        audienceStore.state.subscribe(
            StatePublisherSelector(keyPath: \AtomicXCore.LiveAudienceState.audienceCount)
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] count in
            guard let self, self.activeLiveID == liveID, self.generation == generation else { return }
            self.audienceCount = count
            if self.audienceListSubscribed == nil {
                self.notifyAudienceChanged()
            } else {
                self.notifyAudienceCountChanged()
            }
        }
        .store(in: &cancellables)
        audienceStore.liveAudienceEventPublisher
            .receive(on: RunLoop.main)
            .sink { [weak self] event in
                guard let self, self.activeLiveID == liveID, self.generation == generation else { return }
                switch event {
                case .onOwnerJoined(let user),
                     .onAdminJoined(let user),
                     .onAudienceJoined(let user):
                    self.notifyMemberChanged(user: user, joined: true)
                case .onOwnerLeft(let user),
                     .onAdminLeft(let user),
                     .onAudienceLeft(let user):
                    self.notifyMemberChanged(user: user, joined: false)
                case .onAudienceMessageDisabled(let audience, let isDisable):
                    self.observer?.onAudienceMessageDisabled(
                        userId: audience.userID,
                        disabled: isDisable
                    )
                @unknown default:
                    break
                }
            }
            .store(in: &cancellables)
        // 首读无人数时初始化一次 Store。名单关闭时不交付结果，随后打开仍发起独立查询。
        if audienceListSubscribed != false || audienceStore.state.value.audienceCount == 0 {
            requestAudienceList()
        }

        observer.onInteractionReady()
    }

    /// 通过当前 BarrageStore 发送原始文本；表情 Token 编码由 shared 完成。
    @MainActor
    func sendBarrage(message: String, callback: GycLiveOperationCallback) {
        guard let barrageStore else {
            callback.onFailure(code: -1, message: "直播互动尚未准备完成")
            return
        }
        barrageStore.sendTextMessage(text: message, extensionInfo: nil) { result in
            LiveMainThread.run {
                switch result {
                case .success:
                    callback.onSuccess()
                case .failure(let error):
                    callback.onFailure(
                        code: Int32(clamping: error.code),
                        message: error.message
                    )
                }
            }
        }
    }

    /// 通过当前 LikeStore 发送由 common 合并后的点赞计数。
    @MainActor
    func sendLike(count: Int32, callback: GycLiveOperationCallback) {
        guard count > 0, let likeStore else {
            callback.onFailure(code: -1, message: "直播互动尚未准备完成")
            return
        }
        likeStore.sendLike(count: UInt(count)) { result in
            LiveMainThread.run {
                switch result {
                case .success:
                    callback.onSuccess()
                case .failure(let error):
                    callback.onFailure(
                        code: Int32(clamping: error.code),
                        message: error.message
                    )
                }
            }
        }
    }

    /// true 仅为本次打开查询一次；关闭使在途结果失效，人数和成员事件仍继续。
    @MainActor
    func setAudienceListSubscribed(_ subscribed: Bool) {
        guard audienceListSubscribed != subscribed else { return }
        audienceListSubscribed = subscribed
        audienceListCancellable = nil
        audienceListRequestGeneration += 1
        audienceListFetchPending = false
        if !subscribed { audienceUsers = [] }
        notifyAudienceCountChanged()
        if audienceListSubscribed == true { requestAudienceList() }
    }

    @MainActor
    func resetAudienceListSubscription() {
        guard audienceListSubscribed != nil else { return }
        audienceListSubscribed = nil
        audienceListRequestGeneration += 1
        audienceListFetchPending = false
        subscribeLegacyAudienceList()
        refreshAudience()
    }

    /// 旧协议保持显式刷新；按需模式由打开触发，避免同次打开又重复刷新。
    @MainActor
    func refreshAudience() {
        guard audienceListSubscribed == nil else { return }
        requestAudienceList()
    }

    @MainActor
    private func requestAudienceList() {
        guard audienceStore != nil else { return }
        audienceListRequestGeneration += 1
        audienceListFetchPending = true
        startAudienceListFetch()
    }

    @MainActor
    private func subscribeLegacyAudienceList() {
        guard audienceListSubscribed == nil, audienceListCancellable == nil,
              let audienceStore, let liveID = activeLiveID else { return }
        let generation = self.generation
        audienceListCancellable = audienceStore.state.subscribe(
            StatePublisherSelector(keyPath: \AtomicXCore.LiveAudienceState.audienceList)
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] users in
            guard let self, self.activeLiveID == liveID, self.generation == generation,
                  self.audienceListSubscribed == nil else { return }
            self.audienceUsers = users
            self.notifyAudienceChanged()
        }
    }

    @MainActor
    private func startAudienceListFetch() {
        guard !audienceListFetchInFlight, audienceListFetchPending,
              let store = audienceStore, let liveID = activeLiveID else { return }
        audienceListFetchPending = false
        audienceListFetchInFlight = true
        audienceListFetchSerial += 1
        let serial = audienceListFetchSerial
        let generation = self.generation
        let request = audienceListRequestGeneration
        // SDK 回执只有 Void，旧请求回写共享 Store 后才能启动下一次查询。
        store.fetchAudienceList { [weak self, weak store] result in
            LiveMainThread.run {
                guard let self, self.audienceListFetchInFlight,
                      self.audienceListFetchSerial == serial else { return }
                self.audienceListFetchInFlight = false
                if self.generation == generation, self.activeLiveID == liveID,
                   self.audienceStore === store, self.audienceListSubscribed == true,
                   self.audienceListRequestGeneration == request,
                   case .success = result, let store {
                    self.audienceUsers = store.state.value.audienceList
                    self.notifyAudienceChanged()
                }
                self.startAudienceListFetch()
            }
        }
    }

    /// 取消订阅并清空全部 Store、快照和观察者，形成不可接收旧回调的终态。
    @MainActor
    func reset() {
        generation += 1
        activeLiveID = nil
        audienceListRequestGeneration += 1
        audienceListFetchPending = false
        audienceListCancellable = nil
        // 在途 SDK 查询不可取消；跨绑定也等其回执，避免旧结果覆盖新查询的共享状态。
        cancellables.removeAll()
        barrageStore = nil
        likeStore = nil
        audienceStore = nil
        audienceUsers = []
        audienceCount = 0
        barrageOrder.removeAll()
        deliveredBarrageIdentities.removeAll()
        observer = nil
    }

    /// SDK 没有给出变更位置。先校验已有前缀，只对新增项做集合写入；重排或缩短时重新核对。
    private func newComments(_ messages: [Barrage]) -> [Barrage] {
        var matched = 0
        var additions: [Barrage] = []
        for message in messages where message.messageType == .text && !message.textContent.isEmpty {
            let id = Self.barrageIdentity(message)
            if matched < barrageOrder.count {
                if barrageOrder[matched] != id { break }
            } else {
                barrageOrder.append(id)
                if deliveredBarrageIdentities.insert(id).inserted { additions.append(message) }
            }
            matched += 1
        }
        if matched == barrageOrder.count { return additions }

        var current = Set<BarrageIdentity>()
        // 列表大幅缩短时释放长直播的峰值容量，普通重排仍复用缓冲区。
        barrageOrder.removeAll(keepingCapacity: messages.count >= barrageOrder.capacity / 2)
        for message in messages where message.messageType == .text && !message.textContent.isEmpty {
            let id = Self.barrageIdentity(message)
            barrageOrder.append(id)
            if current.insert(id).inserted && !deliveredBarrageIdentities.contains(id) {
                additions.append(message)
            }
        }
        deliveredBarrageIdentities = current
        return additions
    }

    private static func barrageIdentity(_ barrage: Barrage) -> BarrageIdentity {
        BarrageIdentity(
            sequence: barrage.sequence,
            timestampSeconds: barrage.timestampInSecond,
            senderID: barrage.sender.userID,
            content: barrage.textContent
        )
    }

    /// 合并 SDK 人数与已加载列表长度，避免分页刷新造成展示人数短暂倒退。
    @MainActor
    private func notifyAudienceChanged() {
        guard audienceListSubscribed != false else { return }
        observer?.onAudienceChanged(
            userIds: audienceUsers.map(\.userID),
            userNames: audienceUsers.map(\.userName),
            userAvatarUrls: audienceUsers.map(\.avatarURL),
            count: Int32(clamping: max(audienceCount, UInt(audienceUsers.count)))
        )
    }

    /// 名单缓存可能已停止刷新，独立人数只采用 SDK 标量。
    @MainActor
    private func notifyAudienceCountChanged() {
        (observer as? GycAudienceCountObserver)?.onAudienceCountChanged(
            count: Int32(clamping: audienceCount)
        )
    }

    /// 成员事件只转换用户快照和时间；业务文案及弹幕语义由 shared 维护。
    @MainActor
    private func notifyMemberChanged(user: LiveUserInfo, joined: Bool) {
        observer?.onMemberChanged(
            joined: joined,
            userId: user.userID,
            userName: user.userName,
            userAvatarUrl: user.avatarURL,
            timestampSeconds: Date().timeIntervalSince1970
        )
    }
}
