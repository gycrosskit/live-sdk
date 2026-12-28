package io.github.gycrosskit.livesdk

import com.tencent.kuikly.core.base.Attr
import com.tencent.kuikly.core.base.DeclarativeBaseView
import com.tencent.kuikly.core.base.ViewContainer
import com.tencent.kuikly.core.base.event.Event
import com.tencent.kuikly.core.nvi.serialization.json.JSONArray
import com.tencent.kuikly.core.nvi.serialization.json.JSONObject

/** 视频层；账号、业务接口、房间页面和生命周期策略由宿主提供。 */
class KuiklyLiveView : DeclarativeBaseView<KuiklyLiveAttr, KuiklyLiveEvent>() {
    /** 鸿蒙桥的成功批次出口；宿主须在挂载前捕获可信房间/账号，Android/iOS 仍由原生工厂注入。 */
    var likeReporter: LiveLikeReporter = LiveLikeReporter.None
    private var nativeController: KuiklyNativeLiveController? = null
    private var acceptingNativeEvents = true
    override fun viewName() = VIEW_NAME
    override fun createAttr() = KuiklyLiveAttr()
    override fun createEvent() = KuiklyLiveEvent()

    override fun didMoveToParentView() {
        acceptingNativeEvents = true
        super.didMoveToParentView()
        // createEvent 返回后 Kuikly 才注入 pagerId；挂载后才能注册需要访问 Pager 的事件。
        // 只有鸿蒙 HAR 发送此事件；Android/iOS 继续使用已有原生会话。
        getViewEvent().register("nativeLiveEvent") { value ->
            if (!this@KuiklyLiveView.acceptingNativeEvents) return@register
            val event = value as? JSONObject ?: return@register
            val controller = this@KuiklyLiveView.nativeController ?: KuiklyNativeLiveController(this@KuiklyLiveView.pagerId, likeReporter) { method, params, callback ->
                val target = this@KuiklyLiveView.renderView
                if (target == null) callback?.invoke(JSONObject().put("success", false).put("message", "View released"))
                else target.callMethod(method, params, callback?.let { done -> { done(it as? JSONObject ?: JSONObject()) } })
            }.also { this@KuiklyLiveView.nativeController = it }
            controller.event(event)
        }
    }

    override fun willRemoveFromParentView() {
        acceptingNativeEvents = false
        nativeController?.release()
        nativeController = null
        super.willRemoveFromParentView()
    }

    /**
     * 待原生节点就绪后发送弹幕，callback 返回已确认的 SDK 结果。
     *
     * @param message 原始弹幕文本，编码与文案由宿主决定。
     * @param callback Renderer 回报成功标记与描述；节点未加载时任务等待渲染。
     */
    fun sendBarrage(message: String, callback: (Boolean, String) -> Unit) {
        performTaskWhenRenderViewDidLoad {
            renderView?.callMethod("sendBarrage", JSONObject().put("message", message).toString()) {
                val result = it as? JSONObject
                callback(result?.optBoolean("success") == true, result?.optString("message").orEmpty())
            }
        }
    }

    /** operationId 为宿主生成的随机 UUID（可带短前缀），用于把可选诊断关联到同一次发送。 */
    fun sendBarrage(message: String, operationId: String, callback: (Boolean, String) -> Unit) {
        performTaskWhenRenderViewDidLoad {
            renderView?.callMethod("sendBarrage", JSONObject().put("message", message).put("operationId", operationId).toString()) {
                val result = it as? JSONObject
                callback(result?.optBoolean("success") == true, result?.optString("message").orEmpty())
            }
        }
    }

    /** 原生节点就绪后记录一次当前观看会话点赞。 */
    fun like() = command("like")
    /** 切换主播关注目标，采用原生共用状态机的在途门禁。 */
    fun toggleFollow() = command("toggleFollow")
    /** 请求刷新当前观看会话的在线观众快照。 */
    fun refreshAudience() = command("refreshAudience")

    /** 打开时查询一次名单，关闭时撤销本次结果。每次打开使用新的正数 requestId。 */
    fun setAudienceSubscribed(enabled: Boolean, requestId: Long) {
        performTaskWhenRenderViewDidLoad {
            renderView?.callMethod("setAudienceSubscribed",
                JSONObject().put("enabled", enabled).put("requestId", requestId).toString())
        }
    }
    /** 异步回报平台是否接受请求；accepted 不能证明系统浮窗可见。 */
    fun enterPictureInPicture(wideContent: Boolean, callback: (accepted: Boolean) -> Unit) {
        performTaskWhenRenderViewDidLoad {
            renderView?.callMethod("enterPictureInPicture", JSONObject().put("wideContent", wideContent).toString()) {
                callback((it as? JSONObject)?.optBoolean("accepted") == true)
            }
        }
    }
    /** 同步宿主收到的真实平台 PiP 状态；不要用 enter 的 accepted 回执填入。 */
    fun updatePictureInPicture(enabled: Boolean) {
        performTaskWhenRenderViewDidLoad {
            renderView?.callMethod("updatePictureInPicture", JSONObject().put("enabled", enabled).toString())
        }
    }
    /** 退出当前会话，直到重新下发 room 才可重启；原生节点销毁时永久释放。 */
    fun release() = command("release")

