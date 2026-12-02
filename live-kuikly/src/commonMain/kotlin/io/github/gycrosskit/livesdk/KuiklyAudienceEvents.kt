package io.github.gycrosskit.livesdk

import com.tencent.kuikly.core.nvi.serialization.json.JSONObject
import kotlinx.coroutines.Job
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch

internal fun Long.kuiklyLikeEffectFields(): Map<String, Any> = mapOf("type" to "likeEffect", "sequence" to this)
internal fun Long.kuiklyLikeEffectJson(): JSONObject = JSONObject().put("type", "likeEffect").put("sequence", this)

/** 只合并可延迟的展示更新，确保播放、观众和主播状态即时发布。 */
internal suspend fun StateFlow<LiveAudienceContentSnapshot>.collectKuiklyAudienceEvents(
    lightweight: Boolean,
    emitSnapshot: (LiveAudienceContentSnapshot) -> Unit,
    emitLike: (Long) -> Unit,
) {
    if (!lightweight) {
        collect(emitSnapshot)
        return
    }
    coroutineScope {
        var latest = value
        var lastSnapshot: LiveAudienceContentSnapshot? = null
        var lastLike = 0L
        var comments: Job? = null
        var likes: Job? = null

        fun publishSnapshot() {
            lastSnapshot = latest
            // 全量快照携带已发布的动效序号，避免评论刷新绕过动效节流。
            emitSnapshot(latest.copy(likeEffectSequence = lastLike))
        }

        collect { next ->
            latest = next
            val previous = lastSnapshot
            if (previous == null || previous.copy(messages = next.messages, likeEffectSequence = next.likeEffectSequence) != next) {
                comments?.cancel()
                comments = null
                if (previous == null) lastLike = next.likeEffectSequence
                publishSnapshot()
            } else if (comments == null && previous.messages !== next.messages) {
                comments = launch {
                    delay(COMMENT_REFRESH_MILLIS)
                    comments = null
                    publishSnapshot()
                }
            }

            if (!next.interactionReady) {
                likes?.cancel()
                likes = null
            } else if (next.likeEffectSequence != lastLike && likes == null) {
                likes = launch {
                    delay(LIKE_REFRESH_MILLIS)
                    likes = null
                    lastLike = latest.likeEffectSequence
                    emitLike(lastLike)
                }
            }
        }
    }
}

private const val COMMENT_REFRESH_MILLIS = 16L
// 本地点击已有即时动效；远端限频以控制同时运行的爱心动画数。
private const val LIKE_REFRESH_MILLIS = 80L
