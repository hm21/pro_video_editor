package ch.waio.pro_video_editor.src.features.render.helpers

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * Pins how a run of static layers over different time ranges is cut into
 * slices, how each slice is drawn, and which pictures are kept between them.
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
        // As OverlayBatch skips them: one microsecond cannot be wrapped, and a
        // start before -1 is not a time.
        assertNull(shownTimeRange(1_000L, 1_001L))
        assertNull(shownTimeRange(-5L, 1_000L))
    }

    @Test
    fun sameRangeGroups_groupNeighboursThatShowAlike() {
        val a = 0L until 1_000L
        val b = 1_000L until 2_000L

        assertEquals(
            listOf(listOf(0, 1), listOf(2), listOf(3, 4)),
            sameRangeGroups(listOf(a, a, b, a, a)),
        )
    }

    @Test
    fun sameRangeGroups_leaveOutRangesThatShowNoFrame() {
        val a = 0L until 1_000L
        val b = 1_000L until 2_000L

        assertEquals(listOf(listOf(1), listOf(3)), sameRangeGroups(listOf(null, a, null, b)))
        assertTrue(sameRangeGroups(listOf(null, null)).isEmpty())
    }

    @Test
    fun sameRangeGroups_doNotSplitAroundARangeThatShowsNoFrame() {
        val a = 0L until 1_000L

        assertEquals(listOf(listOf(0, 2)), sameRangeGroups(listOf(a, null, a)))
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
        val slices = layerSlices(frameRanges(180))

        assertEquals(180, slices.size)
        for (i in 0 until 180) {
            assertEquals(i, sliceAt(slices, frameStart(i)))
            assertEquals(i, sliceAt(slices, frameStart(i + 1) - 1))
        }
    }

    @Test
    fun staticRunPlan_skipsARunThatNeverShows() {
        assertEquals(StaticRunPlan.NeverShown, staticRunPlan(listOf(null, null)))
    }

    @Test
    fun staticRunPlan_drawsTheOnlyLayerShownOnItsOwn() {
        assertEquals(
            StaticRunPlan.OneLayer(1),
            staticRunPlan(listOf(null, 0L until 1_000L, null)),
        )
    }

    @Test
    fun staticRunPlan_drawsLayersOverOneRangeIntoOneImage() {
        val a = 0L until 1_000L

        assertEquals(StaticRunPlan.OneImage(listOf(0, 2)), staticRunPlan(listOf(a, null, a)))
    }

    @Test
    fun staticRunPlan_slicesLayersOverDifferentRanges() {
        val plan = assertIs<StaticRunPlan.Sliced>(
            staticRunPlan(listOf(500L until 1_000L, 500L until 1_000L, 1_000L until 2_000L))
        )

        assertEquals(listOf(listOf(0, 1), listOf(2)), plan.groups)
        assertEquals(
            listOf(LayerSlice(500L, 1_000L, listOf(0)), LayerSlice(1_000L, 2_000L, listOf(1))),
            plan.slices,
        )
        assertEquals(500L, plan.startUs)
        assertEquals(2_000L, plan.endUs)
    }

    @Test
    fun staticRunPlan_showsARunFromTheStartToTheEndWithoutBounds() {
        // -1 needs no timestamp wrapper, which holds a texture of its own.
        val plan = assertIs<StaticRunPlan.Sliced>(
            staticRunPlan(listOf(0L until 1_000L, 500L until Long.MAX_VALUE))
        )

        assertEquals(-1L, plan.startUs)
        assertEquals(-1L, plan.endUs)
    }

    @Test
    fun sliceDrawing_drawsEverythingOnAClearedImageAtFirst() {
        assertEquals(SliceDrawing(clear = true, groups = listOf(0, 1)), sliceDrawing(null, listOf(0, 1)))
    }

    @Test
    fun sliceDrawing_drawsOnlyWhatIsAddedOnTop() {
        assertEquals(
            SliceDrawing(clear = false, groups = listOf(2)),
            sliceDrawing(listOf(0, 1), listOf(0, 1, 2)),
        )
    }

    @Test
    fun sliceDrawing_drawsAgainWhenAGroupBelowChanges() {
        // The background stays, the frame drawing above it changes.
        assertEquals(
            SliceDrawing(clear = true, groups = listOf(0, 2)),
            sliceDrawing(listOf(0, 1), listOf(0, 2)),
        )
        // A group below another ends.
        assertEquals(
            SliceDrawing(clear = true, groups = listOf(1)),
            sliceDrawing(listOf(0, 1), listOf(1)),
        )
    }

    /**
     * Pictures named by group, recording what was built, fitted and released,
     * in order. A group in [fitted] fits into a copy of that size, named
     * [FITTED] + the group.
     */
    private class Recorder(
        budgetBytes: Long,
        private val broken: Set<Int> = emptySet(),
        private val sizes: Map<Int, Long> = emptyMap(),
        private val fitted: Map<Int, Long> = emptyMap(),
    ) {
        val events = mutableListOf<String>()
        val built get() = events.filter { it.startsWith("build") }.map { it.substringAfter(' ').toInt() }
        val released get() = events.filter { it.startsWith("release") }.map { it.substringAfter(' ').toInt() }
        val pictures = SlicePictures(
            budgetBytes = budgetBytes,
            build = { group ->
                events += "build $group"
                if (group in broken) null else group
            },
            sizeOf = { picture: Int ->
                if (picture >= FITTED) fitted.getValue(picture - FITTED) else sizes[picture] ?: 10L
            },
            release = { events += "release $it" },
            fit = { picture ->
                events += "fit $picture"
                if (picture in fitted) FITTED + picture else picture
            },
        )

        fun draw(groups: List<Int>, keep: List<Int>): List<Int> {
            val drawn = mutableListOf<Int>()
            pictures.forEach(groups, keep) { drawn += it }
            return drawn
        }

        /** Draws [slices] in order, as [TimeSlicedOverlay] does. */
        fun play(slices: List<LayerSlice>) {
            var drawn: List<Int>? = null
            for ((index, slice) in slices.withIndex()) {
                val drawing = sliceDrawing(drawn, slice.groups)
                draw(drawing.groups, slices.getOrNull(index + 1)?.groups.orEmpty())
                drawn = slice.groups
            }
        }
    }

    @Test
    fun slicePictures_buildAGroupThatStaysOnScreenOnce() {
        val recorder = Recorder(budgetBytes = 100L)

        assertEquals(listOf(0, 1), recorder.draw(listOf(0, 1), keep = listOf(0, 2)))
        assertEquals(listOf(0, 2), recorder.draw(listOf(0, 2), keep = listOf(0, 3)))
        assertEquals(listOf(0, 3), recorder.draw(listOf(0, 3), keep = emptyList()))

        assertEquals(listOf(0, 1, 2, 3), recorder.built)
    }

    @Test
    fun slicePictures_keepNoPictureTheNextSliceDoesNotShow() {
        val recorder = Recorder(budgetBytes = 100L)

        recorder.draw(listOf(0, 1), keep = listOf(0, 2))

        // Released as soon as it is drawn, not held for a slice.
        assertEquals(listOf(1), recorder.released)
    }

    @Test
    fun slicePictures_releaseWhatIsNoLongerShownBeforeBuilding() {
        val recorder = Recorder(budgetBytes = 100L)

        recorder.draw(listOf(0, 1), keep = listOf(0, 1))
        recorder.events.clear()
        recorder.draw(listOf(2), keep = emptyList())

        assertEquals(listOf("release 0", "release 1", "build 2", "release 2"), recorder.events)
    }

    @Test
    fun slicePictures_keepOnlyWhatFitsTheBudget() {
        // Room for two pictures of ten bytes.
        val recorder = Recorder(budgetBytes = 20L)

        recorder.draw(listOf(0, 1, 2), keep = listOf(0, 1, 2))
        assertEquals(listOf(2), recorder.released)

        recorder.draw(listOf(0, 1, 2), keep = listOf(0, 1, 2))
        assertEquals(listOf(0, 1, 2, 2), recorder.built)
    }

    @Test
    fun slicePictures_leaveOutAGroupThatDoesNotBuild() {
        val recorder = Recorder(budgetBytes = 100L, broken = setOf(1))

        assertEquals(listOf(0, 2), recorder.draw(listOf(0, 1, 2), keep = listOf(0, 1, 2)))
        assertEquals(listOf(0, 2), recorder.draw(listOf(0, 1, 2), keep = listOf(0, 1, 2)))
        // Not tried again on every slice.
        assertEquals(listOf(0, 1, 2), recorder.built)
    }

    @Test
    fun slicePictures_fitOnlyWhatIsKept() {
        val recorder = Recorder(budgetBytes = 100L, fitted = mapOf(0 to 5L, 1 to 5L))

        // Each drawn as built; only the one kept is fitted, and its copy kept.
        assertEquals(listOf(0, 1), recorder.draw(listOf(0, 1), keep = listOf(0)))
        assertEquals(
            listOf("build 0", "fit 0", "release 0", "build 1", "release 1"),
            recorder.events,
        )

        recorder.events.clear()
        assertEquals(listOf(FITTED), recorder.draw(listOf(0), keep = emptyList()))
        assertEquals(listOf("release $FITTED"), recorder.events)
    }

    @Test
    fun slicePictures_keepAPictureOnceItFitsTheBudget() {
        // Built at four times the budget, fitted to half of it.
        val recorder = Recorder(
            budgetBytes = 20L, sizes = mapOf(0 to 80L), fitted = mapOf(0 to 10L)
        )

        recorder.draw(listOf(0), keep = listOf(0))
        recorder.draw(listOf(0), keep = listOf(0))

        assertEquals(listOf(0), recorder.built)
    }

    @Test
    fun slicePictures_releaseAllFreesWhatIsKept() {
        val recorder = Recorder(budgetBytes = 100L)

        recorder.draw(listOf(0, 1), keep = listOf(0, 1))
        recorder.pictures.releaseAll()

        assertEquals(listOf(0, 1), recorder.released)
    }

    @Test
    fun drawingSlices_buildsEachLayerThatBuildsUpOnce() {
        // A write-on: layer i shows from frame i to the end, each as large as
        // the frame, so the budget holds only four of them.
        val ranges = List(180) { frameStart(it) until Long.MAX_VALUE }
        val recorder = Recorder(budgetBytes = 40L)

        recorder.play(layerSlices(ranges))

        assertEquals((0 until 180).toList(), recorder.built)
    }

    @Test
    fun drawingSlices_buildsWhatStaysBehindAndAboveAnAnimationOnce() {
        // Bottom to top: a background, 180 one-frame drawings and a sticker
        // twice the frame's size, all for the whole clip. The budget is four
        // frames.
        val ranges = listOf(0L until frameStart(180)) + frameRanges(180) +
                listOf(0L until frameStart(180))
        val sticker = 181
        val recorder = Recorder(budgetBytes = 40L, sizes = mapOf(sticker to 20L))

        recorder.play(layerSlices(ranges))

        assertEquals(1, recorder.built.count { it == 0 })
        assertEquals(1, recorder.built.count { it == sticker })
        assertEquals(182, recorder.built.size)
        // A drawing shown for one frame is drawn once and never fitted.
        assertEquals(
            listOf("fit 0", "fit $sticker"),
            recorder.events.filter { it.startsWith("fit") },
        )
    }

    private fun frameStart(i: Int) = i * 1_000_000L / 30

    private fun frameRanges(count: Int) = List(count) { frameStart(it) until frameStart(it + 1) }

    private companion object {
        /** Added to a group to name its fitted copy; see [Recorder]. */
        const val FITTED = 1000
    }
}
