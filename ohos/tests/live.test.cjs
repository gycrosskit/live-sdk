const assert = require('node:assert/strict');
const test = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const { randomUUID } = require('node:crypto');
const ts = require(process.env.TYPESCRIPT_PATH || '/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/ets/build-tools/ets-loader/node_modules/typescript');
const root = path.resolve(__dirname, '../live-native/src/main/ets');
const deferred = () => { let resolve, reject; const promise = new Promise((r, j) => { resolve = r; reject = j; }); return { promise, resolve, reject }; };
const tick = async () => { for (let i = 0; i < 24; i++) await Promise.resolve(); };

function fixture() {
  const calls = [];
  const timers = new Map();
  const playerEvents = new Set();
  const playerStates = new Set();
  let nextTimer = 0; let uuidCalls = 0;
  const identity = { user: '', status: 3 };
  let accountEvent = null;
  const login = { sdkAppID: 0, state: { loginStatus: 3 }, loginEventEmitter: { subscribe(target, callback) { accountEvent = callback; return () => { accountEvent = null; }; } },
    async login(app, user) { calls.push(['login', user]); this.sdkAppID = app; identity.user = user; identity.status = 1; this.state.loginStatus = 1; },
    async logout() { calls.push(['logout']); identity.user = ''; identity.status = 3; this.state.loginStatus = 3; },
    async setSelfInfo() {},
  };
  const source = () => ({ listeners: new Set(), values: [], getAllData() { return this.values; },
    getData(index) { return this.values[index] ?? null; }, totalCount() { return this.values.length; },
    registerDataChangeListener(value) { this.listeners.add(value); }, unregisterDataChangeListener(value) { this.listeners.delete(value); } });
  const barrage = { barrageState: { messageList: source(), isMessageDisable: false }, async sendTextMessage(message) { calls.push(['barrage', message]); if (barrage.pending) await barrage.pending.promise; } };
  const audience = { listeners: new Set(), liveAudienceState: { audienceCount: 0, audienceList: source(), messageBannedUserList: source() }, async fetchAudienceList() { calls.push(['fetchAudience']); if (this.fetchPending) await this.fetchPending.promise; },
    addLiveAudienceListener(value) { this.listeners.add(value); }, removeLiveAudienceListener(value) { this.listeners.delete(value); } };
  const likes = { async sendLike(count) { calls.push(['like', count]); if (likes.pending) await likes.pending.promise; }, addLikeListener() {}, removeLikeListener() {} };
  const friendship = { followed: false, fans: 9, resultCode: 0,
    async checkFollowType(ids) { calls.push(['checkFollow', ...ids]); return [{ userID: ids[0], resultCode: this.resultCode, followType: this.followed ? 3 : 2 }]; },
    async followUser(ids) { calls.push(['follow', ...ids]); this.followed = true; return [{ userID: ids[0], resultCode: this.resultCode }]; },
    async unfollowUser(ids) { calls.push(['unfollow', ...ids]); this.followed = false; return [{ userID: ids[0], resultCode: this.resultCode }]; },
    async getUserFollowInfo(ids) { return [{ userID: ids[0], resultCode: this.resultCode, followersCount: this.fans }]; },
  };
  const live = { listeners: new Set(), join: null, leaveError: null, liveState: { currentLive: { liveID: '' } },
    addLiveListListener(listener) { this.listeners.add(listener); },
    removeLiveListListener(listener) { this.listeners.delete(listener); },
    endLive(id) {
      for (const listener of this.listeners) listener.onLiveEnded(id);
      if (this.liveState.currentLive.liveID === id) this.liveState.currentLive = { liveID: '' };
    },
    async joinLive(id) {
      calls.push(['joinLive', id], ['join', id]); this.id = id;
      if (this.join) await this.join.promise;
      if (this.joinError) throw this.joinError;
      return this.liveState.currentLive = { liveID: id, liveName: id, notice: '', liveOwner: { userID: 'host', userName: '', avatarURL: '' }, ...this.override };
    },
    async leaveLive() {
      calls.push(['leaveLive', this.id], ['leave', this.id]);
      if (this.leaving) await this.leaving.promise;
      if (this.leaveError) throw this.leaveError;
      this.liveState.currentLive = { liveID: '' };
    },
    async fetchLiveInfo(id) { calls.push(['fetchInfo', id]); if (this.infoError) throw this.infoError; return { liveID: id, liveName: id, notice: '', liveOwner: { userID: 'host', userName: '', avatarURL: '' }, ...this.override }; },
  };

  const cloud = {
    callbacks: new Set(),
    addCallback(listener) { this.callbacks.add(listener); calls.push(['listen']); },
    removeCallback(listener) { this.callbacks.delete(listener); calls.push(['detach']); },
    setDefaultStreamRecvMode(audio, video) { calls.push(['recv', audio, video]); },
    enterRoom(params, scene) {
      calls.push(['enterRoom', { ...params }, scene]);
      const [listener] = this.callbacks;
      if (this.entering) this.entering.promise.then(result => listener.onEnterRoom(result));
      else listener.onEnterRoom(1);
    },
    exitRoom() {
      calls.push(['exitRoom']);
      const [listener] = this.callbacks;
      if (this.exiting) this.exiting.promise.then(() => listener.onExitRoom(0));
      else listener.onExitRoom(0);
    },
    muteRemoteAudio(id, mute) { calls.push(['mute', id, mute]); },
    setRemoteRenderParams() {},
    startRemoteView(...args) { calls.push(['startRemoteView', ...args]); },
    updateRemoteView(...args) { calls.push(['updateRemoteView', ...args]); },
    stopRemoteView(...args) { calls.push(['stopRemoteView', ...args]); },
  };
  const trtc = { getTRTCShareInstance() { calls.push(['cloud']); return cloud; },
    TRTCVideoStreamType: { TRTCVideoStreamTypeBig: 0 }, TRTCVideoFillMode: { TRTCVideoFillMode_Fit: 1 },
    TRTCParams: class {}, TRTCAppScene: { TRTCAppSceneLIVE: 1 }, TRTCRoleType: { TRTCRoleAudience: 21 },
    TRTCRenderParams: class {} };
  class Player {
    constructor() { calls.push(['newPlayer']); }
    state = { playbackStatus: 0 }; listener = null;
    setView(view) { this.view = view; }
    async joinChannel(id) { this.liveId = id; calls.push(['joinChannel', id], ['join', id]); if (live.join) await live.join.promise; if (live.joinError) throw live.joinError; }
    leaveChannel() { calls.push(['leaveChannel', this.liveId], ['leave', this.liveId]); if (live.leaveError) throw live.leaveError; }
    setVolume(value) { this.volume = value; calls.push(['volume', value]); }
    addListener(value) { this.listener = value; } removeListener() { this.listener = null; }
    startPlay(url) { calls.push(['play', url]); } stopPlay() { calls.push(['stop']); }
    getState() { return this.state; }
  }
  const modes = { SEAT_SINGLE: 0, SEI_MIXED: 1 };
  class RenderController {
    mode = modes.SEI_MIXED;
    surfaceId = '';
    getMode() { return this.mode; }
    applyLayout(layout) { this.mode = layout.mode; }
    onMixStreamViewCreated(id) { this.surfaceId = id; calls.push(['bindSurface', id]); }
    onMixStreamViewDisposed(id) { calls.push(['unbindSurface', id]); if (this.surfaceId === id) this.surfaceId = ''; }
  }
  const ability = { moveError: null, moveWait: null };
  const windowContext = { windowContext: true, async moveAbilityToBackground() { calls.push(['moveBackground']); if (ability.moveWait) await ability.moveWait.promise; if (ability.moveError) throw ability.moveError; } };
  class BaseView { hostContext = windowContext; getUIContext() { return { getHostContext: () => this.hostContext }; } setProp() { return false; } onDestroy() {} }
  const imListeners = new Set(); const groupListeners = new Set();
  const im = { getLoginUser: () => identity.user, getLoginStatus: () => identity.status,
    addSDKListener(value) { imListeners.add(value); }, removeSDKListener(value) { imListeners.delete(value); },
    addGroupListener(value) { groupListeners.add(value); }, removeGroupListener(value) { groupListeners.delete(value); } };
  const sdk = { AtomicPlayer: Player, AtomicLiveController: { create() { return new RenderController(); } },
    AtomicLiveView: class { constructor(controller) { this.controller = controller; } }, AtomicLiveViewType: { playView: 0 },
    BarrageStore: { create: () => barrage }, BarrageType: { TEXT: 0 }, LikeStore: { create: () => likes }, LikeListener: class {},
    LiveAudienceStore: { create: () => audience }, LiveAudienceListener: class {}, LiveListStore: { shared: () => live }, LiveListListener: class {},
    LoginStore: { shared: () => login }, LoginStatus: { LOGINED: 1 }, PlayerListener: class {}, PlayerPlaybackStatus: { PLAYING: 2 }, UserProfile: class {},
    V2TIMManager: { getFriendshipManager: () => friendship, getInstance: () => im },
    EngineBridge: {
      subscribe(channel, handler) {
        if (channel === 'AtomicPlayer.stateChanged') playerStates.add(handler);
        else { assert.equal(channel, 'AtomicPlayer.event'); playerEvents.add(handler); }
        return handler;
      },
      unsubscribe(handler) {
        if (playerStates.delete(handler)) return;
        assert.equal(playerEvents.delete(handler), true); calls.push(['unsubscribePlayerEvent']);
      },
    },
  };
  const pip = { supported: true, autoLoad: true, autoStop: true, controllers: [], createWait: null, startWait: null,
    PiPState: { ABOUT_TO_START: 1, STARTED: 2, ABOUT_TO_STOP: 3, STOPPED: 4, ABOUT_TO_RESTORE: 5, ERROR: 6 },
    PiPTemplateType: { VIDEO_LIVE: 3 },
    isPiPEnabled() { return this.supported; },
    async create(config) {
      calls.push(['createPiP', config]); if (this.createWait) await this.createWait.promise;
      const controller = { listener: null,
        on(type, callback) { this.listener = callback; }, off() { this.listener = null; },
        setAutoStartEnabled(enabled) { calls.push(['autoPiP', enabled]); },
        async startPiP() { calls.push(['startPiP']); this.emit(1); if (pip.startWait) await pip.startWait.promise; },
        async stopPiP() { calls.push(['stopPiP']); this.emit(3); if (pip.autoStop) this.emit(4); },
        emit(state) { this.listener?.(state, 'test'); },
      };
      this.controllers.push(controller); return controller;
    },
  };
  const cache = new Map();
  function load(name) {
    if (cache.has(name)) return cache.get(name);
    const result = ts.transpileModule(fs.readFileSync(path.join(root, name + '.ets'), 'utf8'), {
      compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2021, experimentalDecorators: true }, reportDiagnostics: true });
    assert.equal(result.diagnostics.filter(d => d.category === ts.DiagnosticCategory.Error).length, 0);
    const module = { exports: {} };
    vm.runInNewContext(result.outputText, { module, exports: module.exports, require(name) {
      if (name === '@tencentcloud/atomicxcore') return sdk;
      if (name.endsWith('/AtomicLiveControllerImpl')) return { AtomicLiveControllerImpl: RenderController };
      if (name.endsWith('/AtomicSeatLayout')) return { AtomicViewListMode: modes };
      if (name === '@tencentcloud/liteavsdk_professional') return trtc;
      if (name === '@kit.AbilityKit') return {};
      if (name === '@kit.ArkTS') return { util: { generateRandomUUID: () => { uuidCalls++; return randomUUID(); }, TextDecoder: { create: () => ({ decodeWithStream: bytes => new TextDecoder().decode(bytes) }) } } };
      if (name === '@kit.PerformanceAnalysisKit') return { hilog: { warn(_domain, _tag, message) { if (message.startsWith('AUTO')) calls.push(['autoWarning']); if (message.startsWith('TRTC 退出')) calls.push(['exitWarning']); }, info() {} } };
      if (name === '@tencentcloud/imsdk') return { V2TIMManager: { getInstance: () => im } };
      if (name === '@kuikly-open/render') return { KuiklyRenderBaseView: BaseView, KuiklyRenderBaseModule: class { onDestroy() {} } };
      if (name === '@ohos.PiPWindow') return { default: pip };
      if (name === '@ohos.arkui.node') return { ComponentContent: class {} };
      if (name === './LiveComponent') return { createGycLiveView() {} };
      return load(name.replace('./', ''));
    }, XComponentController: class { surfaceId = ''; getXComponentSurfaceId() { return this.surfaceId; } }, Observed: value => value, setInterval(fn) { const id = ++nextTimer; timers.set(id, fn); return id; }, clearInterval(id) { timers.delete(id); },
      setTimeout(fn, ms) { const id = ++nextTimer; fn.ms = ms; timers.set(id, fn); return id; }, clearTimeout(id) { timers.delete(id); },
      Map, Set, Number, Promise, Error, encodeURIComponent }, { filename: name + '.ets' });
    cache.set(name, module.exports); return module.exports;
  }
  const { GycLiveClient: client, NativeLiveSession: Session } = load('GycLiveClient');
  const { GycLiveView } = load('GycLiveView');
  const { GycLiveModule: Module } = load('GycLiveModule');
  class View extends GycLiveView {
    call(method, params, callback) {
      const before = this.pictureInPictureSurface;
      const result = super.call(method, params, callback);
      if (method === 'sdkJoin' && this.surfaceController.surfaceId) {
        this.session?.audienceRenderer?.onMixStreamViewCreated(this.surfaceController.surfaceId);
      }
      const surface = this.pictureInPictureSurface;
      if (method === 'enterPictureInPicture' && surface && surface !== before && pip.autoLoad) {
        surface.controller.surfaceId = `pip-${surface.request}`;
        this.pictureInPictureSurfaceLoaded(surface);
      }
      return result;
    }
  }
  return { client, cloud, Session, View, Module, imListeners, groupListeners, uuidCalls: () => uuidCalls, modes, calls, timers, identity, login, live, barrage, audience, pip, ability, windowContext, friendship, likes, playerEvents,
    playerStates,
    playerState(id, state = { property: 'playbackStatus', playbackStatus: 2 }) {
      for (const handler of [...playerStates]) handler(id, JSON.stringify(state));
    },
    playerEvent(id, event) { for (const handler of [...playerEvents]) handler(id, JSON.stringify(event)); },
    accountExpired() { accountEvent?.(); } };
}

function pendingAudienceFetches(f) {
  const requests = [];
  f.audience.fetchAudienceList = async () => {
    f.calls.push(['fetchAudience']);
    const request = deferred(); requests.push(request);
    const users = await request.promise;
    const source = f.audience.liveAudienceState.audienceList;
    source.values = users;
    for (const listener of source.listeners) listener.onDataReloaded();
  };
  return requests;
}

test('owned login does not wait for user profile; owned logout cleans the actual identity', async () => {
  const f = fixture(); f.login.setSelfInfo = () => new Promise(() => {});
  await f.client.login(123, 'viewer', 'sig', {});
  assert.equal(f.client.isReady(), true);
  await f.client.logout();
  assert.equal(f.client.isReady(), false); assert.equal(f.identity.user, '');
});

test('foreign user/app is rejected; borrowed identity survives logout', async () => {
  const f = fixture(); f.identity.user = 'external'; f.identity.status = 1; f.login.sdkAppID = 123;
  await assert.rejects(f.client.login(123, 'viewer', 'sig', {}), /Foreign/);
  await assert.rejects(f.client.login(456, 'external', 'sig', {}), /Foreign/);
  f.login.sdkAppID = 0;
  await assert.rejects(f.client.login(123, 'external', 'sig', {}), /Foreign/);
  f.login.sdkAppID = 123;
  await f.client.login(123, 'external', 'sig', {});
  await f.client.logout();
  assert.equal(f.identity.user, 'external'); assert.equal(f.calls.some(c => c[0] === 'logout'), false);
});

test('preview is muted and never joins the complete live room; stop clears the state timer', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {});
  const events = []; const session = new f.Session('room-A', 1, true, event => events.push(event));
  await f.client.enter(session);
  assert.equal(session.player.volume, 0);
  assert.equal(f.calls.some(c => c[0] === 'join'), false);
  assert.equal(f.calls.some(c => c[0] === 'play' && c[1] === 'livekit://liveid=room-A'), true);
  session.player.state.playbackStatus = 2; [...f.timers.values()][0]();
  assert.equal(events.at(-1).state, 'PLAYING');
  assert.equal(f.playerEvents.size, 0);
  const listener = session.player.listener;
  listener.playerError(-1001, 'preview failed');
  assert.deepEqual({ ...events.at(-1) }, { type: 'previewState', state: 'FAILED', code: -1001, message: 'preview failed', generation: 1 });
  await f.client.leave(session); assert.equal(f.timers.size, 0);
  assert.equal(session.player.listener, null);
  const count = events.length;
  listener.playerError(-1002, 'late');
  assert.equal(events.length, count);
  assert.equal(f.calls.some(c => c[0] === 'leave'), false);
});

test('release while joining waits for join, then submits leave before the next room', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {});
  f.live.join = deferred();
  const a = new f.Session('A', 1, false, () => {});
  const entering = f.client.enter(a); const failed = assert.rejects(entering, /released/);
  await tick(); const leaving = f.client.leave(a);
  const b = new f.Session('B', 2, false, () => {}); const next = f.client.enter(b);
  await tick(); assert.equal(f.calls.filter(c => c[0] === 'join').length, 1);
  f.live.join.resolve(); await failed; await leaving; await next;
  assert.deepEqual(f.calls.filter(c => c[0] === 'join' || c[0] === 'leave'), [['join', 'A'], ['leave', 'A'], ['join', 'B']]);
  await f.client.leave(b);
});

