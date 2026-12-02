const assert = require('node:assert/strict');
const test = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const ts = require(process.env.TYPESCRIPT_PATH || '/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/ets/build-tools/ets-loader/node_modules/typescript');
const root = path.resolve(__dirname, '../live-native/src/main/ets');
const deferred = () => { let resolve, reject; const promise = new Promise((r, j) => { resolve = r; reject = j; }); return { promise, resolve, reject }; };
const tick = async () => { for (let i = 0; i < 24; i++) await Promise.resolve(); };

function fixture() {
  const calls = [];
  const timers = new Map();
  let nextTimer = 0;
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
  const audience = { listeners: new Set(), liveAudienceState: { audienceCount: 0, audienceList: source(), messageBannedUserList: source() }, async fetchAudienceList() {},
    addLiveAudienceListener(value) { this.listeners.add(value); }, removeLiveAudienceListener(value) { this.listeners.delete(value); } };
  const likes = { async sendLike(count) { calls.push(['like', count]); if (likes.pending) await likes.pending.promise; }, addLikeListener() {}, removeLikeListener() {} };
  const friendship = { followed: false, fans: 9, resultCode: 0,
    async checkFollowType(ids) { calls.push(['checkFollow', ...ids]); return [{ userID: ids[0], resultCode: this.resultCode, followType: this.followed ? 3 : 2 }]; },
    async followUser(ids) { calls.push(['follow', ...ids]); this.followed = true; return [{ userID: ids[0], resultCode: this.resultCode }]; },
    async unfollowUser(ids) { calls.push(['unfollow', ...ids]); this.followed = false; return [{ userID: ids[0], resultCode: this.resultCode }]; },
    async getUserFollowInfo(ids) { return [{ userID: ids[0], resultCode: this.resultCode, followersCount: this.fans }]; },
  };
  const live = { listeners: new Set(), join: null, leave: null, liveState: { currentLive: { liveID: '' } },
    async fetchLiveInfo(id) { calls.push(['fetchInfo', id]); if (this.infoError) throw this.infoError; return { liveID: id, liveName: id, notice: '', liveOwner: { userID: 'host', userName: '', avatarURL: '' } }; },
  };

  class Player {
    constructor() { calls.push(['newPlayer']); }
    state = { playbackStatus: 0 }; listener = null;
    setView(view) { this.view = view; }
    async joinChannel(id) { calls.push(['join', id]); if (live.join) await live.join.promise; if (live.joinError) throw live.joinError; }
    leaveChannel() { throw new Error('void leave must not bypass settlement'); }
    setVolume(value) { this.volume = value; }
    addListener(value) { this.listener = value; } removeListener() { this.listener = null; }
    startPlay(url) { calls.push(['play', url]); } stopPlay() { calls.push(['stop']); }
    getState() { return this.state; }
  }
  const ability = { moveError: null, moveWait: null };
  const windowContext = { windowContext: true, async moveAbilityToBackground() { calls.push(['moveBackground']); if (ability.moveWait) await ability.moveWait.promise; if (ability.moveError) throw ability.moveError; } };
  class BaseView { hostContext = windowContext; getUIContext() { return { getHostContext: () => this.hostContext }; } setProp() { return false; } onDestroy() {} }
  const sdk = { AtomicPlayer: Player, AtomicLiveController: { create() { return {}; } }, AtomicLiveView: class {}, AtomicLiveViewType: { playView: 0 },
    BarrageStore: { create: () => barrage }, BarrageType: { TEXT: 0 }, LikeStore: { create: () => likes }, LikeListener: class {},
    LiveAudienceStore: { create: () => audience }, LiveAudienceListener: class {}, LiveListStore: { shared: () => live }, LiveListListener: class {},
    LoginStore: { shared: () => login }, LoginStatus: { LOGINED: 1 }, PlayerListener: class {}, PlayerPlaybackStatus: { PLAYING: 2 }, UserProfile: class {},
    V2TIMManager: { getFriendshipManager: () => friendship, getInstance: () => ({ getLoginUser: () => identity.user, getLoginStatus: () => identity.status }) },
    EngineBridge: { async call(method, data, id) {
      assert.equal(method, 'AtomicPlayer.leaveChannel'); assert.equal(data, '{}');
      calls.push(['leave', id]); if (live.leave) await live.leave.promise;
    } },
  };
  const pip = { supported: true, controllers: [], createWait: null, startWait: null,
    PiPState: { ABOUT_TO_START: 1, STARTED: 2, ABOUT_TO_STOP: 3, STOPPED: 4, ABOUT_TO_RESTORE: 5, ERROR: 6 },
    PiPTemplateType: { VIDEO_LIVE: 3 },
    isPiPEnabled() { return this.supported; },
    async create(config) {
      calls.push(['createPiP', config]); if (this.createWait) await this.createWait.promise;
      const controller = { listener: null,
        on(type, callback) { this.listener = callback; }, off() { this.listener = null; },
        setAutoStartEnabled(enabled) { calls.push(['autoPiP', enabled]); },
        async startPiP() { calls.push(['startPiP']); this.emit(1); if (pip.startWait) await pip.startWait.promise; },
        async stopPiP() { calls.push(['stopPiP']); this.emit(3); this.emit(4); },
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
      if (name === '@tencentcloud/liteavsdk_professional') throw new Error('manual TRTC must not be loaded');
      if (name.endsWith('/impl/common/StoreFactory')) return { StoreFactory: { shared: { removeStores(id) { calls.push(['removeStores', id]); } } } };
      if (name === '@kit.AbilityKit') return {};
      if (name === '@kuikly-open/render') return { KuiklyRenderBaseView: BaseView };
      if (name === '@ohos.PiPWindow') return { default: pip };
      if (name === '@ohos.arkui.node') return { ComponentContent: class {} };
      if (name === './LiveComponent') return { createGycLiveView() {} };
      return load(name.replace('./', ''));
    }, XComponentController: class { surfaceId = ''; getXComponentSurfaceId() { return this.surfaceId; } }, Observed: value => value, setInterval(fn) { const id = ++nextTimer; timers.set(id, fn); return id; }, clearInterval(id) { timers.delete(id); },
      setTimeout(fn) { const id = ++nextTimer; timers.set(id, fn); return id; }, clearTimeout(id) { timers.delete(id); },
      Map, Set, Number, Promise, Error, encodeURIComponent }, { filename: name + '.ets' });
    cache.set(name, module.exports); return module.exports;
  }
  const { GycLiveClient: client, NativeLiveSession: Session } = load('GycLiveClient');
  return { client, Session, View: load('GycLiveView').GycLiveView, calls, timers, identity, login, live, barrage, audience, pip, ability, windowContext, friendship, likes, accountExpired() { accountEvent?.(); } };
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
  await f.client.leave(session); assert.equal(f.timers.size, 0);
});

