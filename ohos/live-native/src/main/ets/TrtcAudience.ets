import { hilog } from '@kit.PerformanceAnalysisKit';
import { common } from '@kit.AbilityKit';
import { getTRTCShareInstance, TRTCCloud, TRTCCloudCallback, TRTCAppScene, TRTCParams, TRTCRoleType, TRTCRenderParams,
  TRTCVideoFillMode, TRTCVideoStreamType } from '@tencentcloud/liteavsdk_professional';

const ENTER_ERROR_TIMEOUT_MS = 20_000;
const EXIT_RETRY_MS = 1_000;
const BIG = TRTCVideoStreamType.TRTCVideoStreamTypeBig;

/** 直连直播间的观众媒体，互动频道由 AtomicPlayer 持有。 */
export class TrtcAudience {
  private static sequence: number = 0;
  readonly viewId: string = 'gyc-live-' + (++TrtcAudience.sequence);
  private cloud?: TRTCCloud;
  private callbacks: TRTCCloudCallback = {};
  private manual: boolean = false;
  private entered: boolean = false;
  private entering: Promise<number> | null = null;
  private finishEnter: ((result: number) => void) | null = null;
  private exiting: Promise<void> | null = null;
  private enterErrorTimer: number = -1;
  private abortingEnter: boolean = false;
  private exitRetried: boolean = false;
  private finishExit: (() => void) | null = null;
  private owner: string = '';
  private videos: Set<string> = new Set();
  private audios: Set<string> = new Set();
  private surfaceReady: boolean = false;
  private pipId: string = '';
  private outputId: string = '';
  private audioEnabled: boolean = false;
  private audioRequested: boolean = false;
  private readonly active: () => boolean;
  private readonly outputBound: () => void;
  private readonly error: (code: number, exited: boolean) => void;

  constructor(active: () => boolean, videoReady: () => void, outputBound: () => void,
    error: (code: number, exited: boolean) => void, terminal: (type: string) => void) {
    this.active = active;
    this.outputBound = outputBound;
    this.error = error;
    this.callbacks.onEnterRoom = result => {
      const finish = this.finishEnter;
      if (!finish || this.abortingEnter) return;
      this.clearEnterErrorTimer();
      this.finishEnter = null;
      this.entered = result > 0;
      finish(result);
      if (this.entered) this.sync();
    };
    this.callbacks.onExitRoom = reason => {
      this.clearEnterErrorTimer();
      const finish = this.finishExit;
      const wasEntered = this.entered;
      this.entered = false;
      this.finishExit = null;
      this.finishEnter?.(-1);
      this.finishEnter = null;
      if (finish) finish();
      else if (wasEntered && this.active()) {
        if (reason === 2) terminal('ended');
        else if (reason === 1) terminal('kickedOut');
        else this.error(reason || -1, true);
      }
    };
    // 房主源早于入房回执时只缓存可用性，不提前订阅。
    this.callbacks.onUserVideoAvailable = (id, available) => {
      if (!this.active() || !id || (this.owner && this.owner !== id)) return;
      if (available) this.videos.add(id);
      else this.videos.delete(id);
      this.sync();
    };
    this.callbacks.onUserAudioAvailable = (id, available) => {
      if (!this.active() || !id || (this.owner && this.owner !== id)) return;
      if (available) this.audios.add(id);
      else this.audios.delete(id);
      this.sync();
    };
    this.callbacks.onFirstVideoFrame = (id, stream, width, height) => {
      if (!this.audioEnabled && this.entered && this.active() && this.outputId && id === this.owner && stream === BIG && width > 0 && height > 0) videoReady();
    };
    this.callbacks.onStatistics = stats => {
      if (!this.audioEnabled && this.entered && this.active() && this.outputId && stats.remoteStatisticsArray?.some(item =>
        item.userId === this.owner && item.streamType === BIG && item.frameRate > 0)) videoReady();
    };
    this.callbacks.onError = code => {
      if (this.entered && this.active()) this.error(code, false);
      // onError 可能先于正常的进房失败回执，不能据此立即释放共享实例。
      if (!this.finishEnter || this.enterErrorTimer >= 0 || this.abortingEnter || this.exitRetried) return;
      this.enterErrorTimer = setTimeout(() => this.abortPendingEnter(), ENTER_ERROR_TIMEOUT_MS);
    };
  }

