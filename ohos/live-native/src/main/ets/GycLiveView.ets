import { KRAny, KuiklyRenderBaseView, KuiklyRenderCallback } from '@kuikly-open/render';
import { GycLiveClient, LivePlaybackMode, NativeLiveSession, LiveNativeEvent, LivePictureInPictureOwner } from './GycLiveClient';
import { AtomicLiveView, ErrorInfo } from '@tencentcloud/atomicxcore';
import { ComponentContent } from '@ohos.arkui.node';
import { createGycLiveView } from './LiveComponent';
import PiPWindow from '@ohos.PiPWindow';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';

interface Command {
  playbackMode?: LivePlaybackMode;
  diagnosticEnabled?: boolean; operationId?: string;
  generation?: number; liveId?: string; count?: number; message?: string; requestId?: string | number;
  success?: boolean; accepted?: boolean; event?: KRAny; wideContent?: boolean;
  userId?: string; followed?: boolean; audienceDelta?: boolean; subscribed?: boolean; enabled?: boolean; audienceRequestId?: number;
}
interface Result { success: boolean; code?: number; message?: string; liveName?: string;
  notice?: string; ownerId?: string; ownerName?: string; ownerAvatarUrl?: string; userId?: string; }
export interface AtomicPlaybackViewParameters {
  view: AtomicLiveView;
  mixSurfaceController: XComponentController;
}
class PendingReply {
  timer: number = -1;
  readonly callback: KuiklyRenderCallback;
  constructor(callback: KuiklyRenderCallback) { this.callback = callback; }
}

export class LivePictureInPictureSurface {
  readonly request: number;
  readonly viewId: string;
  readonly libraryName?: string;
  readonly session: NativeLiveSession;
  readonly aspect: number;
  readonly controller: XComponentController = new XComponentController();
  readonly ready: Promise<void>;
  readonly windowFinished: Promise<void>;
  surfaceId: string = '';
  outputLost: boolean = false;
  reportedActive: boolean = false;
  systemStopping: boolean = false;
  cleanupOnly: boolean = false;
  stopping: Promise<void> | null = null;
  private resolveReady: (() => void) | null = null;
  private resolveWindowFinished: (() => void) | null = null;

  constructor(request: number, session: NativeLiveSession, aspect: number) {
    this.request = request;
    this.viewId = (session.trtc?.viewId ?? 'live') + '-pip-' + request;
    if (session.trtc?.canUsePictureInPicture()) this.libraryName = 'liteavsdk';
    this.session = session;
    this.aspect = aspect;
    this.ready = new Promise<void>(resolve => { this.resolveReady = resolve; });
    this.windowFinished = new Promise<void>(resolve => { this.resolveWindowFinished = resolve; });
  }

  completeLoad(surfaceId: string): void {
    const resolve = this.resolveReady;
    if (!resolve) return;
    this.resolveReady = null;
    this.surfaceId = surfaceId;
    resolve();
  }

  completeWindow(): void {
    this.systemStopping = true;
    const resolve = this.resolveWindowFinished;
    this.resolveWindowFinished = null;
    resolve?.();
  }
}

/** 与现有 LiveVideo 协议同名注册；公共状态机在 Kotlin，原生节点只传输与渲染。 */
@Observed
export class GycLiveView extends KuiklyRenderBaseView implements LivePictureInPictureOwner {
  static readonly VIEW_NAME: string = 'GycLiveView';
  session: NativeLiveSession | null = null;
  private renderMode: LivePlaybackMode = LivePlaybackMode.AUTO;
  get trtcSession(): NativeLiveSession | null {
    return this.renderMode === LivePlaybackMode.ATOMIC_PLAYER ? null : this.session;
  }
  get playerSession(): NativeLiveSession | null {
    return this.renderMode === LivePlaybackMode.TRTC ? null : this.session;
  }
  readonly surfaceController: XComponentController = new XComponentController();
  pictureInPictureSurface: LivePictureInPictureSurface | null = null;
  get pictureInPictureAspect(): number { return this.pictureInPictureSurface?.aspect ?? -1; }
  private pipController: PiPWindow.PiPController | null = null;
  private pipStarting: Promise<void> | null = null;
  private pipPhase: string = 'idle';
  private pictureInPictureHostManaged: boolean = false;
  private room: string = '';
  private roomClosed: boolean = false;
  private nativeCallback: KuiklyRenderCallback | null = null;
  private publicCallback: KuiklyRenderCallback | null = null;
  private attached: boolean = false;
  private destroyed: boolean = false;
  private stopReady: (() => void) | null = null;
  private requestId: number = 0;
  private pending: Map<string, PendingReply> = new Map();
  private publishedGeneration: number = -1;

