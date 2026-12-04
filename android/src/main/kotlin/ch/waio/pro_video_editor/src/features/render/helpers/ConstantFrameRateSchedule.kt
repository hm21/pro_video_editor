package ch.waio.pro_video_editor.src.features.render.helpers

import java.util.concurrent.atomic.AtomicLong

/**
 * Where the frames of a render at a constant [frameRate] fall: one at every
 * `1 / frameRate` s of the output timeline, from its start, cut down to the
 * microsecond, as iOS and macOS time the frames of a composition.
 *
 * Each output frame shows the last source frame that starts before the next
 * output frame does: the picture a player paused just before that moment
 * shows. A source frame a little off the grid, as a camera's are, keeps its
 * own output frame; one the camera dropped is filled by the frame before it,
 * and of two frames in one output frame the later one shows.
 *
 * One schedule runs through every clip of a render, so a clip never puts out
 * an output frame the one before it already put out, and the output frames
 * of a render only ever move forward.
 */
internal class ConstantFrameRateSchedule(private val frameRate: Int) : OutputFrameSchedule {

    init {
        require(frameRate > 0) { "frameRate must be positive, was $frameRate" }
    }

    /** The index of the last output frame put out, across clips. */
    private val lastIndex = AtomicLong(Long.MIN_VALUE)

    /** When output frame [index] starts, cut down to the microsecond. */
    fun frameTimeUs(index: Long): Long = Math.floorDiv(index * MICROS, frameRate.toLong())

    /** The index of the output frame [timeUs] falls in. */
    fun frameIndexAt(timeUs: Long): Long =
        Math.floorDiv((timeUs + 1) * frameRate - 1, MICROS)

    /**
     * The output frames that show the source frame at [previousUs], given that
     * the next one starts at [currentUs]: every output frame that ends after
     * the first and no later than the second starts.
     */
    override fun between(previousUs: Long, currentUs: Long, firstUs: Long): List<BlendedFrame> =
        putOut(frameIndexAt(previousUs), frameIndexAt(currentUs) - 1)

    /**
     * The output frame the last frame of a clip, at [lastUs], shows on: the
     * one it starts in, unless that is out already.
     */
    override fun last(lastUs: Long): BlendedFrame? {
        val index = frameIndexAt(lastUs)
        return putOut(index, index).firstOrNull()
    }

    /** Output frames [from] to [to] that are not before the start or out already. */
    private fun putOut(from: Long, to: Long): List<BlendedFrame> {
        val first = maxOf(from, 0L, lastIndex.get() + 1)
        if (first > to) return emptyList()
        lastIndex.set(to)
        return (first..to).map { BlendedFrame(frameTimeUs(it), 0f) }
    }

    private companion object {
        const val MICROS = 1_000_000L
    }
}