test('SDK dataset callbacks publish updated barrage contents', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {});
  const events = []; const session = new f.Session('A', 1, false, event => events.push(event));
  await f.client.enter(session); session.observe();
  const source = f.barrage.barrageState.messageList;
  const listener = [...source.listeners][0];
  source.values = [{ sequence: 1, timestampInSecond: 1, sender: { userID: 'u', userName: 'viewer', avatarURL: '' },
    messageType: 0, textContent: 'first', businessID: '', data: '' }];
  listener.onDataAdded(0);
  assert.equal(events.filter(e => e.type === 'messages').at(-1).messages[0].content, 'first');
  source.values[0].textContent = 'updated'; listener.onDatasetChange([]);
  assert.equal(events.filter(e => e.type === 'messages').at(-1).messages[0].content, 'updated');
  await f.client.leave(session); assert.equal(source.listeners.size, 0);
});

test('cumulative barrage datasets emit only new identities across member events and reconnects', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {});
  const events = []; const session = new f.Session('A', 1, false, event => events.push(event));
  await f.client.enter(session); session.observe();
  const source = f.barrage.barrageState.messageList;
  const listener = [...source.listeners][0];
  const message = sequence => ({ sequence, timestampInSecond: sequence, sender: { userID: 'u', userName: 'viewer', avatarURL: '' },
    messageType: 0, textContent: `message-${sequence}`, businessID: '', data: '' });
  source.values = Array.from({ length: 200 }, (_, index) => message(index + 1));
  listener.onDataReloaded();
  const batches = () => events.filter(event => event.type === 'messages');
  assert.equal(batches().at(-1).messages.length, 200);
  [...f.audience.listeners][0].onAudienceJoined({ userID: 'member', userName: 'Member', avatarURL: '' });
  const count = batches().length;
  listener.onDatasetChange([]); session.observe();
  assert.equal(batches().length, count, 'an unchanged dataset must not replay messages evicted from the UI window');
  assert.equal(events.filter(event => event.type === 'memberChanged').length, 1);
  source.values.push(message(201), message(201)); listener.onDataAdded(200);
  assert.equal(batches().at(-1).messages.length, 1);
  assert.equal(batches().at(-1).messages[0].sequence, 201);
  source.values = []; listener.onDataReloaded();
  source.values = [message(201)]; listener.onDataReloaded();
  assert.equal(batches().length, count + 2, 'a reset source can emit an identity from its previous list again');
  source.values = [{ ...message(1), timestampInSecond: 202, businessID: 'business|id', data: 'payload|data' }];
  listener.onDataReloaded();
  assert.equal(batches().at(-1).messages[0].timestampSeconds, 202, 'reused sequence after reconnect remains a new identity');
  const current = source.values[0];
  const getAllData = source.getAllData;
  let fullReads = 0;
  source.getAllData = () => { fullReads++; return getAllData.call(source); };
  source.values.push({ ...current, businessID: 'business', data: 'id|payload|data' });
  listener.onDataAdded(1);
  assert.equal(batches().at(-1).messages.length, 1, 'structured identity must keep business and payload fields distinct');
  assert.equal(fullReads, 0, 'a confirmed single tail append needs only an indexed read');
  source.values.unshift(message(80));
  listener.onDataAdded(0);
  assert.equal(fullReads, 1, 'a non-tail addition must reconcile the window');
  assert.equal(batches().at(-1).messages[0].sequence, 80);
  await f.client.leave(session);
});

test('released barrage cannot report success and old events stop reaching the observer', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {});
  const events = []; const session = new f.Session('A', 1, false, event => events.push(event));
  await f.client.enter(session); session.observe();
  f.barrage.pending = deferred(); const sending = session.sendBarrage('hello'); const failed = assert.rejects(sending, /released/);
  const [listener] = f.playerEvents;
  await f.client.leave(session); const count = events.length;
  listener('A', '{"type":"onLiveEnded"}'); listener('A', '{"type":"onPlayerError","message":"late"}');
  f.barrage.pending.resolve(); await failed;
  assert.equal(events.length, count); assert.equal(f.barrage.barrageState.messageList.listeners.size, 0);
});

test('initial unmuted state and audience counts do not impersonate mute changes', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {});
  const events = []; const session = new f.Session('A', 1, false, event => events.push(event));
  await f.client.enter(session); session.observe();
  const tickState = [...f.timers.values()][0];
  const muteEvents = () => events.filter(event => event.type === 'messageDisabled').map(event => event.disabled);
  f.audience.liveAudienceState.audienceCount = 2; tickState();
  assert.deepEqual(muteEvents(), []);
  const listener = [...f.audience.listeners][0];
  listener.onAudienceMessageDisabled({ userID: 'other' }, true);
  assert.deepEqual(muteEvents(), []);
  listener.onAudienceMessageDisabled({ userID: 'viewer' }, true); tickState();
  f.audience.liveAudienceState.audienceCount = 3; tickState();
  assert.deepEqual(muteEvents(), [true]);
  listener.onAudienceMessageDisabled({ userID: 'viewer' }, false); tickState();
  assert.deepEqual(muteEvents(), [true, false]);
  f.barrage.barrageState.isMessageDisable = true; tickState(); tickState();
  f.barrage.barrageState.isMessageDisable = false; tickState();
  assert.deepEqual(muteEvents(), [true, false, true, false]);
  await f.client.leave(session);
});

test('owner admin and audience membership callbacks retain semantic data and stop after release', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {});
  const events = []; const session = new f.Session('A', 1, false, event => events.push(event));
  await f.client.enter(session); session.observe();
  const listener = [...f.audience.listeners][0];
  const user = { userID: 'member', userName: 'name', avatarURL: 'avatar' };
  for (const role of ['Owner', 'Admin', 'Audience']) {
    listener['on' + role + 'Joined'](user); listener['on' + role + 'Left'](user);
  }
  const members = events.filter(event => event.type === 'memberChanged');
  assert.deepEqual(members.map(event => event.joined), [true, false, true, false, true, false]);
  assert.ok(members.every(event => event.user.id === 'member' && event.user.name === 'name' && event.user.avatarUrl === 'avatar' && event.timestampSeconds > 0));
  assert.equal(events.some(event => event.type === 'messageDisabled'), false);
  await f.client.leave(session);
  listener.onAudienceJoined(user);
  assert.equal(events.filter(event => event.type === 'memberChanged').length, 6);
});

test('initial mute waits for common joined acknowledgement and repeated observation does not duplicate it', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {}); f.client.setForeground(true);
  f.barrage.barrageState.isMessageDisable = true;
  const events = []; const view = new f.View(); view.attach(); view.setProp('nativeLiveEvent', event => events.push(event));
  let joined; view.call('sdkJoin', JSON.stringify({ generation: 1, liveId: 'A' }), reply => joined = reply);
  await tick(); assert.equal(joined.success, true);
  assert.equal(events.some(event => event.type === 'messageDisabled'), false);
  assert.equal(f.audience.listeners.size, 0);
  view.call('sdkObserve', JSON.stringify({ generation: 1 }), null);
  view.call('sdkObserve', JSON.stringify({ generation: 1 }), null);
  assert.deepEqual(events.filter(event => event.type === 'messageDisabled').map(event => event.disabled), [true]);
  view.onDestroy(); await tick(); assert.equal(f.audience.listeners.size, 0);
});

test('a synchronous leave exception reports failure without blocking the next room', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {});
  const a = new f.Session('A', 1, false, () => {}); await f.client.enter(a);
  f.live.leaveError = new Error('native leave failed');
  await assert.rejects(f.client.leave(a), /native leave failed/);
  assert.equal(f.client.isReady(), true);
  f.live.leaveError = null;
  const b = new f.Session('B', 2, false, () => {}); await f.client.enter(b);
  assert.deepEqual(f.calls.filter(c => c[0] === 'join' || c[0] === 'leave'), [['join', 'A'], ['leave', 'A'], ['join', 'B']]);
  await f.client.leave(b);
});

test('native view forwards configuration and commands, settles pending replies on destroy', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {}); f.client.setForeground(true);
  const events = []; const view = new f.View();
  view.setProp('nativeLiveEvent', event => events.push(event)); view.setProp('room', JSON.stringify({ liveId: 'A' })); view.attach();
  assert.equal(events.at(-1).visible, true);
  let result; view.call('sendBarrage', JSON.stringify({ message: 'hello' }), value => result = value);
  assert.equal(events.at(-1).method, 'sendBarrage'); assert.equal(result, undefined);
  view.onDestroy(); assert.equal(result.success, false);
  view.onDestroy();
});

test('foreground changes gate playback without losing the prepared account', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {});
  const events = []; const view = new f.View(); view.setProp('nativeLiveEvent', e => events.push(e)); view.attach();
  f.client.setForeground(true); assert.equal(events.at(-1).visible, true);
  f.client.setForeground(false); assert.equal(events.at(-1).visible, false); assert.equal(f.client.isReady(), true);
  view.onDestroy();
});

test('expired credentials close the account gate immediately', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {});
  f.accountExpired(); assert.equal(f.client.isReady(), false);
  await f.client.logout(); assert.equal(f.identity.user, '');
});

test('join failure still leaves; a throwing media cleanup does not skip SDK leave', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {});
  f.live.join = deferred(); const a = new f.Session('A', 1, false, () => {});
  const joining = f.client.enter(a); const failed = assert.rejects(joining, /bad room/);
  await tick(); f.live.join.reject(new Error('bad room')); await failed;
  assert.equal(f.calls.some(c => c[0] === 'leave'), false);
  await f.client.leave(a);
  assert.equal(f.calls.filter(c => c[0] === 'leave').length, 1);
  f.live.join = null;
  const b = new f.Session('B', 2, false, () => {}); await f.client.enter(b);
  b.player.stopPlay = () => { throw new Error('native stop'); };
  await assert.rejects(f.client.leave(b), /cleanup failed/);
  assert.equal(f.calls.filter(c => c[0] === 'leave').length, 2);
});

test('missing room keeps its original join error, settles leave, and permits login and a later live room', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {}); f.client.setForeground(true);
  const events = []; const view = new f.View(); view.setProp('nativeLiveEvent', e => events.push(e)); view.attach();
  f.live.join = deferred();
  let result;
  view.call('sdkJoin', JSON.stringify({ generation: 1, liveId: 'ended' }), value => result = value);
  await tick(); f.live.join.reject(Object.assign(new Error('room not exist'), { code: 100004 }));
  await tick();
  assert.equal(result.code, 100004); assert.equal(result.message, 'room not exist');
  assert.equal(f.client.isReady(), true);
  assert.equal(events.some(e => e.type === 'visibility' && e.ready === false), false);
  let left; view.call('sdkLeave', JSON.stringify({ generation: 1 }), value => left = value); await tick();
  assert.equal(left.success, true); assert.equal(f.calls.filter(c => c[0] === 'leave').length, 1);
  f.live.join = null;
  await f.client.login(123, 'viewer', 'sig', {});
  let next; view.call('sdkJoin', JSON.stringify({ generation: 2, liveId: 'running' }), value => next = value); await tick();
  assert.equal(next.success, true); assert.equal(f.calls.some(c => c[0] === 'play' && c[1] === 'livekit://liveid=running'), true);
  view.onDestroy(); await tick();
});

test('closing a session before it attempts to join never calls player leave', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {});
  const session = new f.Session('A', 1, false, () => {});
  await f.client.leave(session);
  await assert.rejects(f.client.enter(session), /released/);
  assert.equal(f.calls.some(c => c[0] === 'join' || c[0] === 'leave'), false);
});

test('joins and leaves only enter the async bridge with liveEvent registered', async () => {
  const f = fixture(); const { view, events } = await joinedView(f, true);
  view.call('sdkObserve', '{"generation":1}', null); await tick();
  const [listener] = f.audience.listeners;
  const user = { userID: 'member', userName: 'Member', avatarURL: '' };
  listener.onAudienceJoined(user);
  listener.onAudienceLeft(user);
  view.setProp('liveEvent', () => {});
  listener.onAudienceJoined(user);
  listener.onAudienceLeft(user);
  assert.deepEqual(events.filter(e => e.type === 'memberChanged').map(e => e.joined), [true, false]);
  view.onDestroy(); await tick();
});

test('memberChanged drops missing listeners and stale or ended sessions without suppressing liveEnded', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {}); f.client.setForeground(true);
  const view = new f.View(); view.attach();
  view.call('sdkJoin', JSON.stringify({ generation: 2, liveId: 'B' }), () => {});
  await tick();
  const publish = (generation, type) => view.call('publish', JSON.stringify({ generation, event: { type } }), null);
  publish(2, 'memberChanged');
  const events = []; view.setProp('liveEvent', e => events.push(e.type));
  publish(1, 'memberChanged');
  publish(2, 'memberChanged');
  f.live.endLive('B');
  publish(2, 'memberChanged');
  publish(2, 'liveEnded');
  assert.deepEqual(events, ['memberChanged', 'liveEnded']);
  view.onDestroy(); await tick();
});

test('SDK view rejects a stale leave and suppresses old snapshot publication', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {}); f.client.setForeground(true);
  const view = new f.View(); view.attach(); const events = []; view.setProp('liveEvent', e => events.push(e));
  let result; view.call('sdkJoin', JSON.stringify({ generation: 2, liveId: 'B' }), r => result = r);
  await tick(); assert.equal(result.success, true);
  let stale; view.call('sdkLeave', JSON.stringify({ generation: 1 }), r => stale = r);
  assert.equal(stale.success, false); assert.equal(view.session.liveId, 'B');
  view.call('publish', JSON.stringify({ generation: 2, event: { type: 'snapshot', room: 'B' } }), null);
  view.call('publish', JSON.stringify({ generation: 1, event: { type: 'snapshot', room: 'A' } }), null);
  assert.deepEqual(events.map(e => e.room), ['B']);
  view.onDestroy(); await tick(); assert.equal(f.timers.size, 0);
});

test('public command timeout settles once and ignores the late completion', async () => {
  const f = fixture(); const view = new f.View(); const events = []; const results = [];
  view.setProp('nativeLiveEvent', e => events.push(e));
  view.call('sendBarrage', JSON.stringify({ message: 'hello' }), r => results.push(r));
  const id = events.at(-1).requestId; [...f.timers.values()][0]();
  view.call('complete', JSON.stringify({ requestId: id, success: true }), null);
  assert.equal(results.length, 1); assert.equal(results[0].success, false);
  view.onDestroy();
});


test('full watch uses one AtomicPlayer channel with sound and the same view, without manual TRTC', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {});
  const events = []; const session = new f.Session('A', 1, false, e => events.push(e), undefined, false, false, 'ATOMIC_PLAYER');
  await f.client.enter(session); session.observe();
  assert.equal(session.player.volume, 100); assert.equal(session.player.view, session.view);
  assert.equal(session.player.listener, null);
  assert.equal(f.playerEvents.size, 1);
  assert.deepEqual(f.calls.filter(c => ['join', 'fetchInfo', 'play'].includes(c[0])), [['join', 'A'], ['fetchInfo', 'A'], ['play', 'livekit://liveid=A']]);
  f.playerEvent('A', { type: 'onPlayerError', code: -1001, message: 'play failed' });
  f.playerEvent('A', { type: 'onLiveEnded' }); f.playerEvent('A', { type: 'onKickedOut', message: 'kicked' });
  assert.deepEqual(events.filter(e => ['playbackError', 'ended', 'kickedOut'].includes(e.type)).map(e => e.type), ['playbackError', 'ended']);
  const [oldListener] = f.playerEvents;
  await f.client.leave(session); const count = events.length; oldListener('A', '{"type":"onLiveEnded"}');
  assert.equal(events.length, count);
  assert.deepEqual(f.calls.filter(c => c[0] === 'leave'), [['leave', 'A']]);
});

test('local cleanup and public leave submission precede the next room; old events stay isolated', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {});
  const events = [];
  const nextEvents = [];
  const presentation = deferred();
  const a = new f.Session('A', 1, false, e => events.push(e), () => presentation.promise, false, false, 'ATOMIC_PLAYER'); await f.client.enter(a);
  const [oldListener] = f.playerEvents;
  const leaving = f.client.leave(a);
  const b = new f.Session('B', 2, false, e => nextEvents.push(e), undefined, false, false, 'ATOMIC_PLAYER'); const entering = f.client.enter(b);
  await tick(); assert.equal(f.calls.filter(c => c[0] === 'join').length, 1);
  assert.equal(f.calls.some(c => c[0] === 'leave'), false);
  presentation.resolve(); await leaving; await entering;
  assert.deepEqual(f.calls.filter(c => ['join', 'stop', 'leave', 'unsubscribePlayerEvent'].includes(c[0])),
    [['join', 'A'], ['unsubscribePlayerEvent'], ['stop'], ['leave', 'A'], ['join', 'B']]);
  oldListener('A', '{"type":"onPlayerError","message":"stale error"}');
  f.playerEvent('A', { type: 'onKickedOut', message: 'stale kick' });
  f.playerEvent('A', { type: 'onLiveEnded' });
  f.playerEvent('A', { type: 'onPlayerError', code: -1, message: 'stale error' });
  f.playerEvent('', { type: 'onLiveEnded' });
  await f.client.leave(a);
  assert.deepEqual(events, []);
  assert.deepEqual(nextEvents, []);
  f.playerEvent('B', { type: 'onKickedOut', message: 'kick B' });
  assert.equal(nextEvents.length, 1);
  assert.equal(nextEvents[0].type, 'kickedOut');
  assert.equal(nextEvents[0].message, 'kick B');
  assert.equal(b.closed, false);
  assert.deepEqual(f.calls.filter(c => c[0] === 'leave'), [['leave', 'A']]);
  await f.client.leave(b);
});

