import { AtomicPlayer, AtomicLiveController, AtomicLiveView, AtomicLiveViewType, BarrageStore,
  Barrage, BarrageType, LikeStore, LikeListener, LiveAudienceStore, LiveAudienceListener,
  LiveListStore, LiveInfo, LiveUserInfo, LoginStore, LoginStatus,
  PlayerListener, PlayerPlaybackStatus, UserProfile, V2TIMManager, EngineBridge, SubscriptionToken } from '@tencentcloud/atomicxcore';
import { common } from '@kit.AbilityKit';
import { AtomicLiveControllerImpl } from '@tencentcloud/atomicxcore/src/main/ets/impl/view/live_view/AtomicLiveControllerImpl';
import { AtomicSeatLayout, AtomicViewListMode } from '@tencentcloud/atomicxcore/src/main/ets/impl/view/live_view/AtomicSeatLayout';

export interface LiveNativeEvent {
  type: string;
  generation?: number;
  state?: string;
  count?: number;
  disabled?: boolean;
  enabled?: boolean;
  code?: number;
  message?: string;
  messages?: LiveMessage[];
  audience?: LiveUser[];
  ready?: boolean;
  user?: LiveUser;
  joined?: boolean;
  timestampSeconds?: number;
}
export interface LiveUser { id: string; name: string; avatarUrl: string; }
export interface LiveMessage {
  sequence: number; timestampSeconds: number; senderId: string; senderName: string;
  senderAvatarUrl: string; content: string; businessId: string; data: string;
}
class LiveAccountObserver {}
export interface LivePictureInPictureOwner { restorePictureInPicture(): Promise<void>; }
interface LivePictureInPictureObserver { changed: (enabled: boolean) => void; closed: () => void; }
interface LivePlayerEngineEvent { type?: string; code?: number; message?: string; }

/** 串行执行原生 SDK 操作；commonMain 仍负责观看排队和超时。 */
export class GycLiveClient {
  private static queue: Promise<void> = Promise.resolve();
  private static owner: NativeLiveSession | null = null;
  private static preparedUser: string = '';
  private static preparedApp: number = 0;
  private static ownsLogin: boolean = false;
  private static listeners: Set<() => void> = new Set();
  private static accountRevision: number = 0;
  private static blocked: boolean = false;
  private static foreground: boolean = false;
  private static abilityForeground: Map<string, boolean> = new Map();
  private static ownedUser: string = '';
  private static ownedApp: number = 0;
  private static accountObserver: LiveAccountObserver = new LiveAccountObserver();
  private static stopAccountEvents: (() => void) | null = null;
  private static pipOwner: LivePictureInPictureOwner | null = null;
  private static pipEnabled: boolean = false;
  private static pipObservers: Set<LivePictureInPictureObserver> = new Set();

  /** 无 Context 保留单 Ability 合同；metadata 作用域仅区分 singleton Ability，不区分同类多实例。 */
  static setForeground(value: boolean, context?: common.Context): void {
    const key = GycLiveClient.abilityKey(context);
    if (key) GycLiveClient.abilityForeground.set(key, value);
    else GycLiveClient.foreground = value;
    GycLiveClient.changed();
  }
  static isForeground(context?: common.Context): boolean {
    const key = GycLiveClient.abilityKey(context);
    return key ? GycLiveClient.abilityForeground.get(key) ?? GycLiveClient.foreground : GycLiveClient.foreground;
  }
  private static abilityKey(context?: common.Context): string {
    const info = (context as common.UIAbilityContext | undefined)?.abilityInfo;
    return info?.bundleName && info.moduleName && info.name ? `${info.bundleName}/${info.moduleName}/${info.name}` : '';
  }