test('release while joining waits for join and leave before allowing the next room', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {});
  f.live.join = deferred(); f.live.leave = deferred();
  const a = new f.Session('A', 1, false, () => {});
  const entering = f.client.enter(a); const failed = assert.rejects(entering, /released/);
  await tick(); const leaving = f.client.leave(a);
  const b = new f.Session('B', 2, false, () => {}); const next = f.client.enter(b);
  await tick(); assert.equal(f.calls.filter(c => c[0] === 'join').length, 1);
  f.live.join.resolve(); await tick();
  assert.equal(f.calls.some(c => c[0] === 'join' && c[1] === 'B'), false);
  f.live.leave.resolve(); await failed; await leaving; await next;
  assert.equal(f.calls.some(c => c[0] === 'join' && c[1] === 'B'), true);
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
  const listener = session.player.listener;
  await f.client.leave(session); const count = events.length;
  listener.liveEnded(0); listener.playerError(-1, 'late'); f.barrage.pending.resolve(); await failed;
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

test('failed leave blocks later rooms instead of pretending the SDK is idle', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {});
  const a = new f.Session('A', 1, false, () => {}); await f.client.enter(a);
  f.live.leave = deferred(); const leaving = f.client.leave(a); const failed = assert.rejects(leaving, /network/);
  await tick(); f.live.leave.reject(new Error('network')); await failed;
  assert.equal(f.client.isReady(), false);
  await assert.rejects(f.client.enter(new f.Session('B', 2, false, () => {})), /not ready/);
  await f.client.logout(); await f.client.login(123, 'viewer', 'sig', {});
  assert.equal(f.client.isReady(), true);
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
  f.live.join = deferred(); f.live.leave = deferred();
  let result;
  view.call('sdkJoin', JSON.stringify({ generation: 1, liveId: 'ended' }), value => result = value);
  await tick(); f.live.join.reject(Object.assign(new Error('room not exist'), { code: 100004 }));
  await tick();
  assert.equal(result.code, 100004); assert.equal(result.message, 'room not exist');
  assert.equal(f.client.isReady(), true);
  assert.equal(events.some(e => e.type === 'visibility' && e.ready === false), false);
  let left; view.call('sdkLeave', JSON.stringify({ generation: 1 }), value => left = value); await tick();
  f.live.leave.reject(Object.assign(new Error('not in live room'), { code: -2 })); await tick();
  assert.equal(left.success, true); assert.equal(f.calls.filter(c => c[0] === 'leave').length, 1);
  f.live.join = null; f.live.leave = null;
  await f.client.login(123, 'viewer', 'sig', {});
  let next; view.call('sdkJoin', JSON.stringify({ generation: 2, liveId: 'running' }), value => next = value); await tick();
  assert.equal(next.success, true); assert.equal(f.calls.some(c => c[0] === 'play' && c[1] === 'livekit://liveid=running'), true);
  view.onDestroy(); await tick();
});