test('the official renderer keeps the SDK view and its own XComponentController', async () => {
  const f = fixture(); const { view } = await joinedView(f);
  const parameters = view.playerViewParameters(view.session);
  assert.equal(parameters.view, view.session.view);
  assert.equal(parameters.mixSurfaceController, view.surfaceController);
  view.onDestroy(); await tick();
});

async function joinedView(f, audienceDelta = false) {
  await f.client.login(123, 'viewer', 'sig', {}); f.client.setForeground(true);
  const view = new f.View(); const events = []; view.setProp('nativeLiveEvent', e => events.push(e)); view.attach();
  view.surfaceController.surfaceId = 'surface';
  view.call('sdkJoin', JSON.stringify({ generation: 1, liveId: 'A', audienceDelta, playbackMode: 'ATOMIC_PLAYER' }), null); await tick();
  return { view, events };
}

test('PiP uses a dedicated Surface and acceptance does not impersonate actual state', async () => {
  const f = fixture(); const { view, events } = await joinedView(f);
  const changed = []; let closed = 0; const unsubscribe = f.client.observePictureInPicture(e => changed.push(e), () => closed++);
  view.call('updatePictureInPicture', JSON.stringify({ enabled: true }), null);
  let reply; view.call('enterPictureInPicture', '{"wideContent":true}', r => reply = r); await tick();
  assert.equal(reply.accepted, true);
  assert.deepEqual(changed, [false]); assert.equal(events.some(e => e.type === 'pictureInPictureChanged'), false);
  const config = f.calls.find(c => c[0] === 'createPiP')[1];
  assert.equal(config.componentController, view.pictureInPictureSurface.controller);
  assert.notEqual(config.componentController, view.surfaceController); assert.equal(config.context.windowContext, true);
  assert.equal(config.contentWidth, 1280); assert.equal(config.contentHeight, 720);
  assert.equal(view.pictureInPictureAspect, 16 / 9);
  assert.equal(view.playerViewParameters(view.session).mixSurfaceController, view.surfaceController);
  f.pip.controllers[0].emit(f.pip.PiPState.STARTED);
  assert.deepEqual(changed, [false, true]);
  assert.equal(events.filter(e => e.type === 'pictureInPictureChanged').at(-1).enabled, true);
  assert.equal(f.calls.filter(c => c[0] === 'play').length, 1);
  assert.equal(f.calls.some(c => ['enterRoom', 'exitRoom', 'updateRemote'].includes(c[0])), false);
  f.pip.controllers[0].emit(f.pip.PiPState.STOPPED);
  assert.equal(view.pictureInPictureAspect, -1);
  assert.deepEqual(changed, [false, true, false]); assert.equal(closed, 1);
  unsubscribe(); view.onDestroy(); await tick();
});

test('restoring after SDK texture recreation binds the latest fullscreen output without restarting playback', async () => {
  const f = fixture(); const { view } = await joinedView(f);
  view.call('enterPictureInPicture', '{"wideContent":true}', null); await tick();
  const surface = view.pictureInPictureSurface;
  f.pip.controllers[0].emit(2);
  view.setVisible(false);
  view.session.audienceRenderer.onMixStreamViewCreated('new-texture');
  view.session.audienceRenderer.onMixStreamViewDisposed('surface');
  assert.equal(view.session.audienceRenderer.surfaceId, surface.surfaceId);
  await f.client.restorePictureInPicture();
  assert.equal(view.pictureInPictureSurface, surface);
  view.setVisible(true);
  assert.equal(view.session.audienceRenderer.surfaceId, 'new-texture');
  assert.equal(view.pictureInPictureSurface, null);
  view.call('enterPictureInPicture', '{"wideContent":true}', null); await tick();
  const next = view.pictureInPictureSurface;
  assert.notEqual(next.controller, surface.controller);
  view.pictureInPictureSurfaceDestroyed(surface);
  assert.equal(view.session.audienceRenderer.surfaceId, next.surfaceId);
  assert.equal(f.calls.filter(c => c[0] === 'join').length, 1);
  assert.equal(f.calls.filter(c => c[0] === 'play').length, 1);
  view.onDestroy(); await tick();
});

test('leaving while waiting for PiP Surface does not hold the next room or accept a stale load', async () => {
  const f = fixture(); const { view } = await joinedView(f); f.pip.autoLoad = false;
  let reply;
  view.call('enterPictureInPicture', '{"wideContent":true}', r => reply = r);
  const surface = view.pictureInPictureSurface; await tick();
  assert.equal(f.pip.controllers.length, 0);
  view.call('sdkLeave', '{"generation":1}', null);
  view.call('sdkJoin', '{"generation":2,"liveId":"B"}', null);
  await tick(); await tick();
  surface.controller.surfaceId = 'late'; view.pictureInPictureSurfaceLoaded(surface); await tick();
  assert.equal(reply.accepted, false);
  assert.equal(f.pip.controllers.length, 0);
  assert.deepEqual(f.calls.filter(c => c[0] === 'join'), [['join', 'A'], ['join', 'B']]);
  assert.equal(f.calls.some(c => c[0] === 'bindSurface' && c[1] === 'late'), false);
  view.onDestroy(); await tick();
});

test('a change to per-seat playback restores the room and rejects system PiP in that mode', async () => {
  const f = fixture(); const { view } = await joinedView(f);
  view.call('enterPictureInPicture', '{"wideContent":true}', null); await tick(); f.pip.controllers[0].emit(2);
  view.session.audienceRenderer.applyLayout({ mode: f.modes.SEAT_SINGLE }); await tick();
  assert.equal(view.pictureInPictureSurface, null);
  assert.equal(f.calls.filter(c => c[0] === 'stopPiP').length, 1);
  assert.equal(f.calls.filter(c => c[0] === 'leave').length, 0);
  let reply;
  view.call('enterPictureInPicture', '{"wideContent":true}', r => reply = r); await tick();
  assert.equal(reply.accepted, false);
  assert.equal(f.pip.controllers.length, 1);
  view.onDestroy(); await tick();
});

test('PiP protects entering and active background playback, but a real close drops that protection', async () => {
  const f = fixture(); const { view, events } = await joinedView(f); f.pip.startWait = deferred();
  view.call('enterPictureInPicture', '{"wideContent":true}', null); await tick(); view.setVisible(false); f.client.setForeground(false);
  assert.equal(events.filter(e => e.type === 'visibility').at(-1).visible, true);
  f.pip.startWait.resolve(); await tick(); f.pip.controllers[0].emit(f.pip.PiPState.STARTED);
  assert.equal(events.filter(e => e.type === 'visibility').at(-1).visible, true);
  f.pip.controllers[0].emit(f.pip.PiPState.STOPPED);
  assert.equal(events.filter(e => e.type === 'visibility').at(-1).visible, false);
  view.onDestroy(); await tick();
});

test('system restore survives STOPPED before foreground and visible area restoration without reporting close', async () => {
  const f = fixture(); const { view, events } = await joinedView(f);
  let closed = 0; f.client.observePictureInPicture(() => {}, () => closed++);
  view.call('enterPictureInPicture', '{"wideContent":true}', null); await tick(); const controller = f.pip.controllers[0]; controller.emit(2);
  view.setVisible(false); f.client.setForeground(false);
  await assert.rejects(f.client.restorePictureInPicture(), /not ready/);
  controller.emit(5); controller.emit(4);
  assert.equal(view.pictureInPictureAspect, 16 / 9);
  assert.equal(events.filter(e => e.type === 'visibility').at(-1).visible, true);
  f.client.setForeground(true);
  assert.equal(events.filter(e => e.type === 'visibility').at(-1).visible, true);
  view.setVisible(true); assert.equal(closed, 0);
  assert.equal(view.pictureInPictureAspect, -1);
  assert.equal(events.filter(e => e.type === 'pictureInPictureChanged').at(-1).enabled, false);
  assert.equal(f.calls.some(c => c[0] === 'stopRemote'), false);
  view.onDestroy(); await tick();
});

test('foreground restore stops PiP while keeping the current video and session; duplicate enter is rejected', async () => {
  const f = fixture(); const { view } = await joinedView(f);
  view.call('enterPictureInPicture', '{"wideContent":true}', null); await tick(); f.pip.controllers[0].emit(2);
  let duplicate; view.call('enterPictureInPicture', '{"wideContent":true}', r => duplicate = r); await tick();
  assert.equal(duplicate.accepted, false);
  await f.client.restorePictureInPicture();
  assert.equal(view.session.closed, false); assert.equal(f.calls.some(c => c[0] === 'leave' || c[0] === 'stopRemote'), false);
  view.onDestroy(); await tick();
});

test('release during PiP creation prevents a late start and logout still settles the business leave', async () => {
  const f = fixture(); const { view } = await joinedView(f); f.pip.createWait = deferred();
  let reply; view.call('enterPictureInPicture', '{"wideContent":true}', r => reply = r); await tick();
  const loggingOut = f.client.logout(); await tick();
  assert.equal(f.calls.some(c => c[0] === 'leave'), false);
  f.pip.createWait.resolve(); await loggingOut; await tick();
  assert.equal(reply.accepted, false); assert.equal(f.calls.some(c => c[0] === 'startPiP'), false);
  assert.equal(f.calls.filter(c => c[0] === 'leave').length, 1); assert.equal(f.pip.controllers[0].listener, null);
  view.onDestroy(); await tick();
});

test('release waits for pending PiP start and actual STOPPED before allowing the next room', async () => {
  const f = fixture(); const { view, events } = await joinedView(f); f.pip.startWait = deferred(); f.pip.autoStop = false;
  let reply; view.call('enterPictureInPicture', '{"wideContent":true}', r => reply = r); await tick();
  const controller = f.pip.controllers[0]; const oldCallback = controller.listener;
  const surface = view.pictureInPictureSurface;
  view.call('sdkLeave', JSON.stringify({ generation: 1 }), null);
  view.call('sdkJoin', JSON.stringify({ generation: 2, liveId: 'B' }), null); await tick();
  assert.equal(f.calls.filter(c => c[0] === 'join').length, 1);
  f.pip.startWait.resolve(); await tick(); await tick();
  assert.equal(f.calls.filter(c => c[0] === 'stopPiP').length, 1);
  assert.equal(f.calls.some(c => c[0] === 'leave'), false);
  assert.equal(view.pictureInPictureSurface, surface);
  assert.equal(surface.session.audienceRenderer.surfaceId, surface.surfaceId);
  const actualEvents = events.filter(e => e.type === 'pictureInPictureChanged').length;
  controller.emit(2);
  assert.equal(events.filter(e => e.type === 'pictureInPictureChanged').length, actualEvents);
  controller.emit(4); await tick(); await tick();
  assert.equal(reply.accepted, false);
  const stop = f.calls.findIndex(c => c[0] === 'stopPiP'); const leave = f.calls.findIndex(c => c[0] === 'leave');
  const dispose = f.calls.findIndex(c => c[0] === 'unbindSurface' && c[1] === surface.surfaceId);
  const unsubscribe = f.calls.findIndex(c => c[0] === 'unsubscribePlayerEvent');
  const stopPlayback = f.calls.findIndex(c => c[0] === 'stop');
  assert.ok(stop >= 0 && dispose > stop && unsubscribe > dispose && stopPlayback > unsubscribe && leave > stopPlayback);
  assert.equal(f.calls.filter(c => c[0] === 'join').length, 2);
  assert.equal(view.pictureInPictureSurface, null);
  oldCallback(2, 'late');
  assert.equal(events.filter(e => e.type === 'pictureInPictureChanged').length, actualEvents);
  view.setVisible(false); f.client.setForeground(false);
  assert.equal(f.pip.controllers[0].listener, null);
  view.onDestroy(); await tick();
});

test('unsupported or failed PiP start restores normal visibility gating and permits retry', async () => {
  const f = fixture(); const { view, events } = await joinedView(f); f.pip.supported = false;
  let reply; view.call('enterPictureInPicture', '{"wideContent":true}', r => reply = r); await tick(); assert.equal(reply.accepted, false);
  f.pip.supported = true; f.pip.startWait = deferred();
  view.call('enterPictureInPicture', '{"wideContent":true}', r => reply = r); await tick();
  f.pip.startWait.reject(new Error('denied')); await tick();
  assert.equal(reply.accepted, false);
  assert.equal(view.pictureInPictureAspect, -1);
  view.setVisible(false); assert.equal(events.filter(e => e.type === 'visibility').at(-1).visible, true);
  view.setVisible(true); f.pip.startWait = null;
  view.call('enterPictureInPicture', '{"wideContent":true}', r => reply = r); await tick(); assert.equal(reply.accepted, true);
  view.onDestroy(); await tick();
});

test('failed system PiP window creation restores fullscreen and permits retry without calling stop', async () => {
  const f = fixture(); const { view } = await joinedView(f); f.pip.startWait = deferred();
  let reply; view.call('enterPictureInPicture', '{"wideContent":true}', r => reply = r); await tick();
  const controller = f.pip.controllers[0];
  controller.stopPiP = async () => {
    f.calls.push(['stopPiP']);
    throw Object.assign(new Error('window state is abnormal'), { code: 1300012 });
  };
  f.pip.startWait.reject(Object.assign(new Error('failed to create window'), { code: 1300013 })); await tick();
  assert.equal(reply.accepted, false);
  assert.equal(f.calls.some(c => c[0] === 'stopPiP'), false);
  assert.equal(view.session.audienceRenderer.surfaceId, 'surface');
  assert.equal(view.pictureInPictureSurface, null); assert.equal(controller.listener, null);
  f.pip.startWait = null;
  view.call('enterPictureInPicture', '{"wideContent":true}', r => reply = r); await tick();
  assert.equal(reply.accepted, true);
  view.onDestroy(); await tick();
});

test('missing PiP terminal event reports timeout then permits the queued next room', async () => {
  const f = fixture(); const { view } = await joinedView(f); f.pip.autoStop = false;
  view.call('enterPictureInPicture', '{"wideContent":true}', null); await tick();
  const controller = f.pip.controllers[0]; controller.emit(2);
  let reply; view.call('sdkLeave', '{"generation":1}', r => reply = r); await tick();
  view.call('sdkJoin', '{"generation":2,"liveId":"B"}', null); await tick();
  assert.equal(reply, undefined);
  assert.equal(f.calls.some(c => c[0] === 'leave'), false);
  assert.equal(f.timers.size, 1);
  [...f.timers.values()][0](); await tick(); await tick();
  assert.equal(reply.success, false);
  assert.equal(f.client.isReady(), true);
  assert.deepEqual(f.calls.filter(c => c[0] === 'join'), [['join', 'A'], ['join', 'B']]);
  assert.equal(f.calls.filter(c => c[0] === 'leave').length, 1);
  assert.equal(view.pictureInPictureSurface, null); assert.equal(controller.listener, null);
  view.onDestroy(); await tick();
});

test('system restore notification reaches cleanup of a closed session before it requests stop', async () => {
  const f = fixture(); const { view } = await joinedView(f);
  view.call('enterPictureInPicture', '{"wideContent":true}', null); await tick();
  const controller = f.pip.controllers[0]; controller.emit(f.pip.PiPState.STARTED);
  let reply; view.call('sdkLeave', '{"generation":1}', r => reply = r);
  controller.emit(f.pip.PiPState.ABOUT_TO_RESTORE); await tick();
  assert.equal(f.calls.some(c => c[0] === 'stopPiP' || c[0] === 'leave'), false);
  assert.ok(view.pictureInPictureSurface);
  controller.emit(f.pip.PiPState.STOPPED); await tick();
  assert.equal(reply.success, true);
  assert.equal(f.calls.filter(c => c[0] === 'leave').length, 1);
  view.onDestroy(); await tick();
});

test('native repeated-stop rejection waits for the late system restore and terminal callbacks', async () => {
  const f = fixture(); const { view } = await joinedView(f);
  view.call('enterPictureInPicture', '{"wideContent":true}', null); await tick();
  const controller = f.pip.controllers[0]; controller.emit(f.pip.PiPState.STARTED);
  controller.stopPiP = async () => {
    f.calls.push(['stopPiP']);
    throw Object.assign(new Error('repeated PiP operation'), { code: 1300015 });
  };
  let reply; view.call('sdkLeave', '{"generation":1}', r => reply = r); await tick();
  assert.equal(f.calls.filter(c => c[0] === 'stopPiP').length, 1);
  assert.equal(f.calls.some(c => c[0] === 'leave'), false);
  assert.ok(view.pictureInPictureSurface);
  controller.emit(f.pip.PiPState.ABOUT_TO_RESTORE);
  controller.emit(f.pip.PiPState.STOPPED); await tick();
  assert.equal(reply.success, true);
  assert.equal(f.calls.filter(c => c[0] === 'leave').length, 1);
  assert.equal(f.client.isReady(), true);
  view.onDestroy(); await tick();
});


