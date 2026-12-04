package ch.waio.pro_video_editor.src.features.render.helpers

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * Pins how a run of static layers over different time ranges is cut into
 * slices, and which pictures a slice keeps for the next one.
 */
internal class LayerTimeSlicesTest {

    @Test
    fun shownTimeRange_readsMinusOneAsTheStartOrTheEnd() {
        assertEquals(0L until Long.MAX_VALUE, shownTimeRange(-1L, -1L))
        assertEquals(0L until 1_000L, shownTimeRange(-1L, 1_000L))
        assertEquals(500L until Long.MAX_VALUE, shownTimeRange(500L, -1L))
        assertEquals(500L until 1_000L, shownTimeRange(500L, 1_000L))
    }

    @Test
    fun shownTimeRange_isNullForARangeThatShowsNoFrame() {
        assertNull(shownTimeRange(1_000L, 1_000L))
        assertNull(shownTimeRange(1_000L, 500L))
    }

    @Test
    fun sameRangeGroups_groupNeighboursThatShowAlike() {
        val a = 0L until 1_000L
        val b = 1_000L until 2_000L

        assertEquals(
            listOf(0..1, 2..2, 3..4),
            sameRangeGroups(listOf(a, a, b, a, a)),
        )
    }

    @Test
    fun sameRangeGroups_leaveOutRangesThatShowNoFrame() {
        val a = 0L until 1_000L

        assertEquals(listOf(1..1, 3..3), sameRangeGroups(listOf(null, a, null, a)))
        assertTrue(sameRangeGroups(listOf(null, null)).isEmpty())
    }

    @Test
    fun layerSlices_changeWhereAGroupStartsOrEnds() {
        val background = 0L until Long.MAX_VALUE
        val frame0 = 0L until 33_333L
        val frame1 = 33_333L until 66_667L

        assertEquals(
            listOf(
                LayerSlice(0L, 33_333L, listOf(0, 1)),
                LayerSlice(33_333L, 66_667L, listOf(0, 2)),
                LayerSlice(66_667L, Long.MAX_VALUE, listOf(0)),
            ),
            layerSlices(listOf(background, frame0, frame1)),
        )
    }

    @Test
    fun layerSlices_keepTheOrderOfTheRunWithinASlice() {
        // Overlapping holds: the later group stays on top.
        val held = 0L until 3_000L
        val next = 1_000L until 4_000L

        assertEquals(
            listOf(
                LayerSlice(0L, 1_000L, listOf(0)),
                LayerSlice(1_000L, 3_000L, listOf(0, 1)),
                LayerSlice(3_000L, 4_000L, listOf(1)),
            ),
            layerSlices(listOf(held, next)),
        )
    }

    @Test
    fun layerSlices_makeNoSliceWhereNothingShows() {
        val first = 1_000L until 2_000L
        val second = 3_000L until 4_000L

        assertEquals(
            listOf(
                LayerSlice(1_000L, 2_000L, listOf(0)),
                LayerSlice(3_000L, 4_000L, listOf(1)),
            ),
            layerSlices(listOf(first, second)),
        )
    }

    @Test
    fun sliceAt_findsTheSliceATimeFallsIn() {
        val slices = layerSlices(listOf(1_000L until 2_000L, 3_000L until 4_000L))

        assertEquals(-1, sliceAt(slices, 0L))
        assertEquals(0, sliceAt(slices, 1_000L))
        assertEquals(0, sliceAt(slices, 1_999L))
        // Gone at its end itself.
        assertEquals(-1, sliceAt(slices, 2_000L))
        assertEquals(1, sliceAt(slices, 3_500L))
        assertEquals(-1, sliceAt(slices, 4_000L))
        assertEquals(-1, sliceAt(emptyList(), 0L))
    }

    @Test
    fun sliceAt_findsEveryFrameOfAFrameByFrameAnimation() {
        val frames = 180
        fun frameStart(i: Int) = i * 1_000_000L / 30
        val slices = layerSlices(List(frames) { frameStart(it) until frameStart(it + 1) })

        assertEquals(frames, slices.size)
        for (i in 0 until frames) {
            assertEquals(i, sliceAt(slices, frameStart(i)))
            assertEquals(i, sliceAt(slices, frameStart(i + 1) - 1))
        }
    }

    /** Pictures named by group, recording what was built and released. */
    private class Recorder(
        budgetBytes: Long,
        private val broken: Set<Int> = emptySet(),
    ) {
        val built = mutableListOf<Int>()
        val released = mutableListOf<String>()
        val pictures = SlicePictures(
            budgetBytes = budgetBytes,
            build = { group ->
                built += group
                if (group in broken) null else "group $group"
            },
            sizeOf = { _: String -> 10L },
            release = { released += it },
        )

        fun draw(vararg groups: Int): List<String> {
            val drawn = mutableListOf<String>()
            pictures.forEach(groups.toList()) { drawn += it }
            return drawn
        }
    }

    @Test
    fun slicePictures_buildAGroupThatStaysOnScreenOnce() {
        val recorder = Recorder(budgetBytes = 100L)

        assertEquals(listOf("group 0", "group 1"), recorder.draw(0, 1))
        assertEquals(listOf("group 0", "group 2"), recorder.draw(0, 2))
        assertEquals(listOf("group 0", "group 3"), recorder.draw(0, 3))

        assertEquals(listOf(0, 1, 2, 3), recorder.built)
    }

    @Test
    fun slicePictures_releaseAPictureOnceASliceNoLongerShowsIt() {
        val recorder = Recorder(budgetBytes = 100L)

        recorder.draw(0, 1)
        recorder.draw(0, 2)

        assertEquals(listOf("group 1"), recorder.released)
    }

    @Test
    fun slicePictures_keepOnlyWhatFitsTheBudget() {
        // Room for two pictures of ten bytes.
        val recorder = Recorder(budgetBytes = 20L)

        recorder.draw(0, 1, 2)
        assertEquals(listOf("group 2"), recorder.released)

        recorder.draw(0, 1, 2)
        assertEquals(listOf(0, 1, 2, 2), recorder.built)
    }

    @Test
    fun slicePictures_leaveOutAGroupThatDoesNotBuild() {
        val recorder = Recorder(budgetBytes = 100L, broken = setOf(1))

        assertEquals(listOf("group 0", "group 2"), recorder.draw(0, 1, 2))
        assertEquals(listOf("group 0", "group 2"), recorder.draw(0, 1, 2))
        // Not tried again on every slice.
        assertEquals(listOf(0, 1, 2), recorder.built)
    }

    @Test
    fun slicePictures_releaseAllFreesWhatIsKept() {
        val recorder = Recorder(budgetBytes = 100L)

        recorder.draw(0, 1)
        recorder.pictures.releaseAll()

        assertEquals(listOf("group 0", "group 1"), recorder.released)
    }
}