  static observePictureInPicture(onChanged: (enabled: boolean) => void, onClosed: () => void): () => void {
    const observer: LivePictureInPictureObserver = { changed: onChanged, closed: onClosed };
    GycLiveClient.pipObservers.add(observer);
    onChanged(GycLiveClient.pipEnabled);
    return () => { GycLiveClient.pipObservers.delete(observer); };
  }
  static claimPictureInPicture(owner: LivePictureInPictureOwner): boolean {
    if (GycLiveClient.pipOwner && GycLiveClient.pipOwner !== owner) return false;
    GycLiveClient.pipOwner = owner;
    return true;
  }
  static pictureInPictureChanged(owner: LivePictureInPictureOwner, enabled: boolean, closed: boolean = false): void {
    if (GycLiveClient.pipOwner !== owner) return;
    GycLiveClient.pipEnabled = enabled;
    GycLiveClient.pipObservers.forEach(observer => {
      try { observer.changed(enabled); if (closed) observer.closed(); } catch (_) {}
    });
  }
  static releasePictureInPicture(owner: LivePictureInPictureOwner): void {
    if (GycLiveClient.pipOwner !== owner) return;
    if (GycLiveClient.pipEnabled) GycLiveClient.pictureInPictureChanged(owner, false);
    GycLiveClient.pipOwner = null;
  }
  static async restorePictureInPicture(): Promise<void> {
    if (!GycLiveClient.pipOwner) throw new Error('Picture in picture is not ready to restore');
    await GycLiveClient.pipOwner.restorePictureInPicture();
  }

  static serial<T>(operation: () => Promise<T>): Promise<T> {
    const result = GycLiveClient.queue.then(operation);
    GycLiveClient.queue = result.then(() => {}, () => {});
    return result;
  }
  static currentUserId(): string { return V2TIMManager.getInstance().getLoginUser(); }
  static isReady(): boolean {
    return !GycLiveClient.blocked && GycLiveClient.preparedUser.length > 0 &&
      GycLiveClient.currentUserId() === GycLiveClient.preparedUser &&
      V2TIMManager.getInstance().getLoginStatus() === 1 &&
      LoginStore.shared().state.loginStatus === LoginStatus.LOGINED &&
      LoginStore.shared().sdkAppID === GycLiveClient.preparedApp;
  }
  static observeReady(listener: () => void): () => void {
    GycLiveClient.listeners.add(listener);
    return () => { GycLiveClient.listeners.delete(listener); };
  }
  private static changed(): void { GycLiveClient.listeners.forEach(listener => { try { listener(); } catch (_) {} }); }

  /** 宿主在同意隐私后传入服务端 UserSig；拒绝接管外部账号，不持久化凭据。 */
  static async login(sdkAppId: number, userId: string, userSig: string, context: common.Context,
    nickname: string = '', avatarUrl: string = ''): Promise<void> {
    if (!Number.isInteger(sdkAppId) || sdkAppId <= 0 || !userId.trim() || !userSig.trim()) throw new Error('Invalid live identity');
    const revision = ++GycLiveClient.accountRevision;
    await GycLiveClient.serial(async () => {
      if (revision !== GycLiveClient.accountRevision) throw new Error('Login superseded');
      if (GycLiveClient.blocked) {
        if (!GycLiveClient.currentUserId() && LoginStore.shared().state.loginStatus !== LoginStatus.LOGINED) GycLiveClient.blocked = false;
        else throw new Error('Previous leave failed; logout the owning SDK before login');
      }
      const actual = GycLiveClient.currentUserId();
      const app = LoginStore.shared().sdkAppID;
      const ownsActual = GycLiveClient.ownsLogin && actual === GycLiveClient.ownedUser && app === GycLiveClient.ownedApp;
      if (actual && (actual !== userId || app !== sdkAppId) && !ownsActual) throw new Error('Foreign IM identity or unknown SDKAppId; logout its owner first');
      // 与公共账号策略的 REUSE 一致：重复 prepare 不撤销正在观看的房间和 PiP。
      if (GycLiveClient.isReady() && GycLiveClient.preparedUser === userId && GycLiveClient.preparedApp === sdkAppId) {
        const profile = new UserProfile(userId, nickname || userId, avatarUrl);
        try { LoginStore.shared().setSelfInfo(profile).catch(() => {}); } catch (_) {}
        return;
      }
      GycLiveClient.preparedUser = '';
      GycLiveClient.changed();
      await GycLiveClient.owner?.close();
      if (revision !== GycLiveClient.accountRevision) throw new Error('Login superseded');
      // 观看和 PiP 清理期间其他 SDK 也可能换号；旧的 ownsActual 不能授权注销新的外部身份。
      if (GycLiveClient.currentUserId() !== actual || LoginStore.shared().sdkAppID !== app) {
        throw new Error('Foreign IM identity or unknown SDKAppId; logout its owner first');
      }
      if (ownsActual && (actual !== userId || app !== sdkAppId)) {
        await LoginStore.shared().logout();
        GycLiveClient.ownsLogin = false;
        GycLiveClient.ownedUser = ''; GycLiveClient.ownedApp = 0;
        if (revision !== GycLiveClient.accountRevision) throw new Error('Login superseded');
        if (GycLiveClient.currentUserId()) throw new Error('Foreign IM identity or unknown SDKAppId; logout its owner first');
      }
      const borrowed = actual.length > 0 && !ownsActual;
      if (!GycLiveClient.stopAccountEvents) {
        GycLiveClient.stopAccountEvents = LoginStore.shared().loginEventEmitter.subscribe(GycLiveClient.accountObserver, () => {
          ++GycLiveClient.accountRevision;
          GycLiveClient.preparedUser = '';
          GycLiveClient.changed();
          const session = GycLiveClient.owner;
          if (session) GycLiveClient.leave(session).catch(() => {});
        });
      }
      await LoginStore.shared().login(sdkAppId, userId, userSig, context);
      if (GycLiveClient.currentUserId() !== userId || LoginStore.shared().sdkAppID !== sdkAppId ||
        V2TIMManager.getInstance().getLoginStatus() !== 1 || LoginStore.shared().state.loginStatus !== LoginStatus.LOGINED) {
        throw new Error('SDK identity does not match');
      }
      GycLiveClient.ownsLogin = !borrowed;
      if (!borrowed) { GycLiveClient.ownedUser = userId; GycLiveClient.ownedApp = sdkAppId; }
      // 即使登录回执已失效，也记录本组件实际取得的身份，供后续 logout 安全清理。
      GycLiveClient.preparedUser = userId;
      GycLiveClient.preparedApp = sdkAppId;
      if (revision !== GycLiveClient.accountRevision) { GycLiveClient.preparedUser = ''; throw new Error('Login superseded'); }
      GycLiveClient.changed();
      const profile = new UserProfile(userId, nickname || userId, avatarUrl);
      try { LoginStore.shared().setSelfInfo(profile).catch(() => {}); } catch (_) {}
    });
  }