  createArkUIView(): ComponentContent<KuiklyRenderBaseView> {
    return new ComponentContent<KuiklyRenderBaseView>(this.getUIContext() as UIContext,
      wrapBuilder<[KuiklyRenderBaseView]>(createGycLiveView), this);
  }

  setProp(key: string, value: KRAny | KuiklyRenderCallback): boolean {
    if (this.destroyed) return true;
    if (key === 'pictureInPictureHostManaged') { this.pictureInPictureHostManaged = value === true; return true; }
    if (key === 'nativeLiveEvent') { this.nativeCallback = value as KuiklyRenderCallback; this.configure(); return true; }
    if (key === 'liveEvent') { this.publicCallback = value as KuiklyRenderCallback; return true; }
    if (key === 'room') { this.roomClosed = false; this.room = typeof value === 'string' ? value : ''; this.configure(); return true; }
    return super.setProp(key, value);
  }
  private configure(): void {
    if (!this.room || !this.nativeCallback) return;
    this.nativeCallback({ type: 'configuration', room: this.room, visible: this.playbackVisible(),
      canStart: this.canStart(), generation: this.session?.generation, ready: GycLiveClient.isReady() });
  }
  /** 完整观看保留已加入的房间；预览仍随前后台和显隐停止。 */
  setVisible(visible: boolean): void {
    if (this.destroyed) return;
    this.attached = visible;
    this.notifyVisibility();
  }
  attach(): void {
    if (!this.stopReady) {
      let foreground = this.isForeground();
      this.stopReady = GycLiveClient.observeReady(() => {
        const currentForeground = this.isForeground();
        const returned = !foreground && currentForeground;
        foreground = currentForeground;
        const surface = this.pictureInPictureSurface;
        if (returned && !this.pictureInPictureHostManaged && this.pipPhase === 'started' && surface) {
          const controller = this.pipController;
          this.restorePictureInPicture().catch(() => {
            if (this.pipCurrent(surface) && this.pipController === controller) this.failPictureInPictureRestore(surface);
          });
        }
        this.notifyVisibility();
      });
    }
    this.setVisible(true);
    this.configure();
  }
  private isForeground(): boolean {
    return GycLiveClient.isForeground(this.getUIContext()?.getHostContext());
  }
  private canStart(): boolean {
    return !this.roomClosed && this.attached && this.isForeground();
  }
  private playbackVisible(): boolean {
    const session = this.session;
    if (this.roomClosed || session?.closed) return false;
    return session !== null && !session.preview && GycLiveClient.isReady() || this.attached && this.isForeground();
  }
  private notifyVisibility(): void {
    // 系统可能先 STOPPED 再恢复前台或可见区域；二者都恢复后才撤销续播保护。
    const surface = this.pictureInPictureSurface;
    if (surface && this.pipCurrent(surface) && this.pipPhase === 'restoring' && !this.pipController && this.attached && this.isForeground()) {
      this.releasePictureInPictureSurface(surface);
    }
    this.nativeCallback?.({ type: 'visibility', visible: this.playbackVisible(),
      canStart: this.canStart(), generation: this.session?.generation, ready: GycLiveClient.isReady() });
  }
  private pipCurrent(surface: LivePictureInPictureSurface): boolean {
    return !this.destroyed && !surface.session.closed && this.session === surface.session && this.pictureInPictureSurface === surface;
  }
  private reportPictureInPicture(surface: LivePictureInPictureSurface, enabled: boolean, closed: boolean = false): void {
    surface.reportedActive = enabled;
    this.emit({ type: 'pictureInPictureChanged', generation: surface.session.generation, enabled: enabled });
    GycLiveClient.pictureInPictureChanged(this, enabled, closed);
  }