test('exact not-in-room is benign only for an unjoined channel; other leave and local errors block reuse', async () => {
  for (const scenario of ['different-error', 'already-joined', 'local-cleanup-failed']) {
    const f = fixture(); await f.client.login(123, 'viewer', 'sig', {});
    const session = new f.Session('A', 1, false, () => {});
    if (scenario === 'already-joined') await f.client.enter(session);
    else {
      f.live.join = deferred(); const failed = assert.rejects(f.client.enter(session)); await tick();
      f.live.join.reject(new Error('join failed')); await failed;
      if (scenario === 'local-cleanup-failed') session.player.stopPlay = () => { throw new Error('local cleanup failed'); };
    }
    f.live.leave = deferred();
    const failed = assert.rejects(f.client.leave(session)); await tick();
    f.live.leave.reject(Object.assign(new Error(scenario === 'different-error' ? 'other SDK error' : 'not in live room'), { code: -2 })); await failed;
    assert.equal(f.client.isReady(), false, scenario);
    await assert.rejects(f.client.enter(new f.Session('B', 2, false, () => {})), /not ready/);
  }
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
  const events = []; const session = new f.Session('A', 1, false, e => events.push(e));
  await f.client.enter(session); session.observe();
  assert.equal(session.player.volume, 100); assert.equal(session.player.view, session.view);
  assert.deepEqual(f.calls.filter(c => ['join', 'fetchInfo', 'play'].includes(c[0])), [['join', 'A'], ['fetchInfo', 'A'], ['play', 'livekit://liveid=A']]);
  session.player.listener.playerError(-1001, 'play failed');
  session.player.listener.liveEnded(0); session.player.listener.kickedOut(0, 'kicked');
  assert.deepEqual(events.filter(e => ['playbackError', 'ended', 'kickedOut'].includes(e.type)).map(e => e.type), ['playbackError', 'ended']);
  const oldListener = session.player.listener;
  await f.client.leave(session); const count = events.length; oldListener.liveEnded(0);
  assert.equal(events.length, count);
  assert.deepEqual(f.calls.filter(c => c[0] === 'removeStores'), [['removeStores', 'A']]);
});