  static async logout(): Promise<void> {
    ++GycLiveClient.accountRevision;
    GycLiveClient.preparedUser = '';
    GycLiveClient.changed();
    await GycLiveClient.serial(async () => {
      await GycLiveClient.owner?.close();
      if (GycLiveClient.ownsLogin && GycLiveClient.currentUserId() === GycLiveClient.ownedUser && LoginStore.shared().sdkAppID === GycLiveClient.ownedApp) {
        await LoginStore.shared().logout();
        GycLiveClient.blocked = false;
      }
      GycLiveClient.ownsLogin = false;
      GycLiveClient.ownedUser = ''; GycLiveClient.ownedApp = 0;
      GycLiveClient.preparedApp = 0;
      GycLiveClient.stopAccountEvents?.(); GycLiveClient.stopAccountEvents = null;
    });
  }

  static async enter(session: NativeLiveSession): Promise<void> {
    await GycLiveClient.serial(async () => {
      if (!GycLiveClient.isReady()) throw new Error('Live identity is not ready');
      if (GycLiveClient.owner !== session) await GycLiveClient.owner?.close();
      if (session.closed) throw new Error('Session released');
      GycLiveClient.owner = session;
      // 公共会话先交付原始 join 终态，再通过 sdkLeave 结算清理；清理错误不能覆盖进房错误。
      await session.open();
    });
  }
  static leave(session: NativeLiveSession): Promise<void> {
    session.invalidate();
    return GycLiveClient.serial(async () => { await session.close(); });
  }
  static didClose(session: NativeLiveSession, succeeded: boolean): void {
    if (GycLiveClient.owner !== session) return;
    GycLiveClient.owner = null;
    if (!succeeded) { GycLiveClient.blocked = true; GycLiveClient.changed(); }
  }
}

class LiveDataListener implements DataChangeListener {
  private changed: () => void;
  private added: (index: number) => void;
  constructor(changed: () => void, added?: (index: number) => void) {
    this.changed = changed;
    this.added = added ?? (() => changed());
  }
  onDataReloaded(): void { this.changed(); }
  onDataAdded(index: number): void { this.added(index); }
  onDataAdd(index: number): void { this.added(index); }
  onDataMoved(_from: number, _to: number): void { this.changed(); }
  onDataMove(_from: number, _to: number): void { this.changed(); }
  onDataDeleted(_index: number): void { this.changed(); }
  onDataDelete(_index: number): void { this.changed(); }
  onDataChanged(_index: number): void { this.changed(); }
  onDataChange(_index: number): void { this.changed(); }
  onDatasetChange(_operations: DataOperation[]): void { this.changed(); }
}