  pictureInPictureSurfaceLoaded(surface: LivePictureInPictureSurface): void {
    if (!this.pipCurrent(surface)) return;
    try { surface.completeLoad(surface.controller.getXComponentSurfaceId()); }
    catch (_) { surface.completeLoad(''); }
  }

  pictureInPictureSurfaceDestroyed(surface: LivePictureInPictureSurface): void {
    if (!this.pipCurrent(surface)) return;
    surface.completeLoad('');
    this.restoreAfterOutputLoss(surface).catch(() => {});
  }

  private releasePictureInPictureSurface(surface: LivePictureInPictureSurface): void {
    if (this.pictureInPictureSurface !== surface) return;
    surface.completeLoad('');
    this.pictureInPictureSurface = null;
    this.pipPhase = 'idle';
    GycLiveClient.releasePictureInPicture(this);
    surface.session.stopPictureInPicture(surface.surfaceId, surface.viewId);
  }

  private async enterPictureInPicture(wideContent: boolean): Promise<void> {
    const session = this.session;
    if (!session || session.closed || !session.info || !session.canUsePictureInPicture() ||
      !this.attached || !this.isForeground() || !PiPWindow.isPiPEnabled() || this.pipPhase !== 'idle' || this.pipStarting !== null ||
      !GycLiveClient.claimPictureInPicture(this)) throw new Error('Picture in picture is not ready');
    const surface = new LivePictureInPictureSurface(++this.requestId, session, wideContent ? 16 / 9 : 9 / 16);
    this.pictureInPictureSurface = surface;
    this.pipPhase = 'starting';
    const starting = this.startPictureInPicture(surface, wideContent);
    this.pipStarting = starting;
    try { await starting; }
    finally { if (this.pipStarting === starting) this.pipStarting = null; }
  }
  private async startPictureInPicture(surface: LivePictureInPictureSurface, wideContent: boolean): Promise<void> {
    let controller: PiPWindow.PiPController | null = null;
    let startCalled = false;
    try {
      const context = this.getUIContext()?.getHostContext();
      if (!context) throw new Error('Window context is unavailable');
      const loadTimeout = setTimeout(() => surface.completeLoad(''), 5000);
      try { await surface.ready; } finally { clearTimeout(loadTimeout); }
      if (!this.pipCurrent(surface)) throw new Error('Session released');
      if (!surface.surfaceId || surface.outputLost || !this.attached || !this.isForeground()) {
        throw new Error('Picture in picture is not ready');
      }
      controller = await PiPWindow.create({ context: context, componentController: surface.controller,
        templateType: PiPWindow.PiPTemplateType.VIDEO_LIVE,
        contentWidth: wideContent ? 1280 : 720, contentHeight: wideContent ? 720 : 1280 });
      if (!this.pipCurrent(surface)) throw new Error('Session released');
      if (!surface.session.canUsePictureInPicture() || surface.outputLost || !this.attached || !this.isForeground()) throw new Error('Picture in picture is not ready');
      this.pipController = controller;
      const currentController = controller;
      controller.on('stateChange', (state: PiPWindow.PiPState, _reason: string) => {
        if (this.pictureInPictureSurface !== surface || this.pipController !== currentController) return;
        const terminal = state === PiPWindow.PiPState.STOPPED || state === PiPWindow.PiPState.ERROR;
        if (state === PiPWindow.PiPState.ABOUT_TO_STOP || state === PiPWindow.PiPState.ABOUT_TO_RESTORE) {
          surface.systemStopping = true;
        }
        if (terminal) surface.completeWindow();
        // 离房先失效业务会话，系统仍须能通知本次渲染面已结束。
        if (!this.pipCurrent(surface) || surface.cleanupOnly) return;
        if (state === PiPWindow.PiPState.STARTED) {
          // 仅本次请求首次启动时退到桌面；恢复/重复通知不能再次最小化宿主。
          if (this.pipPhase === 'starting' && !surface.outputLost) {
            this.pipPhase = 'started';
            this.reportPictureInPicture(surface, true);
            // 单 Ability 容器自己切换首页与直播；默认仍保留独立窗口的退后台行为。
            if (!this.pictureInPictureHostManaged) {
              this.moveToBackground(surface, currentController, context as common.UIAbilityContext).catch(() => {});
            }
          }
        } else if (state === PiPWindow.PiPState.ABOUT_TO_STOP) {
          // 系统关闭尚未 STOPPED 时回前台，不能再以恢复名义重复 stopPiP。
          if (this.pipPhase !== 'restoring') this.pipPhase = 'stopping';
        } else if (state === PiPWindow.PiPState.ABOUT_TO_RESTORE) {
          this.pipPhase = 'restoring';
        } else if (terminal) {
          const restoring = this.pipPhase === 'restoring' && state !== PiPWindow.PiPState.ERROR;
          const closed = !restoring && state === PiPWindow.PiPState.STOPPED && surface.reportedActive;
          if (closed) this.roomClosed = true;
          currentController.off('stateChange');
          this.pipController = null;
          if (surface.reportedActive) this.reportPictureInPicture(surface, false, closed);
          if (!restoring) {
            this.releasePictureInPictureSurface(surface);
            if (closed) GycLiveClient.leave(surface.session).catch(() => {});
          }
        }
        this.notifyVisibility();
      });
      controller.setAutoStartEnabled(false);
      surface.session.startPictureInPicture(surface.surfaceId, surface.viewId, () => { this.restoreAfterOutputLoss(surface).catch(() => {}); });
      startCalled = true;
      await controller.startPiP();
      if (!this.pipCurrent(surface)) throw new Error('Session released');
      if (surface.outputLost) throw new Error('Picture in picture is not ready');
    } catch (error) {
      let stopped = true;
      // 1300013 表示本次系统窗口创建失败，继续 stop 只会得到窗口状态异常。
      const createFailed = (error as BusinessError).code === 1300013 && !surface.reportedActive;
      if (startCalled && !createFailed && controller && this.pipController === controller) {
        surface.cleanupOnly = true;
        try { await this.stopPiPWindow(surface, controller); } catch (_) { stopped = false; }
      }
      if (stopped && this.pictureInPictureSurface === surface) {
        controller?.off('stateChange');
        this.pipController = null;
        if (surface.reportedActive) this.reportPictureInPicture(surface, false);
        this.releasePictureInPictureSurface(surface);
      }
      // stop 失败先保留 controller，交会话清理再结算；迟到回调按窗口身份隔离。
      this.notifyVisibility();
      throw error as Error;
    }
  }

