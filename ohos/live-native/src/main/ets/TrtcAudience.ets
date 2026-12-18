import { common } from '@kit.AbilityKit';
import { getTRTCShareInstance, TRTCCloud, TRTCCloudCallback, TRTCRenderParams,
  TRTCVideoFillMode, TRTCVideoStreamType } from '@tencentcloud/liteavsdk_professional';

const BIG = TRTCVideoStreamType.TRTCVideoStreamTypeBig;

/** 只订阅 joinLive 所在的共享实例，不另行进退房。 */
export class TrtcAudience {
  private static sequence: number = 0;
  readonly viewId: string = 'gyc-live-' + (++TrtcAudience.sequence);
  private cloud?: TRTCCloud;
  private callbacks: TRTCCloudCallback = {};
  private manual: boolean = false;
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
  private readonly error: (code: number) => void;

  constructor(active: () => boolean, videoReady: () => void, outputBound: () => void, error: (code: number) => void) {
    this.active = active;
    this.outputBound = outputBound;
    this.error = error;
    // 视频、音频源可早于 joinLive 返回，匹配房主前只缓存可用性。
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
      if (this.active() && this.outputId && id === this.owner && stream === BIG && width > 0 && height > 0) videoReady();
    };
    this.callbacks.onStatistics = stats => {
      if (this.active() && this.outputId && stats.remoteStatisticsArray?.some(item =>
        item.userId === this.owner && item.streamType === BIG && item.frameRate > 0)) videoReady();
    };
    this.callbacks.onError = code => { if (this.active()) this.error(code); };
  }

  listen(context?: common.Context): void {
    this.cloud = getTRTCShareInstance(context);
    this.cloud.addCallback(this.callbacks);
    this.cloud.setDefaultStreamRecvMode(false, false);
    this.manual = true;
  }

  subscribe(owner: string): void {
    this.owner = owner;
    this.sync();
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
    if (!this.active() || !this.cloud || !this.owner) return;
    try {
      const audio = this.audioEnabled && this.audios.has(this.owner);
      if (audio !== this.audioRequested) {
        this.cloud.muteRemoteAudio(this.owner, !audio);
        this.audioRequested = audio;
      }
      this.syncVideo();
    } catch (_) { this.error(-1); }
  }

  private syncVideo(): void {
    if (!this.cloud || !this.active()) return;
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
    return this.active() && this.outputId === this.viewId;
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
    try { this.cloud?.removeCallback(this.callbacks); } finally {
      try { this.stopVideo(); } finally {
        if (this.audioRequested) this.cloud?.muteRemoteAudio(this.owner, true);
      }
    }
  }

  restoreReceiveMode(): void {
    if (this.manual) this.cloud?.setDefaultStreamRecvMode(true, true);
  }
}