    private fun command(name: String) {
        performTaskWhenRenderViewDidLoad { renderView?.callMethod(name, null) }
    }

    companion object {
        /** Native View 注册名称，双端宿主必须使用相同名称。 */
        const val VIEW_NAME = "GycLiveView"
    }
}

/** 一次下发房间、预览模式及活动标记的原生属性。 */
class KuiklyLiveAttr : Attr() {
    /**
     * 一次提交完整配置，避免 native 因属性更新顺序创建错误模式的会话。
     *
     * @param liveId 当前实例的腾讯房间 ID，不跨房间复用。
     * @param preview true 静音预览，默认 false 完整观看。
     * @param active 业务激活标记，false 停止播放。
     */
    fun room(liveId: String, preview: Boolean = false, active: Boolean = true): KuiklyLiveAttr {
        return room(liveId, LivePlaybackMode.AUTO, preview, active)
    }

    /** 显式选择完整观看方式，预览不受影响。 */
    fun room(liveId: String, playbackMode: LivePlaybackMode, preview: Boolean = false, active: Boolean = true): KuiklyLiveAttr {
        "room" with JSONObject().put("liveId", liveId).put("preview", preview).put("active", active)
            .put("playbackMode", playbackMode.name).toString()
        return this
    }
}

/** 原生 SDK 确认后的会话事件与中立快照，不代替宿主业务路由。 */
class KuiklyLiveEvent : Event() {
    /**
     * `memberChanged` 实时交付成员加入和离开，`snapshot` 携带中立快照；启用轻量协议后，`likeEffect` 单独携带 `sequence`。
     *
     * @param handler Renderer 接收原生事件 JSON 的处理器。
     */
    fun liveEvent(handler: (JSONObject) -> Unit) {
        register("liveEvent") { handler(it as? JSONObject ?: JSONObject()) }
    }
}

/**
 * 在 Kuikly 容器中添加视频节点；尺寸与业务操作层由宿主声明。
 *
 * @param init 视频节点属性、事件和尺寸配置。
 */
fun ViewContainer<*, *>.LiveVideo(init: KuiklyLiveView.() -> Unit) = addChild(KuiklyLiveView(), init)

internal fun LiveAudienceContentSnapshot.toKuiklySnapshotEventMap(delta: Boolean = false): Map<String, Any> =
    encodeKuiklySnapshotEvent(delta, objectOf = { it }, arrayOf = { it })

internal fun LiveAudienceContentSnapshot.toKuiklySnapshotEventJson(delta: Boolean = false): JSONObject =
    encodeKuiklySnapshotEvent(delta, ::kuiklyJsonObject, ::kuiklyJsonArray)

internal fun kuiklyJsonObject(fields: Map<String, Any>): JSONObject =
    JSONObject().apply { fields.forEach { (key, value) -> put(key, value) } }

internal fun kuiklyJsonArray(items: List<JSONObject>): JSONArray =
    JSONArray().apply { items.forEach { put(it) } }

/** 三端共用字段映射；只在需要 JSON 的原生边界创建 JSON 容器。 */
private inline fun <T : Any> LiveAudienceContentSnapshot.encodeKuiklySnapshotEvent(
    delta: Boolean,
    objectOf: (Map<String, Any>) -> T,
    arrayOf: (List<T>) -> Any,
): T {
    val hostFields = buildMap {
        put("roomId", host.roomId)
        put("roomName", host.roomName)
        put("followVisible", host.followVisible)
        put("followed", host.followed)
        put("followRequestRunning", host.followRequestRunning)
        put("fansCount", host.fansCount)
        host.owner?.let { put("owner", objectOf(it.toKuiklyUserFields())) }
    }
    val snapshot = objectOf(buildMap {
        put("introduction", introduction)
        put("interactionReady", interactionReady)
        put("loading", loading)
        put("pictureInPicture", pictureInPicture)
        put("likeEffectSequence", likeEffectSequence)
        put("audienceCount", audienceCount)
        put("host", objectOf(hostFields))
        if (!delta) {
            put("audience", arrayOf(audience.map { objectOf(it.toKuiklyUserFields()) }))
            put("messages", arrayOf(messages.map { objectOf(it.toKuiklyMessageFields()) }))
        }
    })
    return objectOf(buildMap {
        put("type", "snapshot")
        put("snapshot", snapshot)
        if (delta) put("delta", true)
    })
}

internal fun LiveAudienceUserSnapshot.toKuiklyUserFields(): Map<String, Any> =
    mapOf("id" to id, "name" to name, "avatarUrl" to avatarUrl)

internal fun LiveAudienceMessageSnapshot.toKuiklyMessageFields(): Map<String, Any> = mapOf(
    "sequence" to sequence,
    "timestampSeconds" to timestampSeconds,
    "senderId" to senderId,
    "senderName" to senderName,
    "senderAvatarUrl" to senderAvatarUrl,
    "content" to content,
    "businessId" to businessId,
    "data" to data,
)