  private async restoreAfterOutputLoss(surface: LivePictureInPictureSurface): Promise<void> {
    if (surface.outputLost) return;
    surface.outputLost = true;
    try { await this.pipStarting; } catch (_) {}
    const controller = this.pipController;
    if (!this.pipCurrent(surface) || !controller || (this.pipPhase !== 'starting' && this.pipPhase !== 'started')) return;
    this.pipPhase = 'restoring';
    try { await this.stopPiPWindow(surface, controller); }
    catch (_) { if (this.pipCurrent(surface) && this.pipController === controller) this.failPictureInPictureRestore(surface); }
  }

  private failPictureInPictureRestore(surface: LivePictureInPictureSurface): void {
    this.roomClosed = true;
    this.emit({ type: 'playbackError', generation: surface.session.generation, code: -1, message: 'Picture in picture restore failed' });
    GycLiveClient.leave(surface.session).catch(() => {});
    this.notifyVisibility();
  }

  private async moveToBackground(surface: LivePictureInPictureSurface, controller: PiPWindow.PiPController,
    context: common.UIAbilityContext): Promise<void> {
    try {
      if (!this.pipCurrent(surface) || this.pipController !== controller || this.pipPhase !== 'started') return;
      if (!this.isForeground()) return;
      if (typeof context.moveAbilityToBackground !== 'function') throw new Error('Window context cannot move to background');
      await context.moveAbilityToBackground();
    } catch (_) {
      // 迟到的拒绝不能收回已经退到后台的窗口；仍在前台时才恢复原 Surface。
      if (!this.pipCurrent(surface) || this.pipController !== controller || this.pipPhase !== 'started') return;
      if (!this.isForeground()) return;
      this.pipPhase = 'restoring';
      try { await this.stopPiPWindow(surface, controller); }
      catch (_) {
        if (this.pipCurrent(surface) && this.pipController === controller) this.failPictureInPictureRestore(surface);
      }
    }
  }
  async restorePictureInPicture(): Promise<void> {
    const surface = this.pictureInPictureSurface;
    const controller = this.pipController;
    if (!surface || !this.pipCurrent(surface) || !this.isForeground() || !controller || this.pipPhase !== 'started') {
      throw new Error('Picture in picture is not ready to restore');
    }
    this.pipPhase = 'restoring';
    try { await this.stopPiPWindow(surface, controller); }
    catch (error) {
      if (this.pipController === controller && !surface.systemStopping) this.pipPhase = 'started';
      throw error as Error;
    }
  }