test('a PiP stop failure still reports leave failure, removes its listener, and keeps identity ready', async () => {
  const f = fixture(); const { view } = await joinedView(f);
  view.call('enterPictureInPicture', '{"wideContent":true}', null); await tick(); const controller = f.pip.controllers[0]; controller.emit(2);
  controller.stopPiP = async () => { throw new Error('stop failed'); };
  let reply; view.call('sdkLeave', JSON.stringify({ generation: 1 }), r => reply = r); await tick();
  assert.equal(reply.success, false); assert.equal(f.calls.filter(c => c[0] === 'leave').length, 1);
  assert.equal(controller.listener, null); assert.equal(f.client.isReady(), true);
  view.onDestroy(); await tick();
});


test('late PiP start with failed stop reports failure before allowing the next room', async () => {
  const f = fixture(); const { view } = await joinedView(f); f.pip.startWait = deferred();
  view.call('enterPictureInPicture', '{"wideContent":true}', null); await tick();
  const controller = f.pip.controllers[0]; controller.stopPiP = async () => { throw new Error('stop failed'); };
  let reply; view.call('sdkLeave', JSON.stringify({ generation: 1 }), r => reply = r); await tick();
  f.pip.startWait.resolve(); await tick(); await tick();
  assert.equal(reply.success, false); assert.equal(f.client.isReady(), true);
  assert.equal(f.calls.filter(c => c[0] === 'leave').length, 1);
  view.onDestroy(); await tick();
});


test('full watch retains one join through background and early foreground restoration, while preview still stops', async () => {
  const f = fixture(); const { view, events } = await joinedView(f); const session = view.session;
  view.setVisible(false); f.client.setForeground(false); await tick();
  assert.equal(events.filter(e => e.type === 'visibility').at(-1).visible, true);
  assert.equal(f.calls.filter(c => c[0] === 'join').length, 1); assert.equal(f.calls.some(c => c[0] === 'leave'), false);
  f.client.setForeground(true); await tick();
  assert.equal(events.filter(e => e.type === 'visibility').at(-1).visible, true);
  view.setVisible(true); assert.equal(view.session, session);
  assert.equal(f.calls.filter(c => c[0] === 'join').length, 1);
  view.onDestroy(); await tick(); assert.equal(f.calls.filter(c => c[0] === 'leave').length, 1);
  const preview = new f.View(); preview.attach(); const previewEvents = [];
  preview.setProp('nativeLiveEvent', e => {
    previewEvents.push(e);
    if (e.type === 'visibility' && !e.visible && preview.session) preview.call('sdkStopPreview', JSON.stringify({ generation: 2 }), null);
  });
  preview.call('sdkPreview', JSON.stringify({ generation: 2, liveId: 'preview' }), null); await tick();
  f.client.setForeground(false); await tick();
  assert.equal(previewEvents.filter(e => e.type === 'visibility').at(-1).visible, false);
  assert.equal(f.calls.filter(c => c[0] === 'stop').length, 2); assert.equal(preview.session, null);
  let reply; preview.call('sdkJoin', JSON.stringify({ generation: 3, liveId: 'B' }), r => reply = r); await tick();
  assert.equal(reply.success, false); assert.equal(f.calls.filter(c => c[0] === 'join').length, 1);
  preview.onDestroy();
});

test('only the current first PiP STARTED backgrounds the ability and restore never backgrounds again', async () => {
  const f = fixture(); const { view } = await joinedView(f);
  const unsubscribe = f.client.observePictureInPicture(() => {}, () => {});
  view.call('enterPictureInPicture', '{"wideContent":true}', null); await tick(); const controller = f.pip.controllers[0];
  assert.equal(f.calls.some(c => c[0] === 'moveBackground'), false);
  controller.emit(2); controller.emit(2); await tick();
  assert.equal(f.calls.filter(c => c[0] === 'moveBackground').length, 1);
  controller.emit(5); controller.emit(2); controller.emit(4); await tick();
  assert.equal(f.calls.filter(c => c[0] === 'moveBackground').length, 1);
  assert.equal(view.session.closed, false); unsubscribe(); view.onDestroy(); await tick();
});

test('failure to background reclaims PiP as restoration without closing or rejoining the room', async () => {
  const f = fixture(); const { view, events } = await joinedView(f); f.ability.moveError = new Error('not supported');
  let closed = 0; f.client.observePictureInPicture(() => {}, () => closed++);
  view.call('enterPictureInPicture', '{"wideContent":true}', null); await tick(); f.pip.controllers[0].emit(2); await tick();
  assert.equal(f.calls.filter(c => c[0] === 'stopPiP').length, 1);
  assert.equal(closed, 0); assert.equal(view.session.closed, false);
  assert.equal(events.filter(e => e.type === 'pictureInPictureChanged').at(-1).enabled, false);
  assert.equal(f.calls.filter(c => c[0] === 'join').length, 1); assert.equal(f.calls.some(c => c[0] === 'leave'), false);
  view.onDestroy(); await tick();
});

test('a late background rejection keeps PiP when the owner is already in background and Main is foreground', async () => {
  const f = fixture(); const main = scopedContext(f, 'Main'); const live = scopedContext(f, 'Audience');
  f.client.setForeground(true, live);
  const { view } = await joinedView(f); view.hostContext = live; f.ability.moveWait = deferred();
  view.call('enterPictureInPicture', '{"wideContent":true}', null); await tick(); f.pip.controllers[0].emit(2);
  f.client.setForeground(false, live); f.client.setForeground(true, main);
  f.ability.moveWait.reject(new Error('owner is no longer foreground')); await tick();
  assert.equal(f.calls.filter(c => c[0] === 'stopPiP').length, 0);
  assert.equal(view.session.closed, false); assert.equal(f.calls.some(c => c[0] === 'leave'), false);
  view.onDestroy(); await tick();
});

test('real PiP close leaves once and cannot rejoin from stale visible or foreground callbacks before a new configuration', async () => {
  const f = fixture(); const { view, events } = await joinedView(f);
  view.call('enterPictureInPicture', '{"wideContent":true}', null); await tick(); const controller = f.pip.controllers[0]; controller.emit(2);
  controller.emit(4); await tick();
  view.call('sdkLeave', JSON.stringify({ generation: 1 }), null); await tick();
  f.client.setForeground(false); f.client.setForeground(true); view.setVisible(true);
  assert.equal(events.filter(e => e.type === 'visibility').at(-1).visible, false);
  let reply; view.call('sdkJoin', JSON.stringify({ generation: 2, liveId: 'A' }), r => reply = r); await tick();
  assert.equal(reply.success, false); assert.equal(f.calls.filter(c => c[0] === 'join').length, 1);
  assert.equal(f.calls.filter(c => c[0] === 'leave').length, 1);
  view.setProp('room', JSON.stringify({ liveId: 'B' }));
  view.call('sdkJoin', JSON.stringify({ generation: 3, liveId: 'B' }), r => reply = r); await tick();
  assert.equal(reply.success, true); view.onDestroy(); await tick();
});


test('returning through the app icon reclaims only its still-started PiP and a late background completion cannot repeat the move', async () => {
  const f = fixture(); const { view, events } = await joinedView(f); f.ability.moveWait = deferred();
  let closed = 0; f.client.observePictureInPicture(() => {}, () => closed++);
  view.call('enterPictureInPicture', '{"wideContent":true}', null); await tick(); const controller = f.pip.controllers[0]; controller.emit(2);
  assert.equal(f.calls.filter(c => c[0] === 'stopPiP').length, 0);
  f.client.setForeground(false); view.setVisible(false); await tick();
  f.client.setForeground(true); await tick();
  assert.equal(f.calls.filter(c => c[0] === 'stopPiP').length, 1);
  assert.equal(events.filter(e => e.type === 'pictureInPictureChanged').at(-1).enabled, false);
  assert.equal(events.filter(e => e.type === 'visibility').at(-1).visible, true);
  f.ability.moveWait.resolve(); await tick(); view.setVisible(true); f.client.setForeground(true);
  assert.equal(f.calls.filter(c => c[0] === 'moveBackground').length, 1);
  assert.equal(f.calls.filter(c => c[0] === 'stopPiP').length, 1);
  assert.equal(closed, 0); assert.equal(view.session.closed, false);
  assert.equal(f.calls.filter(c => c[0] === 'join').length, 1); assert.equal(f.calls.some(c => c[0] === 'leave'), false);
  view.onDestroy(); await tick();
});


test('a late restore rejection from an old PiP controller cannot close a newer PiP on the same room session', async () => {
  const f = fixture(); const { view } = await joinedView(f);
  view.call('enterPictureInPicture', '{"wideContent":true}', null); await tick(); const old = f.pip.controllers[0]; old.emit(2);
  const stopping = deferred(); old.stopPiP = () => stopping.promise;
  f.client.setForeground(false); view.setVisible(false); f.client.setForeground(true); await tick();
  old.emit(4); view.setVisible(true);
  view.call('enterPictureInPicture', '{"wideContent":true}', null); await tick(); const current = f.pip.controllers[1]; current.emit(2);
  stopping.reject(new Error('old failure')); await tick();
  assert.equal(view.session.closed, false); assert.equal(f.calls.some(c => c[0] === 'leave'), false);
  view.onDestroy(); await tick();
});


function scopedContext(f, name) {
  return { ...f.windowContext, abilityInfo: { bundleName: 'test.app', moduleName: 'entry', name } };
}

test('singleton Ability foreground is keyed by metadata and does not depend on Context object identity', () => {
  const f = fixture(); const main = scopedContext(f, 'Main'); const live = scopedContext(f, 'Audience');
  const liveWindowContext = scopedContext(f, 'Audience'); assert.notEqual(live, liveWindowContext);
  f.client.setForeground(true, main);
  assert.equal(f.client.isForeground(main), true); assert.equal(f.client.isForeground(live), false);
  f.client.setForeground(true, live); f.client.setForeground(false, main);
  assert.equal(f.client.isForeground(main), false); assert.equal(f.client.isForeground(liveWindowContext), true);
  f.client.setForeground(true, main); f.client.setForeground(false, liveWindowContext);
  assert.equal(f.client.isForeground(main), true); assert.equal(f.client.isForeground(live), false);
});

test('legacy foreground API still drives an unregistered single Ability and cannot override registered scopes', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {});
  const live = scopedContext(f, 'Audience'); const view = new f.View(); view.hostContext = live; view.attach();
  f.client.setForeground(true);
  assert.equal(f.client.isForeground(), true); assert.equal(f.client.isForeground(live), true);
  let reply; view.call('sdkJoin', JSON.stringify({ generation: 1, liveId: 'A' }), r => reply = r); await tick();
  assert.equal(reply.success, true);
  f.client.setForeground(false, live); f.client.setForeground(true);
  assert.equal(f.client.isForeground(), true); assert.equal(f.client.isForeground(live), false);
  view.onDestroy(); await tick();
});

test('Main foreground leaves live PiP floating, and only the owner Ability returning to foreground restores it', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {});
  const main = scopedContext(f, 'Main'); const live = scopedContext(f, 'Audience');
  f.client.setForeground(false, main); f.client.setForeground(true, live);
  const view = new f.View(); view.hostContext = scopedContext(f, 'Audience'); const events = [];
  view.setProp('nativeLiveEvent', e => events.push(e)); view.attach(); view.surfaceController.surfaceId = 'surface';
  let reply; view.call('sdkJoin', JSON.stringify({ generation: 1, liveId: 'A' }), r => reply = r); await tick();
  assert.equal(reply.success, true); assert.equal(f.client.isForeground(), false);
  f.playerState(view.session.liveId); view.call('enterPictureInPicture', '{"wideContent":true}', null); await tick(); const controller = f.pip.controllers[0]; controller.emit(2);
  f.client.setForeground(false, live); view.setVisible(false); f.client.setForeground(true, main); await tick();
  assert.equal(f.calls.some(c => c[0] === 'stopPiP'), false);
  assert.equal(events.filter(e => e.type === 'pictureInPictureChanged').at(-1).enabled, true);
  await assert.rejects(f.client.restorePictureInPicture(), /not ready/);
  f.client.setForeground(false, main); await tick(); assert.equal(f.calls.some(c => c[0] === 'stopPiP'), false);
  f.client.setForeground(true, live); await tick();
  assert.equal(f.calls.filter(c => c[0] === 'stopPiP').length, 1);
  assert.equal(events.filter(e => e.type === 'pictureInPictureChanged').at(-1).enabled, false);
  assert.equal(view.session.closed, false); assert.equal(f.calls.filter(c => c[0] === 'join').length, 1);
  assert.equal(f.calls.some(c => c[0] === 'leave'), false);
  view.onDestroy(); await tick();
});


test('static PiP restore delegates to its foreground owner even when the legacy global foreground is false', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {});
  const live = scopedContext(f, 'Audience'); f.client.setForeground(true, live);
  const view = new f.View(); view.hostContext = scopedContext(f, 'Audience'); view.attach(); view.surfaceController.surfaceId = 'surface';
  view.call('sdkJoin', JSON.stringify({ generation: 1, liveId: 'A' }), null); await tick();
  f.playerState(view.session.liveId); view.call('enterPictureInPicture', '{"wideContent":true}', null); await tick(); f.pip.controllers[0].emit(2);
  assert.equal(f.client.isForeground(), false);
  await f.client.restorePictureInPicture();
  assert.equal(f.calls.filter(c => c[0] === 'stopPiP').length, 1); assert.equal(view.session.closed, false);
  view.onDestroy(); await tick();
});


test('portrait PiP follows the shared 9 by 16 canvas and rejects missing or invalid layout flags', async () => {
  const f = fixture(); const { view } = await joinedView(f);
  for (const params of ['{}', 'null', '{"wideContent":"false"}']) {
    let reply; view.call('enterPictureInPicture', params, r => reply = r); await tick();
    assert.equal(reply.accepted, false);
  }
  assert.equal(f.pip.controllers.length, 0);
  view.call('enterPictureInPicture', '{"wideContent":false}', null); await tick();
  const config = f.calls.find(c => c[0] === 'createPiP')[1];
  assert.equal(config.contentWidth, 720); assert.equal(config.contentHeight, 1280);
  assert.equal(view.pictureInPictureAspect, 9 / 16);
  assert.equal(f.calls.filter(c => c[0] === 'join').length, 1);
  view.onDestroy(); await tick();
  assert.equal(view.pictureInPictureAspect, -1);
});


test('host-managed PiP keeps the one Ability usable and foreground returns do not restore the live page', async () => {
  const f = fixture(), { view, events } = await joinedView(f);
  assert.equal(view.setProp('pictureInPictureHostManaged', true), true);
  view.call('enterPictureInPicture', '{"wideContent":true}', null); await tick();
  const controller = f.pip.controllers[0]; controller.emit(f.pip.PiPState.STARTED); await tick();
  assert.equal(f.calls.filter(c => c[0] === 'moveBackground').length, 0);
  view.setVisible(false); f.client.setForeground(false); f.client.setForeground(true); await tick();
  assert.equal(events.filter(e => e.type === 'visibility').at(-1).visible, true);
  assert.equal(f.calls.filter(c => c[0] === 'stopPiP').length, 0);
  assert.equal(f.calls.filter(c => c[0] === 'play').length, 1);
  await f.client.restorePictureInPicture();
  assert.equal(f.calls.filter(c => c[0] === 'stopPiP').length, 1);
  view.onDestroy(); await tick();
});


test('same-account preparation preserves the joined room and PiP; owned account replacement resets safely', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {}); f.client.setForeground(true);
  const view = new f.View(); view.setProp('nativeLiveEvent', () => {}); view.attach();
  view.surfaceController.surfaceId = 'surface';
  view.call('sdkJoin', JSON.stringify({ generation: 1, liveId: 'running' }), () => {}); await tick();
  const original = view.session;
  f.playerState(view.session.liveId); view.call('enterPictureInPicture', JSON.stringify({ wideContent: true }), () => {}); await tick();
  f.pip.controllers[0].emit(2);
  await f.client.login(123, 'viewer', 'fresh-sig', {}); await tick();
  assert.equal(original.closed, false);
  assert.equal(f.calls.some(c => c[0] === 'leave' || c[0] === 'stopPiP'), false);
  assert.equal(f.calls.filter(c => c[0] === 'login').length, 1);
  await f.client.login(456, 'second', 'sig', {}); await tick();
  assert.equal(original.closed, true); assert.equal(f.identity.user, 'second');
  assert.equal(f.calls.filter(c => c[0] === 'logout').length, 1);
  view.onDestroy();
});

test('original join failure and cleanup failure retain their results without closing identity readiness', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {}); f.client.setForeground(true);
  const sequence = []; const view = new f.View();
  view.setProp('nativeLiveEvent', e => { if (e.type === 'visibility' && !e.ready) sequence.push('not-ready'); }); view.attach();
  f.live.join = deferred();
  view.call('sdkJoin', JSON.stringify({ generation: 1, liveId: 'failed' }), result => sequence.push(result.code));
  await tick(); f.live.join.reject(Object.assign(new Error('join rejected'), { code: 100005 })); await tick();
  assert.deepEqual(sequence, [100005]); assert.equal(f.client.isReady(), true);
  f.live.leaveError = new Error('native leave failed');
  let left; view.call('sdkLeave', JSON.stringify({ generation: 1 }), result => left = result); await tick();
  assert.deepEqual(sequence, [100005]); assert.equal(left.success, false);
  await f.client.login(123, 'viewer', 'sig', {}); assert.equal(f.client.isReady(), true);
  view.onDestroy();
});

