package ch.waio.pro_video_editor.src.features.render.helpers

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue

internal class MaxFrameRateScheduleTest {

    /**
     * Feeds [streams] of source frame times through one schedule, each list a
     * clip of its own, as the shader program does, and returns the times of
     * the frames that come out.
     */
    private fun play(vararg streams: List<Long>, maxFrameRate: Int): List<Long> {
        val schedule = MaxFrameRateSchedule(maxFrameRate)
        val out = mutableListOf<BlendedFrame>()
        for (times in streams) {
            for (i in 1 until times.size) {
                out += schedule.between(times[i - 1], times[i], times[0])
            }
            out += schedule.last(times.lastOrNull(), times.firstOrNull())
        }
        assertTrue(out.all { it.weight == 0f }, "a kept frame is mixed with the next one: $out")
        return out.map { it.presentationTimeUs }
    }

    private fun grid(count: Int, frameRate: Int, startUs: Long = 0L) =
        List(count) { startUs + it * 1_000_000L / frameRate }

    @Test
    fun clipBelowTheCap_keepsEveryFrame() {
        val times = grid(90, frameRate = 30)

        assertEquals(times, play(times, maxFrameRate = 60))
        assertEquals(times, play(times, maxFrameRate = 31))
    }

    @Test
    fun clipAtTheCap_keepsEveryFrame() {
        val times = grid(90, frameRate = 30)

        assertEquals(times, play(times, maxFrameRate = 30))
    }

    @Test
    fun clipAtTwiceTheCap_keepsEveryOtherFrame() {
        val times = grid(60, frameRate = 60)

        assertEquals(
            times.filterIndexed { index, _ -> index % 2 == 0 },
            play(times, maxFrameRate = 30),
        )
    }

    @Test
    fun lastFrame_isKeptOnlyWhenItIsDue() {
        // 60 fps capped at 30: the 61st frame follows the last one kept by a
        // whole frame of the cap, the 60th by half of one.
        assertEquals(1_000_000L, play(grid(61, frameRate = 60), maxFrameRate = 30).last())
        assertEquals(966_666L, play(grid(60, frameRate = 60), maxFrameRate = 30).last())
    }

    @Test
    fun joinedClips_eachStartOverAtTheirFirstFrame() {
        val slow = grid(30, frameRate = 30)
        val fast = grid(60, frameRate = 60, startUs = 1_000_000L)
        // The cut comes half a frame of the cap after the last frame kept.
        val cut = grid(30, frameRate = 30, startUs = 1_983_333L)

        assertEquals(
            slow + fast.filterIndexed { index, _ -> index % 2 == 0 } + cut,
            play(slow, fast, cut, maxFrameRate = 30),
        )
    }

    @Test
    fun framesOffTheGrid_keepTheirOwnTimes() {
        // A camera at a nominal 60 fps, a few milliseconds off, with a gap.
        val times = listOf(0L, 15_000L, 34_000L, 51_000L, 66_000L, 140_000L, 156_000L, 175_000L)

        val kept = play(times, maxFrameRate = 30)

        assertEquals(listOf(0L, 34_000L, 66_000L, 140_000L, 175_000L), kept)
    }

    @Test
    fun clipsOfOneFrameOrNone_playOn() {
        assertEquals(
            listOf(0L, 40_000L, 80_000L),
            play(listOf(0L), emptyList(), listOf(40_000L, 80_000L), maxFrameRate = 30),
        )
    }

    @Test
    fun capThatIsNotPositive_isRejected() {
        assertFailsWith<IllegalArgumentException> { MaxFrameRateSchedule(0) }
    }
}