  private async stopPiPWindow(surface: LivePictureInPictureSurface, controller: PiPWindow.PiPController): Promise<void> {
    if (surface.stopping) return surface.stopping;
    let timeout = -1;
    const deadline = new Promise<void>((_resolve, reject) => {
      timeout = setTimeout(() => reject(new Error('Picture in picture stop timed out')), 5000);
    });
    const request = Promise.resolve().then(async () => {
      if (!surface.systemStopping) {
        try { await controller.stopPiP(); }
        catch (error) {
          // 系统可能已开始关闭或展开，状态回调随后才到 JS。
          if ((error as BusinessError).code !== 1300015) throw error as Error;
        }
        surface.systemStopping = true;
      }
      await surface.windowFinished;
    });
    const stopping = Promise.race([surface.windowFinished, request, deadline]);
    surface.stopping = stopping;
    try { await stopping; }
    finally {
      clearTimeout(timeout);
      if (surface.stopping === stopping) surface.stopping = null;
    }
  }

  private async stopPictureInPicture(session: NativeLiveSession): Promise<void> {
    const surface = this.pictureInPictureSurface;
    if (!surface || surface.session !== session) return;
    surface.completeLoad('');
    try { await this.pipStarting; } catch (_) {}
    if (this.pictureInPictureSurface !== surface) return;
    const controller = this.pipController;
    try {
      if (controller) await this.stopPiPWindow(surface, controller);
    } finally {
      this.pipController = null;
      try { controller?.off('stateChange'); }
      finally {
        if (surface.reportedActive) this.reportPictureInPicture(surface, false);
        this.releasePictureInPictureSurface(surface);
      }
    }
  }
  private emit(event: LiveNativeEvent): void {
    if (this.destroyed) return;
    // 进场提示不补发，离开事件仍交给共享层撤销待发提示。
    if (event.type === 'memberChanged' && event.joined && !this.publicCallback) return;
    this.nativeCallback?.(event);
  }
  playerViewParameters(session: NativeLiveSession): AtomicPlaybackViewParameters {
    return { view: session.view!, mixSurfaceController: this.surfaceController };
  }