// shortcut: AtomicX 5.3.6 does not expose a PiP output; use its mix-surface callbacks until a public binding is available.
class AudienceRenderController extends AtomicLiveControllerImpl {
  private fullscreenSurfaceId: string = '';
  private pipSurfaceId: string = '';
  private onMixedOutputLost: (() => void) | null = null;

  canUsePictureInPicture(): boolean {
    return this.fullscreenSurfaceId.length > 0 && this.getMode() === AtomicViewListMode.SEI_MIXED;
  }

  onMixStreamViewCreated(surfaceId: string): void {
    this.fullscreenSurfaceId = surfaceId;
    // The vendor renderer can recreate its TEXTURE on a change of canvas or seats.
    if (!this.pipSurfaceId) super.onMixStreamViewCreated(surfaceId);
  }

  onMixStreamViewDisposed(surfaceId: string): void {
    if (this.fullscreenSurfaceId === surfaceId) this.fullscreenSurfaceId = '';
    if (!this.pipSurfaceId) super.onMixStreamViewDisposed(surfaceId);
  }

  applyLayout(layout: AtomicSeatLayout): void {
    super.applyLayout(layout);
    if (this.getMode() !== AtomicViewListMode.SEI_MIXED) this.onMixedOutputLost?.();
  }

  startPictureInPicture(surfaceId: string, onMixedOutputLost: () => void): void {
    if (!surfaceId || !this.canUsePictureInPicture()) throw new Error('Picture in picture is not ready');
    this.pipSurfaceId = surfaceId;
    this.onMixedOutputLost = onMixedOutputLost;
    super.onMixStreamViewCreated(surfaceId);
  }

  stopPictureInPicture(surfaceId: string): void {
    if (!surfaceId || this.pipSurfaceId !== surfaceId) return;
    this.pipSurfaceId = '';
    this.onMixedOutputLost = null;
    super.onMixStreamViewDisposed(surfaceId);
    if (this.fullscreenSurfaceId) super.onMixStreamViewCreated(this.fullscreenSurfaceId);
  }
}

/** 一实例一房间一代次；不维护业务快照、消息去重或点赞节流。 */
export class NativeLiveSession {
  readonly liveId: string;
  readonly generation: number;
  readonly preview: boolean;
  private emit: (event: LiveNativeEvent) => void;
  readonly player: AtomicPlayer;
  readonly view: AtomicLiveView;
  readonly audienceRenderer: AudienceRenderController | null;
  closed: boolean = false;
  info: LiveInfo | null = null;
  private joined: boolean = false;
  private joinAttempted: boolean = false;
  private channelEnded: boolean = false;
  private closing: Promise<void> | null = null;
  private stopPresentation: () => Promise<void>;
  private timer: number = -1;
  private observing: boolean = false;
  private identity: string = GycLiveClient.currentUserId();
  private lastState: string = '';
  private userDisabled: boolean = false;
  private lastMessageDisabled: boolean = false;
  private barrage: BarrageStore | null = null;
  private audienceStore: LiveAudienceStore | null = null;
  private likeStore: LikeStore | null = null;
  private messageChanges: LiveDataListener = new LiveDataListener(() => this.messages(), index => this.messages(index));
  private barrageKeys: Set<string> = new Set();
  private barrageWindow: string[] = [];
  private barrageSize: number = 0;
  private audienceChanges: LiveDataListener = new LiveDataListener(() => this.audience());
  private likeListener: LikeListener = new LikeListener();
  private audienceListener: LiveAudienceListener = new LiveAudienceListener();
  private playerListener: PlayerListener = new PlayerListener();
  private playerEventToken: SubscriptionToken | null = null;

