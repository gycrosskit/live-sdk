package io.github.gycrosskit.livesdk

import android.app.Activity
import android.app.PictureInPictureParams
import android.content.Context
import android.content.ContextWrapper
import android.content.pm.PackageManager
import android.os.Build
import android.util.Rational
import android.widget.FrameLayout
import io.trtc.tuikit.atomicxcore.api.CompletionHandler
import io.trtc.tuikit.atomicxcore.api.barrage.Barrage
import io.trtc.tuikit.atomicxcore.api.barrage.BarrageStore
import io.trtc.tuikit.atomicxcore.api.barrage.BarrageType
import io.trtc.tuikit.atomicxcore.api.live.LiveAudienceListener
import io.trtc.tuikit.atomicxcore.api.live.LiveAudienceStore
import io.trtc.tuikit.atomicxcore.api.live.LiveInfo
import io.trtc.tuikit.atomicxcore.api.live.LiveInfoCompletionHandler
import io.trtc.tuikit.atomicxcore.api.live.LiveEndedReason
import io.trtc.tuikit.atomicxcore.api.live.LiveKickedOutReason
import io.trtc.tuikit.atomicxcore.api.live.LiveListListener
import io.trtc.tuikit.atomicxcore.api.live.LiveListStore
import io.trtc.tuikit.atomicxcore.api.live.LiveUserInfo
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

/**
 * AtomicX 观看端会话与原生播放器入口。
 *
 * 本类只管理腾讯会话、Store 和 媒体订阅生命周期；直播间操作层 UI 由宿主绘制。
 * 类本身不继承 Android View，原生视频容器由宿主挂载。
 *
 * @param context 当前页面 Context，在实例存活期间持有。
 * @param liveId 当前实例的腾讯房间 ID，不跨房间复用。
 * @param listener Main 观看事件监听，释放后不再交付有效会话事件。
 * @param playbackMode 当前会话固定的播放方式，默认使用 AUTO。
 * @param likeReporter SDK 成功的点赞批次上报，回调不执行阻塞任务。
 */
