package io.github.gycrosskit.livesdk

import kotlin.uuid.ExperimentalUuidApi
import kotlin.uuid.Uuid

enum class LiveDiagnosticKind { RENDER_BOUND, FIRST_FRAME, BARRAGE_RESULT, IM_CONNECTION }
enum class LiveDiagnosticState { OBSERVED, UNAVAILABLE, SUCCEEDED, FAILED, CONNECTING, CONNECTED }
enum class LiveDiagnosticSource { ANDROID_LIVE_CORE_VIEW, IOS_UIKIT_MOUNT, OHOS_ATOMIC_PLAYER, ANDROID_BARRAGE_STORE, IOS_BARRAGE_STORE, OHOS_BARRAGE_STORE, ANDROID_IM_SDK, IOS_IM_SDK, OHOS_IM_SDK, ANDROID_ATOMIC_LIVE_VIEW, ANDROID_TRTC, OHOS_TRTC }

/** 只含受控状态、随机实例和操作关联号；不承载房间、账号、凭据、弹幕或厂商文本。 */
class LiveDiagnosticEvent(
    val kind: LiveDiagnosticKind,
    val state: LiveDiagnosticState,
    val source: LiveDiagnosticSource,
    val instanceId: String,
    val generation: Long,
    val code: Int? = null,
    operationId: String? = null,
) {
    val operationId: String? = operationId?.takeIf { LIVE_OPERATION_ID.matches(it) }
    init {
        require(LIVE_INSTANCE_ID.matches(instanceId) && generation >= 0)
        require(when (kind) {
            LiveDiagnosticKind.RENDER_BOUND -> state == LiveDiagnosticState.OBSERVED && code == null
            LiveDiagnosticKind.FIRST_FRAME -> state == LiveDiagnosticState.UNAVAILABLE && code == null
            LiveDiagnosticKind.BARRAGE_RESULT -> state == LiveDiagnosticState.SUCCEEDED || state == LiveDiagnosticState.FAILED
            LiveDiagnosticKind.IM_CONNECTION -> state in setOf(LiveDiagnosticState.CONNECTING, LiveDiagnosticState.CONNECTED, LiveDiagnosticState.FAILED)
        })
    }
}

internal val LIVE_INSTANCE_ID = Regex("[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}")
private val LIVE_OPERATION_ID = Regex("(?:[a-z][a-z0-9-]{0,16}:)?[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}")

/** 独立可选接口，旧播放和 IM observer 不需要新增方法。 */
interface LiveDiagnosticObserver {
    val liveDiagnosticsEnabled: Boolean get() = true
    fun onLiveDiagnostic(event: LiveDiagnosticEvent)
}

@OptIn(ExperimentalUuidApi::class)
internal class LiveDiagnosticEmitter(private val observer: () -> LiveDiagnosticObserver?) {
    val instanceId = Uuid.random().toString()
    var generation = 0L
        private set
    fun operationId(value: String?): String? = if (observer()?.liveDiagnosticsEnabled != true) null
        else value?.takeIf { LIVE_OPERATION_ID.matches(it) } ?: Uuid.random().toString()
    fun bound(source: LiveDiagnosticSource) {
        val boundGeneration = ++generation
        emit(LiveDiagnosticKind.RENDER_BOUND, LiveDiagnosticState.OBSERVED, source, capturedGeneration = boundGeneration)
        // 当前播放器公开合同没有可归属此输出的首帧回调，不能用 playing 或状态快照代替。
        emit(LiveDiagnosticKind.FIRST_FRAME, LiveDiagnosticState.UNAVAILABLE, source, capturedGeneration = boundGeneration)
    }
    fun connection(state: LiveDiagnosticState, source: LiveDiagnosticSource, code: Int? = null) {
        if (state == LiveDiagnosticState.CONNECTING || generation == 0L) generation++
        emit(LiveDiagnosticKind.IM_CONNECTION, state, source, code)
    }
    fun emit(kind: LiveDiagnosticKind, state: LiveDiagnosticState, source: LiveDiagnosticSource, code: Int? = null,
        operationId: String? = null, capturedGeneration: Long = generation) {
        val target = observer()?.takeIf { it.liveDiagnosticsEnabled } ?: return
        val event = LiveDiagnosticEvent(kind, state, source, instanceId, capturedGeneration, code, operationId)
        try { target.onLiveDiagnostic(event) } catch (_: Exception) { /* 观察失败不能改变 SDK 或业务回调。 */ }
    }
}
