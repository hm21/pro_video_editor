package ch.waio.pro_video_editor.src.features.render.helpers

import android.content.Context
import androidx.media3.common.util.UnstableApi
import androidx.media3.effect.GlEffect
import androidx.media3.effect.GlShaderProgram

/**
 * Drops the frames that take a render above [maxFrameRate] frames per second;
 * see [MaxFrameRateSchedule] for which ones.
 *
 * Stands in for Media3's `FrameDropEffect`, whose shader program (1.11.1)
 * deletes the texture it keeps the previous frame in at the end of each clip
 * and goes on drawing into it on the next one: every render of two joined
 * clips of one size failed with GL error 0x506. It also never put out the
 * last frame of a clip.
 */
@UnstableApi
class MaxFrameRateGlEffect(private val maxFrameRate: Int) : GlEffect {

    override fun toGlShaderProgram(context: Context, useHdr: Boolean): GlShaderProgram =
        ScheduledFrameShaderProgram(MaxFrameRateSchedule(maxFrameRate), useHdr)

    override fun isNoOp(inputWidth: Int, inputHeight: Int): Boolean = false
}