test('follow gateway validates the actual owner and per-user SDK result; late SDK likes keep their success', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {});
  const session = new f.Session('A', 1, false, () => {}); await f.client.enter(session); session.observe();
  assert.equal(await session.checkFollowed('host'), false);
  await session.updateFollow('host', true); assert.equal(await session.checkFollowed('host'), true);
  assert.equal(await session.fetchFans('host'), 9);
  await session.updateFollow('host', false);
  await assert.rejects(session.updateFollow('foreign', true), /Invalid follow target/);
  f.friendship.resultCode = 5; await assert.rejects(session.checkFollowed('host'), /unavailable/);
  f.friendship.resultCode = 0; f.friendship.fans = -1; await assert.rejects(session.fetchFans('host'));
  f.likes.pending = deferred(); const sending = session.sendLike(2); await tick();
  await f.client.leave(session); f.likes.pending.resolve(); await sending;
  await assert.rejects(session.updateFollow('host', true), /Invalid follow target/);
});

test('foreign identity takeover during an owned room cleanup cannot be logged out or replaced', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {});
  const presentation = deferred();
  const session = new f.Session('A', 1, false, () => {}, () => presentation.promise); await f.client.enter(session);
  const changing = f.client.login(456, 'second', 'sig', {});
  const rejected = assert.rejects(changing, /Foreign|superseded/);
  await tick(); f.identity.user = 'external'; f.login.sdkAppID = 789;
  presentation.resolve(); await rejected;
  assert.equal(f.identity.user, 'external');
  assert.equal(f.calls.filter(c => c[0] === 'logout').length, 0);
  assert.equal(f.calls.filter(c => c[0] === 'login').length, 1);
});


test('a terminal while join is pending cannot restart playback; leave is submitted once', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {});
  f.live.join = deferred(); const events = [];
  const session = new f.Session('A', 1, false, e => events.push(e), undefined, false, false, 'ATOMIC_PLAYER');
  const joining = f.client.enter(session); const failed = assert.rejects(joining, /ended while joining/);
  await tick(); f.playerEvent('A', { type: 'onLiveEnded' }); f.live.join.resolve(); await failed;
  assert.equal(f.calls.some(c => c[0] === 'play'), false);
  await f.client.leave(session);
  await f.client.leave(session);
  assert.deepEqual(f.calls.filter(c => c[0] === 'leave'), [['leave', 'A']]);
  assert.equal(f.client.isReady(), true);
  assert.equal(events.filter(e => e.type === 'ended').length, 1);
});

test('metadata failure preserves the error and still settles the acquired channel before another room', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {});
  f.live.infoError = new Error('metadata unavailable');
  const session = new f.Session('A', 1, false, () => {}, undefined, false, false, 'ATOMIC_PLAYER');
  await assert.rejects(f.client.enter(session), /metadata unavailable/);
  assert.equal(f.calls.some(c => c[0] === 'play'), false);
  await f.client.leave(session); assert.equal(f.client.isReady(), true);
  f.live.infoError = null;
  const next = new f.Session('B', 2, false, () => {}, undefined, false, false, 'ATOMIC_PLAYER'); await f.client.enter(next); await f.client.leave(next);
  assert.deepEqual(f.calls.filter(c => c[0] === 'leave').map(c => c[1]), ['A', 'B']);
});


test('returning to foreground during system PiP close waits for STOPPED without repeating stop', async () => {
  const f = fixture(); const { view, events } = await joinedView(f);
  let closed = 0; f.client.observePictureInPicture(() => {}, () => closed++);
  view.call('enterPictureInPicture', '{"wideContent":true}', null); await tick();
  const controller = f.pip.controllers[0]; controller.emit(2); f.client.setForeground(false);
  controller.emit(3); f.client.setForeground(true); await tick();
  assert.equal(f.calls.filter(c => c[0] === 'stopPiP').length, 0);
  assert.equal(f.calls.filter(c => c[0] === 'leave').length, 0);
  assert.equal(events.some(e => e.type === 'playbackError'), false);
  controller.emit(4); await tick();
  assert.equal(closed, 1); assert.equal(f.client.isReady(), true);
  assert.equal(f.calls.filter(c => c[0] === 'leave').length, 1);
  view.onDestroy(); await tick();
});


test('delta observation with a positive count does not read or fetch the unsubscribed audience list', async () => {
  const f = fixture(); const { view, events } = await joinedView(f, true);
  const source = f.audience.liveAudienceState.audienceList;
  f.audience.liveAudienceState.audienceCount = 3;
  source.getAllData = () => { throw new Error('unsubscribed audience must not be converted'); };
  view.call('sdkObserve', '{"generation":1}', null); await tick();
  assert.equal(source.listeners.size, 0);
  assert.equal(f.calls.some(c => c[0] === 'fetchAudience'), false);
  f.audience.liveAudienceState.audienceCount = 42;
  [...f.timers.values()][0](); [...f.timers.values()][0]();
  const [listener] = f.audience.listeners;
  view.setProp('liveEvent', () => {});
  listener.onAudienceJoined({ userID: 'member', userName: 'Member', avatarURL: '' });
  listener.onAudienceMessageDisabled({ userID: 'viewer' }, true);
  assert.deepEqual(events.filter(e => e.type === 'audienceCount').map(e => [e.count, e.generation]), [[3, 1], [42, 1]]);
  assert.equal(events.some(e => e.type === 'audience'), false);
  assert.equal(events.some(e => e.type === 'memberChanged' && e.joined), true);
  assert.equal(events.some(e => e.type === 'messageDisabled' && e.disabled), true);
  assert.equal(f.barrage.barrageState.messageList.listeners.size, 1);
  view.onDestroy(); await tick(); assert.equal(f.audience.listeners.size, 0);
});

test('opening a delta audience query emits only the successful fresh result once', async () => {
  const f = fixture(); const { view, events } = await joinedView(f, true);
  view.call('sdkObserve', '{"generation":1}', null); await tick();
  const source = f.audience.liveAudienceState.audienceList;
  source.values = [{ userID: 'cached', userName: '', avatarURL: '' }];
  const requests = pendingAudienceFetches(f);
  view.call('sdkSetAudienceSubscribed', '{"generation":1,"subscribed":true,"audienceRequestId":11}', null); await tick();
  assert.equal(source.listeners.size, 0); assert.equal(requests.length, 1);
  assert.equal(events.some(e => e.type === 'audience'), false);
  requests[0].resolve([{ userID: 'fresh', userName: '', avatarURL: '' }]); await tick();
  const rosters = () => events.filter(e => e.type === 'audience');
  assert.equal(rosters().length, 1); assert.equal(rosters()[0].audience[0].id, 'fresh');
  assert.equal(rosters()[0].audienceRequestId, 11);
  source.values = [{ userID: 'later-update', userName: '', avatarURL: '' }];
  for (const listener of source.listeners) listener.onDataReloaded();
  view.call('sdkObserve', '{"generation":1}', null);
  view.call('sdkSetAudienceSubscribed', '{"generation":1,"subscribed":true,"audienceRequestId":11}', null); await tick();
  assert.equal(requests.length, 1); assert.equal(rosters().length, 1);
  f.audience.liveAudienceState.audienceCount = 7; [...f.timers.values()][0]();
  assert.equal(events.filter(e => e.type === 'audienceCount').at(-1).count, 7);
  assert.equal(rosters().length, 1); view.onDestroy(); await tick();
});

test('old fetch dataset writes cannot bypass query identity and rapid reopens merge behind the running request', async () => {
  const f = fixture(); const { view, events } = await joinedView(f, true);
  view.call('sdkSetAudienceSubscribed', '{"generation":1,"subscribed":true,"audienceRequestId":1}', null);
  const requests = pendingAudienceFetches(f);
  assert.equal(requests.length, 0);
  view.call('sdkObserve', '{"generation":1}', null); await tick();
  assert.equal(requests.length, 1);
  view.call('sdkSetAudienceSubscribed', '{"generation":1,"subscribed":false,"audienceRequestId":0}', null);
  view.call('sdkSetAudienceSubscribed', '{"generation":1,"subscribed":true,"audienceRequestId":2}', null);
  view.call('sdkSetAudienceSubscribed', '{"generation":1,"subscribed":false,"audienceRequestId":0}', null);
  view.call('sdkSetAudienceSubscribed', '{"generation":1,"subscribed":true,"audienceRequestId":3}', null); await tick();
  assert.equal(requests.length, 1);
  requests[0].resolve([{ userID: 'old-write-before-promise-resolution', userName: '', avatarURL: '' }]); await tick();
  assert.equal(events.filter(e => e.type === 'audience').length, 0);
  assert.equal(requests.length, 2);
  requests[1].resolve([{ userID: 'current-result', userName: '', avatarURL: '' }]); await tick();
  const rosters = events.filter(e => e.type === 'audience');
  assert.equal(rosters.length, 1); assert.equal(rosters[0].audience[0].id, 'current-result');
  assert.equal(rosters[0].audienceRequestId, 3);
  view.onDestroy(); await tick();
});

test('query identities reject invalid and old generation commands and fetching does not block room replacement', async () => {
  const f = fixture(); const { view, events } = await joinedView(f, true);
  view.call('sdkObserve', '{"generation":1}', null); await tick();
  let result;
  for (const audienceRequestId of [0, -1, 1.5, Number.MAX_SAFE_INTEGER + 1]) {
    view.call('sdkSetAudienceSubscribed', JSON.stringify({ generation: 1, subscribed: true, audienceRequestId }), value => result = value);
    assert.equal(result.success, false);
  }
  const requests = pendingAudienceFetches(f);
  view.call('sdkSetAudienceSubscribed', '{"generation":1,"subscribed":true,"audienceRequestId":1}', null); await tick();
  let joined; view.call('sdkJoin', '{"generation":2,"liveId":"B","audienceDelta":true}', value => joined = value); await tick();
  assert.equal(joined.success, true);
  view.call('sdkObserve', '{"generation":2}', null);
  view.call('sdkSetAudienceSubscribed', '{"generation":2,"subscribed":true,"audienceRequestId":8}', null);
  view.call('sdkSetAudienceSubscribed', '{"generation":1,"subscribed":true,"audienceRequestId":2}', value => result = value);
  assert.equal(result.success, false); await tick(); assert.equal(requests.length, 1);
  requests[0].resolve([{ userID: 'old-room', userName: '', avatarURL: '' }]); await tick();
  assert.equal(events.filter(e => e.type === 'audience').length, 0); assert.equal(requests.length, 2);
  requests[1].resolve([{ userID: 'current-room', userName: '', avatarURL: '' }]); await tick();
  const resultList = events.filter(e => e.type === 'audience').at(-1);
  assert.equal(resultList.generation, 2); assert.equal(resultList.audienceRequestId, 8);
  assert.equal(resultList.audience[0].id, 'current-room');
  view.onDestroy(); await tick();
});

test('legacy observation retains full audience events and ignores the optional list subscription command', async () => {
  const f = fixture(); const { view, events } = await joinedView(f);
  view.call('sdkObserve', '{"generation":1}', null); await tick();
  view.call('sdkSetAudienceSubscribed', '{"generation":1,"subscribed":false,"audienceRequestId":0}', null);
  assert.equal(f.audience.liveAudienceState.audienceList.listeners.size, 1);
  f.audience.liveAudienceState.audienceCount = 5;
  [...f.timers.values()][0]();
  assert.equal(events.filter(e => e.type === 'audience').at(-1).count, 5);
  assert.equal(events.some(e => e.type === 'audienceCount'), false);
  const source = f.audience.liveAudienceState.audienceList;
  source.values = [{ userID: 'legacy-live-update', userName: '', avatarURL: '' }];
  for (const listener of source.listeners) listener.onDataReloaded();
  const roster = events.filter(e => e.type === 'audience').at(-1);
  assert.equal(roster.audience[0].id, 'legacy-live-update'); assert.equal(roster.audienceRequestId, undefined);
  view.call('sdkObserve', '{"generation":1}', null); await tick();
  assert.equal(f.calls.filter(c => c[0] === 'fetchAudience').length, 2);
  view.onDestroy(); await tick();
});


test('audience command forwards the host request number separately from its native completion token', async () => {
  const f = fixture(); const { view, events } = await joinedView(f, true);
  let result;
  view.call('setAudienceSubscribed', '{"enabled":true,"requestId":73}', value => result = value);
  const command = events.filter(e => e.type === 'command').at(-1);
  assert.equal(command.enabled, true); assert.equal(command.audienceRequestId, 73);
  assert.equal(typeof command.requestId, 'string'); assert.notEqual(command.requestId, '73');
  view.call('complete', JSON.stringify({ requestId: 73, success: true }), null);
  assert.equal(result, undefined);
  view.call('complete', JSON.stringify({ requestId: command.requestId, success: true }), null);
  assert.equal(result.success, true);
  const sent = events.length;
  view.call('setAudienceSubscribed', '{"enabled":"true","requestId":74}', value => result = value);
  assert.equal(result.success, false); assert.equal(events.length, sent);
  view.call('setAudienceSubscribed', '{"enabled":false,"requestId":"75"}', value => result = value);
  assert.equal(result.success, false); assert.equal(events.length, sent);
  view.onDestroy(); await tick();
});


test('implicit room replacement waits for failed old cleanup, preserves that error, and still joins the next room', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {});
  const cleaning = deferred();
  const a = new f.Session('A', 1, false, () => {}, () => cleaning.promise); await f.client.enter(a);
  f.live.leaveError = new Error('old leave failed');
  const b = new f.Session('B', 2, false, () => {}); const entering = f.client.enter(b);
  await tick(); assert.equal(f.calls.filter(c => c[0] === 'join').length, 1);
  const oldFailure = assert.rejects(a.close(), /old leave failed/);
  cleaning.reject(new Error('old presentation cleanup failed'));
  await oldFailure; await entering;
  assert.equal(f.client.isReady(), true);
  assert.deepEqual(f.calls.filter(c => c[0] === 'join' || c[0] === 'leave'), [['join', 'A'], ['leave', 'A'], ['join', 'B']]);
  f.live.leaveError = null; await f.client.leave(b);
});

test('identity is checked again after old cleanup and genuine login mismatches still reject a new room', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {});
  const cleaning = deferred();
  const a = new f.Session('A', 1, false, () => {}, () => cleaning.promise); await f.client.enter(a);
  const entering = f.client.enter(new f.Session('B', 2, false, () => {}));
  const rejected = assert.rejects(entering, /not ready/);
  await tick(); f.identity.user = 'foreign'; cleaning.resolve(); await rejected;
  assert.deepEqual(f.calls.filter(c => c[0] === 'join'), [['join', 'A']]);
  f.identity.user = 'viewer'; f.identity.status = 3;
  await assert.rejects(f.client.enter(new f.Session('C', 3, false, () => {})), /not ready/);
  f.identity.status = 1; f.login.sdkAppID = 456;
  await assert.rejects(f.client.enter(new f.Session('D', 4, false, () => {})), /not ready/);
});

test('failed old PiP cleanup and late renderer or system callbacks cannot disturb a new room and its PiP', async () => {
  const f = fixture(); const { view, events } = await joinedView(f);
  const oldRenderer = view.session.audienceRenderer;
  view.call('enterPictureInPicture', '{"wideContent":true}', null); await tick();
  const oldController = f.pip.controllers[0]; const oldCallback = oldController.listener;
  oldController.emit(f.pip.PiPState.STARTED);
  oldController.stopPiP = async () => { throw new Error('native stop failed'); };
  let left; view.call('sdkLeave', '{"generation":1}', value => left = value); await tick();
  assert.equal(left.success, false); assert.equal(f.client.isReady(), true);
  assert.equal(oldController.listener, null);
  view.surfaceController.surfaceId = 'fullscreen-B';
  let joined; view.call('sdkJoin', '{"generation":2,"liveId":"B"}', value => joined = value); await tick();
  assert.equal(joined.success, true);
  f.playerState(view.session.liveId); view.call('enterPictureInPicture', '{"wideContent":false}', null); await tick();
  const newController = f.pip.controllers[1]; newController.emit(f.pip.PiPState.STARTED);
  const current = view.session; const surface = view.pictureInPictureSurface;
  const callCount = f.calls.length; const eventCount = events.length;
  oldRenderer.onMixStreamViewCreated('late-fullscreen-A');
  oldRenderer.applyLayout({ mode: f.modes.SEAT_SINGLE });
  oldRenderer.onMixStreamViewDisposed('late-fullscreen-A');
  oldCallback(f.pip.PiPState.STARTED, 'late'); oldCallback(f.pip.PiPState.STOPPED, 'late');
  oldCallback(f.pip.PiPState.ERROR, 'late'); await tick();
  assert.equal(f.calls.length, callCount); assert.equal(events.length, eventCount);
  assert.equal(view.session, current); assert.equal(current.closed, false);
  assert.equal(view.pictureInPictureSurface, surface); assert.equal(current.audienceRenderer.surfaceId, surface.surfaceId);
  assert.equal(oldRenderer.canUsePictureInPicture(), false);
  view.onDestroy(); await tick();
});


test('native PiP listener or render-disposal failure still clears ownership before the next room', async () => {
  for (const failure of ['listener', 'renderer']) {
    const f = fixture(); const { view } = await joinedView(f);
    const oldRenderer = view.session.audienceRenderer;
    view.call('enterPictureInPicture', '{"wideContent":true}', null); await tick();
    const oldController = f.pip.controllers[0]; const oldCallback = oldController.listener;
    oldController.emit(f.pip.PiPState.STARTED);
    if (failure === 'listener') oldController.off = () => { throw new Error('off failed'); };
    else oldRenderer.stopPictureInPicture = () => { throw new Error('renderer dispose failed'); };
    let left; view.call('sdkLeave', '{"generation":1}', value => left = value); await tick();
    assert.equal(left.success, false); assert.equal(f.client.isReady(), true);
    assert.equal(view.pictureInPictureSurface, null);
    let joined; view.call('sdkJoin', '{"generation":2,"liveId":"B"}', value => joined = value); await tick();
    assert.equal(joined.success, true);
    let pip; f.playerState(view.session.liveId); view.call('enterPictureInPicture', '{"wideContent":true}', value => pip = value); await tick();
    assert.equal(pip.accepted, true);
    const current = view.session; const currentSurface = view.pictureInPictureSurface;
    oldCallback(f.pip.PiPState.STOPPED, 'late'); await tick();
    assert.equal(view.session, current); assert.equal(current.closed, false);
    assert.equal(view.pictureInPictureSurface, currentSurface);
    view.onDestroy(); await tick();
  }
});


