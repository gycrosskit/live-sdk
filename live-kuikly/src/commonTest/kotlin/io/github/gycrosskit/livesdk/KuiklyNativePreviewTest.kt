package io.github.gycrosskit.livesdk

import com.tencent.kuikly.core.nvi.serialization.json.JSONObject
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.resetMain
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlinx.coroutines.test.setMain
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull

@OptIn(ExperimentalCoroutinesApi::class)
class KuiklyNativePreviewTest {
    private val replies = mutableListOf<(JSONObject) -> Unit>()
    private val stops = mutableListOf<Long>()
    private val failed = CompletableDeferred<Long>()
    private val rejection = JSONObject().put("success", false).put("message", "Not ready")

    private fun controller() = KuiklyNativeLiveController("test", LiveLikeReporter.None, { _, task -> task(false) }) { method, json, reply ->
        val body = JSONObject(json)
        when (method) {
            "sdkPreview" -> replies += assertNotNull(reply)
            "sdkStopPreview" -> stops += body.optLong("generation")
            "publish" -> if (body.optJSONObject("event")?.optString("state") == "FAILED") {
                failed.complete(body.optLong("generation"))
            }
        }
    }

    private fun configure(id: String) = JSONObject().put("type", "configuration")
        .put("room", """{"liveId":"$id","preview":true}""").put("ready", true).put("visible", true)

    @Test fun rejectedStartStopsAndReportsFailureWithoutPlayerEvents() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        val controller = controller()
        try {
            controller.event(configure("A"))
            runCurrent()
            replies.single()(rejection)
            runCurrent()
            val stopped = stops.single()
            // 通知在 Default 上编码，再回 Main 交给 Renderer。
            assertEquals(stopped, withContext(Dispatchers.Default) { withTimeout(3_000) { failed.await() } })
            replies.single()(rejection)
            runCurrent()
            assertEquals(listOf(stopped), stops)
        } finally {
            controller.release()
            runCurrent()
            Dispatchers.resetMain()
        }
    }

    @Test fun previousStartCannotStopReenteredRoomOrPublishAfterDestruction() = runTest {
        Dispatchers.setMain(StandardTestDispatcher(testScheduler))
        val controller = controller()
        try {
            for (id in listOf("A", "B", "A")) {
                controller.event(configure(id))
                runCurrent()
            }
            assertEquals(3, replies.size)
            assertEquals(2, stops.size)
            replies[0](rejection)
            replies[1](rejection)
            replies[2](JSONObject().put("success", true))
            runCurrent()
            // 销毁会取消待发布事件，先让串行编码和 Main 回调完成，避免掩盖旧预览的误报。
            withContext(liveNotificationEncoder) { Unit }
            runCurrent()
            assertEquals(false, failed.isCompleted)
            assertEquals(2, stops.size)
            controller.event(JSONObject().put("type", "destroyed"))
            runCurrent()
            replies[2](rejection)
            runCurrent()
            withContext(liveNotificationEncoder) { Unit }
            runCurrent()
            assertEquals(3, stops.distinct().size)
            assertEquals(3, stops.size)
            assertEquals(false, failed.isCompleted)
        } finally {
            controller.release()
            runCurrent()
            Dispatchers.resetMain()
        }
    }
}
