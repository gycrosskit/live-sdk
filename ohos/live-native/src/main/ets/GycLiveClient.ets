import { AtomicPlayer, AtomicLiveController, AtomicLiveView, AtomicLiveViewType, BarrageStore,
  Barrage, BarrageType, LikeStore, LikeListener, LiveAudienceStore, LiveAudienceListener,
  LiveListStore, LiveListListener, LiveInfo, LiveUserInfo, LoginStore, LoginStatus,
  PlayerListener, PlayerPlaybackStatus, UserProfile, V2TIMManager, EngineBridge, SubscriptionToken, ErrorInfo } from '@tencentcloud/atomicxcore';
import { common } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { AtomicLiveControllerImpl } from '@tencentcloud/atomicxcore/src/main/ets/impl/view/live_view/AtomicLiveControllerImpl';
import { AtomicSeatLayout, AtomicViewListMode } from '@tencentcloud/atomicxcore/src/main/ets/impl/view/live_view/AtomicSeatLayout';

import { TrtcAudience } from './TrtcAudience';

export enum LivePlaybackMode {
  AUTO = 'AUTO',
  TRTC = 'TRTC',
  ATOMIC_PLAYER = 'ATOMIC_PLAYER'
}

export interface LiveNativeEvent {
  type: string;
  generation?: number;
  diagnosticKind?: string;
  diagnosticState?: string;
  diagnosticSource?: string;
  instanceId?: string;
  diagnosticGeneration?: number;
  operationId?: string;
  state?: string;
  count?: number;
  disabled?: boolean;
  enabled?: boolean;
  code?: number;
  message?: string;
  messages?: LiveMessage[];
  audience?: LiveUser[];
  audienceRequestId?: number;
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
interface LivePlayerStatistics { videoFps?: number; }
interface LivePlayerStateEvent { property?: string; playbackStatus?: number; statistics?: LivePlayerStatistics; }
interface LivePlayerEngineEvent { type?: string; code?: number; message?: string; }

/** 串行执行原生 SDK 操作；commonMain 仍负责观看排队和超时。 */
export class GycLiveClient {
  private static queue: Promise<void> = Promise.resolve();
  private static audienceFetchRunning: boolean = false;
  private static pendingAudienceFetch: (() => Promise<void>) | null = null;
  private static owner: NativeLiveSession | null = null;
  private static preparedUser: string = '';
  private static preparedSig: string = '';
  private static preparedApp: number = 0;
  private static ownsLogin: boolean = false;
  private static listeners: Set<() => void> = new Set();
  private static accountRevision: number = 0;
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
  /** SDK 只返回 void 并更新共享名单；仅保留一个在途查询和最新待查请求，不占进退房队列。 */
  static scheduleAudienceFetch(operation: () => Promise<void>): void {
    GycLiveClient.pendingAudienceFetch = operation;
    if (GycLiveClient.audienceFetchRunning) return;
    GycLiveClient.audienceFetchRunning = true;
    GycLiveClient.drainAudienceFetches().catch(() => {});
  }
  private static async drainAudienceFetches(): Promise<void> {
    try {
      while (GycLiveClient.pendingAudienceFetch) {
        const operation = GycLiveClient.pendingAudienceFetch;
        GycLiveClient.pendingAudienceFetch = null;
        try { await operation(); } catch (_) {}
      }
    } finally { GycLiveClient.audienceFetchRunning = false; }
  }
  static currentUserId(): string { return V2TIMManager.getInstance().getLoginUser(); }
  private static clearPreparedIdentity(): void {
    GycLiveClient.preparedUser = '';
    GycLiveClient.preparedSig = '';
    GycLiveClient.preparedApp = 0;
  }
  static isReady(): boolean {
    return GycLiveClient.preparedUser.length > 0 &&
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
      const actual = GycLiveClient.currentUserId();
      const app = LoginStore.shared().sdkAppID;
      const ownsActual = GycLiveClient.ownsLogin && actual === GycLiveClient.ownedUser && app === GycLiveClient.ownedApp;
      if (actual && (actual !== userId || app !== sdkAppId) && !ownsActual) throw new Error('Foreign IM identity or unknown SDKAppId; logout its owner first');
      // 与公共账号策略的 REUSE 一致：重复 prepare 不撤销正在观看的房间和 PiP。
      if (GycLiveClient.isReady() && GycLiveClient.preparedUser === userId && GycLiveClient.preparedApp === sdkAppId) {
        GycLiveClient.preparedSig = userSig;
        const profile = new UserProfile(userId, nickname || userId, avatarUrl);
        try { LoginStore.shared().setSelfInfo(profile).catch(() => {}); } catch (_) {}
        return;
      }
      GycLiveClient.clearPreparedIdentity();
      GycLiveClient.changed();
      await GycLiveClient.owner?.close();
      TrtcAudience.checkAvailable();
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
          GycLiveClient.clearPreparedIdentity();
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
      GycLiveClient.preparedSig = userSig;
      GycLiveClient.preparedApp = sdkAppId;
      if (revision !== GycLiveClient.accountRevision) { GycLiveClient.clearPreparedIdentity(); throw new Error('Login superseded'); }
      GycLiveClient.changed();
      const profile = new UserProfile(userId, nickname || userId, avatarUrl);
      try { LoginStore.shared().setSelfInfo(profile).catch(() => {}); } catch (_) {}
    });
  }

  static async logout(): Promise<void> {
    ++GycLiveClient.accountRevision;
    GycLiveClient.clearPreparedIdentity();
    GycLiveClient.changed();
    await GycLiveClient.serial(async () => {
      await GycLiveClient.owner?.close();
      TrtcAudience.checkAvailable();
      if (GycLiveClient.ownsLogin && GycLiveClient.currentUserId() === GycLiveClient.ownedUser && LoginStore.shared().sdkAppID === GycLiveClient.ownedApp) {
        await LoginStore.shared().logout();
      }
      GycLiveClient.ownsLogin = false;
      GycLiveClient.ownedUser = ''; GycLiveClient.ownedApp = 0;
      GycLiveClient.stopAccountEvents?.(); GycLiveClient.stopAccountEvents = null;
    });
  }

  static async enter(session: NativeLiveSession): Promise<void> {
    await GycLiveClient.serial(async () => {
      if (!GycLiveClient.isReady()) throw new Error('Live identity is not ready');
      if (GycLiveClient.owner !== session) {
        // 旧会话仍向退出调用方报告失败，队列只等待清理结算，不把旧错误带给新房间。
        try { await GycLiveClient.owner?.close(); } catch (_) {}
      }
      if (!GycLiveClient.isReady()) throw new Error('Live identity is not ready');
      if (session.closed) throw new Error('Session released');
      TrtcAudience.checkAvailable();
      GycLiveClient.owner = session;
      // 公共会话先交付原始 join 终态，再通过 sdkLeave 结算清理；清理错误不能覆盖进房错误。
      await session.open(GycLiveClient.preparedApp, GycLiveClient.preparedSig);
    });
  }
  static leave(session: NativeLiveSession): Promise<void> {
    session.invalidate();
    return GycLiveClient.serial(async () => { await session.close(); });
  }
  static didClose(session: NativeLiveSession): void {
    if (GycLiveClient.owner === session) GycLiveClient.owner = null;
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

// shortcut: AtomicX 5.3.6 未公开 PiP 输出，使用混流回调绑定；升级至公开接口时替换并复验。
class AudienceRenderController extends AtomicLiveControllerImpl {
  private retired: boolean = false;
  private fullscreenSurfaceId: string = '';
  private pipSurfaceId: string = '';
  private onMixedOutputLost: (() => void) | null = null;

  private readonly outputBound: () => void;
  constructor(type: AtomicLiveViewType, outputBound: () => void) {
    super(type);
    this.outputBound = outputBound;
  }

  private bindOutput(surfaceId: string): void {
    super.onMixStreamViewCreated(surfaceId);
    if (surfaceId) this.outputBound();
  }

  retire(): void {
    this.retired = true;
    this.onMixedOutputLost = null;
  }

  canUsePictureInPicture(): boolean {
    return !this.retired && this.fullscreenSurfaceId.length > 0 && this.getMode() === AtomicViewListMode.SEI_MIXED;
  }

  onMixStreamViewCreated(surfaceId: string): void {
    if (this.retired) return;
    this.fullscreenSurfaceId = surfaceId;
    // 厂商节点可能因画布或席位变化重建 TEXTURE，PiP 期间不能抢回混流输出。
    if (!this.pipSurfaceId) this.bindOutput(surfaceId);
  }

  onMixStreamViewDisposed(surfaceId: string): void {
    if (this.retired) return;
    if (this.fullscreenSurfaceId === surfaceId) this.fullscreenSurfaceId = '';
    if (!this.pipSurfaceId) super.onMixStreamViewDisposed(surfaceId);
  }

  applyLayout(layout: AtomicSeatLayout): void {
    if (this.retired) return;
    super.applyLayout(layout);
    if (this.getMode() !== AtomicViewListMode.SEI_MIXED) this.onMixedOutputLost?.();
  }

  startPictureInPicture(surfaceId: string, onMixedOutputLost: () => void): void {
    if (!surfaceId || !this.canUsePictureInPicture()) throw new Error('Picture in picture is not ready');
    this.pipSurfaceId = surfaceId;
    this.onMixedOutputLost = onMixedOutputLost;
    this.bindOutput(surfaceId);
  }

  stopPictureInPicture(surfaceId: string): void {
    if (!surfaceId || this.pipSurfaceId !== surfaceId) return;
    this.pipSurfaceId = '';
    this.onMixedOutputLost = null;
    super.onMixStreamViewDisposed(surfaceId);
    if (!this.retired && this.fullscreenSurfaceId) this.bindOutput(this.fullscreenSurfaceId);
  }
}

/** 一实例一房间一代次；不维护业务快照、消息去重或点赞节流。 */
export class NativeLiveSession {
  readonly liveId: string;
  readonly generation: number;
  readonly preview: boolean;
  private emit: (event: LiveNativeEvent) => void;
  readonly player: AtomicPlayer;
  readonly view: AtomicLiveView | null;
  readonly trtc: TrtcAudience | null;
  private route: LivePlaybackMode;
  private readonly routeChanged: (route: LivePlaybackMode) => void;
  private readonly context?: common.Context;
  private liveEvents: LiveListListener | null = null;
  private playerStopped: boolean = false;
  private selecting: boolean = false;
  private routeFailed: boolean = false;
  private pendingPlayerError: LiveNativeEvent | null = null;
  readonly audienceRenderer: AudienceRenderController | null;
  closed: boolean = false;
  info: LiveInfo | null = null;
  private joined: boolean = false;
  private joinAttempted: boolean = false;
  private channelEnded: boolean = false;
  private closing: Promise<void> | null = null;
  private stopPresentation: () => Promise<void>;
  private timer: number = -1;
  private probeTicks: number = 0;
  private observing: boolean = false;
  private readonly audienceDelta: boolean;
  private audienceSubscribed: boolean;
  private audienceSubscriptionRevision: number = 0;
  private audienceRequestId: number = 0;
  private audienceFetchRevision: number = -1;
  private lastAudienceCount: number = -1;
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
  private previewListener: PlayerListener | null = null;
  private playerEventToken: SubscriptionToken | null = null;
  private playerStateToken: SubscriptionToken | null = null;
  private readonly diagnosticInstanceId: string;
  private diagnosticGeneration: number = 0;
  private readonly diagnosticEnabled: boolean;

  constructor(liveId: string, generation: number, preview: boolean, emit: (event: LiveNativeEvent) => void,
    stopPresentation: () => Promise<void> = async () => {}, audienceDelta: boolean = false,
    diagnosticEnabled: boolean = false, mode: LivePlaybackMode = LivePlaybackMode.AUTO,
    context?: common.Context, routeChanged: (route: LivePlaybackMode) => void = () => {}) {
    this.diagnosticEnabled = diagnosticEnabled;
    this.diagnosticInstanceId = diagnosticEnabled ? util.generateRandomUUID(true) : '';
    this.liveId = liveId;
    this.generation = generation;
    this.preview = preview;
    this.emit = emit;
    this.stopPresentation = stopPresentation;
    this.audienceDelta = audienceDelta;
    this.audienceSubscribed = !audienceDelta;
    this.context = context;
    this.routeChanged = routeChanged;
    this.route = preview ? LivePlaybackMode.ATOMIC_PLAYER : mode;
    this.trtc = this.route === LivePlaybackMode.ATOMIC_PLAYER ? null : new TrtcAudience(
      () => this.valid() && !this.routeFailed && this.route !== LivePlaybackMode.ATOMIC_PLAYER,
      () => this.selectRoute(true), () => this.outputBound('OHOS_TRTC'), (code, exited) => {
        if (this.route === LivePlaybackMode.TRTC) this.playbackError(code);
        // 普通错误之后仍可能出帧，只有被动退房才结束探测。
        else if (exited) this.selectRoute(false, this.pendingPlayerError);
      }, type => this.onChannelEnded(type));
    this.player = new AtomicPlayer();
    this.playerStopped = this.route === LivePlaybackMode.TRTC;
    this.audienceRenderer = preview || this.playerStopped ? null :
      new AudienceRenderController(AtomicLiveViewType.playView, () => this.outputBound());
    this.view = this.playerStopped ? null : new AtomicLiveView(this.audienceRenderer ?? AtomicLiveController.create(AtomicLiveViewType.playView));
    if (this.view) {
      this.player.setView(this.view);
      if (preview) this.player.setVolume(0);
    }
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
    if (!this.valid()) return;
    this.channelEnded = true;
    this.emit({ type: this.preview ? 'previewState' : type, generation: this.generation, state: 'FAILED', message: message });
  }

  private onPlayerEngineEvent(liveId: string, payload: string): void {
    if (liveId !== this.liveId || !this.valid()) return;
    let event: LivePlayerEngineEvent;
    try { event = JSON.parse(payload) as LivePlayerEngineEvent; } catch (_) { return; }
    if (!event || typeof event !== 'object') return;
    const message = typeof event.message === 'string' ? event.message : '';
    if (event.type === 'onLiveEnded') this.onChannelEnded('ended');
    else if (event.type === 'onKickedOut') this.onChannelEnded('kickedOut', message);
    else if (event.type === 'onPlayerError' && !this.routeFailed && !this.selecting && this.route !== LivePlaybackMode.TRTC) {
      const error: LiveNativeEvent = { type: 'playbackError', state: 'FAILED',
        code: typeof event.code === 'number' ? event.code : -1, message: message };
      // 探测时播放器可能先报错，TRTC 进房失败或探测中异常退房时再补发。
      if (this.route === LivePlaybackMode.AUTO) this.pendingPlayerError = error;
      else this.event(error);
    }
  }

  private onPlayerState(liveId: string, payload: string): void {
    // AtomicX 5.3.6 的 getState() 丢失来源房间，其他房间的迟到状态不能决定本次播放路径。
    if (liveId !== this.liveId || this.route !== LivePlaybackMode.AUTO || this.selecting || !this.valid()) return;
    let event: LivePlayerStateEvent;
    try { event = JSON.parse(payload) as LivePlayerStateEvent; } catch (_) { return; }
    if (!event) return;
    const fps = event.statistics?.videoFps;
    if ((event.property === 'playbackStatus' && event.playbackStatus === PlayerPlaybackStatus.PLAYING) ||
      (event.property === 'statistics' && typeof fps === 'number' && fps > 0)) this.selectRoute(false);
  }

  private removePlayerState(): void {
    const token = this.playerStateToken;
    if (token) EngineBridge.unsubscribe(token);
    this.playerStateToken = null;
  }

  private removePlayerEvents(): void {
    try {
      this.removePlayerState();
    } finally {
      const token = this.playerEventToken;
      this.playerEventToken = null;
      if (token) EngineBridge.unsubscribe(token);
      if (this.previewListener) this.player.removeListener(this.previewListener);
      this.previewListener = null;
    }
  }

  async open(sdkAppId: number, userSig: string): Promise<void> {
    if (this.preview) {
      // 预览没有混流输出 hook，只确认已成功返回的 setView，不声称节点挂载或出画。
      this.outputBound();
      const listener = new PlayerListener();
      listener.playerError = (code, message) => this.event({ type: 'previewState', state: 'FAILED', code, message });
      listener.liveEnded = () => this.onChannelEnded('ended');
      listener.kickedOut = (_reason, message) => this.onChannelEnded('kickedOut', message);
      this.previewListener = listener;
      this.player.addListener(listener);
    } else {
      // 互动仅进一个频道。鸿蒙 5.3.6 的 joinLive 路径在主播关播时会进入异常的原生清房流程。
      if (this.trtc) {
        const listener: LiveListListener = {};
        listener.onLiveEnded = id => { if (id === this.liveId) this.onChannelEnded('ended'); };
        listener.onKickedOutOfLive = (id, _reason, message) => {
          if (id === this.liveId) this.onChannelEnded('kickedOut', message);
        };
        this.liveEvents = listener;
        LiveListStore.shared().addLiveListListener(listener);
      }
      this.playerEventToken = EngineBridge.subscribe('AtomicPlayer.event', (liveId, payload) => this.onPlayerEngineEvent(liveId, payload));
      this.joinAttempted = true;
      await this.player.joinChannel(this.liveId);
      this.joined = true;
      this.checkJoining();
      this.info = await LiveListStore.shared().fetchLiveInfo(this.liveId);
      if (this.trtc && (this.info.liveID !== this.liveId || !this.info.liveOwner.userID.trim())) {
        throw new Error('Invalid live room or owner');
      }
    }
    this.checkJoining();
    if (this.route === LivePlaybackMode.AUTO) {
      this.playerStateToken = EngineBridge.subscribe('AtomicPlayer.stateChanged', (liveId, payload) => this.onPlayerState(liveId, payload));
    }
    if (!this.playerStopped) {
      this.player.startPlay(`livekit://liveid=${this.liveId}`);
      // startPlay 才把 liveID 绑定给音量指令，同房预览转观看需重新恢复音量。
      this.player.setVolume(this.preview ? 0 : 100);
    }
    if (this.trtc && this.info && this.route !== LivePlaybackMode.ATOMIC_PLAYER) {
      this.checkJoining();
      const entering = this.trtc.enter(this.liveId, this.info.liveOwner.userID, sdkAppId, this.identity, userSig, this.context);
      if (this.route === LivePlaybackMode.TRTC) {
        const result = await entering;
        this.checkJoining();
        if (result <= 0) throw new Error('TRTC entry failed');
        this.trtc.enableAudio();
      } else {
        // 自动模式不等媒体探测结果才启用互动。
        entering.then(result => { if (result <= 0) this.selectRoute(false, this.pendingPlayerError); });
      }
    }
    // 完整观看等 common 确认 joined 后由 sdkObserve 启用，避免初始状态被提前丢弃。
    this.timer = setInterval(() => {
      // 复用状态时钟。慢探测仅告警，迟到的房主发布或播放器信号仍可选路。
      if (this.route === LivePlaybackMode.AUTO && !this.routeFailed && !this.selecting && this.probeTicks < 40 &&
        ++this.probeTicks === 40 && this.valid()) {
        hilog.warn(0x30, 'GycLiveSdk', 'AUTO 等待媒体信号已达 10 秒');
      }
      this.stateChanged();
    }, 250);
  }

  private checkJoining(): void {
    if (this.channelEnded) throw new Error('Live channel ended while joining');
    if (!this.valid()) throw new Error('Session released');
  }

  private playbackError(code: number): void {
    this.event({ type: 'playbackError', state: 'FAILED', code, message: 'Live playback failed' });
  }

  private stopPlayer(): void {
    if (this.playerStopped) return;
    this.player.stopPlay();
    this.playerStopped = true;
  }

  private selectRoute(trtcReady: boolean, fallbackError: LiveNativeEvent | null = null): void {
    if (this.route !== LivePlaybackMode.AUTO || !this.valid() || !this.joined ||
      !this.trtc || this.routeFailed || this.selecting) return;
    this.selecting = true;
    this.pendingPlayerError = null;
    try {
      if (!trtcReady) {
        this.route = LivePlaybackMode.ATOMIC_PLAYER;
        this.routeChanged(this.route);
        this.trtc.stopVideo();
        this.trtc.exit().catch(() => {});
      } else {
        this.stopPlayer();
        if (!this.valid()) return;
        this.audienceRenderer?.retire();
        this.route = LivePlaybackMode.TRTC;
        this.routeChanged(this.route);
        this.trtc.enableAudio();
      }
    } catch (_) {
      // 未确认停播时绝不能解静音。失败留给当前会话处理，不重试切路。
      this.routeFailed = true;
      try { this.trtc.detach(); } catch (_) {}
      this.trtc.exit().catch(() => {});
      this.playbackError(-1);
      return;
    } finally {
      this.selecting = false;
      try { this.removePlayerState(); } catch (_) {
        // 选路已经结束，清理时重试；晚到的引擎统计不能再次触发切换。
        hilog.warn(0x30, 'GycLiveSdk', '取消播放状态订阅失败');
      }
    }
    if (fallbackError) this.event(fallbackError);
  }

  canUsePictureInPicture(): boolean {
    if (!this.valid() || this.routeFailed) return false;
    if (this.route === LivePlaybackMode.TRTC) return this.trtc?.canUsePictureInPicture() === true;
    return this.route === LivePlaybackMode.ATOMIC_PLAYER && this.audienceRenderer?.canUsePictureInPicture() === true;
  }

  startPictureInPicture(surfaceId: string, viewId: string, onLost: () => void): void {
    if (this.route === LivePlaybackMode.TRTC && this.trtc) this.trtc.startPictureInPicture(viewId);
    else if (this.route === LivePlaybackMode.ATOMIC_PLAYER && this.audienceRenderer) {
      this.audienceRenderer.startPictureInPicture(surfaceId, onLost);
    } else throw new Error('Picture in picture is not ready');
  }

  stopPictureInPicture(surfaceId: string, viewId: string): void {
    if (this.route === LivePlaybackMode.TRTC) this.trtc?.stopPictureInPicture(viewId);
    else this.audienceRenderer?.stopPictureInPicture(surfaceId);
  }

  observe(): void {
    if (!this.valid() || !this.joined) return;
    const initial = !this.observing;
    if (initial) {
      this.observing = true;
      this.barrage = BarrageStore.create(this.liveId);
      this.audienceStore = LiveAudienceStore.create(this.liveId);
      this.likeStore = LikeStore.create(this.liveId);
      this.barrage.barrageState.messageList.registerDataChangeListener(this.messageChanges);
      if (!this.audienceDelta) this.audienceStore.liveAudienceState.audienceList.registerDataChangeListener(this.audienceChanges);
      this.audienceStore.addLiveAudienceListener(this.audienceListener);
      this.likeStore.addLikeListener(this.likeListener);
    }
    this.messages(); this.audience(); this.stateChanged();
    if (initial && this.audienceDelta && !this.audienceSubscribed && this.lastAudienceCount <= 0) {
      // 首次快照可能还未同步。只补读人数，面板请求独立排队并保留自己的请求号。
      GycLiveClient.scheduleAudienceFetch(async () => {
        if (!this.valid() || this.audienceSubscribed || !this.audienceStore || this.lastAudienceCount > 0) return;
        await this.audienceStore.fetchAudienceList();
        this.audienceCount();
      });
    } else this.fetchAudience();
  }
  setAudienceSubscribed(subscribed: boolean, requestId: number): boolean {
    if (!this.audienceDelta) return true;
    if (!this.valid() || this.preview || !Number.isSafeInteger(requestId) ||
      (subscribed ? requestId <= 0 : requestId !== 0)) return false;
    if (this.audienceSubscribed === subscribed && this.audienceRequestId === requestId) return true;
    this.audienceSubscribed = subscribed;
    this.audienceRequestId = requestId;
    this.audienceSubscriptionRevision++;
    if (subscribed && this.observing) this.fetchAudience();
    return true;
  }
  private fetchAudience(): void {
    if (!this.valid() || !this.audienceSubscribed || !this.audienceStore) return;
    if (this.audienceDelta && this.audienceFetchRevision === this.audienceSubscriptionRevision) return;
    this.audienceFetchRevision = this.audienceSubscriptionRevision;
    const revision = this.audienceSubscriptionRevision;
    const requestId = this.audienceRequestId;
    GycLiveClient.scheduleAudienceFetch(async () => {
      if (!this.valid() || !this.audienceSubscribed || !this.audienceStore ||
        revision !== this.audienceSubscriptionRevision || requestId !== this.audienceRequestId) return;
      await this.audienceStore.fetchAudienceList();
      this.audience(requestId, revision);
    });
  }
  private outputBound(source: string = 'OHOS_ATOMIC_PLAYER'): void {
    if (!this.valid() || !this.diagnosticEnabled) return;
    const generation = ++this.diagnosticGeneration;
    this.diagnostic('RENDER_BOUND', 'OBSERVED', source, generation);
    // 播放器状态和探测流首帧均不能证明当前输出已经呈现。
    this.diagnostic('FIRST_FRAME', 'UNAVAILABLE', source, generation);
  }
  private diagnostic(kind: string, state: string, source: string, generation: number,
    operationId?: string, code?: number): void {
    if (!this.diagnosticEnabled || !this.valid() || generation < 0) return;
    try {
      this.event({ type: 'diagnostic', diagnosticKind: kind, diagnosticState: state,
        diagnosticSource: source, instanceId: this.diagnosticInstanceId, diagnosticGeneration: generation,
        operationId, code });
    } catch (_) { /* 诊断消费者不能改变 SDK 或旧业务回执。 */ }
  }
  async sendBarrage(message: string, operationId?: string): Promise<void> {
    if (!this.valid() || !this.barrage || !message.trim()) throw new Error('Not ready');
    const generation = this.diagnosticGeneration;
    const id = !this.diagnosticEnabled ? undefined : typeof operationId === 'string' && /^(?:[a-z][a-z0-9-]{0,16}:)?[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(operationId)
      ? operationId : util.generateRandomUUID(true);
    try {
      await this.barrage.sendTextMessage(message, new Map<string, string>());
    } catch (error) {
      if (this.diagnosticEnabled) {
        const code = (error as ErrorInfo | undefined)?.code;
        this.diagnostic('BARRAGE_RESULT', 'FAILED', 'OHOS_BARRAGE_STORE', generation, id,
          Number.isInteger(code) ? code : undefined);
      }
      return Promise.reject(error);
    }
    this.diagnostic('BARRAGE_RESULT', 'SUCCEEDED', 'OHOS_BARRAGE_STORE', generation, id);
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
  private valid(): boolean { return !this.closed && !this.channelEnded && GycLiveClient.isReady() && this.identity === GycLiveClient.currentUserId(); }
  canPublishMemberChange(): boolean { return this.joined && this.valid(); }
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
  private audienceCount(): void {
    if (!this.audienceDelta || !this.valid() || !this.audienceStore) return;
    const count = this.audienceStore.liveAudienceState.audienceCount;
    if (count === this.lastAudienceCount) return;
    this.lastAudienceCount = count;
    this.event({ type: 'audienceCount', count: count });
  }
  private audience(requestId?: number, revision?: number): void {
    if (!this.valid() || !this.audienceStore) return;
    this.audienceCount();
    if (!this.valid() || !this.audienceSubscribed || (this.audienceDelta &&
      (requestId !== this.audienceRequestId || revision !== this.audienceSubscriptionRevision))) return;
    const event: LiveNativeEvent = { type: 'audience', count: this.audienceStore.liveAudienceState.audienceCount,
      audience: this.audienceStore.liveAudienceState.audienceList.getAllData().map((user: LiveUserInfo): LiveUser => {
        return { id: user.userID, name: user.userName, avatarUrl: user.avatarURL };
      }) };
    if (this.audienceDelta) event.audienceRequestId = requestId;
    this.event(event);
  }
  private stateChanged(): void {
    if (this.closed || this.channelEnded) return;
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
        this.lastState = key;
        if (this.audienceDelta) this.audienceCount();
        else this.audience();
      }
      // 首次未禁言及人数变化只是快照，不能冒充一次解除禁言通知。
      if (disabled !== this.lastMessageDisabled) {
        this.lastMessageDisabled = disabled;
        this.event({ type: 'messageDisabled', disabled: disabled });
      }
    }
  }
  invalidate(): void {
    this.closed = true;
    this.audienceSubscriptionRevision++;
    // 即使窗口停止或退房失败，旧节点的迟到重建也不能重新绑定渲染输出。
    this.audienceRenderer?.retire();
  }
  close(): Promise<void> {
    if (this.closing) return this.closing;
    this.invalidate();
    this.closing = this.cleanup();
    return this.closing;
  }
  private async cleanup(): Promise<void> {
    if (this.timer >= 0) { clearInterval(this.timer); this.timer = -1; }
    let cleanupFailed = false;
    // PiP 必须在共享房间退出前收尾，包括账号 logout 触发的直接会话释放。
    try { await this.stopPresentation(); } catch (_) { cleanupFailed = true; }
    const cleanup: Array<() => void> = [
      () => this.removePlayerEvents(), () => this.stopPlayer(), () => this.trtc?.detach(),
      () => { if (this.liveEvents) LiveListStore.shared().removeLiveListListener(this.liveEvents); },
      () => this.barrage?.barrageState.messageList.unregisterDataChangeListener(this.messageChanges),
      () => { if (!this.audienceDelta) this.audienceStore?.liveAudienceState.audienceList.unregisterDataChangeListener(this.audienceChanges); },
      () => this.audienceStore?.removeLiveAudienceListener(this.audienceListener),
      () => this.likeStore?.removeLikeListener(this.likeListener)
    ];
    cleanup.forEach(action => { try { action(); } catch (_) { cleanupFailed = true; } });
    try {
      try {
        if (this.joinAttempted) this.player.leaveChannel();
      } finally {
        if (this.trtc) await this.trtc.exit();
      }
      if (cleanupFailed) throw new Error('SDK cleanup failed');
    } finally {
      this.joined = false;
      GycLiveClient.didClose(this);
    }
  }
}
