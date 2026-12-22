package ch.waio.pro_video_editor.src.features.render.helpers

import kotlin.math.abs
import kotlin.math.roundToInt
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/** The colors [CustomClipTransitionComposer] hands a shader and reads back. */
internal class I420ColorsTest {

    private val bt601 = I420Colors.of(standard = 4, range = 2, width = 1920, height = 1080)
    private val bt709 = I420Colors.of(standard = 1, range = 2, width = 1920, height = 1080)

    /** The I420 (Y, U, V) of a flat 2×2 picture of [r], [g], [b]. */
    private fun I420Colors.yuv(r: Int, g: Int, b: Int): List<Int> {
        val rgba = ByteArray(16)
        for (pixel in 0 until 4) {
            rgba[pixel * 4] = r.toByte()
            rgba[pixel * 4 + 1] = g.toByte()
            rgba[pixel * 4 + 2] = b.toByte()
        }
        val out = ByteArray(6).also { toI420(rgba, 2, 2, it) }
        return listOf(out[0], out[4], out[5]).map { it.toInt() and 0xFF }
    }

    /** What the shader makes of a stored [yuv]. */
    private fun I420Colors.rgb(yuv: List<Int>): List<Int> {
        val centered = yuv.mapIndexed { i, value -> value / 255f - offset[i] }
        return (0 until 3).map { row ->
            val value = (0 until 3).sumOf { (toRgb[it * 3 + row] * centered[it]).toDouble() }
            (value.coerceIn(0.0, 1.0) * 255).roundToInt()
        }
    }

    @Test
    fun storesTheReferenceValuesOfBothStandards() {
        assertEquals(listOf(16, 128, 128), bt601.yuv(0, 0, 0))
        assertEquals(listOf(235, 128, 128), bt601.yuv(255, 255, 255))
        assertEquals(listOf(81, 90, 240), bt601.yuv(255, 0, 0))
        assertEquals(listOf(63, 102, 240), bt709.yuv(255, 0, 0))
        assertEquals(listOf(32, 240, 118), bt709.yuv(0, 0, 255))
    }

    @Test
    fun aStoredColorSurvivesTheWayThroughRgb() {
        val fullRange = I420Colors.of(standard = 1, range = 1, width = 1920, height = 1080)
        for ((name, colors) in mapOf("601" to bt601, "709" to bt709, "full" to fullRange)) {
            for (r in 0..255 step 51) for (g in 0..255 step 51) for (b in 0..255 step 51) {
                val stored = colors.yuv(r, g, b)
                val (backR, backG, backB) = colors.rgb(stored)
                colors.yuv(backR, backG, backB).zip(stored).forEach { (again, before) ->
                    assertTrue(abs(again - before) <= 1, "$name $r,$g,$b: $again, was $before")
                }
            }
        }
    }

    @Test
    fun turnsTheRowsOfAGlReadbackUpright() {
        // Bottom row first: black below, white above.
        val rgba = ByteArray(4 * 4 * 4) { if (it < 2 * 4 * 4) 0 else 255.toByte() }
        val out = ByteArray(4 * 4 * 3 / 2).also { bt709.toI420(rgba, 4, 4, it) }

        assertEquals(List(8) { 235 }, out.slice(0 until 8).map { it.toInt() and 0xFF })
        assertEquals(List(8) { 16 }, out.slice(8 until 16).map { it.toInt() and 0xFF })
    }

    @Test
    fun anUntaggedVideoIsBt601UpToStandardDefinition() {
        fun red(width: Int, height: Int) =
            I420Colors.of(standard = null, range = null, width, height).yuv(255, 0, 0)

        assertEquals(bt601.yuv(255, 0, 0), red(640, 480))
        assertEquals(bt601.yuv(255, 0, 0), red(576, 720))
        assertEquals(bt709.yuv(255, 0, 0), red(1280, 720))
        assertEquals(bt709.yuv(255, 0, 0), red(1080, 1920))
    }
}
