package ch.waio.pro_video_editor.src.features.render.helpers

import java.util.concurrent.atomic.AtomicInteger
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
 * One schedule runs through every stream of a render, in order: the clips of
 * a sequence, or the one composed stream of a layered composition. The
 * output frames only ever move forward, and none is left out:
 * - A clip's last frame holds up to the end of the clip, given by
 *   [setStreamEnds]: over every output frame that ends by then, and on the
 *   last stream over every one that starts before the end of the render.
 * - The output frames before a stream's first frame, the one the cut to it
 *   falls in or those a late first frame leaves, show that first frame.
 *
 * For an export: a seek would need the frames behind the ones put out.
 */
internal class ConstantFrameRateSchedule(private val frameRate: Int) : OutputFrameSchedule {

    init {
        require(frameRate > 0) { "frameRate must be positive, was $frameRate" }
    }

    /** Where each stream ends on the output timeline, in order; see [setStreamEnds]. */
    @Volatile
    private var streamEndsUs: List<Long> = emptyList()

    /** How many streams have ended. */
    private val streamsEnded = AtomicInteger(0)

    /** The first output frame not put out yet. */
    private val nextIndex = AtomicLong(0)

    /**
     * Sets where each stream of the render ends on the output timeline, in
     * the order they play: where Media3 starts the next one. Without them a
     * stream's last frame only gets the output frame it starts in.
     *
     * Media3 ends every stream on its own, so the n-th stream to end is the
     * n-th of these. An end that comes out early never costs the next stream
     * a frame: the output frames before the next stream's first frame show
     * that frame, and a last frame past the end keeps its own output frame.
     */
    fun setStreamEnds(endsUs: List<Long>) {
        streamEndsUs = endsUs.toList()
    }

    /** When output frame [index] starts, cut down to the microsecond. */
    fun frameTimeUs(index: Long): Long = Math.floorDiv(index * MICROS, frameRate.toLong())

    /** The index of the output frame [timeUs] falls in. */
    fun frameIndexAt(timeUs: Long): Long =
        Math.floorDiv((timeUs + 1) * frameRate - 1, MICROS)

    /**
     * The output frames that show the source frame at [previousUs], given that
     * the next one starts at [currentUs]: every output frame that ends after
     * the first and no later than the second starts, and for a stream's first
     * frame, at [firstUs], also those before it not out yet.
     */
    override fun between(previousUs: Long, currentUs: Long, firstUs: Long): List<BlendedFrame> {
        val from = if (previousUs == firstUs) nextIndex.get() else frameIndexAt(previousUs)
        return putOut(from, frameIndexAt(currentUs) - 1)
    }

    /**
     * The output frames the last frame of a stream, at [lastUs], shows on: the
     * one it starts in and those up to the end of its stream. [firstUs] is the
     * stream's first frame; both are `null` for a stream without frames, which
     * still counts as one.
     */
    override fun last(lastUs: Long?, firstUs: Long?): List<BlendedFrame> {
        val ends = streamEndsUs
        val stream = streamsEnded.getAndIncrement()
        if (lastUs == null) return emptyList()
        val own = frameIndexAt(lastUs)
        val to = when {
            stream >= ends.size -> own
            // The end of the render: every output frame that starts before it.
            stream == ends.size - 1 -> maxOf(own, frameIndexAt(ends[stream] - 1))
            // An end before the last frame came out early.
            lastUs >= ends[stream] -> own
            // The cut: the output frame it falls in goes to the next stream.
            else -> frameIndexAt(ends[stream]) - 1
        }
        val from = if (lastUs == firstUs) nextIndex.get() else own
        return putOut(from, to)
    }

    /** Output frames [from] to [to] that are not before the start or out already. */
    private fun putOut(from: Long, to: Long): List<BlendedFrame> {
        val first = maxOf(from, nextIndex.get())
        if (first > to) return emptyList()
        nextIndex.set(to + 1)
        return (first..to).map { BlendedFrame(frameTimeUs(it), 0f) }
    }

    private companion object {
        const val MICROS = 1_000_000L
    }
}