class AtomicAudienceView(
    private val context: Context,
    private val liveId: String,
    private val listener: AtomicAudienceListener,
    likeReporter: LiveLikeReporter,
    private val playbackMode: LivePlaybackMode,
) : LiveAudienceCommands {
    constructor(context: Context, liveId: String, listener: AtomicAudienceListener, likeReporter: LiveLikeReporter) :
        this(context, liveId, listener, likeReporter, LivePlaybackMode.AUTO)

    private val diagnostics = LiveDiagnosticEmitter { if (interactionStoresReleased) null else listener as? LiveDiagnosticObserver }
    // 会话资源：所有 AtomicX Store 和回调都限定在本实例生命周期内。
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val liveListStore = LiveListStore.shared()
    private val onDemandAudienceList = MutableStateFlow(false)
    private var audienceListRequest: Long? = null
    private var startedAudienceListRequest: Long? = null
    private var audienceFetchInFlight = false
    // 与 iOS 共用不可变快照和去重规则；Store 回调必须先切回主线程。
    private val snapshotStore = LiveAudienceSnapshotStore(
        liveId = liveId,
        initialIntroduction = context.getString(R.string.atomic_audience_no_introduction),
    )
    private val player get() = AndroidAtomicPlayback.player
    private val container = FrameLayout(context)
    private val roomInfoController = LiveHostFollowController(
        gateway = AndroidLiveHostFollowGateway,
        scope = scope,
        onStateChanged = snapshotStore::updateFollowState,
        onFailure = { description ->
            AtomicAudienceRuntimeRegistry.showMessage(
                context.getString(R.string.atomic_audience_follow_failed, description),
            )
        },
    )
    private val likeController = AtomicLikeController(
        context = context,
        likeReporter = likeReporter,
        onLikeReceived = snapshotStore::emitLikeEffect,
    )
    private var barrageStore: BarrageStore? = null
    private var audienceStore: LiveAudienceStore? = null
    private var interactionStoresReleased = false
    private var joinRequested = false
    private var sharedPlayback: AndroidSharedPlayback? = null
    private val roomEvents = object : LiveListListener() {
        override fun onLiveEnded(liveID: String, reason: LiveEndedReason, message: String) = post {
            if (interactionStoresReleased || liveID != liveId) return@post
            // LiveListStore 会在关播通知后重置已加入的房间。在途 join 的回执仍须结算。
            if (session.isJoined) joinRequested = false
            session.liveEnded(message)
        }

        override fun onKickedOutOfLive(liveID: String, reason: LiveKickedOutReason, message: String) = post {
            if (!interactionStoresReleased && liveID == liveId) kickedOut()
        }
    }

    private fun kickedOut() {
        releaseRoomResources()
        session.release()
        listener.onKickedOut()
    }

    private var stopObservingPlayer: (() -> Unit)? = null
    private val renderAttachment = object : android.view.View.OnAttachStateChangeListener {
        override fun onViewAttachedToWindow(view: android.view.View) {
            if (!interactionStoresReleased) diagnostics.bound(LiveDiagnosticSource.ANDROID_ATOMIC_LIVE_VIEW)
        }
        override fun onViewDetachedFromWindow(view: android.view.View) = Unit
    }

    private fun observePlayerEvents() {
        stopObservingPlayer = AndroidAtomicPlayback.events.observe(liveId) { event ->
            if (interactionStoresReleased) return@observe
            when (event.optString("type")) {
                "onPlayerError" -> {
                    val code = event.optInt("code", -1)
                    AtomicAudienceRuntimeRegistry.warning("AtomicX 直播播放错误，liveId=$liveId, code=$code")
                    if (session.isJoined) (listener as? AtomicPlaybackErrorObserver)?.onPlaybackError(code)
                }
                "onLiveEnded" -> session.liveEnded(event.optString("message"))
                "onKickedOut" -> {
                    AtomicAudienceRuntimeRegistry.warning(
                        "AtomicX 当前观众被移出直播间，liveId=$liveId, reason=${event.optInt("reason", -1)}",
                    )
                    kickedOut()
                }
            }
        }
    }

    private val liveAudienceListener = object : LiveAudienceListener() {
        override fun onOwnerJoined(owner: LiveUserInfo) = appendMemberMessage(owner, joined = true)

        override fun onOwnerLeft(owner: LiveUserInfo) = appendMemberMessage(owner, joined = false)

        override fun onAdminJoined(admin: LiveUserInfo) = appendMemberMessage(admin, joined = true)

        override fun onAdminLeft(admin: LiveUserInfo) = appendMemberMessage(admin, joined = false)

        override fun onAudienceJoined(audience: LiveUserInfo) = appendMemberMessage(audience, joined = true)

        override fun onAudienceLeft(audience: LiveUserInfo) = appendMemberMessage(audience, joined = false)

        override fun onAudienceMessageDisabled(audience: LiveUserInfo, isDisable: Boolean) {
            post {
                if (!interactionStoresReleased && session.isJoined && audience.userID == AtomicXSession.currentUserId()) {
                    listener.onCurrentUserMessageDisabled(isDisable)
                }
            }
        }
    }

    private val session = AtomicAudienceSession(
        liveId = liveId,
        messages = AtomicAudienceSessionMessages(
            queueTimeout = context.getString(R.string.atomic_audience_session_queue_timeout),
            joinTimeout = context.getString(R.string.atomic_audience_join_timeout),
            joinInvocationFailed = context.getString(R.string.atomic_audience_join_failed),
        ),
        events = object : AtomicAudienceSessionEvents {
            override fun onJoinStarted() {
                snapshotStore.updateLoading(true)
                listener.onJoinStarted()
            }

            override fun onJoinSucceeded() {
                snapshotStore.updateLoading(false)
                listener.onJoinSucceeded()
            }

            override fun onJoinFailed(code: Int, message: String) {
                snapshotStore.updateLoading(false)
                releaseRoomResources()
                listener.onJoinFailed(code, message)
            }

            override fun onLiveUnavailable(message: String) {
                snapshotStore.updateLoading(false)
                releaseRoomResources()
                listener.onLiveUnavailable(message)
            }

            override fun onLiveEnded() {
                snapshotStore.updateLoading(false)
                releaseRoomResources()
                listener.onLiveEnded()
            }
        },
        join = ::joinLive,
        leave = ::leaveLive,
        // 超时后仍等 SDK 结算，防止旧 join 或 leave 改写下一房的共享状态。
        awaitStoreCallbackAfterTimeout = true,
    )

    /**
     * 向 shared 操作层暴露只读快照。两种 UI 通过同一个 StateFlow 观察更新，
     * 但 AtomicX 的 Barrage、LiveInfo 与 LiveUserInfo 不会越过模块边界。
     */
    override val snapshots: kotlinx.coroutines.flow.StateFlow<LiveAudienceContentSnapshot> get() = snapshotStore.snapshots
    internal val audienceListResults get() = snapshotStore.audienceListResults.asStateFlow()

    override val snapshot: LiveAudienceContentSnapshot
        get() = snapshotStore.snapshot()

    /** 当前实例视频容器，只用于 Main 上挂载，不承载业务 UI。 */
    val nativeView: android.view.View get() = container

    override fun like() = likeController.like()

    override fun toggleFollow() = roomInfoController.toggleFollow()

    /**
     * 发起系统画中画请求。这里只在平台 View 层解析 Activity，不把 Android 宿主类型泄漏到 common。
     */
    override fun enterPictureInPicture(wideContent: Boolean): Boolean {
        if (interactionStoresReleased || !session.isJoined) return false
        val activity = context.findActivity() ?: return false
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
        if (!activity.packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)) {
            return false
        }
        val ratio = if (wideContent) Rational(16, 9) else Rational(9, 16)
        val accepted = try {
            activity.enterPictureInPictureMode(PictureInPictureParams.Builder().setAspectRatio(ratio).build())
        } catch (_: IllegalStateException) { false } catch (_: IllegalArgumentException) { false }
        // 请求受理与浮窗状态不同；Activity 的实际回报才决定快照，避免准备阶段误报已进入。
        updatePictureInPicture(activity.isInPictureInPictureMode)
        return accepted
    }

    /** 同步宿主 Activity 回报的系统画中画实际状态。 */
    override fun updatePictureInPicture(enabled: Boolean) {
        if (interactionStoresReleased || snapshot.pictureInPicture == enabled) return
        snapshotStore.updatePictureInPicture(enabled)
        listener.onPictureInPictureChanged(enabled)
    }

    /**
     * 幂等释放当前观看实例。公共队列保留令牌直到本实例处理完停播和离房调用。
     */
    override fun release() {
        AtomicAudienceRuntimeRegistry.info("释放 AtomicX 观看会话，liveId=$liveId")
        releaseRoomResources()
        session.release()
    }

    private fun joinLive() {
        if (playbackMode == LivePlaybackMode.ATOMIC_PLAYER) {
            joinChannel()
            return
        }
        val media = AndroidSharedPlayback(container, renderAttachment, playbackMode, diagnostics::bound) { code ->
            if (session.isJoined) (listener as? AtomicPlaybackErrorObserver)?.onPlaybackError(code)
        }
        sharedPlayback = media
        media.prepare()
        liveListStore.addLiveListListener(roomEvents)
        // joinLive 已占用房间会话。再 joinChannel 会导致退出时两路争抢同一会话。
        joinRequested = true
        liveListStore.joinLive(liveId, object : LiveInfoCompletionHandler {
            override fun onSuccess(liveInfo: LiveInfo) = post {
                if (interactionStoresReleased || session.isJoined) {
                    session.joined()
                    return@post
                }
                val owner = liveInfo.liveOwner.userID.orEmpty()
                if (liveInfo.liveID != liveId || owner.isBlank()) {
                    session.joinFailed(ERROR_ATOMIC_JOIN_INVOCATION, context.getString(R.string.atomic_audience_join_failed))
                    return@post
                }
                try {
                    media.start(liveId, owner)
                } catch (error: RuntimeException) {
                    AtomicAudienceRuntimeRegistry.warning("直播媒体启动失败", error)
                    session.joinFailed(ERROR_ATOMIC_JOIN_INVOCATION, context.getString(R.string.atomic_audience_join_failed))
                    return@post
                }
                session.joined {
                    bindInteractionStores()
                    updateLiveInfo(liveInfo)
                }
            }

            override fun onFailure(code: Int, desc: String) = post { session.joinFailed(code, desc) }
        })
    }

    private fun joinChannel() {
        AndroidAtomicPlayback.renderer.attach(container, renderAttachment)
        observePlayerEvents()
        joinRequested = true
        player.joinChannel(
            liveId,
            object : CompletionHandler {
                override fun onSuccess() {
                    post {
                        // 超时或提前释放后，迟到的回执只用于结算频道，不能再拉流。
                        if (interactionStoresReleased || session.isJoined) {
                            session.joined()
                            return@post
                        }
                        try {
                            player.setVolume(100)
                            player.startPlay("livekit://liveid=$liveId")
                        } catch (error: RuntimeException) {
                            AtomicAudienceRuntimeRegistry.warning("AtomicX 开始拉流异常，liveId=$liveId", error)
                            session.joinFailed(ERROR_ATOMIC_JOIN_INVOCATION, context.getString(R.string.atomic_audience_join_failed))
                            return@post
                        }
                        session.joined {
                            bindInteractionStores()
                            fetchLiveInfo()
                        }
                    }
                }

                override fun onFailure(code: Int, desc: String) {
                    post { session.joinFailed(code, desc) }
                }
            },
        )
    }

    private fun fetchLiveInfo() {
        try {
            liveListStore.fetchLiveInfo(
                liveId,
                object : LiveInfoCompletionHandler {
                    override fun onSuccess(liveInfo: LiveInfo) {
                        post {
                            if (!interactionStoresReleased && session.isJoined && liveInfo.liveID == liveId) {
                                updateLiveInfo(liveInfo)
                            }
                        }
                    }

                    override fun onFailure(code: Int, desc: String) {
                        post {
                            if (!interactionStoresReleased && session.isJoined) {
                                AtomicAudienceRuntimeRegistry.warning(
                                    "AtomicX 获取直播间资料失败，liveId=$liveId, code=$code, message=$desc",
                                )
                            }
                        }
                    }
                },
            )
        } catch (error: RuntimeException) {
            AtomicAudienceRuntimeRegistry.warning("AtomicX 获取直播间资料异常，liveId=$liveId", error)
        }
    }

    private fun bindInteractionStores() {
        if (interactionStoresReleased) return
        likeController.bind(liveId)
        barrageStore = try {
            BarrageStore.create(liveId).also { store ->
                scope.launch {
                    store.barrageState.messageList.collectLatest(::appendNewBarrages)
                }
                // 5.4.1 冷启动只查询状态不会激活收信。用纯本地提示触发模块，不发送群消息。
                try {
                    store.appendLocalTip(localBarrageTip(liveId))
                } catch (error: RuntimeException) {
                    AtomicAudienceRuntimeRegistry.warning("AtomicX 本地弹幕初始化失败", error)
                }
            }
        } catch (error: Throwable) {
            AtomicAudienceRuntimeRegistry.warning(
                "AtomicX 弹幕 Store 初始化失败，直播继续以只读模式运行，liveId=$liveId",
                error,
            )
            null
        }
        snapshotStore.updateInteractionReady(barrageStore != null)
        audienceStore = try {
            LiveAudienceStore.create(liveId).also { store ->
                store.addLiveAudienceListener(liveAudienceListener)
                scope.launch {
                    onDemandAudienceList.collectLatest { onDemand ->
                        if (onDemand) {
                            store.liveAudienceState.audienceCount.collect(snapshotStore::updateAudienceCount)
                        } else {
                            combine(store.liveAudienceState.audienceList, store.liveAudienceState.audienceCount, ::Pair)
                                .collect { (users, count) -> snapshotStore.updateAudience(users.map(::audienceUserSnapshot), count) }
                        }
                    }
                }
            }
        } catch (error: Throwable) {
            AtomicAudienceRuntimeRegistry.warning(
                "AtomicX 观众 Store 初始化失败，直播继续播放，liveId=$liveId",
                error,
            )
            null
        }
        val store = audienceStore ?: return
        when {
            !onDemandAudienceList.value -> refreshAudience()
            audienceListRequest != null -> requestAudienceListIfNeeded()
            // 首读无人数时只初始化一次 Store，空请求号不交付名单，弹窗查询仍排在其后。
            store.liveAudienceState.audienceCount.value <= 0 -> fetchAudienceList(store, null)
        }
    }

    private fun updateLiveInfo(liveInfo: LiveInfo) {
        val owner = liveInfo.liveOwner
        snapshotStore.updateHost(
            LiveAudienceHostSnapshot(
                roomId = liveInfo.liveID,
                roomName = liveInfo.liveName,
                owner = LiveAudienceUserSnapshot(owner.userID, owner.userName, owner.avatarURL),
                followVisible = false,
                followed = false,
                followRequestRunning = false,
                fansCount = 0L,
            ),
        )
        roomInfoController.bind(liveInfo.liveOwner.userID)
        snapshotStore.updateIntroduction(liveInfo.notice.ifBlank {
            liveInfo.liveName.ifBlank { context.getString(R.string.atomic_audience_no_introduction) }
        })
    }

    override fun refreshAudience() {
        if (!onDemandAudienceList.value) audienceStore?.let { fetchAudienceList(it, null) }
    }

    internal fun setAudienceListRequest(requestId: Long?) {
        onDemandAudienceList.value = true
        audienceListRequest = requestId
        if (requestId == null) snapshotStore.audienceListResults.value = null
        requestAudienceListIfNeeded()
    }

    private fun requestAudienceListIfNeeded() {
        val store = audienceStore ?: return
        val requestId = audienceListRequest ?: return
        if (interactionStoresReleased || audienceFetchInFlight || startedAudienceListRequest == requestId) return
        startedAudienceListRequest = requestId
        fetchAudienceList(store, requestId)
    }

    private fun fetchAudienceList(store: LiveAudienceStore, requestId: Long?) {
        if (audienceFetchInFlight) return
        audienceFetchInFlight = true
        fun finish(succeeded: Boolean) {
            audienceFetchInFlight = false
            if (interactionStoresReleased || audienceStore !== store) return
            if (succeeded && requestId != null && audienceListRequest == requestId) {
                val users = store.liveAudienceState.audienceList.value.map(::audienceUserSnapshot)
                snapshotStore.audienceListResults.value = LiveAudienceListResult(requestId, users)
            }
            // SDK 成功回执只返回状态，下一次查询须等旧查询写完同一 Store。
            if (onDemandAudienceList.value) requestAudienceListIfNeeded()
        }
        try {
            store.fetchAudienceList(
                object : CompletionHandler {
                    override fun onSuccess() = post { finish(true) }

                    override fun onFailure(code: Int, desc: String) {
                        AtomicAudienceRuntimeRegistry.warning(
                            "AtomicX 刷新在线观众失败，liveId=$liveId, code=$code, message=$desc",
                        )
                        post { finish(false) }
                    }
                },
            )
        } catch (error: Throwable) {
            AtomicAudienceRuntimeRegistry.warning(
                "AtomicX 刷新在线观众异常，liveId=$liveId",
                error,
            )
            finish(false)
        }
    }

    private fun audienceUserSnapshot(user: LiveUserInfo) =
        LiveAudienceUserSnapshot(user.userID, user.userName, user.avatarURL)

    override fun sendBarrage(message: String, onFinished: (Boolean, String) -> Unit) = sendBarrage(message, null, onFinished)

    fun sendBarrage(message: String, operationId: String?, onFinished: (Boolean, String) -> Unit) {
        val operation = diagnostics.operationId(operationId)
        val renderGeneration = diagnostics.generation
        fun observed(success: Boolean, code: Int? = null) {
            if (operation == null) return
            if (!interactionStoresReleased) diagnostics.emit(LiveDiagnosticKind.BARRAGE_RESULT,
                if (success) LiveDiagnosticState.SUCCEEDED else LiveDiagnosticState.FAILED,
                LiveDiagnosticSource.ANDROID_BARRAGE_STORE, code, operation, renderGeneration)
        }
        val store = barrageStore
        if (store == null) {
            post { onFinished(false, context.getString(R.string.atomic_audience_not_ready)) }
            return
        }
        try {
            store.sendTextMessage(
                message,
                emptyMap(),
                object : CompletionHandler {
                    override fun onSuccess() {
                        post { observed(true); onFinished(true, "") }
                    }

                    override fun onFailure(code: Int, desc: String) {
                        AtomicAudienceRuntimeRegistry.warning(
                            "AtomicX 弹幕发送失败，liveId=$liveId, code=$code, message=$desc",
                        )
                        post { observed(false, code); onFinished(false, desc) }
                    }
                },
            )
        } catch (error: Throwable) {
            AtomicAudienceRuntimeRegistry.warning(
                "AtomicX 弹幕发送异常，liveId=$liveId",
                error,
            )
            post { onFinished(false, context.getString(R.string.atomic_audience_not_ready)) }
        }
    }

    /** 主动退出共享房间必须等 leaveLive 回执。只有独立播放器频道没有离房回调。 */
    private fun leaveLive(onFinished: (Boolean, Int, String) -> Unit) {
        if (joinRequested) {
            joinRequested = false
            if (playbackMode != LivePlaybackMode.ATOMIC_PLAYER) {
                liveListStore.leaveLive(object : CompletionHandler {
                    override fun onSuccess() = post { onFinished(true, 0, "") }
                    override fun onFailure(code: Int, desc: String) = post { onFinished(false, code, desc) }
                })
                return
            }
            try {
                player.stopPlay()
            } finally {
                player.leaveChannel()
            }
        }
        onFinished(true, 0, "")
    }

    /** 先关闭回调入口，再归还视图并释放互动资源。频道仍由会话在进房结算后退出。 */
    private fun releaseRoomResources() {
        if (interactionStoresReleased) return
        interactionStoresReleased = true
        cleanupAudienceResource("取消播放器订阅") { stopObservingPlayer?.invoke() }
        stopObservingPlayer = null
        if (playbackMode == LivePlaybackMode.ATOMIC_PLAYER) {
            cleanupAudienceResource("解绑播放器") { AndroidAtomicPlayback.renderer.detach(container, renderAttachment) }
        }
        sharedPlayback?.let {
            cleanupAudienceResource("移除房间监听") { liveListStore.removeLiveListListener(roomEvents) }
            cleanupAudienceResource("关闭共享播放") { it.close() }
            sharedPlayback = null
        }
        cleanupAudienceResource("取消观看协程") { scope.cancel() }
        cleanupAudienceResource("移除观众监听") { audienceStore?.removeLiveAudienceListener(liveAudienceListener) }
        audienceStore = null
        barrageStore = null
        snapshotStore.updateInteractionReady(false)
        cleanupAudienceResource("释放点赞") { likeController.release() }
        cleanupAudienceResource("释放房间信息") { roomInfoController.release() }
    }

    private fun appendNewBarrages(incoming: List<Barrage>) {
        snapshotStore.appendBarrageSnapshot(incoming, Barrage::audienceIdentity, Barrage::toAudienceMessageSnapshot)
    }

    /**
     * 成员进退房只消费 AtomicX AudienceStore 事件，避免再与 IM 群成员回调重复计数和重复展示。
     * 人工弹幕保留完整 sender 副本，因此消息列表能继续显示成员昵称和头像。
     */
    private fun appendMemberMessage(userInfo: LiveUserInfo, joined: Boolean) {
        post {
            if (interactionStoresReleased || !session.isJoined) return@post
            snapshotStore.appendMemberMessage(
                user = LiveAudienceUserSnapshot(
                    id = userInfo.userID,
                    name = userInfo.userName,
                    avatarUrl = userInfo.avatarURL,
                ),
                joined = joined,
                timestampSeconds = System.currentTimeMillis() / 1_000.0,
            )
        }
    }

    /** 腾讯回调不保证线程；所有状态修改统一回到主线程。 */
    private fun post(block: () -> Unit) {
        AtomicMainThread.post(block)
    }

}

