package ch.waio.pro_video_editor.src.features.render.helpers

import kotlin.math.abs

/**
 * Which frames of a clip a render capped at [maxFrameRate] keeps, each at its
 * own time; the others are dropped, and none is ever added.
 *
 * A clip's first frame is kept, and after it every frame whose distance from
 * the last one kept is closer to the cap's frame duration than that of the
 * frame after it. A clip at or below the cap so keeps all of its frames. A
 * clip's last frame has none after it, so the next one is taken to come as
 * long after it as it came after its own predecessor.
 *
 * Every stream, a clip of a sequence or the composed stream of a layered
 * composition, starts over at its first frame, so a cut always falls where
 * the clips have it.
 */
internal class MaxFrameRateSchedule(maxFrameRate: Int) : OutputFrameSchedule {

    init {
        require(maxFrameRate > 0) { "maxFrameRate must be positive, was $maxFrameRate" }
    }

    private val frameDurationUs = MICROS / maxFrameRate

    /** The last frame kept of the stream running. */
    private var lastKeptUs = 0L

    /** How far the last two frames of the stream running are apart. */
    private var inputGapUs = 0L

    /** The frame at [previousUs], if the cap keeps it. */
    override fun between(previousUs: Long, currentUs: Long, firstUs: Long): List<BlendedFrame> {
        inputGapUs = currentUs - previousUs
        return keep(previousUs, nextUs = currentUs, firstUs)
    }

    /** The stream's last frame, at [lastUs], if the cap keeps it. */
    override fun last(lastUs: Long?, firstUs: Long?): List<BlendedFrame> {
        if (lastUs == null || firstUs == null) return emptyList()
        return keep(lastUs, nextUs = lastUs + inputGapUs, firstUs)
    }

    private fun keep(frameUs: Long, nextUs: Long, firstUs: Long): List<BlendedFrame> {
        val isKept = frameUs == firstUs || offBy(frameUs) < offBy(nextUs)
        if (!isKept) return emptyList()
        lastKeptUs = frameUs
        return listOf(BlendedFrame(frameUs, 0f))
    }

    /** How far a frame at [timeUs] is off one frame duration after the last one kept. */
    private fun offBy(timeUs: Long): Long = abs(timeUs - lastKeptUs - frameDurationUs)

    private companion object {
        const val MICROS = 1_000_000L
    }
}
