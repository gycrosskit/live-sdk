@file:Suppress("INVISIBLE_MEMBER", "INVISIBLE_REFERENCE")

package io.github.gycrosskit.livesdk

import com.tencent.kuikly.compose.coroutines.internal.KuiklyContextScheduler
import com.tencent.kuikly.core.nvi.serialization.json.JSONObject
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

/** Renderer 只传输；公共观看状态仍在 Main，ArkTS 只持有原生 Store/View。 */
internal class KuiklyNativeLiveController(
    private val pagerId: String,
    private val likeReporter: LiveLikeReporter,
    private val schedule: (String, (Boolean) -> Unit) -> Unit = { id, task -> KuiklyContextScheduler.runOnKuiklyThread(id, task) },
    private val call: (String, String, ((JSONObject) -> Unit)?) -> Unit,
) {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var room: KuiklyLiveRoom? = null
    private val audienceRequest = MutableStateFlow<Long?>(null)
    private val audienceListResults = MutableStateFlow<LiveAudienceListResult?>(null)
    private var joining: Long? = null
    private var explicitRelease = false
    private var disposed = false
    private var generation = 0L
    private var audience: LiveBridgeAudienceSession? = null
    private var observer: LiveAudiencePlatformObserver? = null
    private var snapshots: Job? = null
    private var preview: AtomicLivePreviewController? = null
    private var previewCallback: AtomicLivePreviewPlayback.Callback? = null

    fun event(event: JSONObject) { scope.launch { receive(event) } }

    private fun receive(event: JSONObject) {
        if (disposed) return
        when (event.optString("type")) {
            "configuration" -> {
                try {
                    val next = KuiklyLiveRoom.parse(event.optString("room"))
                    if (room?.matchesSession(next) != true) { audienceRequest.value = null; stop() }
                    room = next
                    explicitRelease = false
                } catch (_: Exception) {
                    room = null
                    stop()
                    publish(liveEventFields("joinFailed", -1, "Invalid room configuration"))
                    return
                }
                reconcile(event)
            }
            "visibility" -> reconcile(event)
            "destroyed" -> release()
            "command" -> command(event)
            else -> {
                if (event.optLong("generation") != generation) return
                when (event.optString("type")) {
                    "diagnostic" -> if (room?.diagnostics == true) event.toLiveDiagnosticOrNull()?.let { publish(it.toLiveDiagnosticFields()) }
                    "pictureInPictureChanged" -> observer?.pictureInPictureChanged(event.optBoolean("enabled"))
                    "ended" -> observer?.liveEnded()
                    "kickedOut" -> observer?.kickedOut()
                    "playbackError" -> publish(liveEventFields("playbackError", event.optInt("code", -1), event.optString("message")))
                    "messages" -> {
                        val list = event.optJSONArray("messages") ?: return
                        observer?.messages((0 until list.length()).mapNotNull { index ->
                            val item = list.optJSONObject(index) ?: return@mapNotNull null
                            LiveAudienceMessageSnapshot(item.optLong("sequence"), item.optDouble("timestampSeconds"),
                                item.optString("senderId"), item.optString("senderName"), item.optString("senderAvatarUrl"),
                                item.optString("content"), item.optString("businessId"), item.optString("data"))
                        })
                    }
                    "memberChanged" -> {
                        val user = event.optJSONObject("user") ?: return
                        observer?.memberChanged(
                            LiveAudienceUserSnapshot(user.optString("id"), user.optString("name"), user.optString("avatarUrl")),
                            event.opt("joined") as? Boolean ?: return, event.optDouble("timestampSeconds"),
                        )
                    }
                    "audienceCount" -> observer?.audienceCount(event.optInt("count"))
                    "audience" -> {
                        val list = event.optJSONArray("audience") ?: return
                        val users = (0 until list.length()).mapNotNull { index ->
                            val item = list.optJSONObject(index) ?: return@mapNotNull null
                            LiveAudienceUserSnapshot(item.optString("id"), item.optString("name"), item.optString("avatarUrl"))
                        }
                        if (room?.deltaAudienceEvents == true) {
                            val requestId = event.optLong("audienceRequestId")
                            if (requestId > 0 && audienceRequest.value == requestId) {
                                audienceListResults.value = LiveAudienceListResult(requestId, users)
                            }
                        } else observer?.audience(users, event.optInt("count"))
                    }
                    "likes" -> observer?.likes(event.optInt("count"))
                    "messageDisabled" -> observer?.messageDisabled(event.optBoolean("disabled"))
                    "previewState" -> when (event.optString("state")) {
                        "PLAYING" -> previewCallback?.onPlaying()
                        "FAILED" -> previewCallback?.onFailure(event.optInt("code", -1), event.optString("message"))
                        else -> previewCallback?.onLoading()
                    }
                }
            }
        }
    }

    private fun reconcile(event: JSONObject) {
        val request = room ?: return
        if (disposed || explicitRelease) return
        // 后台续播只属于正在观看的这一代，不能据此启动换房或切模式后的新会话。
        val visible = event.optBoolean("visible")
        val continuing = audience != null && visible && event.optLong("generation") == generation
        if (!event.optBoolean("ready") || !request.active || (!continuing && !event.optBoolean("canStart", visible))) {
            stop()
            return
        }
        if (request.preview) {
            if (preview == null) {
                val token = ++generation
                preview = AtomicLivePreviewController(request.liveId, object : AtomicLivePreviewPlayback {
                    override fun start(liveId: String, callback: AtomicLivePreviewPlayback.Callback) {
                        previewCallback = callback
                        native("sdkPreview", token, { put("liveId", liveId); put("diagnosticEnabled", request.diagnostics) }) { result ->
                            // 启动被拒绝时没有播放器事件。用本次回调校验播放代次，迟到的错误不能停止后续预览。
                            if (!result.optBoolean("success")) {
                                callback.onFailure(result.optInt("code", -1), result.optString("message"))
                            }
                        }
                    }
                    override fun stopAndDetach(liveId: String) {
                        previewCallback = null
                        native("sdkStopPreview", token)
                    }
                }, { state -> publish(mapOf("type" to "previewState", "state" to state.name), token) }, AtomicAudienceLivePreviewStartGate)
            }
            preview?.setActive(true)
            preview?.setLifecycleStarted(true)
        } else if (audience == null) {
            val token = ++generation
            val session = LiveBridgeAudienceSession(request.liveId, object : LiveAudiencePlatform, LiveBarrageOperationPlatform {
                override var currentUserId: String = ""
                override fun join(liveId: String, observer: LiveAudiencePlatformObserver) {
                    this@KuiklyNativeLiveController.observer = observer
                    joining = token
                    native("sdkJoin", token, {
                        put("liveId", liveId)
                        put("playbackMode", request.playbackMode.name)
                        put("audienceDelta", request.deltaAudienceEvents)
                        put("diagnosticEnabled", request.diagnostics)
                    }) { result ->
                        if (joining == token) joining = null
                        // join 回调仍须交公共状态机结算；released 的旧实例不能更新当前快照。
                        if (result.optBoolean("success")) {
                            currentUserId = result.optString("userId")
                            val host = LiveAudienceHostSnapshot(liveId, result.optString("liveName"),
                                LiveAudienceUserSnapshot(result.optString("ownerId"), result.optString("ownerName"), result.optString("ownerAvatarUrl")),
                                false, false, false, 0L)
                            observer.joined(host, result.optString("notice").ifBlank { host.roomName })
                            if (token == generation) {
                                native("sdkObserve", token)
                                if (request.deltaAudienceEvents && audienceRequest.value != null) {
                                    sendAudienceListRequest(token)
                                }
                            }
                        } else observer.joinFailed(result.optInt("code", -1), result.optString("message"))
                    }
                }
                override fun leave(onFinished: (Boolean, Int, String) -> Unit) {
                    native("sdkLeave", token, callback = { onFinished(it.optBoolean("success"), it.optInt("code", -1), it.optString("message")) })
                }
                override fun sendBarrage(message: String, onFinished: (Boolean, String) -> Unit) {
                    native("sdkSendBarrage", token, { put("message", message) }) { onFinished(it.optBoolean("success"), it.optString("message")) }
                }
                override fun sendBarrage(message: String, operationId: String, onFinished: (Boolean, String) -> Unit) {
                    native("sdkSendBarrage", token, { put("message", message); put("operationId", operationId) }) { onFinished(it.optBoolean("success"), it.optString("message")) }
                }
                override fun sendLike(count: Int, onFinished: (Boolean) -> Unit) {
                    native("sdkLike", token, { put("count", count) }) { onFinished(it.optBoolean("success")) }
                }
                override fun refreshAudience() { native("sdkObserve", token) }
                override fun checkFollowed(userId: String, callback: (LiveFollowResult<Boolean>) -> Unit) {
                    native("sdkCheckFollow", token, { put("userId", userId) }) {
                        callback(if (it.optBoolean("success")) LiveFollowResult.Success(it.optBoolean("followed")) else LiveFollowResult.Failure(it.optString("message")))
                    }
                }
                override fun updateFollow(userId: String, followed: Boolean, callback: (LiveFollowResult<Unit>) -> Unit) {
                    native("sdkFollow", token, { put("userId", userId); put("followed", followed) }) {
                        callback(if (it.optBoolean("success")) LiveFollowResult.Success(Unit) else LiveFollowResult.Failure(it.optString("message")))
                    }
                }
                override fun fetchFans(userId: String, callback: (LiveFollowResult<Long>) -> Unit) {
                    native("sdkFans", token, { put("userId", userId) }) {
                        callback(if (it.optBoolean("success")) LiveFollowResult.Success(it.optLong("fansCount")) else LiveFollowResult.Failure(it.optString("message")))
                    }
                }
            }, kuiklyLiveCallbacks({ room?.diagnostics == true }) { publish(it, token) }, likeReporter)
            audience = session
            snapshots = scope.launch {
                session.snapshots.collectKuiklyAudienceEvents(request, session.memberChanged, audienceRequest, audienceListResults,
                    emitSnapshot = { snapshot ->
                        publishDisplay(token, { snapshot.toKuiklySnapshotEventJson() })
                    },
                    emitLike = { sequence -> publishDisplay(token, sequence::kuiklyLikeEffectJson) },
                    emitDelta = { publishDisplay(token, it::json, awaitDelivery = true) })
            }
        }
    }

    private fun command(event: JSONObject) {
        val id = event.optString("requestId")
        fun complete(success: Boolean, message: String = "") = native("complete", generation, {
            put("requestId", id); put("success", success); put("accepted", false); put("message", message)
        })
        when (event.optString("method")) {
            "release" -> { explicitRelease = true; stop() }
            "like" -> audience?.like()
            "refreshAudience" -> audience?.refreshAudience()
            "setAudienceSubscribed" -> if (room?.deltaAudienceEvents == true) {
                audienceRequest.value = event.optLong("audienceRequestId").takeIf {
                    event.opt("enabled") == true && it > 0
                }
                if (audienceRequest.value == null) audienceListResults.value = null
                sendAudienceListRequest(generation)
            }
            "sendBarrage" -> audience?.sendBarrage(event.optString("message"), event.optString("operationId")) { ok, message -> complete(ok, message) } ?: complete(false, "Not ready")
            "toggleFollow" -> audience?.toggleFollow()
            "enterPictureInPicture" -> complete(false, "Picture in picture requires a native video node")
        }
    }

    private fun sendAudienceListRequest(token: Long) {
        val requestId = audienceRequest.value ?: 0
        native("sdkSetAudienceSubscribed", token, {
            put("subscribed", requestId > 0)
            put("audienceRequestId", requestId)
        })
    }

    private fun stop() {
        generation++
        // 只阻止迟到进房启动旧媒体，原始回执及 sdkLeave 仍由公共会话串行结算。
        joining?.let { native("sdkInvalidateJoin", it) }
        joining = null
        audienceListResults.value = null
        snapshots?.cancel(); snapshots = null
        preview?.release(); preview = null
        audience?.release(); audience = null
        observer = null
    }

    fun release() { scope.launch {
        if (!disposed) { disposed = true; stop(); scope.cancel() }
    } }

    private fun publish(fields: Map<String, Any>, token: Long = generation) {
        if (disposed || token != generation) return
        scope.launch {
            val payload = withContext(liveNotificationEncoder) { publishPayload(token, kuiklyJsonObject(fields)) }
            if (token == generation) sendNative("publish", { payload })
        }
    }

    private suspend fun publishDisplay(token: Long, event: () -> JSONObject, awaitDelivery: Boolean = false): Boolean {
        val payload = withContext(liveDisplayEncoder) { publishPayload(token, event()) }
        if (token != generation) return false
        if (!awaitDelivery) {
            sendNative("publish", { payload })
            return true
        }
        val delivered = CompletableDeferred<Boolean>()
        sendNative("publish", { payload }) { delivered.complete(it.optBoolean("success")) }
        return withTimeoutOrNull(1_000) { delivered.await() } == true && token == generation
    }

    private fun publishPayload(token: Long, event: JSONObject): String =
        JSONObject().put("generation", token).put("event", event).toString()

    private fun native(method: String, token: Long, configure: JSONObject.() -> Unit = {}, callback: ((JSONObject) -> Unit)? = null) {
        val params = JSONObject().put("generation", token).apply(configure)
        sendNative(method, params::toString, callback)
    }

    private fun sendNative(method: String, payload: () -> String, callback: ((JSONObject) -> Unit)? = null) {
        // shortcut: Kuikly 2.28 的 Renderer scheduler 为 internal；升级时核对线程与取消语义。
        schedule(pagerId) { cancelled ->
            if (cancelled) {
                callback?.let { done -> CoroutineScope(Dispatchers.Main.immediate).launch { done(JSONObject().put("success", false).put("message", "Page released")) } }
            } else try {
                call(method, payload(), callback?.let { done -> { result ->
                    // 本地离房命令的返回在页面销毁后仍须结算公共会话令牌。
                    CoroutineScope(Dispatchers.Main.immediate).launch { done(result) }
                    Unit
                } })
            } catch (_: Exception) {
                callback?.let { done -> CoroutineScope(Dispatchers.Main.immediate).launch {
                    done(JSONObject().put("success", false).put("message", "Native live call failed"))
                } }
            }
        }
    }
}
