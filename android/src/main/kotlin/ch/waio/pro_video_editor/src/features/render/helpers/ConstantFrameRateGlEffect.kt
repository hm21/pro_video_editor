package ch.waio.pro_video_editor.src.features.render.helpers

import android.content.Context
import androidx.media3.common.util.UnstableApi
import androidx.media3.effect.GlEffect
import androidx.media3.effect.GlShaderProgram

/**
 * Puts the frames of a render on a grid of [frameRate] frames per second:
 * every output frame starts at a multiple of `1 / frameRate` s, and each
 * shows the source frame [ConstantFrameRateSchedule] picks for it.
 *
 * A camera records on Android at a variable frame rate: its frames sit a few
 * milliseconds off a 30 fps grid, now and then one is missing, and the
 * low-light boost drops to 10 fps. Media3 keeps those times, so a layer timed
 * to one frame of the grid could fall on no output frame or on two. On the
 * grid, every frame of it has exactly one, as on iOS and macOS.
 *
 * One instance goes into every clip of a render, after the speed changes, so
 * it sees the output timeline, and its schedule carries on across the clips.
 * The builder of the render tells it where they end, with [setStreamEnds].
 */
@UnstableApi
class ConstantFrameRateGlEffect(frameRate: Int) : GlEffect {

    private val schedule = ConstantFrameRateSchedule(frameRate)

    /**
     * Where each clip of a sequence, or the composed stream of a layered
     * composition, ends on the output timeline, in order, so a clip's last
     * frame holds up to its end; see [ConstantFrameRateSchedule].
     */
    fun setStreamEnds(endsUs: List<Long>) = schedule.setStreamEnds(endsUs)

    override fun toGlShaderProgram(context: Context, useHdr: Boolean): GlShaderProgram =
        ScheduledFrameShaderProgram(schedule, useHdr)

    override fun isNoOp(inputWidth: Int, inputHeight: Int): Boolean = false
}
