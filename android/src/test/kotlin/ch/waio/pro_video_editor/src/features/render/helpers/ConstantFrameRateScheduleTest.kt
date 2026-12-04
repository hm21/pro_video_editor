package ch.waio.pro_video_editor.src.features.render.helpers

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNull

internal class ConstantFrameRateScheduleTest {

    /** An output frame: its time and the index of the source frame it shows. */
    private data class Out(val timeUs: Long, val source: Int)

    /**
     * Feeds [streams] of source frame times through one schedule, each list a
     * clip of its own, as the shader program does, and returns the output.
     */
    private fun play(vararg streams: List<Long>, frameRate: Int = 30): List<Out> {
        val schedule = ConstantFrameRateSchedule(frameRate)
        val out = mutableListOf<Out>()
        var source = 0
        for (times in streams) {
            for (i in 1 until times.size) {
                schedule.between(times[i - 1], times[i], times[0])
                    .forEach { out += Out(it.presentationTimeUs, source) }
                source++
            }
            schedule.last(times.last())?.let { out += Out(it.presentationTimeUs, source) }
            source++
        }
        return out
    }

    private fun grid(count: Int, frameRate: Int = 30) =
        List(count) { it * 1_000_000L / frameRate }

    @Test
    fun frameTimes_areCutDownToTheMicrosecond() {
        val schedule = ConstantFrameRateSchedule(30)

        assertEquals(listOf(0L, 33_333L, 66_666L, 100_000L), (0L..3L).map(schedule::frameTimeUs))
        assertEquals(6_000_000L, schedule.frameTimeUs(180))
    }

    @Test
    fun frameIndexAt_findsTheFrameATimeFallsIn() {
        val schedule = ConstantFrameRateSchedule(30)

        assertEquals(0L, schedule.frameIndexAt(0L))
        assertEquals(0L, schedule.frameIndexAt(33_332L))
        assertEquals(1L, schedule.frameIndexAt(33_333L))
        assertEquals(2L, schedule.frameIndexAt(99_999L))
        assertEquals(3L, schedule.frameIndexAt(100_000L))
        assertEquals(-1L, schedule.frameIndexAt(-1L))
    }

    @Test
    fun aSourceOnTheGrid_keepsEveryFrameWhereItIs() {
        val times = grid(90)

        assertEquals(times.mapIndexed { i, t -> Out(t, i) }, play(times))
    }

    @Test
    fun cameraJitter_givesEveryFrameItsOwnOutputFrame() {
        // A camera's frames come up to 12 ms after the grid, as in Android
        // recordings.
        val jitter = listOf(0L, 11_900L, 4_000L, 12_000L, 7_500L, 300L)
        val times = grid(60).mapIndexed { i, t -> t + jitter[i % jitter.size] }

        assertEquals(grid(60).mapIndexed { i, t -> Out(t, i) }, play(times))
    }

    @Test
    fun aFrameStartingJustBeforeItsOutputFrame_showsInTheOneBefore() {
        // Frame 2 starts 0.2 ms early. A player paused just before output
        // frame 2 starts shows it already, so output frame 1 does too, and
        // frame 1 is not shown.
        val times = grid(4).toMutableList().apply { this[2] -= 200L }

        assertEquals(listOf(0, 2, 2, 3), play(times).map { it.source })
    }

    @Test
    fun aDroppedFrame_holdsTheFrameBeforeIt() {
        // The camera dropped frame 3: frame 2 fills its place.
        val times = grid(6).filterIndexed { i, _ -> i != 3 }

        assertEquals(
            listOf(0, 1, 2, 2, 3, 4),
            play(times).map { it.source },
        )
        assertEquals(grid(6), play(times).map { it.timeUs })
    }

    @Test
    fun twoFramesInOneOutputFrame_showTheLaterOne() {
        // Frames 1 and 2 both start in output frame 1; a player paused at its
        // end shows frame 2, which then holds until frame 3.
        val times = listOf(0L, 40_000L, 60_000L, 100_000L)

        assertEquals(
            listOf(Out(0L, 0), Out(33_333L, 2), Out(66_666L, 2), Out(100_000L, 3)),
            play(times),
        )
    }

    @Test
    fun aSlowSource_repeatsEachFrameOnEveryOutputFrameItCovers() {
        // 10 fps, as a camera's low-light boost records.
        val times = List(4) { it * 100_000L }

        assertEquals(
            listOf(0, 0, 0, 1, 1, 1, 2, 2, 2, 3),
            play(times).map { it.source },
        )
        assertEquals(grid(10), play(times).map { it.timeUs })
    }

    @Test
    fun theNextClip_takesNoOutputFrameTheLastOneFilled() {
        // The first clip's last frame lands in the output frame the next
        // clip's first frame starts in: it keeps it, and the next clip goes
        // on from the following one.
        val first = listOf(0L, 33_400L, 66_800L)
        val second = listOf(90_000L, 123_400L, 156_800L)

        val out = play(first, second)

        assertEquals(grid(5), out.map { it.timeUs })
        assertEquals(listOf(0, 1, 2, 4, 5), out.map { it.source })
    }

    @Test
    fun framesBeforeTheStart_areNotPutOut() {
        val times = listOf(-20_000L, 10_000L, 40_000L)

        assertEquals(listOf(Out(0L, 1), Out(33_333L, 2)), play(times))
    }

    @Test
    fun last_putsTheFrameOutWhereItStarts() {
        val schedule = ConstantFrameRateSchedule(30)

        assertEquals(BlendedFrame(33_333L, 0f), schedule.last(50_000L))
        // Already out: nothing more for the same output frame.
        assertNull(schedule.last(60_000L))
    }

    @Test
    fun otherFrameRates_putFramesOnTheirOwnGrid() {
        val times = List(5) { it * 41_708L }

        assertEquals(grid(5, 24), play(times, frameRate = 24).map { it.timeUs })
    }

    @Test
    fun aFrameRateBelowOne_isRejected() {
        assertFailsWith<IllegalArgumentException> { ConstantFrameRateSchedule(0) }
    }
}
