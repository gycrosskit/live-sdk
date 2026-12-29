# 更新记录

## 4.0.1（Maven / iOS Git Pod）

- 三端通过 LiveMemberChanged.avatarUrl 和 Kuikly 的 memberChanged 事件传递本次进出房回调中的头像地址。缺失时返回空字符串，宿主可展示默认头像。
- 接入方使用新版 Maven 重新编译。iOS 配套标签为 native-4.0.1，鸿蒙原生 HAR 沿用 4.0.0。

## 4.0.0（Maven / iOS Git Pod / OHPM）

- 破坏性变更。用 memberChanged 和 LiveMemberChanged 替换 memberJoined 和 LiveMemberJoined。joined 为 true 表示加入，false 表示离开。三端与宿主同时升级。
- 仅向当前会话实时交付成员事件，独立于评论窗口。慢消费者最多缓冲 64 条，超限淘汰最旧待发项。不会补发历史进出记录。
- REST 自定义消息继续使用 onCustomMessage。

## 3.0.0（Maven / iOS Git Pod / OHPM）

- 移除成员合成评论、成员枚举和评论 kind 字段。观看命令新增 memberJoined 流，Kuikly 同名事件只通知当前节点，不参与历史恢复。
- 群组 REST 回调从 onRestCustomData 改名为 onCustomMessage，三端必须同步更新观察者。业务正文、群组过滤及会话隔离不变。
- 无效评论批次整体拒绝，增量状态快照不要求携带评论。

## 2.1.4（Maven / iOS Git Pod / OHPM）

- 进房准备异常时释放资源，隔离成功通知中的异常。Android 停播失败时重试一次，避免同时播放两路音频。
- 优化重复历史弹幕的增量处理，iOS 在弹幕列表大幅缩短时释放多余数组容量。
- 鸿蒙为 TRTC 进退房增加回执期限。退出未确认时阻止共享实例复用，收到迟到回执并清理后恢复。

## 2.1.3（Maven / iOS Git Pod / OHPM）

- Android 和 iOS 只转换累计弹幕中的新增项，列表替换、重排和缩短时重新核对。三端关闭按需名单时清空查询结果，人数继续更新。
- 自动选路等待十秒只记录告警，保留迟到的有效信号。选路完成后停止探测统计。
- 隔离宿主日志、通知和资源清理异常。鸿蒙直连进房报错后长时间无回执时请求退出，仍等待实际回执。

## 2.1.2（Maven / iOS Git Pod）

- 修复 Android 和 iOS 冷启动后首次观看时，观众未发言就收不到其他人评论的问题。仅使用本地提示初始化，不发送群消息。

## 2.1.2（OHPM）

- 修复 `AUTO` 选路前 TRTC 异常退房与播放器报错先后到达时漏报 `playbackError` 的问题。播放器正常接管时不报错。
- 鸿蒙 HAR 已独立发布，本次不重复发布。

## 2.1.1（Maven / iOS Git Pod / OHPM）