  private abortPendingEnter(): void {
    this.clearEnterErrorTimer();
    if (!this.finishEnter || !this.cloud) return;
    // 超时仅请求取消，仍由 onExitRoom 结算。迟到的入房成功不能再启动渲染。
    this.abortingEnter = true;
    try {
      this.cloud.exitRoom();
    } catch (_) {
      this.abortingEnter = false;
      if (!this.finishEnter) return;
      // 同步异常时允许真实回执先结算，避免重复退出或旧定时器误退下一房。
      if (!this.exitRetried) {
        this.exitRetried = true;
        this.enterErrorTimer = setTimeout(() => this.abortPendingEnter(), EXIT_RETRY_MS);
        hilog.warn(0x30, 'GycLiveSdk', 'TRTC 取消进房失败，稍后重试一次');
      } else {
        hilog.warn(0x30, 'GycLiveSdk', 'TRTC 取消进房重试失败，继续等待 SDK 回执');
      }
    }
  }

  private clearEnterErrorTimer(): void {
    if (this.enterErrorTimer >= 0) clearTimeout(this.enterErrorTimer);
    this.enterErrorTimer = -1;
  }

  enter(liveId: string, owner: string, sdkAppId: number, userId: string, userSig: string,
    context?: common.Context): Promise<number> {
    this.owner = owner;
    this.cloud = getTRTCShareInstance(context);
    this.cloud.addCallback(this.callbacks);
    this.cloud.setDefaultStreamRecvMode(false, false);
    this.manual = true;
    const params = new TRTCParams();
    params.sdkAppId = sdkAppId;
    params.userId = userId;
    params.userSig = userSig;
    params.roomId = 0;
    params.strRoomId = liveId;
    params.role = TRTCRoleType.TRTCRoleAudience;
    // enterRoom 可同步触发回调，先建立本次进房的结算入口。
    const entering = new Promise<number>(resolve => { this.finishEnter = resolve; });
    this.entering = entering;
    try { this.cloud.enterRoom(params, TRTCAppScene.TRTCAppSceneLIVE); }
    catch (_) {
      this.clearEnterErrorTimer();
      this.finishEnter?.(-1);
      this.finishEnter = null;
    }
    return entering;
  }

  enableAudio(): void {
    this.audioEnabled = true;
    this.sync();
  }

  setSurface(ready: boolean): void {
    this.surfaceReady = ready;
    this.sync();
  }

  private sync(): void {
    if (!this.entered || !this.active() || !this.cloud || !this.owner) return;
    try {
      const audio = this.audioEnabled && this.audios.has(this.owner);
      if (audio !== this.audioRequested) {
        this.cloud.muteRemoteAudio(this.owner, !audio);
        this.audioRequested = audio;
      }
      this.syncVideo();
    } catch (_) { this.error(-1, false); }
  }

  private syncVideo(): void {
    if (!this.entered || !this.cloud || !this.active()) return;
    const target = this.videos.has(this.owner) ? (this.pipId || (this.surfaceReady ? this.viewId : '')) : '';
    if (target === this.outputId) return;
    if (!target) {
      this.stopVideo();
      return;
    }
    if (this.outputId) {
      this.cloud.updateRemoteView(this.owner, BIG, target);
    } else {
      const params = new TRTCRenderParams();
      params.fillMode = TRTCVideoFillMode.TRTCVideoFillMode_Fit;
      this.cloud.setRemoteRenderParams(this.owner, BIG, params);
      this.cloud.startRemoteView(this.owner, BIG, target);
    }
    this.outputId = target;
    this.outputBound();
  }

  canUsePictureInPicture(): boolean {
    return this.entered && this.active() && this.outputId === this.viewId;
  }

  startPictureInPicture(id: string): void {
    if (!id || !this.canUsePictureInPicture()) throw new Error('Picture in picture is not ready');
    this.pipId = id;
    try { this.syncVideo(); } catch (_) { this.pipId = ''; throw new Error('Picture in picture binding failed'); }
  }

  stopPictureInPicture(id: string): void {
    if (this.pipId !== id) return;
    this.pipId = '';
    this.sync();
  }

  stopVideo(): void {
    if (!this.outputId) return;
    this.cloud?.stopRemoteView(this.owner, BIG);
    this.outputId = '';
  }

  detach(): void {
    try { this.stopVideo(); } finally {
      if (this.audioRequested) this.cloud?.muteRemoteAudio(this.owner, true);
    }
  }

  exit(): Promise<void> {
    // 探测结束和最终离房可能交错，二者须等同一个退出回执。
    if (!this.exiting) this.exiting = this.exitOnce();
    return this.exiting;
  }

  private async exitOnce(): Promise<void> {
    const cloud = this.cloud;
    if (!cloud) return;
    try {
      // 共享实例未完成退房前不能放行下一场。失败或已被动退出不会再收到退出回执。
      if (this.finishEnter) await this.entering;
      if (this.entered) {
        await new Promise<void>(resolve => {
          this.finishExit = resolve;
          cloud.exitRoom();
        });
      }
    } finally {
      this.finishExit = null;
      try { cloud.removeCallback(this.callbacks); } finally {
        if (this.manual) cloud.setDefaultStreamRecvMode(true, true);
      }
    }
  }
}