test('closed or failed one-shot queries do not publish cache and a later open can fetch again', async () => {
  const f = fixture(); const { view, events } = await joinedView(f, true);
  view.call('sdkObserve', '{"generation":1}', null); await tick();
  const requests = pendingAudienceFetches(f);
  view.call('sdkSetAudienceSubscribed', '{"generation":1,"subscribed":true,"audienceRequestId":1}', null); await tick();
  view.call('sdkSetAudienceSubscribed', '{"generation":1,"subscribed":false,"audienceRequestId":0}', null);
  requests[0].resolve([{ userID: 'closed-result', userName: '', avatarURL: '' }]); await tick();
  assert.equal(events.some(e => e.type === 'audience'), false);
  view.call('sdkSetAudienceSubscribed', '{"generation":1,"subscribed":true,"audienceRequestId":2}', null); await tick();
  requests[1].reject(new Error('request failed')); await tick();
  assert.equal(events.some(e => e.type === 'audience'), false);
  view.call('sdkSetAudienceSubscribed', '{"generation":1,"subscribed":true,"audienceRequestId":3}', null); await tick();
  requests[2].resolve([{ userID: 'retry-result', userName: '', avatarURL: '' }]); await tick();
  const rosters = events.filter(e => e.type === 'audience');
  assert.equal(rosters.length, 1); assert.equal(rosters[0].audienceRequestId, 3);
  view.onDestroy(); await tick();
});


test('the global query runner drops closed queued rooms and retains only the newest effective request', async () => {
  const f = fixture(); const { view, events } = await joinedView(f, true);
  const requests = pendingAudienceFetches(f);
  view.call('sdkObserve', '{"generation":1}', null);
  view.call('sdkSetAudienceSubscribed', '{"generation":1,"subscribed":true,"audienceRequestId":1}', null); await tick();
  view.call('sdkJoin', '{"generation":2,"liveId":"B","audienceDelta":true}', null); await tick();
  view.call('sdkObserve', '{"generation":2}', null);
  view.call('sdkSetAudienceSubscribed', '{"generation":2,"subscribed":true,"audienceRequestId":2}', null);
  view.call('sdkJoin', '{"generation":3,"liveId":"C","audienceDelta":true}', null); await tick();
  view.call('sdkObserve', '{"generation":3}', null);
  view.call('sdkSetAudienceSubscribed', '{"generation":3,"subscribed":true,"audienceRequestId":3}', null);
  assert.equal(requests.length, 1);
  requests[0].resolve([{ userID: 'retired-A', userName: '', avatarURL: '' }]); await tick();
  assert.equal(requests.length, 2); assert.equal(events.filter(e => e.type === 'audience').length, 0);
  requests[1].resolve([{ userID: 'current-C', userName: '', avatarURL: '' }]); await tick();
  const roster = events.filter(e => e.type === 'audience').at(-1);
  assert.equal(roster.generation, 3); assert.equal(roster.audienceRequestId, 3);
  assert.equal(roster.audience[0].id, 'current-C');
  view.onDestroy(); await tick();
});


test('OHOS diagnostics are opt-in, follow real output binding, and never infer a first frame', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {});
  const oldEvents = [];
  const old = new f.Session('room-secret', 1, false, e => oldEvents.push(e));
  await f.client.enter(old); old.audienceRenderer.onMixStreamViewCreated('surface-secret'); old.observe();
  await old.sendBarrage('message-secret');
  assert.equal(oldEvents.some(e => e.type === 'diagnostic'), false); assert.equal(f.uuidCalls(), 0); await f.client.leave(old);
  const events = [];
  const session = new f.Session('room-secret', 2, false, e => events.push(e), async () => {}, false, true);
  await f.client.enter(session); session.observe();
  assert.equal(events.some(e => e.type === 'diagnostic'), false);
  session.audienceRenderer.onMixStreamViewCreated('surface-secret');
  const diagnostics = () => events.filter(e => e.type === 'diagnostic');
  assert.deepEqual(diagnostics().map(e => [e.diagnosticKind, e.diagnosticState, e.diagnosticGeneration]),
    [['RENDER_BOUND', 'OBSERVED', 1], ['FIRST_FRAME', 'UNAVAILABLE', 1]]);
  session.player.state.playbackStatus = 2; [...f.timers.values()].forEach(fn => fn());
  session.audienceRenderer.onMixStreamViewCreated('surface-new');
  assert.equal(diagnostics().at(-1).diagnosticGeneration, 2);
  session.audienceRenderer.startPictureInPicture('pip-secret', () => {});
  assert.equal(diagnostics().at(-1).diagnosticGeneration, 3);
  session.audienceRenderer.stopPictureInPicture('pip-secret');
  assert.equal(diagnostics().at(-1).diagnosticGeneration, 4);
  assert.equal(diagnostics().filter(e => e.diagnosticKind === 'FIRST_FRAME').every(e => e.diagnosticState === 'UNAVAILABLE'), true);
  assert.equal(new Set(diagnostics().map(e => e.instanceId)).size, 1);
  assert.match(diagnostics()[0].instanceId, /^[a-f0-9-]{36}$/);
  assert.equal(JSON.stringify(diagnostics()).includes('secret'), false);
  await f.client.leave(session);
  const count = diagnostics().length; session.audienceRenderer.onMixStreamViewCreated('late');
  assert.equal(diagnostics().length, count);
});

test('OHOS barrage receipt captures operation/output generation and only real SDK integer codes', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {});
  const events = []; const s = new f.Session('room', 7, false, e => events.push(e), async () => {}, false, true);
  await f.client.enter(s); s.observe();
  const operationId = 'send:' + randomUUID();
  f.barrage.pending = deferred();
  const sending = s.sendBarrage('secret-content', operationId);
  s.audienceRenderer.onMixStreamViewCreated('surface');
  const failure = Object.assign(new Error('secret-sdk-message'), { code: 10017 });
  f.barrage.pending.reject(failure); await assert.rejects(sending, e => e === failure);
  const result = events.filter(e => e.diagnosticKind === 'BARRAGE_RESULT');
  assert.equal(result.length, 1); assert.equal(result[0].code, 10017);
  assert.equal(result[0].diagnosticGeneration, 0); assert.equal(result[0].operationId, operationId);
  assert.equal(result[0].generation, 7); assert.equal(result[0].diagnosticState, 'FAILED');
  assert.equal(JSON.stringify(result).includes('secret'), false);
  f.barrage.pending = null; await s.sendBarrage('secret-content', 'private-bad-id');
  const succeeded = events.at(-1);
  assert.equal(succeeded.diagnosticState, 'SUCCEEDED'); assert.equal(succeeded.code, undefined);
  assert.match(succeeded.operationId, /^[a-f0-9-]{36}$/); assert.equal(succeeded.diagnosticGeneration, 1);
  f.barrage.pending = deferred(); const late = s.sendBarrage('secret-content');
  await f.client.leave(s); const count = events.length;
  f.barrage.pending.resolve(); await assert.rejects(late, /released/); assert.equal(events.length, count);
});

test('OHOS preview reports setView binding and diagnostics cannot change legacy send receipts', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {});
  const events = []; const preview = new f.Session('room', 1, true, e => events.push(e), async () => {}, false, true);
  await f.client.enter(preview);
  assert.deepEqual(events.filter(e => e.type === 'diagnostic').map(e => e.diagnosticState), ['OBSERVED', 'UNAVAILABLE']);
  await f.client.leave(preview);
  const s = new f.Session('room', 2, false, e => { if (e.type === 'diagnostic') throw new Error('consumer'); }, async () => {}, false, true);
  await f.client.enter(s); s.observe(); s.audienceRenderer.onMixStreamViewCreated('surface');
  await s.sendBarrage('message');
  f.barrage.pending = deferred(); const sending = s.sendBarrage('message');
  const error = Object.assign(new Error('original'), { code: 'private-text' });
  f.barrage.pending.reject(error); await assert.rejects(sending, e => e === error);
  await f.client.leave(s);
});

test('OHOS IM observes real callbacks on the sole listener and retires replaced subscriptions', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {});
  const module = new f.Module({}); const events = [];
  const listen = (diagnosticEnabled) => module.call('listen', JSON.stringify({ id: 'same', groups: ['room-secret'], diagnosticEnabled }), e => events.push(e));
  listen(false); let listener = [...f.imListeners][0];
  listener.onConnecting(); listener.onConnectSuccess(); listener.onConnectFailed(6013, 'secret-sdk-message');
  assert.equal(events.length, 0); assert.equal(f.uuidCalls(), 0);
  listen(true); const old = listener; listener = [...f.imListeners][0];
  assert.equal(f.imListeners.size, 1); assert.equal(f.groupListeners.size, 1);
  old.onConnecting(); listener.onConnecting(); listener.onConnectSuccess(); listener.onConnectFailed(6013, 'secret-sdk-message');
  assert.deepEqual(events.map(e => e.diagnosticState), ['CONNECTING', 'CONNECTED', 'FAILED']);
  assert.equal(events[2].code, 6013); assert.equal(new Set(events.map(e => e.instanceId)).size, 1);
  assert.equal(events.every(e => e.diagnosticGeneration === 1), true);
  assert.equal(JSON.stringify(events).includes('secret'), false);
  listener.onConnecting(); listener.onConnectSuccess();
  assert.deepEqual(events.slice(-2).map(e => e.diagnosticGeneration), [2, 2]);
  listen(true); listener = [...f.imListeners][0]; listener.onConnectFailed(6013, 'secret');
  assert.equal(events.at(-1).diagnosticGeneration, 1);
  assert.notEqual(events.at(-1).instanceId, events[0].instanceId);
  listener.onUserSigExpired(); assert.equal(events.at(-1).type, 'expired');
  module.onDestroy(); const count = events.length; listener.onConnecting();
  assert.equal(events.length, count); assert.equal(f.imListeners.size, 0); assert.equal(f.groupListeners.size, 0);
});


test('OHOS view forwards opt-in and operation IDs while retaining Boolean/message SDK callbacks', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {}); f.client.setForeground(true);
  const events = []; const view = new f.View(); view.setProp('nativeLiveEvent', e => events.push(e)); view.attach();
  const join = deferred(); view.call('sdkJoin', JSON.stringify({ generation: 1, liveId: 'room', diagnosticEnabled: true }), join.resolve);
  assert.equal((await join.promise).success, true); view.call('sdkObserve', JSON.stringify({ generation: 1 }), null);
  view.session.audienceRenderer.onMixStreamViewCreated('surface');
  const operationId = randomUUID();
  view.call('sendBarrage', JSON.stringify({ message: 'secret-message', operationId }), null);
  const command = events.at(-1); assert.equal(command.type, 'command'); assert.equal(command.operationId, operationId);
  f.barrage.pending = deferred(); const reply = deferred();
  view.call('sdkSendBarrage', JSON.stringify({ generation: 1, message: 'secret-message', operationId }), reply.resolve);
  f.barrage.pending.reject(Object.assign(new Error('old-business-message'), { code: 10017 }));
  const result = await reply.promise;
  assert.equal(result.success, false); assert.equal(result.message, 'old-business-message');
  const diagnostic = events.find(e => e.diagnosticKind === 'BARRAGE_RESULT');
  assert.equal(diagnostic.operationId, operationId); assert.equal(diagnostic.code, 10017);
  f.barrage.pending = deferred(); const next = deferred();
  view.call('sdkSendBarrage', JSON.stringify({ generation: 1, message: 'secret-message' }), next.resolve);
  f.barrage.pending.reject(Object.assign(new Error('old-text'), { code: 'private-text' }));
  assert.equal((await next.promise).message, 'old-text');
  assert.equal(events.filter(e => e.diagnosticKind === 'BARRAGE_RESULT').at(-1).code, undefined);
  view.onDestroy(); await tick();
});


test('OHOS diagnostic extraction preserves null and undefined SDK rejection values', async () => {
  for (const enabled of [false, true]) {
    const f = fixture(); await f.client.login(123, 'viewer', 'sig', {});
    const events = []; const s = new f.Session('room', 1, false, e => events.push(e), async () => {}, false, enabled);
    await f.client.enter(s); s.observe();
    for (const error of [null, undefined]) {
      f.barrage.pending = deferred(); const sending = s.sendBarrage('private-content');
      f.barrage.pending.reject(error);
      await sending.then(() => assert.fail('SDK rejection must remain a rejection'), actual => assert.equal(actual, error));
      const diagnostic = events.filter(e => e.diagnosticKind === 'BARRAGE_RESULT');
      if (enabled) { assert.equal(diagnostic.at(-1).diagnosticState, 'FAILED'); assert.equal(diagnostic.at(-1).code, undefined); }
      else { assert.equal(diagnostic.length, 0); assert.equal(f.uuidCalls(), 0); }
    }
    await f.client.leave(s);
  }
});

async function playbackFixture(playbackMode, pending = false, pendingEnter = false) {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {}); f.client.setForeground(true);
  const view = new f.View(); const events = []; const replies = [];
  view.setProp('nativeLiveEvent', e => events.push(e)); view.attach();
  if (pending) f.live.join = deferred();
  if (pendingEnter) f.cloud.entering = deferred();
  view.call('sdkJoin', JSON.stringify({ generation: 1, liveId: 'A', diagnosticEnabled: true, playbackMode }), r => replies.push(r));
  await tick();
  const [listener] = f.cloud.callbacks;
  return { ...f, view, events, replies, listener, session: view.session, named: name => f.calls.filter(c => c[0] === name) };
}

test('AUTO joins one interactive channel and one media room, retains early sources, validates bound host Big, and stops Atomic before audio', async () => {
  const { view, session, calls, named, listener, cloud, replies, events, playerEvents } = await playbackFixture(undefined, false, true);
  assert.equal(view.trtcSession, session); assert.equal(view.playerSession, session);
  assert.deepEqual(named('recv'), [['recv', false, false]]);
  assert.ok(calls.findIndex(c => c[0] === 'listen') < calls.findIndex(c => c[0] === 'enterRoom'));
  assert.deepEqual(named('joinChannel'), [['joinChannel', 'A']]);
  assert.equal(named('joinLive').length, 0);
  assert.deepEqual(named('enterRoom'), [['enterRoom', {
    sdkAppId: 123, userId: 'viewer', userSig: 'sig', roomId: 0, strRoomId: 'A', role: 21,
  }, 1]]);
  for (const user of ['guest', 'host']) {
    listener.onUserVideoAvailable(user, true); listener.onUserAudioAvailable(user, true);
  }
  const [oldPlayer] = playerEvents;
  assert.equal(replies[0].success, true);
  assert.equal(named('startRemoteView').length, 0);
  cloud.entering.resolve(1); await tick();
  assert.equal(replies[0].ownerId, 'host');
  assert.deepEqual(named('play'), [['play', 'livekit://liveid=A']]);
  listener.onFirstVideoFrame('host', 0, 640, 360);
  assert.equal(named('stop').length, 0);
  session.trtc.setSurface(true);
  assert.deepEqual(named('startRemoteView'), [['startRemoteView', 'host', 0, session.trtc.viewId]]);
  assert.deepEqual(events.filter(e => e.diagnosticSource === 'OHOS_TRTC').map(e => e.diagnosticState), ['OBSERVED', 'UNAVAILABLE']);
  listener.onFirstVideoFrame('host', 1, 640, 360);
  listener.onFirstVideoFrame('guest', 0, 640, 360);
  listener.onFirstVideoFrame('host', 0, 0, 360);
  listener.onStatistics({ remoteStatisticsArray: [{ userId: 'guest', streamType: 0, frameRate: 25 },
    { userId: 'host', streamType: 1, frameRate: 25 }, { userId: 'host', streamType: 0, frameRate: 0 }] });
  assert.equal(named('stop').length, 0); assert.equal(named('mute').length, 0);
  const [latePlayer] = playerEvents;
  session.player.state.playbackStatus = 2; // another room's unscoped getState must not win
  listener.onFirstVideoFrame('host', 0, 640, 360);
  assert.equal(view.playerSession, null); assert.equal(view.trtcSession, session);
  assert.deepEqual(named('mute'), [['mute', 'host', false]]);
  assert.ok(calls.findIndex(c => c[0] === 'stop') < calls.findIndex(c => c[0] === 'mute'));
  assert.equal(playerEvents.size, 1);
  const eventCount = events.length;
  latePlayer('A', '{"type":"onPlayerError"}'); session.audienceRenderer.onMixStreamViewCreated('stale');
  assert.equal(events.length, eventCount);
  assert.equal(named('leaveLive').length, 0);
  view.onDestroy(); await tick();
  assert.equal(named('stop').length, 1); assert.equal(named('leaveChannel').length, 1);
  assert.equal(named('exitRoom').length, 1); assert.equal(named('leaveLive').length, 0); assert.deepEqual(named('recv').at(-1), ['recv', true, true]);
  assert.deepEqual(named('mute').at(-1), ['mute', 'host', true]);
  assert.equal(oldPlayer, latePlayer); assert.equal(playerEvents.size, 0);
});

