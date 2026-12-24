package ch.waio.pro_video_editor.src.features.render.helpers

import ch.waio.pro_video_editor.src.features.render.models.LayerAudioVisualizerConfig.Style
import kotlin.math.PI
import kotlin.math.hypot
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * The numbers here are those of the Dart `audio_visualizer_shapes_test.dart`,
 * so the export draws what the editor previews. Change them together.
 */
internal class AudioVisualizerShapesTest {

    private fun assertBars(expected: List<AudioVisualizerBar>, actual: List<AudioVisualizerBar>) {
        assertEquals(expected.size, actual.size)
        for ((e, a) in expected.zip(actual)) {
            assertEquals(e.left, a.left, 1e-9)
            assertEquals(e.top, a.top, 1e-9)
            assertEquals(e.right, a.right, 1e-9)
            assertEquals(e.bottom, a.bottom, 1e-9)
            assertEquals(e.radius, a.radius, 1e-9)
            assertEquals(e.pivotX, a.pivotX, 1e-9)
            assertEquals(e.pivotY, a.pivotY, 1e-9)
            assertEquals(e.rotation, a.rotation, 1e-9)
        }
    }

    @Test
    fun barsStandOnTheBottomASilentOneAsADot() {
        val shapes = audioVisualizerShapes(
            Style.BARS, 100.0, 50.0, floatArrayOf(0f, 0.5f, 1f, 0.2f)
        )

        assertNull(shapes.outline)
        assertBars(
            listOf(
                AudioVisualizerBar(3.75, 32.5, 21.25, 50.0, 8.75),
                AudioVisualizerBar(28.75, 25.0, 46.25, 50.0, 8.75),
                AudioVisualizerBar(53.75, 0.0, 71.25, 50.0, 8.75),
                AudioVisualizerBar(78.75, 32.5, 96.25, 50.0, 8.75),
            ),
            shapes.bars,
        )
    }

    @Test
    fun mirroredBarsGrowFromTheMiddle() {
        val shapes = audioVisualizerShapes(
            Style.MIRRORED_BARS, 100.0, 50.0, floatArrayOf(0f, 0.5f, 1f, 0.2f)
        )

        assertBars(
            listOf(
                AudioVisualizerBar(3.75, 16.25, 21.25, 33.75, 8.75),
                AudioVisualizerBar(28.75, 12.5, 46.25, 37.5, 8.75),
                AudioVisualizerBar(53.75, 0.0, 71.25, 50.0, 8.75),
                AudioVisualizerBar(78.75, 16.25, 96.25, 33.75, 8.75),
            ),
            shapes.bars,
        )
    }

    @Test
    fun aCircleMirrorsTheBandsDownBothSidesOfItsRing() {
        val shapes = audioVisualizerShapes(Style.CIRCLE, 200.0, 100.0, floatArrayOf(1f, 0f))

        fun bar(top: Double, rotation: Double) =
            AudioVisualizerBar(-6.25, top, 6.25, -25.0, 6.25, 100.0, 50.0, rotation)
        assertBars(
            listOf(
                bar(-50.0, PI / 4),
                bar(-37.5, 3 * PI / 4),
                bar(-37.5, 5 * PI / 4),
                bar(-50.0, 7 * PI / 4),
            ),
            shapes.bars,
        )
    }

    @Test
    fun aBarFillsTheShareOfItsSlotItIsGiven() {
        val shapes = audioVisualizerShapes(Style.BARS, 100.0, 50.0, floatArrayOf(1f, 0f), 0.5)

        assertBars(
            listOf(
                AudioVisualizerBar(12.5, 0.0, 37.5, 50.0, 12.5),
                AudioVisualizerBar(62.5, 25.0, 87.5, 50.0, 12.5),
            ),
            shapes.bars,
        )
    }