test('AtomicPlayer leave waits for the real SDK result before releasing room stores and next room', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {});
  const a = new f.Session('A', 1, false, () => {}); await f.client.enter(a);
  f.live.leave = deferred(); const leaving = f.client.leave(a);
  const b = new f.Session('B', 2, false, () => {}); const entering = f.client.enter(b);
  await tick(); assert.equal(f.calls.filter(c => c[0] === 'join').length, 1);
  assert.equal(f.calls.some(c => c[0] === 'removeStores'), false);
  f.live.leave.resolve(); await leaving; await entering;
  assert.deepEqual(f.calls.filter(c => c[0] === 'removeStores'), [['removeStores', 'A']]);
  assert.ok(f.calls.findIndex(c => c[0] === 'removeStores') < f.calls.findIndex(c => c[0] === 'join' && c[1] === 'B'));
  await f.client.leave(b);
});

test('player view parameters preserve the exact SDK view and PiP Surface controller', async () => {
  const f = fixture(); const { view } = await joinedView(f);
  const parameters = view.playerViewParameters(view.session);
  assert.equal(parameters.view, view.session.view);
  assert.equal(parameters.mixSurfaceController, view.surfaceController);
  view.onDestroy(); await tick();
});

async function joinedView(f) {
  await f.client.login(123, 'viewer', 'sig', {}); f.client.setForeground(true);
  const view = new f.View(); const events = []; view.setProp('nativeLiveEvent', e => events.push(e)); view.attach();
  view.surfaceController.surfaceId = 'surface';
  view.call('sdkJoin', JSON.stringify({ generation: 1, liveId: 'A' }), null); await tick();
  return { view, events };
}