test('slow AUTO warns once without committing, accepts late media, and ignores retired timer ticks', async () => {
  for (const route of ['AUTO', 'TRTC', 'ATOMIC_PLAYER']) {
    const { view, timers, listener, named, session, playerState } = await playbackFixture(route);
    const poll = [...timers.values()][0];
    for (let i = 0; i < 39; i++) poll();
    assert.equal(named('autoWarning').length, 0);
    for (let i = 0; i < 50; i++) poll();
    assert.equal(named('autoWarning').length, route === 'AUTO' ? 1 : 0);
    assert.equal(named('stop').length, 0);
    assert.equal(named('exitRoom').length, 0);
    if (route === 'AUTO') {
      session.trtc.setSurface(true);
      listener.onUserVideoAvailable('host', true);
      listener.onFirstVideoFrame('host', 0, 640, 360);
      playerState('A');
      assert.equal(named('stop').length, 1);
      assert.equal(view.playerSession, null);
    }
    view.onDestroy(); await tick();
    assert.equal(timers.size, 0);
  }
  const f = await playbackFixture('AUTO');
  const stale = [...f.timers.values()][0];
  f.view.onDestroy(); await tick();
  for (let i = 0; i < 50; i++) stale();
  assert.equal(f.named('autoWarning').length, 0);
});

test('AUTO retries failed statistics unsubscribe on leave without reselecting or losing channel events', async () => {
  const { view, playerStates, playerEvents, playerState, playerEvent, events, named } = await playbackFixture();
  const remove = playerStates.delete.bind(playerStates);
  playerStates.delete = () => { throw new Error('unsubscribe failed'); };
  playerState('A');
  assert.equal(playerStates.size, 1);
  assert.equal(view.trtcSession, null);
  playerStates.delete = remove;
  playerState('A');
  playerEvent('A', { type: 'onPlayerError', code: -8 });
  assert.equal(events.filter(e => e.type === 'playbackError').length, 1);
  assert.equal(named('exitRoom').length, 1);
  view.onDestroy(); await tick();
  assert.equal(playerStates.size, 0);
  assert.equal(playerEvents.size, 0);
});

test('AUTO host FPS can win without audio. Late audio and source restarts follow only the owner', async () => {
  const { view, session, named, listener } = await playbackFixture('AUTO');
  session.trtc.setSurface(true); listener.onUserVideoAvailable('host', true);
  listener.onStatistics({ remoteStatisticsArray: [{ userId: 'host', streamType: 0, frameRate: 25 }] });
  assert.equal(named('stop').length, 1); assert.equal(named('mute').length, 0);
  listener.onUserAudioAvailable('guest', true); listener.onUserAudioAvailable('host', true);
  listener.onUserAudioAvailable('host', false); listener.onUserAudioAvailable('host', true);
  listener.onUserVideoAvailable('host', false); listener.onUserVideoAvailable('host', true);
  assert.deepEqual(named('mute').map(c => c.slice(1)), [['host', false], ['host', true], ['host', false]]);
  assert.equal(named('startRemoteView').length, 2);
  session.player.state.playbackStatus = 2; session.observe();
  assert.equal(view.playerSession, null);
  view.onDestroy(); await tick();
});

test('AUTO locks only room-scoped PLAYING or positive Atomic FPS before TRTC evidence', async () => {
  for (const frameRace of [true, false]) {
    const { view, session, named, listener, playerState, playerStates, live, events } = await playbackFixture();
    session.trtc.setSurface(true); listener.onUserVideoAvailable('host', true); listener.onUserAudioAvailable('host', true);
    playerState('other');
    playerState('other', { property: 'statistics', statistics: { videoFps: 20 } });
    playerState('A', { property: 'statistics', statistics: { videoFps: 0 } });
    playerState('A', { property: 'playbackStatus', playbackStatus: 1 });
    assert.equal(view.trtcSession, session);
    if (frameRace) playerState('A');
    else playerState('A', { property: 'statistics', statistics: { videoFps: 1 } });
    assert.equal(playerStates.size, 0);
    listener.onUserVideoAvailable('host', true); listener.onFirstVideoFrame('host', 0, 640, 360);
    assert.equal(view.trtcSession, null); assert.equal(view.playerSession, session);
    assert.equal(named('stop').length, 0); assert.equal(named('mute').length, 0);
    assert.deepEqual(named('stopRemoteView'), [['stopRemoteView', 'host', 0]]);
    const [room] = live.listeners;
    room.onLiveEnded('other'); room.onKickedOutOfLive('A', 0, 'removed'); room.onLiveEnded('A');
    assert.deepEqual(events.filter(e => ['kickedOut', 'ended'].includes(e.type)).map(e => e.type), ['kickedOut']);
    view.onDestroy(); await tick();
    assert.equal(live.listeners.size, 0); assert.equal(named('leaveLive').length, 0);
  }
});

test('AUTO retires the probe on mixed playback and serializes reentry behind both outstanding callbacks', async () => {
  for (const pendingEnter of [true, false]) {
    const { cloud, view, playerState, named, listener, events } = await playbackFixture('AUTO', false, pendingEnter);
    cloud.exiting = deferred();
    playerState('A');
    assert.equal(named('exitRoom').length, pendingEnter ? 0 : 1);
    assert.equal(named('leaveChannel').length, 0);
    let next;
    view.call('sdkJoin', '{"generation":2,"liveId":"B","playbackMode":"ATOMIC_PLAYER"}', r => next = r);
    await tick();
    assert.equal(named('joinChannel').length, 1);
    if (pendingEnter) { cloud.entering.resolve(1); await tick(); }
    assert.equal(named('exitRoom').length, 1);
    assert.equal(named('detach').length, 0);
    assert.deepEqual(named('recv'), [['recv', false, false]]);
    assert.equal(next, undefined);
    cloud.exiting.resolve(); await tick();
    assert.equal(next.success, true);
    assert.deepEqual(named('joinChannel'), [['joinChannel', 'A'], ['joinChannel', 'B']]);
    assert.deepEqual(named('recv').at(-1), ['recv', true, true]);
    assert.equal(named('detach').length, 1);
    const count = events.length;
    listener.onExitRoom(2); listener.onUserVideoAvailable('host', true);
    assert.equal(events.length, count);
    view.onDestroy(); await tick();
    assert.equal(named('exitRoom').length, 1);
  }
});

test('forced TRTC invalidation during entry never starts media and a new room waits for exit', async () => {
  const { view, cloud, listener, session, named, replies } = await playbackFixture('TRTC', false, true);
  session.trtc.setSurface(true);
  listener.onUserVideoAvailable('host', true); listener.onUserAudioAvailable('host', true);
  view.call('sdkInvalidateJoin', '{"generation":1}', null);
  cloud.exiting = deferred();
  let left;
  view.call('sdkLeave', '{"generation":1}', reply => left = reply);
  const next = deferred();
  view.call('sdkJoin', '{"generation":2,"liveId":"B","playbackMode":"ATOMIC_PLAYER"}', next.resolve);
  await tick();
  assert.equal(named('joinChannel').length, 1);
  assert.equal(named('exitRoom').length, 0);
  cloud.entering.resolve(1); await tick();
  assert.equal(replies[0].success, false);
  assert.equal(left, undefined);
  assert.equal(named('exitRoom').length, 1);
  assert.equal(named('joinChannel').length, 1);
  assert.equal(named('mute').length, 0);
  assert.equal(named('startRemoteView').length, 0);
  cloud.exiting.resolve();
  assert.equal((await next.promise).success, true);
  assert.equal(left.success, true);
  assert.equal(named('joinChannel').length, 2);
  view.onDestroy(); await tick();
});

test('AUTO ignores late owner frames and FPS after the probe exits with a server error', async () => {
  const { view, session, listener, named, playerState, events } = await playbackFixture('AUTO');
  session.trtc.setSurface(true);
  listener.onUserVideoAvailable('host', true);
  assert.equal(named('startRemoteView').length, 1);
  listener.onExitRoom(3);
  assert.equal(view.trtcSession, null);
  assert.equal(events.some(e => e.type === 'playbackError'), false);
  listener.onFirstVideoFrame('host', 0, 640, 360);
  listener.onStatistics({ remoteStatisticsArray: [{ userId: 'host', streamType: 0, frameRate: 25 }] });
  assert.equal(named('stop').length, 0);
  playerState('A');
  assert.equal(view.playerSession, session);
  assert.equal(view.trtcSession, null);
  view.onDestroy(); await tick();
  assert.equal(named('exitRoom').length, 0);
  assert.equal(named('detach').length, 1);
});

test('AUTO reports a player failure before or after a passive TRTC probe exit', async () => {
  for (const playerFirst of [true, false]) {
    const { view, listener, playerEvent, events, named } = await playbackFixture('AUTO');
    const fail = () => playerEvent('A', { type: 'onPlayerError', code: -2301, message: 'play failed' });
    const failures = () => events.filter(e => e.type === 'playbackError');
    if (playerFirst) fail();
    listener.onError(-1);
    assert.equal(failures().length, 0);
    listener.onExitRoom(3);
    if (!playerFirst) fail();
    assert.deepEqual(failures().map(e => [e.generation, e.code, e.message]), [[1, -2301, 'play failed']]);
    view.onDestroy(); await tick();
    assert.equal(named('exitRoom').length, 0);
    assert.equal(failures().length, 1);
  }
});

test('TRTC passive exit maps terminal reasons once across media, channel and list callbacks', async () => {
  for (const [reason, terminal] of [[2, 'ended'], [1, 'kickedOut']]) {
    const { view, listener, playerEvent, live, named, events } = await playbackFixture('TRTC');
    listener.onExitRoom(reason);
    assert.equal(events.at(-1).type, terminal);
    playerEvent('A', { type: 'onLiveEnded' });
    live.endLive('A');
    assert.deepEqual(events.filter(e => ['ended', 'kickedOut', 'playbackError'].includes(e.type)).map(e => e.type), [terminal]);
    view.onDestroy(); await tick();
    assert.equal(named('exitRoom').length, 0);
    assert.equal(named('leaveChannel').length, 1);
    assert.equal(named('detach').length, 1);
  }
});

test('TRTC winner retains room-scoped channel terminals while ignoring unused player errors', async () => {
  const { session, listener, view, events, live, playerEvent } = await playbackFixture('AUTO');
  session.trtc.setSurface(true); listener.onUserVideoAvailable('host', true);
  listener.onFirstVideoFrame('host', 0, 640, 360);
  assert.equal(view.playerSession, null);
  const before = events.length;
  playerEvent('B', { type: 'onKickedOut' });
  playerEvent('A', { type: 'onPlayerError', code: -99 });
  playerEvent('A', { type: 'onKickedOut', message: 'removed' });
  live.endLive('A'); listener.onExitRoom(2);
  assert.deepEqual(events.slice(before).map(e => e.type), ['kickedOut']);
  view.onDestroy(); await tick();
});

test('AUTO reports the latest player failure when both paths fail in either order', async () => {
  for (const playerFirst of [true, false]) {
    const { view, cloud, events, playerEvent } = await playbackFixture('AUTO', false, true);
    const failures = () => events.filter(e => e.type === 'playbackError');
    const fail = () => playerEvent('A', { type: 'onPlayerError', code: -2301, message: 'play failed' });
    if (playerFirst) {
      playerEvent('A', { type: 'onPlayerError', code: -1 });
      fail();
      playerEvent('B', { type: 'onPlayerError', code: -2 });
    }
    assert.equal(failures().length, 0);
    cloud.entering.resolve(-7); await tick();
    if (!playerFirst) fail();
    assert.deepEqual(failures().map(e => [e.generation, e.code, e.message]), [[1, -2301, 'play failed']]);
    view.onDestroy(); await tick();
    assert.equal(failures().length, 1);
  }
});

test('AUTO discards probe errors on either successful route, host end or replacement', async () => {
  for (const outcome of ['player', 'trtc', 'ended', 'replaced']) {
    const { view, cloud, events, playerEvent, playerState, session, listener, live } = await playbackFixture('AUTO', false, true);
    playerEvent('A', { type: 'onPlayerError', code: -2301 });
    if (outcome === 'player') playerState('A');
    if (outcome === 'ended') live.endLive('A');
    let next;
    if (outcome === 'replaced') {
      view.call('sdkJoin', '{"generation":2,"liveId":"A","playbackMode":"ATOMIC_PLAYER"}', reply => next = reply);
      await tick();
    }
    cloud.entering.resolve(outcome === 'trtc' ? 1 : -7); await tick();
    if (outcome === 'trtc') {
      session.trtc.setSurface(true); listener.onUserVideoAvailable('host', true);
      listener.onFirstVideoFrame('host', 0, 640, 360);
      assert.equal(view.playerSession, null);
    }
    if (outcome === 'player') assert.equal(view.trtcSession, null);
    if (outcome === 'ended') assert.equal(events.at(-1).type, 'ended');
    if (outcome === 'replaced') { await tick(); assert.equal(next.success, true); }
    view.onDestroy(); await tick();
    assert.equal(events.some(e => e.type === 'playbackError'), false);
  }
});

test('TRTC entry error does not preempt the SDK entry result or leave a cancellation timer', async () => {
  for (const result of [1, -7]) {
    const { view, listener, cloud, named, replies, timers } = await playbackFixture('TRTC', false, true);
    listener.onError(-7);
    listener.onError(-7);
    assert.equal(timers.size, 1);
    cloud.entering.resolve(result);
    await tick();
    assert.equal(replies[0].success, result > 0);
    for (const timer of timers.values()) timer();
    assert.equal(named('exitRoom').length, 0);
    view.onDestroy(); await tick();
    assert.equal(timers.size, 0);
    assert.equal(named('exitRoom').length, result > 0 ? 1 : 0);
  }
});

test('TRTC entry cancellation retries a synchronous failure once and defers to real receipts', async () => {
  for (const outcome of ['success', 'failed', 'entered', 'rejected', 'exited']) {
    const { view, listener, cloud, timers, named, replies } = await playbackFixture('TRTC', false, true);
    const exit = cloud.exitRoom.bind(cloud);
    let attempts = 0;
    cloud.exitRoom = () => {
      if (++attempts === 1 || outcome === 'failed') throw new Error('temporary exit failure');
      exit();
    };
    listener.onError(-7);
    for (const timer of [...timers.values()]) timer();
    assert.equal(attempts, 1);
    assert.equal(named('exitWarning').length, 1);
    if (outcome === 'entered') listener.onEnterRoom(1);
    if (outcome === 'rejected') listener.onEnterRoom(-7);
    if (outcome === 'exited') listener.onExitRoom(0);
    if (outcome === 'success' || outcome === 'failed') {
      cloud.exiting = deferred();
      for (const timer of [...timers.values()]) timer();
      listener.onError(-7);
      assert.equal(attempts, 2);
      assert.equal(named('exitWarning').length, outcome === 'failed' ? 2 : 1);
      assert.equal(timers.size, 1);
      assert.equal(replies.length, 0);
      assert.equal(cloud.callbacks.size, 1);
      if (outcome === 'failed') listener.onExitRoom(0);
      else cloud.exiting.resolve();
    } else {
      assert.equal(timers.size, 0);
      assert.equal(attempts, 1);
    }
    await tick();
    assert.equal(replies[0].success, outcome === 'entered');
    view.onDestroy(); await tick();
    assert.equal(cloud.callbacks.size, 0);
    assert.equal(timers.size, 0);
  }
});

test('TRTC error without entry result requests exit but waits for the real receipt before switching rooms', async () => {
  for (const mode of ['TRTC', 'AUTO']) {
    const { view, listener, cloud, named, timers, session } = await playbackFixture(mode, false, true);
    session.trtc.setSurface(true);
    listener.onUserVideoAvailable('host', true);
    cloud.exiting = deferred();
    listener.onError(-7);
    const next = deferred();
    view.call('sdkJoin', '{"generation":2,"liveId":"B","playbackMode":"ATOMIC_PLAYER"}', next.resolve);
    await tick();
    assert.equal(named('exitRoom').length, 0);
    for (const timer of [...timers.values()]) timer();
    await tick();
    assert.equal(named('exitRoom').length, 1);
    cloud.entering.resolve(1); await tick();
    assert.equal(named('startRemoteView').length, 0);
    assert.equal(named('joinChannel').length, 1);
    assert.equal(cloud.callbacks.size, 1);
    cloud.exiting.resolve(); await tick();
    assert.equal((await next.promise).success, true);
    assert.equal(named('exitRoom').length, 1);
    assert.equal(cloud.callbacks.size, 0);
    view.onDestroy(); await tick();
    assert.equal(timers.size, 0);
  }
});

