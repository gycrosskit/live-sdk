# 鸿蒙直播观看接入

`@gycrosskit/live-native@2.1.2` 配套 Maven `live-core` / `live-kuikly` 的 `2.1.1`。已接入 2.1.1 的宿主只需更新 HAR。三种播放方式从 2.1.0 起提供，2.1.1 增加 TRTC 观众直连和首次人数补查。版本配套见[仓库 README](https://github.com/gycrosskit/live-sdk/blob/main/README.md)。

原生层只处理腾讯 SDK、ArkUI 视频节点和事件转换。`LiveBridgeAudienceSession` 复用 `AtomicAudienceSession`、`AtomicAudienceSessionCoordinator`、`LiveAudienceSnapshotStore`、`LiveLikeBatcher`；预览复用 `AtomicLivePreviewController`。Renderer 与 SDK UI 主线程之间异步传输，禁止阻塞互等。原生 Promise 队列额外保证即使公共会话超时，未结束的 SDK join/leave 也不会被下一场 SDK 操作越过。

## 依赖与注册

发布后安装配套版本。

```bash
ohpm install @gycrosskit/live-native@2.1.2
```


本版本精确依赖腾讯 `atomicxcore 5.3.6`、`imsdk 9.1.7834`、`liteavsdk_professional 13.6.9323` 和 Kuikly Render `2.29.1`。AtomicXCore 的 HAR 要求最低 API 14。腾讯依赖遵循其 Proprietary 许可，本仓库接线代码使用 Apache-2.0。Kotlin 侧使用 Kuikly `2.29.1-2.0.21-ohos`，宿主须统一版本。

诊断功能默认关闭。Kotlin 首次创建前设置 `roomExtras["diagnosticProtocol"] = "diagnostic-v1"`。正式观看在混流输出 hook 或 TRTC 的 `startRemoteView` / `updateRemoteView` 返回后分别报告 `OHOS_ATOMIC_PLAYER` / `OHOS_TRTC` 绑定。预览只确认 `setView`。首帧均为 `UNAVAILABLE`，探测到主播流不能证明当前可见输出已经呈现。弹幕诊断保留随机操作号、发送时代次及真实数字码，IM 复用既有 listener；字段不含消息、房间、账号、凭据或厂商文本。存活会话不因切换诊断开关重建，旧 Kotlin/HAR 缺观察时保持未知。详见[诊断来源合同](https://github.com/gycrosskit/live-sdk/blob/main/docs/功能与平台差异.md#一期业务诊断源码候选)。

在宿主原有外部 View 注册回调中追加以下注册，保留其他组件已有注册。组件自己的 `createArkUIView()` 创建 ArkUI 节点，宿主无需另接 Builder：

```ts
import { ViewsRegisterEntry } from '@kuikly-open/render';
import { GycLiveClient, GycLiveView } from '@gycrosskit/live-native';

ViewsRegisterEntry.registerViewCreator(GycLiveView.VIEW_NAME, () => new GycLiveView());
```

宿主在已同意隐私后，把服务端 UserSig、业务用户与真实 Ability Context 交给 `await GycLiveClient.login(sdkAppId, userId, userSig, context, nickname, avatarUrl)`。组件核对 IM 实际用户、IM/AtomicX 登录状态和 SDKAppId；异步昵称/头像不参与认证，不在客户端生成 UserSig。

在 Ability `onForeground()` / `onBackground()` 分别调用 `GycLiveClient.setForeground(true/false, this.context)`，创建和销毁时也报告该 Context 为 false。默认 false，首次入房及列表预览必须在前台；本地修订的完整观看保留已建立的会话，不因普通后台重新退房。多宿主必须各自上报：主页面前台不能代表直播宿主前台。当前按 `bundleName/moduleName/Ability name` 区分 singleton；不保证同类多实例隔离。旧单 Ability 可继续使用无 Context 调用。ArkUI 组件另同步可见区域与移除事件。注销/切换账号先移除当前观看节点，再 `await GycLiveClient.logout()`；同一已就绪身份重复 login 只更新资料，不离房；组件拥有的旧身份切换时先清理/注销。借用的外部 IM 身份不会被本组件注销，外部账号必须由原 owner 清理；无法从 AtomicX 确认匹配 SDKAppId 的外部 IM 身份也拒绝借用。

Kotlin 继续使用既有 `io.github.gycrosskit.livesdk.kuikly.LiveVideo(liveId, preview, active, onEvent, onController)` 或 raw DSL。业务 UI 和房间 ID 由宿主提供，完整观看支持弹幕、点赞、观众列表/人数、公告、关播、被踢和禁言事件。

## 完整观看与静音预览

旧调用默认使用 `AUTO`。可用 `LiveVideo(liveId, playbackMode = LivePlaybackMode.TRTC)` 选择完整观看路径。Kuikly 的 `room` JSON 字段为 `playbackMode`，由公共层透传到 `sdkJoin`。同房修改模式会先退出旧会话再重新进房。后台只保留当前完整观看，新会话等所属页面可见且前台时启动。在途进房收到 `sdkInvalidateJoin` 后停止启播，原进房回执和离房清理仍按队列结算。鸿蒙包从 `Index.ets` 导出同名枚举。

| 模式 | 进房与播放 | 退出 |
| --- | --- | --- |
| `AUTO` | 通过 `joinChannel` 接收互动，启动播放器，同时探测 TRTC 房主主视频 | 退出频道，已加入 TRTC 时等待 `onExitRoom` |
| `TRTC` | 通过 `joinChannel` 接收互动，仅订阅房主 TRTC 音视频，不启动混流播放 | 退出频道，已加入 TRTC 时等待 `onExitRoom` |
| `ATOMIC_PLAYER` | 仅 `joinChannel`、`fetchLiveInfo`、`startPlay`，保留原混流流程 | 停播后 `leaveChannel` |

三种模式都通过 `AtomicPlayer.joinChannel` 进入互动频道，使用 `fetchLiveInfo` 获取房主。按 `AtomicPlayer.event` 携带的房间 ID 过滤关播和踢出，`AUTO` 和 `TRTC` 同时监听本房 `LiveListStore` 终态，去重后停止互动更新。宿主无需另调 `joinLive` 或 `leaveLive`。

**直连条件**

`AUTO` 和 `TRTC` 复用当前登录在内存中的 UserSig，以观众身份调用 `enterRoom`。组件设置 `roomId = 0`，要求同一 SDKAppId 下的 TRTC 公开房使用 `strRoomId = liveId`，房主身份与直播资料一致且允许订阅。当前未传 `privateMapKey`，不支持需要额外进房凭证的私有房。不要把 UserSig 写入日志、配置或页面参数。直连失败时 `AUTO` 继续尝试播放器，强制 `TRTC` 返回进房失败。

`AUTO` 探测期间仅播放器发声。若当前房号的 `AtomicPlayer.stateChanged` 先报告 `PLAYING` 或正视频帧率，停止 TRTC 视频探测，不启用 TRTC 音频，并释放探测连接。若进房仍在进行，先等进房结果，成功后调用 `exitRoom` 并等 `onExitRoom`。若房主主流先报告正尺寸首帧或正帧率，先停播放器再订阅房主音频，保留频道事件。若 TRTC 进房失败或在选路前异常退房，继续使用播放器。此时若播放器已报错，补发最近一次播放错误。踢出和关播仍按房间终态处理。每次进房只选择一次，无固定等待时间。两路均无视频时不推断房型。

预览始终使用音量 0 的 AtomicPlayer，只调用 `startPlay`，不进完整频道。完整观看在 `startPlay` 绑定房号后将播放器音量设为 100，避免沿用同房预览的静音状态。播放器与 `AtomicLiveViewImpl` 共用同一 `AtomicLiveView`。TRTC 主路使用独立的 `liteavsdk` XComponent，仅匹配本次查询到的房主。公共层确认 joined 后启用互动。

消息使用 SDK 数据源监听；预览播放状态、人数及禁言标量每 250ms 读取变化，停止时撤销。公共排队、generation/账号隔离、关注、点赞尾批和借用 IM 所有权规则不变。

本版本不开放连麦、PK、开播。原始 IM 由组件 GycLiveModule 按调用方群白名单投递，业务消息由宿主解析。关注复用公共状态机，成功点赞批次由挂载前注入的 `KuiklyLiveView.likeReporter` 交给宿主。保留 1.1.8 的混流系统 PiP 与原生弹幕增量。播放器错误发布 `playbackError`。

## 原生桥的按需观众名单

Kotlin 在 `sdkJoin` 传 `audienceDelta=true` 时启用独立 `audienceCount` 事件。首次安装监听后若人数不大于零且面板尚未订阅，串行调用一次 `fetchAudienceList`，完成后重新读取人数，不转换或发送名单。名单面板每次打开通过 `sdkSetAudienceSubscribed` 发送新的 `audienceRequestId`，仅查询一次。成功后发送带同一请求号的 `audience` 结果，关闭或切房后的结果丢弃。查询串行以隔离共享数据源的旧写入；`sdkObserve` 继续独立安装弹幕、成员、禁言和点赞监听。

未协商 `audienceDelta` 的消费者保持原 `audience` 全量事件与刷新行为。该开关仅属于 Kotlin/ArkTS 内部桥，不改变宿主业务协议；新 Kotlin 不能假定旧 HAR 支持本协议。

## 本地候选的系统 PiP 接线

自动模式选定播放路径后才可启动 PiP。TRTC 在全屏主视频绑定后可进入 PiP，通过 `updateRemoteView` 把同一路视频切到独立的 `liteavsdk` SURFACE，展开时切回有效的全屏输出。该路径和自动模式的双视图叠放仍需鸿蒙真机验收。

AtomicXCore 5.3.6 的全屏混流节点使用 `TEXTURE`，鸿蒙系统 PiP 要求 `SURFACE`。完整混流房间进入 PiP 时，组件创建独立 `SURFACE` 并把同一播放器的混流输出切过去。全屏官方节点保持挂载，即使房间布局刷新也不会抢回 PiP 输出。展开或启动失败时恢复到仍有效的全屏节点；切为分流时退出 PiP，保留当前房间。混流绑定依赖本版本的腾讯控制器回调，升级依赖时需复验。宿主把
`GycLiveClient.observePictureInPicture(onChanged, onClosed)` 转接到公共页面的真实状态/关闭观察入口，
页面移除时执行返回的取消函数。可见前台页面的恢复命令调用 `await GycLiveClient.restorePictureInPicture()`；
后台点击浮窗展开由系统恢复页面，组件不构造宿主 Ability Want。

`enterPictureInPicture` 回执只表示系统启动请求受理；快照以真实 `STARTED/STOPPED` 回调为准。系统 `ABOUT_TO_STOP` 到 `STOPPED` 之间回前台时等待原关闭完成，不再发起恢复停止；主动恢复的同阶段仍保持恢复语义。
命令必须携带布尔 `wideContent`：横向画布为 1280×720（16:9），标准竖向画布为 720×1280（9:16），与 Android/iOS 的房间布局合同一致。它不是源视频分辨率；视频比例与混流画布由 AtomicPlayer 的 SDK 节点渲染。不能省略内容尺寸，依赖临时 XComponent 大小决定浮窗比例。
PiP 专用 XComponent 和系统浮窗使用同一目标比例。展开后等待所属页面可见且前台恢复，再清理独立节点，关闭、失败或会话释放也会清理。
`updatePictureInPicture(true)` 是宿主预布局提示，不伪造已进入状态。普通后台保留完整观看会话、停止列表预览；单 Ability 宿主在 View 创建后设置 `pictureInPictureHostManaged=true`，真实 PiP STARTED 后隐藏 Audience 子树并显示可操作 Root，不把整个应用退后台。
注销及释放等待当前 PiP 窗口实际报告 `STOPPED` 或 `ERROR`，再释放独立渲染面、停播并按上表退出。系统已发起停止或展开时等待同一个终态。建窗失败会还原全屏并允许重试，等待终态超时则阻止下一会话提前进入。

单 UIAbility 宿主保留 Root/Audience 两个 Renderer。进入 PiP 后使用保留布局和 Renderer 的 `Visibility.Hidden` 隐藏整棵直播子树，不能只依赖透明度或 `HitTestMode.None`，否则子节点仍可能拦截首页触摸。展开恢复同一 Renderer/会话，关闭和注销只清理所属直播；系统最近任务保留一张应用卡片。单 Ability 分项回归已由用户确认，后续整套 Module 候选的设备验收另列。SDK 和组件不负责创建业务首页 Want。

离房调用或本地释放异常回报给旧会话。下一房间在原生清理结算后继续，并重新核验真实账号。尚未返回的进房 Promise 仍在原生队列中串行处理。

## 最小真机验收

1. 测试环境登录观众账号，使用相同 SDKAppId / liveId，分别观看普通房和大直播间，覆盖默认与强制模式，核对实际画面、单路声音及 PiP 进入和恢复。
2. 首次进入先不点名单，核对在线人数、成员进退提示和新文字弹幕。三端互发文本及现有表情协议，核对原始内容、观众人数、禁言和点赞；SDK 成功与业务后台记账分别验收。
3. A→B→A 快速切房和同房切换模式，覆盖 join 在途时退出及弱网。确认旧消息、旧画面不能进入新房间。
4. 列表静音预览→完整观看→退出回列表，再切后台/前台、账号 A→注销→B；核对旧播放器释放及无后台声音。
5. 主播关播时保持结束弹窗，确认进程存活，退出后再进房。对照同设备同网络下首帧耗时、帧率、CPU、内存与流量，分别检查探测期间及选路后的开销。

本地真机参数保留在受控的忽略目录，不提交 UserSig、账号参数、签名或原始 SDK 日志。替身测试、SDK 声明类型检查、Kotlin 编译、HAR 编译、远程公开消费和真机验收分别记录，当前分项结果见[功能与平台差异](../../docs/功能与平台差异.md)，命令见[开发与验证](../../docs/开发与验证.md)。

远程 HAR 编译由源码 CI 的 `ohos-har` job 执行；使用华为 Linux x64 CLT 直链 `OHOS_CLT_URL` 和对应 SHA-256 `OHOS_CLT_SHA256`，SDK 必须匹配 API 22。本轮已核对官方 `6.0.2.670` 工具链，实际编译结果见开发与验证记录；产物归档不会发布到 ohpm 或创建 Release。

当前版本提供 Kotlin `LiveSdkModule` 与 HAR `GycLiveModule`，注册名为 `GycLiveSdk`；宿主注入当前 UIAbilityContext，账号复用既有 GycLiveClient。原始 IM 回调复用 LiveImObserver，业务消息解析、页面导航和窗口策略留宿主。Renderer 配套为 2.29.1，不能混用旧 HAR。