/** 逐层解包宿主提供的 ContextWrapper，找不到 Activity 时由调用方按不支持 PiP 处理。 */
private tailrec fun Context.findActivity(): Activity? = when (this) {
    is Activity -> this
    is ContextWrapper -> baseContext.findActivity()
    else -> null
}

private const val LOCAL_BARRAGE_INIT = "gycrosskit.local.barrage.init"

internal fun localBarrageTip(liveId: String) = Barrage(
    liveID = liveId,
    messageType = BarrageType.CUSTOM,
    businessID = LOCAL_BARRAGE_INIT,
)

internal fun Barrage.audienceIdentity(previous: LiveAudienceMessageIdentity?): LiveAudienceMessageIdentity? {
    if (messageType == BarrageType.CUSTOM && businessID == LOCAL_BARRAGE_INIT && data.isEmpty()) return null
    // 复用旧前缀的身份对象，避免在主线程为每条历史消息重新分配快照和去重键。
    if (previous != null && previous.sequence == sequence && previous.senderId == sender.userID &&
        previous.timestampSeconds == timestampInSecond.toDouble() && previous.content == textContent &&
        previous.businessId == businessID && previous.data == data) return previous
    return LiveAudienceMessageIdentity(
        sender.userID, sequence, timestampInSecond.toDouble(), textContent, businessID, data, LiveAudienceMessageKind.TEXT,
    )
}

internal fun Barrage.toAudienceMessageSnapshot(): LiveAudienceMessageSnapshot {
    return LiveAudienceMessageSnapshot(
        sequence = sequence,
        timestampSeconds = timestampInSecond.toDouble(),
        senderId = sender.userID,
        senderName = sender.userName,
        senderAvatarUrl = sender.avatarURL,
        content = textContent,
        businessId = businessID,
        data = data,
    )
}
