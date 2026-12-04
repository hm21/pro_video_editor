package ch.waio.pro_video_editor.src.features.render.helpers

import android.content.Context
import androidx.media3.common.util.UnstableApi
import androidx.media3.effect.GlEffect
import androidx.media3.effect.GlShaderProgram

/**
 * Fills the frames a slowed-down clip holds with cross-fades of its
 * neighbouring source frames.
 *
 * Goes right after the clip's speed change, so the frames it sees are already
 * on the output timeline. It puts out a frame every [frameUs] from the clip's
 * first frame, each mixing the source frames around it as
 * [FrameBlendSchedule] places it; one input frame can give several output
 * frames, or none on a sped-up stretch.
 *
 * Every input stream is a clip of its own: blending starts over at every cut,
 * so a clip never mixes in the one before it.
 */
@UnstableApi
class FrameBlendGlEffect(private val frameUs: Long) : GlEffect {

    override fun toGlShaderProgram(context: Context, useHdr: Boolean): GlShaderProgram =
        ScheduledFrameShaderProgram(FrameBlendOutputs(frameUs), useHdr)

    override fun isNoOp(inputWidth: Int, inputHeight: Int): Boolean = false
}

/**
 * The output frames of [FrameBlendGlEffect]: a frame every [frameUs] from the
 * clip's first frame, as [FrameBlendSchedule] places them, and the last
 * source frame at its own time.
 */
private class FrameBlendOutputs(private val frameUs: Long) : OutputFrameSchedule {

    override fun between(previousUs: Long, currentUs: Long, firstUs: Long): List<BlendedFrame> =
        FrameBlendSchedule.between(previousUs, currentUs, firstUs, frameUs)

    override fun last(lastUs: Long?, firstUs: Long?): List<BlendedFrame> =
        listOfNotNull(lastUs?.let { BlendedFrame(it, 0f) })
}