test('silent TRTC entry and exit fail callers without handing over the cloud until real exit', async () => {
  for (const mode of ['TRTC', 'AUTO']) {
    const { view, cloud, replies, events, timers, named, playerEvent, session, listener } = await playbackFixture(mode, false, true);
    cloud.exiting = deferred();
    if (mode === 'AUTO') playerEvent('A', { type: 'onPlayerError', code: -2301 });
    const cancel = [...timers.values()].find(fn => fn.ms === 20000);
    cancel(); await tick();
    assert.equal(named('exitRoom').length, 1);
    const expire = [...timers.values()].find(fn => fn.ms === 20000);
    expire(); await tick();
    if (mode === 'TRTC') assert.deepEqual(replies.map(r => r.success), [false]);
    else {
      assert.deepEqual(replies.map(r => r.success), [true]);
      assert.deepEqual(events.filter(e => e.type === 'playbackError').map(e => e.code), [-2301]);
    }
    session.trtc.setSurface(true);
    cloud.entering.resolve(1); await tick();
    listener.onUserVideoAvailable('host', true);
    assert.equal(named('startRemoteView').length, 0);
    let left, next;
    view.call('sdkLeave', '{"generation":1}', r => left = r);
    view.call('sdkJoin', '{"generation":2,"liveId":"B","playbackMode":"ATOMIC_PLAYER"}', r => next = r);
    await tick();
    assert.equal(left.success, false);
    assert.equal(next.success, false);
    assert.equal(named('joinChannel').length, 1);
    assert.equal(cloud.callbacks.size, 1);
    cloud.exiting.resolve(); await tick();
    assert.equal(cloud.callbacks.size, 0);
    cloud.entering = null;
    cloud.exiting = null;
    view.call('sdkJoin', '{"generation":3,"liveId":"C","playbackMode":"TRTC"}', r => next = r);
    await tick();
    assert.equal(next.success, true);
    cancel(); expire(); listener.onExitRoom(0); await tick();
    assert.equal(named('exitRoom').length, 1);
    assert.equal(cloud.callbacks.size, 1);
    view.onDestroy(); await tick();
    assert.equal(timers.size, 0);
  }
});

test('TRTC ordinary exit tolerates one throw and fences a missing receipt until late confirmation', async () => {
  const { view, cloud, timers, named } = await playbackFixture('TRTC');
  cloud.exiting = deferred();
  const exit = cloud.exitRoom.bind(cloud);
  let attempts = 0, left, next;
  cloud.exitRoom = () => {
    if (++attempts === 1) throw new Error('first exit failed');
    exit();
  };
  view.call('sdkLeave', '{"generation":1}', r => left = r);
  await tick();
  const retry = [...timers.values()].find(fn => fn.ms === 1000);
  retry(); retry(); await tick();
  assert.equal(attempts, 2);
  assert.equal(left, undefined);
  [...timers.values()][0](); await tick();
  assert.equal(left.success, false);
  view.call('sdkJoin', '{"generation":2,"liveId":"B"}', r => next = r);
  await tick();
  assert.equal(next.success, false);
  assert.equal(named('joinChannel').length, 1);
  cloud.exiting.resolve(); await tick();
  assert.equal(cloud.callbacks.size, 0);
  assert.equal(timers.size, 0);
  view.onDestroy(); await tick();
});

test('AUTO route commit failure reports once, ends only the probe and still permits explicit leave', async () => {
  for (const winner of ['TRTC', 'ATOMIC_PLAYER']) {
    const { view, session, listener, events, named, playerEvent, playerState } = await playbackFixture('AUTO');
    session.trtc.setSurface(true);
    listener.onUserVideoAvailable('host', true);
    listener.onUserAudioAvailable('host', true);
    session.routeChanged = () => { throw new Error('view retired'); };
    if (winner === 'TRTC') listener.onFirstVideoFrame('host', 0, 640, 360);
    else playerState('A');
    listener.onFirstVideoFrame('host', 0, 640, 360);
    listener.onError(-1);
    playerEvent('A', { type: 'onPlayerError', code: -1 });
    await tick();
    assert.equal(named('mute').length, 0);
    assert.equal(named('exitRoom').length, 1);
    assert.equal(named('leaveChannel').length, 0);
    assert.deepEqual(events.filter(e => ['ended', 'kickedOut', 'playbackError'].includes(e.type)).map(e => e.type), ['playbackError']);
    let left;
    view.call('sdkLeave', '{"generation":1}', r => left = r);
    await tick();
    assert.equal(left.success, true);
    assert.equal(named('leaveChannel').length, 1);
    assert.equal(named('exitRoom').length, 1);
    view.onDestroy(); await tick();
  }
});

test('selected TRTC skips media probe statistics after binding video', async () => {
  const { view, listener, session } = await playbackFixture('AUTO');
  session.trtc.setSurface(true);
  listener.onUserVideoAvailable('host', true);
  listener.onFirstVideoFrame('host', 0, 640, 360);
  assert.equal(view.playerSession, null);
  listener.onStatistics({ get remoteStatisticsArray() { throw new Error('unnecessary statistics scan'); } });
  view.onDestroy(); await tick();
});

test('TRTC entry failure rejects forced media but preserves the AUTO channel and player', async () => {
  for (const mode of ['TRTC', 'AUTO']) {
    const { view, cloud, replies, named, listener, session } = await playbackFixture(mode, false, true);
    session.trtc.setSurface(true); listener.onUserVideoAvailable('host', true);
    assert.equal(named('startRemoteView').length, 0);
    assert.equal(replies.length, mode === 'TRTC' ? 0 : 1);
    cloud.entering.resolve(-7); await tick();
    assert.equal(replies[0].success, mode === 'AUTO');
    if (mode === 'AUTO') {
      assert.equal(view.trtcSession, null);
      assert.equal(view.playerSession, session);
      assert.equal(named('stop').length, 0);
    }
    view.onDestroy(); await tick();
    assert.equal(named('exitRoom').length, 0);
    assert.equal(named('leaveChannel').length, 1);
    assert.equal(cloud.callbacks.size, 0);
  }
});

test('forced TRTC creates only an interactive channel and moves the owner output to PiP then back', async () => {
  const { view, session, named, listener, pip, client } = await playbackFixture('TRTC');
  assert.equal(view.playerSession, null); assert.equal(named('newPlayer').length, 1);
  assert.equal(named('joinLive').length, 0); assert.equal(named('joinChannel').length, 1);
  session.trtc.setSurface(true); listener.onUserVideoAvailable('host', true); listener.onUserAudioAvailable('host', true);
  assert.deepEqual(named('mute'), [['mute', 'host', false]]);
  let reply; view.call('enterPictureInPicture', '{"wideContent":true}', r => reply = r); await tick();
  assert.equal(reply.accepted, true);
  const surface = view.pictureInPictureSurface;
  assert.equal(surface.libraryName, 'liteavsdk'); pip.controllers[0].emit(2);
  await client.restorePictureInPicture();
  assert.deepEqual(named('updateRemoteView').map(c => c.slice(1)), [['host', 0, surface.viewId], ['host', 0, session.trtc.viewId]]);
  view.onDestroy(); await tick();
  assert.equal(named('leaveLive').length, 0); assert.equal(named('play').length, 0);
  assert.equal(named('exitRoom').length, 1); assert.equal(named('leaveChannel').length, 1);
});

test('forced Atomic retains joinChannel and never touches shared TRTC or joinLive. Invalid modes are rejected', async () => {
  const { view, named, replies } = await playbackFixture('ATOMIC_PLAYER');
  assert.equal(replies[0].success, true); assert.equal(view.trtcSession, null);
  assert.equal(named('cloud').length, 0); assert.equal(named('joinLive').length, 0);
  assert.equal(named('joinChannel').length, 1); assert.equal(named('fetchInfo').length, 1);
  for (const invalid of ['trtc', 'unknown', null, 0]) {
    let reply;
    view.call('sdkJoin', JSON.stringify({ generation: 2, liveId: 'B', playbackMode: invalid }), r => reply = r);
    assert.equal(reply.success, false); assert.equal(view.session.liveId, 'A');
  }
  view.onDestroy(); await tick(); assert.equal(named('leaveChannel').length, 1);
});

test('AUTO stop failure never unmutes and late callbacks cannot switch routes after a same-room restart', async () => {
  const { view, session, named, listener, live, cloud, events, calls, playerStates } = await playbackFixture();
  session.trtc.setSurface(true); listener.onUserVideoAvailable('host', true); listener.onUserAudioAvailable('host', true);
  cloud.exiting = deferred();
  session.player.stopPlay = () => { throw new Error('stop failed'); };
  listener.onFirstVideoFrame('host', 0, 640, 360);
  assert.equal(playerStates.size, 0);
  assert.equal(named('mute').length, 0); assert.equal(events.filter(e => e.type === 'playbackError').length, 1);
  const [oldRoom] = live.listeners;
  view.call('sdkJoin', '{"generation":2,"liveId":"A","playbackMode":"ATOMIC_PLAYER"}', null);
  await tick(); assert.equal(named('joinChannel').length, 1);
  assert.equal(named('exitRoom').length, 1);
  cloud.exiting.resolve(); await tick(); assert.equal(named('joinChannel').length, 2);
  const count = calls.length; const eventCount = events.length;
  listener.onUserAudioAvailable('host', true); listener.onFirstVideoFrame('host', 0, 640, 360); oldRoom.onLiveEnded('A');
  assert.equal(calls.length, count); assert.equal(events.length, eventCount);
  view.onDestroy(); await tick();
});

test('AUTO validates metadata and exits pending joins without playing or activating expired listeners', async () => {
  for (const action of ['exit', 'ended', 'wrongRoom', 'noOwner']) {
    const { view, session, named, listener, live, cloud } = await playbackFixture(undefined, true);
    session.trtc.setSurface(true); assert.equal(listener, undefined);
    if (action === 'exit') view.onDestroy();
    if (action === 'ended') live.endLive('A');
    if (action === 'wrongRoom') live.override = { liveID: 'B' };
    if (action === 'noOwner') live.override = { liveOwner: { userID: '' } };
    live.join.resolve(); await tick();
    if (action !== 'exit') view.onDestroy();
    await tick();
    assert.equal(named('play').length, 0); assert.equal(named('startRemoteView').length, 0);
    assert.equal(live.liveState.currentLive.liveID, '');
    assert.equal(named('leaveChannel').length, 1); assert.equal(cloud.callbacks.size, 0); assert.equal(live.listeners.size, 0);
    assert.equal(named('enterRoom').length, 0); assert.equal(named('recv').length, 0);
  }
});

test('background keeps the current audience but cannot start a different mode until the host returns', async () => {
  const { view, client, events } = await playbackFixture();
  client.setForeground(false);
  view.setProp('room', '{"liveId":"A","playbackMode":"TRTC"}');
  let event = events.at(-1);
  assert.equal(event.type, 'configuration'); assert.equal(event.generation, 1);
  assert.equal(event.visible, true); assert.equal(event.canStart, false);
  view.call('sdkLeave', '{"generation":1}', null); await tick();
  view.setVisible(false); client.setForeground(true);
  assert.equal(events.at(-1).canStart, false);
  view.setVisible(true); event = events.at(-1);
  assert.equal(event.canStart, true); assert.equal(event.visible, true);
  let result; view.call('sdkJoin', '{"generation":2,"liveId":"A","playbackMode":"TRTC"}', r => result = r);
  await tick(); assert.equal(result.success, true); assert.equal(view.playerSession, null);
  view.onDestroy(); await tick();
});

test('cancelled pending joins return their result without playback and wait for sdkLeave exactly once', async () => {
  for (const mode of ['AUTO', 'TRTC', 'ATOMIC_PLAYER']) {
    const { view, session, named, listener, live, replies } = await playbackFixture(mode, true);
    session.trtc?.setSurface(true);
    listener?.onUserVideoAvailable('host', true); listener?.onUserAudioAvailable('host', true);
    let stale; view.call('sdkInvalidateJoin', '{"generation":0}', r => stale = r);
    assert.equal(stale.success, false); assert.equal(session.closed, false);
    view.call('sdkInvalidateJoin', '{"generation":1}', null); await tick();
    assert.equal(session.closed, true); assert.equal(named('leave').length, 0);
    live.join.resolve(); await tick();
    assert.equal(replies.length, 1); assert.equal(replies[0].success, false);
    for (const method of ['play', 'startRemoteView', 'mute', 'leave', 'fetchInfo']) assert.equal(named(method).length, 0);
    let left;
    view.call('sdkLeave', '{"generation":1}', r => left = r); await tick();
    assert.equal(left.success, true); assert.equal(named('enterRoom').length, 0);
    view.onDestroy(); await tick(); assert.equal(named('leave').length, 1);
  }
});

test('same-room preview then watch restores volume after the URL binds the live ID', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {});
  for (const [index, mode] of [undefined, 'AUTO', 'ATOMIC_PLAYER'].entries()) {
    const session = new f.Session('A', index + 1, !mode, () => {}, undefined, false, false, mode);
    await f.client.enter(session);
    assert.deepEqual(f.calls.filter(c => ['play', 'volume'].includes(c[0])).slice(-2), [['play', 'livekit://liveid=A'], ['volume', mode ? 100 : 0]]);
    await f.client.leave(session); assert.equal(f.playerStates.size, 0);
  }
});

test('LiveListStore host end settles media once without leaving the destroyed room or polling its stores', async () => {
  for (const route of ['TRTC', 'AUTO']) {
    const { view, session, events, listener, live, named, audience, timers, cloud, client } = await playbackFixture(route);
    session.observe();
    session.trtc.setSurface(true);
    listener.onUserVideoAvailable('host', true);
    live.endLive('A');
    assert.equal(events.at(-1).type, 'ended');
    const count = events.length;
    live.endLive('A');
    audience.liveAudienceState.audienceCount++;
    for (const timer of timers.values()) timer();
    session.observe();
    assert.equal(events.length, count);

    const leave = deferred();
    view.call('sdkLeave', '{"generation":1}', leave.resolve);
    view.onDestroy();
    assert.equal((await leave.promise).success, true);
    assert.equal(live.liveState.currentLive.liveID, '');
    assert.equal(named('leaveLive').length, 0);
    assert.equal(named('leaveChannel').length, 1); assert.equal(named('exitRoom').length, 1);
    assert.equal(named('stopRemoteView').length, 1);
    assert.equal(named('stop').length, route === 'AUTO' ? 1 : 0);
    assert.equal(live.listeners.size, 0);
    assert.equal(cloud.callbacks.size, 0);
    assert.equal(audience.listeners.size, 0);
    assert.equal(timers.size, 0);
    assert.deepEqual(named('recv').at(-1), ['recv', true, true]);
    assert.equal(client.isReady(), true);
  }
});

test('a matching host end during a queued exit suppresses redundant leave without closing the next room', async () => {
  const { view, live, named, events } = await playbackFixture('AUTO');
  const leave = deferred();
  view.call('sdkLeave', '{"generation":1}', leave.resolve);
  live.endLive('A');
  assert.equal((await leave.promise).success, true);
  assert.equal(events.filter(e => e.type === 'ended').length, 0);
  assert.equal(named('leaveLive').length, 0);
  const joined = deferred();
  view.call('sdkJoin', '{"generation":2,"liveId":"B","playbackMode":"TRTC"}', joined.resolve);
  assert.equal((await joined.promise).success, true);
  view.onDestroy(); await tick();
  assert.equal(named('leaveLive').length, 0);
  assert.deepEqual(named('leaveChannel'), [['leaveChannel', 'A'], ['leaveChannel', 'B']]);
  assert.equal(named('exitRoom').length, 2);
});

test('ordinary exit still awaits onExitRoom once after an unrelated host ends', async () => {
  const { view, live, cloud, named } = await playbackFixture('AUTO');
  [...live.listeners][0].onLiveEnded('other');
  cloud.exiting = deferred();
  let result;
  view.call('sdkLeave', '{"generation":1}', reply => result = reply);
  await tick();
  assert.equal(result, undefined);
  assert.deepEqual(named('leaveChannel'), [['leaveChannel', 'A']]);
  assert.equal(named('exitRoom').length, 1);
  cloud.exiting.resolve(); await tick();
  assert.equal(result.success, true);
  view.onDestroy(); await tick();
  assert.equal(named('exitRoom').length, 1); assert.equal(named('leaveLive').length, 0);
});

test('zero initial delta count loads once and rereads count without converting or publishing a roster', async () => {
  const f = fixture(); const { view, events } = await joinedView(f, true);
  const requests = pendingAudienceFetches(f);
  let reads = 0;
  f.audience.liveAudienceState.audienceList.getAllData = () => { reads++; return []; };
  view.call('sdkObserve', '{"generation":1}', null);
  view.call('sdkObserve', '{"generation":1}', null);
  assert.equal(requests.length, 1);
  assert.equal(f.barrage.barrageState.messageList.listeners.size, 1);
  f.audience.liveAudienceState.audienceCount = 31;
  requests[0].resolve([{ userID: 'cached' }]); await tick();
  assert.deepEqual(events.filter(e => e.type === 'audienceCount').map(e => e.count), [0, 31]);
  assert.equal(reads, 0);
  assert.equal(events.some(e => e.type === 'audience'), false);
  view.onDestroy(); await tick();
});

test('roster open during initialization keeps its own request and cannot publish initialization data', async () => {
  for (const failed of [false, true]) {
    const f = fixture(); const { view, events } = await joinedView(f, true);
    const requests = pendingAudienceFetches(f);
    view.call('sdkObserve', '{"generation":1}', null);
    view.call('sdkSetAudienceSubscribed', '{"generation":1,"subscribed":true,"audienceRequestId":7}', null);
    assert.equal(requests.length, 1);
    if (failed) requests[0].reject(new Error('initial fetch failed'));
    else requests[0].resolve([{ userID: 'initial' }]);
    await tick();
    assert.equal(events.some(e => e.type === 'audience'), false);
    assert.equal(requests.length, 2);
    requests[1].resolve([{ userID: 'fresh' }]); await tick();
    assert.deepEqual(events.filter(e => e.type === 'audience').map(e => [e.audienceRequestId, e.audience[0].id]), [[7, 'fresh']]);
    view.onDestroy(); await tick();
  }
});
