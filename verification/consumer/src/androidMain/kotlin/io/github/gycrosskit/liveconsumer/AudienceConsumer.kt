package io.github.gycrosskit.liveconsumer

import android.content.Context
import io.github.gycrosskit.livesdk.AtomicAudienceListener
import io.github.gycrosskit.livesdk.AtomicAudienceView

/** 旧版直接接入方可通过尾随 lambda 注入点赞上报。 */
internal fun consumeAudience(context: Context, liveId: String, listener: AtomicAudienceListener) =
    AtomicAudienceView(context, liveId, listener) { _, _, _ -> }
