package io.github.gycrosskit.livesdk

import com.tencent.kuikly.core.nvi.serialization.json.JSONObject
import platform.Foundation.NSDate
import platform.Foundation.NSRunLoop
import platform.Foundation.dateWithTimeIntervalSinceNow
import platform.Foundation.runUntilDate
import platform.Foundation.timeIntervalSinceNow
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull

class IosKuiklyLiveLifecycleTest {
    @Test fun sessionReleaseAcceptsNewRoomButNodeReleaseIsTerminal() {
        // 不安装原生桥，用进房失败事件观察控制器是否真的尝试重建。
        assertNull(IosLiveSdkRuntime.bridge)
        val events = mutableListOf<String>()
        IosLiveSdkRuntime.updateSessionReady(true)
        // 与宿主 Renderer 一样直接接收字段，避免把异步 JSON 编码当成同步回调。
        val controller = IosKuiklyLiveController.withEventFields { events += it["type"].toString() }
        try {
            controller.setVisible(true)
            controller.configure("""{"liveId":"first-room","preview":true}""")
            assertEquals(listOf("joinFailed"), events)
            controller.command("release", "{}") {}
            controller.setVisible(false)
            controller.setVisible(true)
            assertEquals(listOf("joinFailed"), events)
            controller.configure("""{"liveId":"next-room","preview":true}""")
            assertEquals(listOf("joinFailed", "joinFailed"), events)
            controller.release()
            controller.configure("""{"liveId":"destroyed-room","preview":true}""")
            assertEquals(listOf("joinFailed", "joinFailed"), events)
        } finally {
            controller.release()
            IosLiveSdkRuntime.updateSessionReady(false)
        }
    }

    @Test fun jsonCallbackDropsQueuedEventAfterReleaseAndDeliversSameRoomReentry() {
        assertNull(IosLiveSdkRuntime.bridge)
        val events = mutableListOf<String>()
        val controller = IosKuiklyLiveController(events::add)
        IosLiveSdkRuntime.updateSessionReady(true)
        try {
            // 先在不可见时记录房间。重进同一房间不会触发换房清理，只有 release 能作废旧事件。
            val room = """{"liveId":"same-room","preview":true}"""
            controller.configure(room)
            controller.configure("invalid")
            controller.command("release", "{}") {}
            controller.setVisible(true)
            controller.configure(room)

            // JSON 在后台编码后回 Main。让出主线程直到回执送达，旧代次的配置错误不能串进新会话。
            val deadline = NSDate.dateWithTimeIntervalSinceNow(3.0)
            while (events.isEmpty() && deadline.timeIntervalSinceNow > 0) {
                NSRunLoop.mainRunLoop.runUntilDate(NSDate.dateWithTimeIntervalSinceNow(0.01))
            }
            val event = JSONObject(events.single())
            assertEquals("joinFailed", event.optString("type"))
            assertEquals("iOS live bridge is not installed", event.optString("message"))
        } finally {
            controller.release()
            IosLiveSdkRuntime.updateSessionReady(false)
        }
    }
}