test('PiP acceptance and layout hints do not impersonate actual state; original Surface controller is supplied', async () => {
  const f = fixture(); const { view, events } = await joinedView(f);
  const changed = []; let closed = 0; const unsubscribe = f.client.observePictureInPicture(e => changed.push(e), () => closed++);
  view.call('updatePictureInPicture', JSON.stringify({ enabled: true }), null);
  let reply; view.call('enterPictureInPicture', '{"wideContent":true}', r => reply = r); await tick();
  assert.equal(reply.accepted, true);
  assert.deepEqual(changed, [false]); assert.equal(events.some(e => e.type === 'pictureInPictureChanged'), false);
  const config = f.calls.find(c => c[0] === 'createPiP')[1];
  assert.equal(config.componentController, view.surfaceController); assert.equal(config.context.windowContext, true);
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

test('release waits for pending PiP start, then stops it before allowing the next room', async () => {
  const f = fixture(); const { view, events } = await joinedView(f); f.pip.startWait = deferred();
  let reply; view.call('enterPictureInPicture', '{"wideContent":true}', r => reply = r); await tick();
  const oldCallback = f.pip.controllers[0].listener;
  view.call('sdkLeave', JSON.stringify({ generation: 1 }), null);
  view.call('sdkJoin', JSON.stringify({ generation: 2, liveId: 'B' }), null); await tick();
  assert.equal(f.calls.filter(c => c[0] === 'join').length, 1);
  f.pip.startWait.resolve(); await tick(); await tick();
  assert.equal(reply.accepted, false);
  const stop = f.calls.findIndex(c => c[0] === 'stopPiP'); const leave = f.calls.findIndex(c => c[0] === 'leave');
  assert.ok(stop >= 0 && leave > stop); assert.equal(f.calls.filter(c => c[0] === 'join').length, 2);
  const actualEvents = events.filter(e => e.type === 'pictureInPictureChanged').length;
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


test('a PiP stop failure still settles business leave, removes its listener, and blocks unsafe room reuse', async () => {
  const f = fixture(); const { view } = await joinedView(f);
  view.call('enterPictureInPicture', '{"wideContent":true}', null); await tick(); const controller = f.pip.controllers[0]; controller.emit(2);
  controller.stopPiP = async () => { throw new Error('stop failed'); };
  let reply; view.call('sdkLeave', JSON.stringify({ generation: 1 }), r => reply = r); await tick();
  assert.equal(reply.success, false); assert.equal(f.calls.filter(c => c[0] === 'leave').length, 1);
  assert.equal(controller.listener, null); assert.equal(f.client.isReady(), false);
  view.onDestroy(); await tick();
});


test('late PiP start with failed stop cannot silently allow the next room', async () => {
  const f = fixture(); const { view } = await joinedView(f); f.pip.startWait = deferred();
  view.call('enterPictureInPicture', '{"wideContent":true}', null); await tick();
  const controller = f.pip.controllers[0]; controller.stopPiP = async () => { throw new Error('stop failed'); };
  let reply; view.call('sdkLeave', JSON.stringify({ generation: 1 }), r => reply = r); await tick();
  f.pip.startWait.resolve(); await tick(); await tick();
  assert.equal(reply.success, false); assert.equal(f.client.isReady(), false);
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
  view.call('enterPictureInPicture', '{"wideContent":true}', null); await tick(); const controller = f.pip.controllers[0]; controller.emit(2);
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
  view.call('enterPictureInPicture', '{"wideContent":true}', null); await tick(); f.pip.controllers[0].emit(2);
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
  view.call('enterPictureInPicture', JSON.stringify({ wideContent: true }), () => {}); await tick();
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

test('original join failure reaches the common owner before genuine cleanup failure closes readiness', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {}); f.client.setForeground(true);
  const sequence = []; const view = new f.View();
  view.setProp('nativeLiveEvent', e => { if (e.type === 'visibility' && !e.ready) sequence.push('not-ready'); }); view.attach();
  f.live.join = deferred(); f.live.leave = deferred();
  view.call('sdkJoin', JSON.stringify({ generation: 1, liveId: 'failed' }), result => sequence.push(result.code));
  await tick(); f.live.join.reject(Object.assign(new Error('join rejected'), { code: 100005 })); await tick();
  assert.deepEqual(sequence, [100005]); assert.equal(f.client.isReady(), true);
  let left; view.call('sdkLeave', JSON.stringify({ generation: 1 }), result => left = result); await tick();
  f.live.leave.reject(Object.assign(new Error('cleanup failed'), { code: -7 })); await tick();
  assert.equal(sequence[0], 100005); assert.ok(sequence.includes('not-ready')); assert.equal(left.success, false);
  await assert.rejects(f.client.login(123, 'viewer', 'sig', {}), /Previous leave failed/);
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
  const session = new f.Session('A', 1, false, () => {}); await f.client.enter(session);
  f.live.leave = deferred();
  const changing = f.client.login(456, 'second', 'sig', {});
  const rejected = assert.rejects(changing, /Foreign|superseded/);
  await tick(); f.identity.user = 'external'; f.login.sdkAppID = 789;
  f.live.leave.resolve(); await rejected;
  assert.equal(f.identity.user, 'external');
  assert.equal(f.calls.filter(c => c[0] === 'logout').length, 0);
  assert.equal(f.calls.filter(c => c[0] === 'login').length, 1);
});


test('a terminal while join is pending cannot restart playback; exact already-left completion settles once', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {});
  f.live.join = deferred(); const events = [];
  const session = new f.Session('A', 1, false, e => events.push(e));
  const joining = f.client.enter(session); const failed = assert.rejects(joining, /ended while joining/);
  await tick(); session.player.listener.liveEnded(0); f.live.join.resolve(); await failed;
  assert.equal(f.calls.some(c => c[0] === 'play'), false);
  f.live.leave = deferred(); const leaving = f.client.leave(session); await tick();
  f.live.leave.reject(Object.assign(new Error('not in live room'), { code: -2 })); await leaving;
  assert.equal(f.client.isReady(), true);
  assert.equal(events.filter(e => e.type === 'ended').length, 1);
});

test('metadata failure preserves the error and still settles the acquired channel before another room', async () => {
  const f = fixture(); await f.client.login(123, 'viewer', 'sig', {});
  f.live.infoError = new Error('metadata unavailable');
  const session = new f.Session('A', 1, false, () => {});
  await assert.rejects(f.client.enter(session), /metadata unavailable/);
  assert.equal(f.calls.some(c => c[0] === 'play'), false);
  await f.client.leave(session); assert.equal(f.client.isReady(), true);
  f.live.infoError = null;
  const next = new f.Session('B', 2, false, () => {}); await f.client.enter(next); await f.client.leave(next);
  assert.deepEqual(f.calls.filter(c => c[0] === 'removeStores').map(c => c[1]), ['A', 'B']);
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