    @Test
    fun aRingOfBarsFillsTheShareOfTheRingItIsGiven() {
        val shapes = audioVisualizerShapes(Style.CIRCLE, 200.0, 100.0, floatArrayOf(1f, 0f), 0.2)
        // 2 pi 25 / 4 * 0.2 wide, leaving 25 - that for the loudest bar.
        val w = 7.853981633974483

        fun bar(top: Double, rotation: Double) =
            AudioVisualizerBar(-w / 2, top, w / 2, -25.0, w / 2, 100.0, 50.0, rotation)
        assertBars(
            listOf(
                bar(-50.0, PI / 4),
                bar(-(25 + w), 3 * PI / 4),
                bar(-(25 + w), 5 * PI / 4),
                bar(-50.0, 7 * PI / 4),
            ),
            shapes.bars,
        )
    }

    @Test
    fun aWaveTapersAtTheEdgesAndStaysInsideTheBox() {
        val shapes = audioVisualizerShapes(Style.WAVE, 40.0, 20.0, floatArrayOf(0.5f, 1f))
        val expected = doubleArrayOf(
            0.0, 10.0,
            1.6666666667, 9.1666666667, 5.0, 6.6666666667, 10.0, 5.0,
            15.0, 3.3333333333, 25.0, 0.0, 30.0, 0.0,
            35.0, 0.8333333333, 38.3333333333, 8.3333333333, 40.0, 10.0,
            38.3333333333, 11.6666666667, 35.0, 19.1666666667, 30.0, 20.0,
            25.0, 20.0, 15.0, 16.6666666667, 10.0, 15.0,
            5.0, 13.3333333333, 1.6666666667, 10.8333333333, 0.0, 10.0,
        )

        assertTrue(shapes.bars.isEmpty())
        val wave = shapes.outline!!
        assertEquals(expected.size, wave.size)
        for (i in expected.indices) assertEquals(expected[i], wave[i], 1e-9, "value $i")
    }

    @Test
    fun aSilentWaveKeepsAThinLine() {
        val wave = audioVisualizerShapes(Style.WAVE, 10.0, 100.0, floatArrayOf(0f)).outline!!

        assertEquals(5.0, wave[6], 1e-9)
        assertEquals(48.0, wave[7], 1e-9)
        assertEquals(52.0, wave[19], 1e-9)
    }

    @Test
    fun blocksStackUpFromTheBottomASilentBandAsOneBlock() {
        val shapes = audioVisualizerShapes(Style.BLOCKS, 120.0, 60.0, floatArrayOf(0f, 0.5f, 1f))

        assertNull(shapes.outline)
        assertEquals(1 + 6 + 12, shapes.bars.size)
        assertBars(
            listOf(
                AudioVisualizerBar(6.0, 55.75, 34.0, 59.25, 0.7),
                AudioVisualizerBar(46.0, 55.75, 74.0, 59.25, 0.7),
                AudioVisualizerBar(46.0, 30.75, 74.0, 34.25, 0.7),
                AudioVisualizerBar(86.0, 0.75, 114.0, 4.25, 0.7),
            ),
            listOf(0, 1, 6, 18).map { shapes.bars[it] },
        )
    }

    @Test
    fun aStackIsAsHighAsItsLevelToTheNearestBlock() {
        val shapes = audioVisualizerShapes(
            Style.BLOCKS, 80.0, 60.0,
            // 0.48, 0.6, 1.5, 2.4, 4.5, 7.5, 11.4 and 11.52 blocks.
            floatArrayOf(0.04f, 0.05f, 0.125f, 0.2f, 0.375f, 0.625f, 0.95f, 0.96f),
        )

        assertEquals(
            listOf(1, 1, 2, 2, 5, 8, 11, 12),
            List(8) { band -> shapes.bars.count { (it.left / 10).toInt() == band } },
        )
    }

    @Test
    fun aBlockFillsTheShareOfItsSlotItIsGiven() {
        val shapes = audioVisualizerShapes(Style.BLOCKS, 120.0, 60.0, floatArrayOf(0f), 0.5)

        assertBars(listOf(AudioVisualizerBar(30.0, 55.75, 90.0, 59.25, 0.7)), shapes.bars)
    }