  constructor(liveId: string, generation: number, preview: boolean, emit: (event: LiveNativeEvent) => void,
    stopPresentation: () => Promise<void> = async () => {}) {
    this.liveId = liveId;
    this.generation = generation;
    this.preview = preview;
    this.emit = emit;
    this.stopPresentation = stopPresentation;
    this.player = new AtomicPlayer();
    this.audienceRenderer = preview ? null : new AudienceRenderController(AtomicLiveViewType.playView);
    this.view = new AtomicLiveView(this.audienceRenderer ?? AtomicLiveController.create(AtomicLiveViewType.playView));
    this.player.setView(this.view);
    this.player.setVolume(preview ? 0 : 100);
    this.playerListener.playerError = (code, message) => this.event({
      type: preview ? 'previewState' : 'playbackError', state: 'FAILED', code: code, message: message });
    this.playerListener.liveEnded = () => this.onChannelEnded('ended');
    this.playerListener.kickedOut = (_reason, message) => this.onChannelEnded('kickedOut', message);
    this.likeListener.onReceiveLikesMessage = (id, count) => { if (id === liveId) this.event({ type: 'likes', count: count }); };
    this.audienceListener.onOwnerJoined = (user) => this.memberChanged(user, true);
    this.audienceListener.onOwnerLeft = (user) => this.memberChanged(user, false);
    this.audienceListener.onAdminJoined = (user) => this.memberChanged(user, true);
    this.audienceListener.onAdminLeft = (user) => this.memberChanged(user, false);
    this.audienceListener.onAudienceJoined = (user) => this.memberChanged(user, true);
    this.audienceListener.onAudienceLeft = (user) => this.memberChanged(user, false);
    this.audienceListener.onAudienceMessageDisabled = (user, disabled) => {
      if (user.userID === this.identity) {
        this.userDisabled = disabled;
        this.stateChanged();
      }
    };
  }

  private onChannelEnded(type: string, message: string = ''): void {
    if (!this.valid() || this.channelEnded) return;
    this.channelEnded = true;
    this.event({ type: this.preview ? 'previewState' : type, state: 'FAILED', message: message });
  }

  private onPlayerEngineEvent(liveId: string, payload: string): void {
    if (liveId !== this.liveId || !this.valid()) return;
    let event: LivePlayerEngineEvent;
    try { event = JSON.parse(payload) as LivePlayerEngineEvent; } catch (_) { return; }
    if (!event || typeof event !== 'object') return;
    const message = typeof event.message === 'string' ? event.message : '';
    if (event.type === 'onLiveEnded') this.onChannelEnded('ended');
    else if (event.type === 'onKickedOut') this.onChannelEnded('kickedOut', message);
    else if (event.type === 'onPlayerError') this.event({ type: 'playbackError', state: 'FAILED',
      code: typeof event.code === 'number' ? event.code : -1, message: message });
  }

  private removePlayerEvents(): void {
    const token = this.playerEventToken;
    this.playerEventToken = null;
    if (token) EngineBridge.unsubscribe(token);
    if (this.preview) this.player.removeListener(this.playerListener);
  }

  async open(): Promise<void> {
    if (this.preview) {
      this.player.addListener(this.playerListener);
    } else {
      // AtomicX 5.3.6 的 PlayerListener 会丢弃引擎房间 ID；正式观看按原始 ID 过滤事件。
      this.playerEventToken = EngineBridge.subscribe('AtomicPlayer.event', (liveId, payload) => this.onPlayerEngineEvent(liveId, payload));
      this.joinAttempted = true;
      await this.player.joinChannel(this.liveId);
      this.joined = true;
      this.info = await LiveListStore.shared().fetchLiveInfo(this.liveId);
    }
    if (this.closed) { await this.close(); throw new Error('Session released'); }
    if (this.channelEnded) throw new Error('Live channel ended while joining');
    // preview 保持只拉流、不加入完整直播间的既有合同。
    this.player.startPlay(`livekit://liveid=${this.liveId}`);
    // 完整观看等 common 确认 joined 后由 sdkObserve 启用，避免初始状态被提前丢弃。
    this.timer = setInterval(() => this.stateChanged(), 250);
  }