- 三端按需名单模式下，首次人数为零时补查一次，不向页面发送未请求的名单。
- 鸿蒙针对主播关播时的原生崩溃调整 `AUTO` 和 `TRTC`。互动、关播和踢出通过 AtomicPlayer 频道接收，房主音视频可通过 TRTC 观众身份直连，退出已加入的 TRTC 房间时等待 `onExitRoom`。详见[公开房要求与限制](ohos/live-native/README.md#完整观看与静音预览)。
- 鸿蒙 `AUTO` 探测时，若播放器先报错、随后 TRTC 进房失败，补发最新的播放器错误。任一路已成功选定或会话已结束时不补发。
- Android 和 iOS 保留共享进房。已入房后收到本房 `onLiveEnded` 时避免重复退房，主动退出和进房在途清理仍等待 SDK 回执。

## 2.1.0（Maven / iOS Git Pod / OHPM）

- 三端完整观看新增 `LivePlaybackMode`。旧入口默认 `AUTO`，也可指定 `ATOMIC_PLAYER` 或 `TRTC`。同房更换模式会重建观看会话，预览不受影响。
- 自动模式只调用一次 `joinLive`，立即拉流并验证房主主视频。选中 TRTC 后先停播放器，再打开主播音频。使用新模式时需同步升级 Maven 和对应的原生 Pod 或 HAR，见[接入指南](docs/接入指南.md#选择播放方式)。

## 2.0.0（Maven / iOS Git Pod / OHPM）

从 1.x 升级时，按[接入指南](docs/接入指南.md#ios-renderer-接入)同步原生标签和 AtomicXCore 安装来源，移除宿主对旧版腾讯依赖的固定声明。

- Android、iOS 完整观看与静音预览迁至 AtomicPlayer。正式观看在 joinChannel 成功后拉流，按房间隔离终态。leaveChannel 无完成回调，仅确认本地清理。鸿蒙原生包同步升级到 `@gycrosskit/live-native@2.0.0`，沿用原有 AtomicPlayer 接线和腾讯 SDK 版本。
- 组件 Native 标签提供 AtomicXCore 的安装描述，Core 锁定 IM 与 LiteAV。宿主只需维护组件版本并更新依赖锁。
- 修复预览在停止旧会话或通知加载时被同步取消后仍会启动的问题。iOS 的观察者重入不再延长旧播放器生命周期。
- 公共观看会话用现有状态判断关播时机与释放结果。进房超时通知期间的迟到回执只触发清理，同步离房后抛出的异常不会再次释放。
- iOS 画中画按 SDK 返回码及响应中的数字结果判断准备是否成功，避免把 `errorCode` 等字段名误当成失败。
- Android 预览与正式观看串行复用一个渲染视图，按房间过滤预览状态。iOS 在进房回调后重新核对会话归属，已退出的房间不再启动播放或绑定互动。
- Android、iOS 可通过 `playbackError` 上报观看中的播放错误码。iOS 自定义宿主桥需转发该回调。鸿蒙预览启动被拒绝时清理本次预览并通知失败。

## 1.1.10（Maven / iOS Git Pod / OHPM）

- 新增独立可选的直播诊断观察接口；Kuikly 通过 `diagnosticProtocol=diagnostic-v1` 启用，旧构造、业务回调和默认事件协议保留。
- 记录 Android 实际 View attach、iOS UIKit mount 及鸿蒙混流输出绑定的实例与代次。当前三端观看路径均缺少可归属输出的首帧来源，明确报告 `FIRST_FRAME/UNAVAILABLE`。
- 弹幕新增随机操作号关联，真实 SDK 回执保留发送时代次和数字码；不透传消息、账号、凭据或厂商文本。原 Bool/message 回执不变。
- 鸿蒙使用 Promise 拒绝透传 SDK 原始失败值，避免任意类型 `throw` 被 ArkTS 编译器拒绝；保留 null/undefined 拒绝行为。
- 复用三端已有唯一 IM listener 观察真实连接回调；iOS 提供独立可选桥协议，由宿主 adapter 显式转发。保留关注快照和账号所有权。
- 新增诊断模型、Kuikly 解码、Android IM、Swift listener 与鸿蒙回归；发布制品、远程消费和真机业务分别验收。

## 1.1.9（Maven / iOS Git Pod / OHPM）

- Android、iOS 完整看播与静音预览恢复 `LiveCoreView` 及升级前的腾讯 SDK。鸿蒙沿用 1.1.8 的腾讯依赖和混流画中画收尾逻辑。
- 宿主显式启用 `audienceDeltaProtocol=delta-v1` 后，顶部人数独立更新，观众名单每次打开只查询一次。弹幕与成员提示按有界增量批次发送，进入新会话或积压溢出时替换消息窗口。
- Android 等待真实退房回执后才移交共享 Store，明确失败的回执同样放行。iOS 保留有界退房等待，迟到的应用回调按会话隔离。
- Kuikly 展示事件在后台串行构建与编码。iOS 直接向 Renderer 交付字典，保留旧字符串入口。
- 保留轻量点赞、互动合批和旧快照协议。

## 1.1.8（Maven / iOS Git Pod / OHPM）

- Android 和 iOS 完整观看与静音预览改用 `AtomicPlayer + AtomicLiveView`，与鸿蒙播放器接入对齐。
- 三端完整观看按房间 ID 过滤关播、踢出和播放错误，停播及离房调用完成后结算本地会话。
- 鸿蒙混流小窗使用独立 `SURFACE`，展开时恢复全屏渲染，关闭小窗后再完成离房。

## 1.1.7（Maven / OHPM）

- 三端 Kuikly 观看入口支持轻量点赞动效事件与评论合并更新，旧消费者继续使用完整快照。
- 鸿蒙原生弹幕在 SDK 明确通知单条尾部追加时只处理新增项，其他变更重新核对弹幕窗口。
- Maven 和私有 OHPM 使用 `1.1.7`，iOS Git Pod 沿用 `native-1.1.5`。

## 1.1.6（Maven）

- 三端 Kuikly 快照共用字段映射。Android 直接回调结构化 Map，iOS 和鸿蒙仅在原生桥接边界编码一次。
- 保留字段、缺省值和会话代次合同；原生接线沿用 Git Pod `native-1.1.5` 和 OHPM `@gycrosskit/live-native@1.1.6`。

## 1.1.5（Maven / iOS）

- Android、iOS、鸿蒙对齐腾讯 AtomicXCore 5.3.6 系列，各渠道的 IM 固定为 `9.1.7834`。
- Android 显式锁定 IM 和 LiteAV，绕开上游 Maven POM 的版本占位符，并适配新版预览回调。
- iOS 通过腾讯固定 Podspec 引入 AtomicXCore，系统 PiP 请求迁到 `LiveListStore`。鸿蒙 `1.1.6` 保留真实离房结算并按新版清理 Store，最低 API 14。

## 1.1.3（原生渠道统一候选）

- HAR/OHPM 与 Git Pod 准备统一到已发布 Maven `1.1.3`，同步原生消费配置和接入示例。
- 原生实现、厂商 SDK 与 Renderer 范围不变；Git Pod 使用既有 `native-<版本>` 合同，不覆盖旧标签或归档。
- HAR/OHPM 与 Git Pod 尚未发布，构建及精确公开消费分别验收。

## 1.1.2 （HAR 候选）

- 补齐包内当前版本更新记录，修复 OHPM 提交时缺少当前版本 CHANGELOG 的拒绝。
- 延续上一版组件能力及宿主可选的 Kuikly Renderer 范围；API、厂商依赖与生命周期行为不变。
- 使用新不可变 HAR 版本，不覆盖旧标签或制品；构建、公开消费、审核与 Registry 安装分别验收，当前尚未发布。

## Maven 1.1.2 / Native 1.0.2 / HAR 1.1.1

- Android/OHOS 累计 SDK 消息列表按身份键去重并提取新增消息，保留有界快照、重连复用与成员事件。
- Renderer Pod/HAR 改为宿主可选 Kuikly 范围；构建基线仍为 2.29.1。Pod Core/Renderer 同用 `native-1.0.2`，Maven 与 HAR 独立版本化。
- 各渠道状态以精确 Release/Registry 及消费收据为准；历史标签、checksum 与设备验收记录保持原范围。

## 1.1.0（发布候选）

- 鸿蒙完整观看与静音预览统一使用 AtomicPlayer，保留进离房结算、关播释放和同会话小窗。
- Kuikly 新增快照/播放事件解码，以及带点赞 reporter 和额外房间字段的 LiveVideo；保留原六参数 API。
- Android 原生节点统一管理挂载与销毁时序；业务点赞房间、账号及成功尾批仍由宿主决定。
- Maven 与 HAR/OHPM 为 1.1.0；Swift 运行时代码不变，iOS 原生 Pod 沿用 native-1.0.1。
- 构建模型对齐固定 CLT 26，目标 API 22 不变；公开坐标消费和真机验收分别记录。

## 1.0.1 - 2026-10-25

- 为本轮最新 dev 配套候选使用新版本，保留既有 1.0.0 标签和制品摘要；源码验证、制品生产与公开消费重新执行，当前尚未发布。

## 1.0.0（未发布）

- Maven、iOS Pod 与 OHPM 统一版本为 1.0.0；同仓模块使用同版，Kuikly 配套保持 2.29.1。
- 本地源码/产物消费与设备、远程发布验收分别记录；不覆盖旧标签或修改历史发布字节。

## 0.3.0-rc.2（预发行）

- 新增鸿蒙 Kuikly 观看及配套 `@gycrosskit/live-native@0.3.0-rc.3` HAR，复用公共会话、预览、快照和点赞逻辑；不含连麦、PK、关注和 PiP。
- Maven 新增 `live-kuikly-ohosarm64`，两产品共 12 个 publication；Android/iOS 平台源码与 SDK 版本不变。
- iOS Git Pod 沿用 `native-0.2.1-rc.15`，不空发原生版本。
- Kotlin/HAR 完整源码 CI 已通过；本版本的归档摘要、发布与精确远程消费由发布收据记录。真机音画未验收。

## 0.3.0-rc.1（已发布）

- 移除根 CMP UI 与根 Maven 产品，仅保留 `live-core` / `live-kuikly`，共 11 个 publication；KuiklyCompose 及原生会话保留。
- OHOS 仅包含 Core KLIB，不包含本次新增的 Kuikly 鸿蒙观看接线。
- iOS Git Pod 配套 `native-0.2.1-rc.15`；历史制品与校验值保持不变。

## 0.2.1-rc.7（预发布）

- Kuikly View提供 PiP进入/实际状态同步，Android/iOS复用核心观看会话。
- 请求accepted与实际浮窗状态分开；iOS实验接口准备成功不再报告actual=true。
- Swift Kuikly换房清除尚未交付的旧房间事件。
- 当前官方Harmony SDK/协议差距、完整46文件覆盖与验证边界见[完整源码审查](docs/完整源码审查.md)。
- 冻结归档/不可变标签/Release重下载、全部JitPack文件、真实Git Pod SDK/App链接及新目录Maven最终消费通过；设备验证未执行，rc.6历史验收保留。