    @Test
    fun aBlobBulgesWhereABandIsLouderThanTheRest() {
        val shapes = audioVisualizerShapes(Style.BLOB, 200.0, 100.0, floatArrayOf(1f, 0f))
        val expected = doubleArrayOf(
            100.0000000000, 7.6232616094,
            110.0931669597, 7.6232616094, 116.8963460975, 22.7630120489, 124.4662213172, 35.8744205365,
            132.0360965370, 48.9858290240, 141.7459154557, 62.4474302036, 136.6993319758, 71.1883691953,
            131.6527484960, 79.9293081870, 115.1397504395, 78.2511589271, 100.0000000000, 78.2511589271,
            84.8602495605, 78.2511589271, 68.3472515040, 79.9293081870, 63.3006680242, 71.1883691953,
            58.2540845443, 62.4474302036, 67.9639034630, 48.9858290240, 75.5337786828, 35.8744205365,
            83.1036539025, 22.7630120489, 89.9068330403, 7.6232616094, 100.0000000000, 7.6232616094,
        )

        assertTrue(shapes.bars.isEmpty())
        val outline = shapes.outline!!
        assertEquals(expected.size, outline.size)
        for (i in expected.indices) assertEquals(expected[i], outline[i], 1e-9, "value $i")
    }

    @Test
    fun aBlobPutsBandsOfTheLowerHalfNextToTheUpperHalf() {
        // Every band at its own level, more of them than share a full bulge.
        val levels = FloatArray(15) { it / 16f }
        val outline = audioVisualizerShapes(Style.BLOB, 100.0, 100.0, levels).outline!!
        // How far each point lies from the middle: bands 0, 8, 1, 9, 2 and so on.
        val expected = doubleArrayOf(
            29.8128437969, 36.4149960564, 30.6381128293, 37.2402650888,
            31.4633818618, 38.0655341213, 32.2886508942, 38.8908031537,
            33.1139199266, 39.7160721861, 33.9391889591, 40.5413412186,
            34.7644579915, 41.3666102510, 35.5897270239,
        )

        for (i in expected.indices) {
            val distance = hypot(outline[i * 6] - 50, outline[i * 6 + 1] - 50)
            assertEquals(expected[i], distance, 1e-9, "point $i")
        }
    }

    @Test
    fun aLoudBlobStaysInItsBoxBesideASilentBand() {
        // Band 6 is the point right of the top, and tilts the curve through
        // the top up out of the box.
        val levels = FloatArray(12) { if (it == 6) 0f else 1f }
        val outline = audioVisualizerShapes(Style.BLOB, 100.0, 100.0, levels).outline!!

        // The control point left of the top, held to the circle in the box.
        assertEquals(42.9624439405, outline[outline.size - 4], 1e-9)
        assertEquals(0.4977494985, outline[outline.size - 3], 1e-9)
    }

    @Test
    fun aNaNLevelCountsAsSilent() {
        for (style in Style.values()) {
            val silent = audioVisualizerShapes(style, 100.0, 50.0, floatArrayOf(0f, 1f))
            val broken = audioVisualizerShapes(style, 100.0, 50.0, floatArrayOf(Float.NaN, 1f))
            assertBars(silent.bars, broken.bars)
            assertContentEquals(silent.outline, broken.outline, "$style")
        }
    }

    @Test
    fun drawsNothingWithoutBandsOrWithoutABox() {
        for (style in Style.values()) {
            val empty = audioVisualizerShapes(style, 0.0, 10.0, floatArrayOf(1f))
            assertTrue(empty.bars.isEmpty())
            assertNull(empty.outline)
            assertTrue(audioVisualizerShapes(style, 10.0, 10.0, FloatArray(0)).bars.isEmpty())
        }
    }

    @Test
    fun aTurnedRasterGrowsToItsBoundingBox() {
        assertEquals(Pair(40, 20), rotatedBoxSize(40, 20, 0f))
        assertEquals(Pair(40, 20), rotatedBoxSize(40, 20, 360f))
        assertEquals(Pair(20, 40), rotatedBoxSize(40, 20, 90f))
        // 40 cos 45° + 20 sin 45° = 42.4
        assertEquals(Pair(42, 42), rotatedBoxSize(40, 20, 45f))
    }
}