  observe(): void {
    if (this.closed || !this.joined) return;
    if (!this.observing) {
      this.observing = true;
      this.barrage = BarrageStore.create(this.liveId);
      this.audienceStore = LiveAudienceStore.create(this.liveId);
      this.likeStore = LikeStore.create(this.liveId);
      this.barrage.barrageState.messageList.registerDataChangeListener(this.messageChanges);
      this.audienceStore.liveAudienceState.audienceList.registerDataChangeListener(this.audienceChanges);
      this.audienceStore.addLiveAudienceListener(this.audienceListener);
      this.likeStore.addLikeListener(this.likeListener);
    }
    this.messages(); this.audience(); this.stateChanged();
    this.audienceStore?.fetchAudienceList().then(() => this.audience()).catch(() => {});
  }
  async sendBarrage(message: string): Promise<void> {
    if (!this.valid() || !this.barrage || !message.trim()) throw new Error('Not ready');
    await this.barrage.sendTextMessage(message, new Map<string, string>());
    if (!this.valid()) throw new Error('Session released');
  }
  async sendLike(count: number): Promise<void> {
    if (!this.valid() || !this.likeStore || !Number.isInteger(count) || count <= 0) throw new Error('Not ready');
    await this.likeStore.sendLike(count);
    // SDK 成功的离房尾批仍须按提交时的账号/房间上报；公共 batcher 不再重试已释放实例。
  }
  async checkFollowed(userId: string): Promise<boolean> {
    this.requireFollowTarget(userId);
    const results = await V2TIMManager.getFriendshipManager().checkFollowType([userId]);
    const item = results.find(value => value.userID === userId);
    if (!item || item.resultCode !== 0) throw new Error(item?.resultInfo || 'Follow state unavailable');
    // IM 9.1 的 followType enum 未公开导出：1 为已关注，3 为互关。
    return item.followType === 1 || item.followType === 3;
  }
  async updateFollow(userId: string, followed: boolean): Promise<void> {
    this.requireFollowTarget(userId);
    const manager = V2TIMManager.getFriendshipManager();
    const results = followed ? await manager.followUser([userId]) : await manager.unfollowUser([userId]);
    const item = results.find(value => value.userID === userId);
    if (!item || item.resultCode !== 0) throw new Error(item?.resultInfo || 'Follow update failed');
  }
  async fetchFans(userId: string): Promise<number> {
    this.requireFollowTarget(userId);
    const results = await V2TIMManager.getFriendshipManager().getUserFollowInfo([userId]);
    const item = results.find(value => value.userID === userId);
    if (!item || item.resultCode !== 0 || !Number.isSafeInteger(item.followersCount) || item.followersCount < 0) {
      throw new Error(item?.resultInfo || 'Fans count unavailable');
    }
    return item.followersCount;
  }
  private requireFollowTarget(userId: string): void {
    if (!this.valid() || !this.joined || !userId || userId !== this.info?.liveOwner.userID) throw new Error('Invalid follow target');
  }
  private valid(): boolean { return !this.closed && GycLiveClient.isReady() && this.identity === GycLiveClient.currentUserId(); }
  private memberChanged(user: LiveUserInfo, joined: boolean): void {
    this.event({ type: 'memberChanged', user: { id: user.userID, name: user.userName, avatarUrl: user.avatarURL },
      joined: joined, timestampSeconds: Date.now() / 1000 });
  }
  private event(event: LiveNativeEvent): void {
    if (this.valid()) { event.generation = this.generation; this.emit(event); }
  }
  private messages(addedIndex: number = -1): void {
    if (!this.valid() || !this.barrage) return;
    const source = this.barrage.barrageState.messageList;
    const size = source.totalCount();
    // 只有 SDK 明确报单条尾部追加且长度吻合才读取该项；重载、移动、删除或批量修改重新扫描窗口。
    if (addedIndex === this.barrageSize && size === addedIndex + 1) {
      const item = source.getData(addedIndex);
      if (item) {
        const content = item.messageType === BarrageType.TEXT ? item.textContent : '';
        const key = this.barrageKey(item, content);
        const duplicate = this.barrageKeys.has(key);
        this.barrageSize = size;
        this.barrageWindow.push(key);
        if (this.barrageWindow.length > 200) {
          const expired = this.barrageWindow.shift();
          if (expired !== undefined && !this.barrageWindow.includes(expired)) this.barrageKeys.delete(expired);
        }
        this.barrageKeys.add(key);
        if (!duplicate) this.event({ type: 'messages', messages: [this.liveMessage(item, content)] });
        return;
      }
    }
    const keys: Set<string> = new Set();
    const window: string[] = [];
    const delta: LiveMessage[] = [];
    for (const item of source.getAllData().slice(-200)) {
      const content = item.messageType === BarrageType.TEXT ? item.textContent : '';
      const key = this.barrageKey(item, content);
      if (!this.barrageKeys.has(key) && !keys.has(key)) delta.push(this.liveMessage(item, content));
      keys.add(key);
      window.push(key);
    }
    // 与 SDK 当前列表同寿命；UI 淘汰及成员消息不影响源列表去重，重连新身份仍可进入。
    this.barrageSize = size;
    this.barrageWindow = window;
    this.barrageKeys = keys;
    if (delta.length > 0) this.event({ type: 'messages', messages: delta });
  }
  private barrageKey(item: Barrage, content: string): string {
    return JSON.stringify([item.sender.userID, item.sequence, item.timestampInSecond, content, item.businessID, item.data]);
  }
  private liveMessage(item: Barrage, content: string): LiveMessage {
    return { sequence: item.sequence, timestampSeconds: item.timestampInSecond,
      senderId: item.sender.userID, senderName: item.sender.userName, senderAvatarUrl: item.sender.avatarURL,
      content: content, businessId: item.businessID, data: item.data };
  }
  private audience(): void {
    if (!this.valid() || !this.audienceStore) return;
    this.event({ type: 'audience', count: this.audienceStore.liveAudienceState.audienceCount,
      audience: this.audienceStore.liveAudienceState.audienceList.getAllData().map((user: LiveUserInfo): LiveUser => {
        return { id: user.userID, name: user.userName, avatarUrl: user.avatarURL };
      }) });
  }
  private stateChanged(): void {
    if (this.closed) return;
    if (!this.valid()) { this.emit({ type: 'visibility', ready: false }); return; }
    if (this.preview) {
      const state = this.player.getState().playbackStatus;
      const name = state === PlayerPlaybackStatus.PLAYING ? 'PLAYING' : 'LOADING';
      if (name !== this.lastState) { this.lastState = name; this.event({ type: 'previewState', state: name }); }
    } else if (this.audienceStore && this.barrage) {
      const disabled = this.userDisabled || this.barrage.barrageState.isMessageDisable ||
        this.audienceStore.liveAudienceState.messageBannedUserList.getAllData().some((user: LiveUserInfo) => user.userID === this.identity);
      const key = `${this.audienceStore.liveAudienceState.audienceCount}:${disabled}`;
      if (key !== this.lastState) {
        this.lastState = key; this.audience();
      }
      // 首次未禁言及人数变化只是快照，不能冒充一次解除禁言通知。
      if (disabled !== this.lastMessageDisabled) {
        this.lastMessageDisabled = disabled;
        this.event({ type: 'messageDisabled', disabled: disabled });
      }
    }
  }
  invalidate(): void { this.closed = true; }
  close(): Promise<void> {
    if (this.closing) return this.closing;
    this.closed = true;
    this.closing = this.cleanup();
    return this.closing;
  }
  private async cleanup(): Promise<void> {
    if (this.timer >= 0) { clearInterval(this.timer); this.timer = -1; }
    let cleanupFailed = false;
    // PiP 必须在共享房间退出前收尾，包括账号 logout 触发的直接会话释放。
    try { await this.stopPresentation(); } catch (_) { cleanupFailed = true; }
    const cleanup: Array<() => void> = [
      () => this.removePlayerEvents(), () => this.player.stopPlay(),
      () => this.barrage?.barrageState.messageList.unregisterDataChangeListener(this.messageChanges),
      () => this.audienceStore?.liveAudienceState.audienceList.unregisterDataChangeListener(this.audienceChanges),
      () => this.audienceStore?.removeLiveAudienceListener(this.audienceListener),
      () => this.likeStore?.removeLikeListener(this.likeListener)
    ];
    cleanup.forEach(action => { try { action(); } catch (_) { cleanupFailed = true; } });
    try {
      // 公开 API 调用返回即完成本地退出流程，SDK 自行处理频道及其 Store。
      if (this.joinAttempted) this.player.leaveChannel();
      if (cleanupFailed) throw new Error('SDK cleanup failed');
      GycLiveClient.didClose(this, true);
    } catch (error) { GycLiveClient.didClose(this, false); throw error as Error; }
    finally { this.joined = false; }
  }
}