  call(method: string, params: KRAny, callback: KuiklyRenderCallback | null): KRAny {
    if (this.destroyed) { callback?.({ success: false, message: 'View released' }); return null; }
    let value: Command;
    try { value = JSON.parse(typeof params === 'string' ? params : '{}') as Command; }
    catch (_) { callback?.({ success: false, message: 'Invalid command' }); return null; }
    if (method === 'enterPictureInPicture') {
      if (value === null || typeof value.wideContent !== 'boolean') {
        callback?.({ success: false, accepted: false, message: 'Invalid picture in picture layout' }); return null;
      }
      this.enterPictureInPicture(value.wideContent).then(() => callback?.({ success: true, accepted: true }))
        .catch((error: Error) => callback?.({ success: false, accepted: false, message: error.message }));
      return null;
    }
    // 宿主的预布局提示不是系统 PiP 状态，不能更新公共快照。
    if (method === 'updatePictureInPicture') { callback?.({ success: true }); return null; }
    if (method === 'publish') {
      // 进场事件可能在跨桥编码期间关播。终态事件本身仍按原路径交付。
      if ((value.event as LiveNativeEvent)?.type === 'memberJoined' &&
        (!this.session || this.session.generation !== value.generation || !this.session.canPublishJoin())) {
        callback?.({ success: false });
        return null;
      }
      if (typeof value.generation === 'number' && value.generation >= this.publishedGeneration) {
        this.publishedGeneration = value.generation;
        if (value.event && this.publicCallback) {
          this.publicCallback(value.event);
          callback?.({ success: true });
          return null;
        }
      }
      callback?.({ success: false });
      return null;
    }
    if (method === 'complete') {
      const id = typeof value.requestId === 'string' ? value.requestId : '';
      const done = this.pending.get(id);
      this.pending.delete(id);
      if (done) { clearTimeout(done.timer); done.callback({ success: value.success === true, accepted: value.accepted === true, message: value.message || '' }); }
      return null;
    }
    if (method === 'sdkJoin' || method === 'sdkPreview') {
      const generation = value.generation;
      const id = value.liveId;
      if (!this.canStart() || !Number.isSafeInteger(generation) || generation! < this.publishedGeneration || typeof id !== 'string' || !id.trim() ||
        !GycLiveClient.isReady()) {
        callback?.({ success: false, message: 'Not ready' }); return null;
      }
      if (value.audienceDelta !== undefined && typeof value.audienceDelta !== 'boolean') {
        callback?.({ success: false, message: 'Invalid audience protocol' }); return null;
      }
      const mode = method === 'sdkPreview' ? LivePlaybackMode.ATOMIC_PLAYER :
        (value.playbackMode === undefined ? LivePlaybackMode.AUTO : value.playbackMode);
      if (mode !== LivePlaybackMode.AUTO && mode !== LivePlaybackMode.TRTC && mode !== LivePlaybackMode.ATOMIC_PLAYER) {
        callback?.({ success: false, message: 'Invalid playback mode' }); return null;
      }
      const old = this.session;
      const session: NativeLiveSession = new NativeLiveSession(id, generation!, method === 'sdkPreview', event => this.emit(event),
        () => this.stopPictureInPicture(session), value.audienceDelta === true, value.diagnosticEnabled === true,
        mode, this.getUIContext()?.getHostContext(), route => {
          if (this.session === session && !session.closed) this.renderMode = route;
        });
      this.renderMode = mode;
      this.session = session;
      if (old) GycLiveClient.leave(old).catch(() => {});
      GycLiveClient.enter(session).then(() => {
        if (this.session !== session || this.destroyed || session.closed) throw new Error('Session released');
        const info = session.info;
        const result: Result = { success: true, liveName: info?.liveName || '', notice: info?.notice || '',
          ownerId: info?.liveOwner.userID || '', ownerName: info?.liveOwner.userName || '', ownerAvatarUrl: info?.liveOwner.avatarURL || '',
          userId: GycLiveClient.currentUserId() };
        callback?.(result);
      }).catch((error: Error) => {
        const code = (error as ErrorInfo).code;
        callback?.({ success: false, code: typeof code === 'number' ? code : -1, message: error.message || 'Join failed' });
      });
      return null;
    }
    const session = this.session;
    if (method.startsWith('sdk')) {
      if (!session || session.generation !== value.generation) { callback?.({ success: false, message: 'Stale session' }); return null; }
      if (method === 'sdkInvalidateJoin') {
        session.invalidate();
        callback?.({ success: true });
      } else if (method === 'sdkLeave' || method === 'sdkStopPreview') {
        this.session = null;
        GycLiveClient.leave(session).then(() => callback?.({ success: true }))
          .catch((error: Error) => callback?.({ success: false, code: -1, message: error.message }));
      } else if (method === 'sdkObserve') session.observe();
      else if (method === 'sdkSetAudienceSubscribed') {
        if (typeof value.subscribed !== 'boolean' || session.closed || session.preview ||
          (value.audienceRequestId !== undefined && typeof value.audienceRequestId !== 'number')) {
          callback?.({ success: false, message: 'Invalid audience subscription' }); return null;
        }
        const accepted = session.setAudienceSubscribed(value.subscribed, value.audienceRequestId ?? 0);
        callback?.({ success: accepted });
      }
      else if (method === 'sdkCheckFollow') {
        session.checkFollowed(value.userId || '').then(followed => callback?.({ success: true, followed }))
          .catch((error: Error) => callback?.({ success: false, message: error.message }));
      } else if (method === 'sdkFollow') {
        session.updateFollow(value.userId || '', value.followed === true).then(() => callback?.({ success: true }))
          .catch((error: Error) => callback?.({ success: false, message: error.message }));
      } else if (method === 'sdkFans') {
        session.fetchFans(value.userId || '').then(fansCount => callback?.({ success: true, fansCount }))
          .catch((error: Error) => callback?.({ success: false, message: error.message }));
      }
      else if (method === 'sdkSendBarrage' || method === 'sdkLike') {
        const result = method === 'sdkSendBarrage' ? session.sendBarrage(value.message || '', value.operationId) : session.sendLike(value.count || 0);
        result.then(() => callback?.({ success: true })).catch((error: Error) => callback?.({ success: false, message: error.message }));
      } else callback?.({ success: false, message: 'Unsupported' });
      return null;
    }
    if (method === 'setAudienceSubscribed' && (typeof value.enabled !== 'boolean' ||
      typeof value.requestId !== 'number' || !Number.isSafeInteger(value.requestId))) {
      callback?.({ success: false, message: 'Invalid audience subscription' }); return null;
    }
    if (!this.nativeCallback) { callback?.({ success: false, accepted: false, message: 'Kotlin controller is not installed' }); return null; }
    if (this.pending.size >= 32) { callback?.({ success: false, accepted: false, message: 'Too many pending live commands' }); return null; }
    const id = `${++this.requestId}`;
    if (callback) {
      const pending = new PendingReply(callback);
      this.pending.set(id, pending);
      pending.timer = setTimeout(() => {
        if (this.pending.get(id) !== pending) return;
        this.pending.delete(id);
        pending.callback({ success: false, accepted: false, message: 'Live command timed out' });
      }, 20000);
    }
    if (method === 'setAudienceSubscribed') {
      this.nativeCallback({ type: 'command', method: method, requestId: id,
        enabled: value.enabled === true, audienceRequestId: value.requestId as number });
    } else this.nativeCallback({ type: 'command', method: method, requestId: id, message: value.message || '',
      operationId: method === 'sendBarrage' ? value.operationId : undefined });
    return null;
  }
  onDestroy(): void {
    if (this.destroyed) return;
    this.nativeCallback?.({ type: 'destroyed' });
    this.destroyed = true;
    this.stopReady?.(); this.stopReady = null;
    const session = this.session;
    this.session = null;
    if (session) GycLiveClient.leave(session).catch(() => {});
    this.pending.forEach(done => { clearTimeout(done.timer); done.callback({ success: false, accepted: false, message: 'View released' }); });
    this.pending.clear();
    this.nativeCallback = null; this.publicCallback = null;
    super.onDestroy();
  }
}
