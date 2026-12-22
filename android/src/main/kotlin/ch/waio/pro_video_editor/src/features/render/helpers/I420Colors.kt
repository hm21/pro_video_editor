package ch.waio.pro_video_editor.src.features.render.helpers

import kotlin.math.roundToInt

/**
 * How packed I420 frames store their colors, to hand them to a shader as RGB
 * and to read its RGB back.
 *
 * Both directions share one set of coefficients, so a frame a shader leaves
 * alone comes out as it went in, give or take rounding, whatever the
 * coefficients are.
 *
 * Free of Android types so the JVM tests can run it.
 */
internal class I420Colors private constructor(
    private val kr: Double,
    private val kb: Double,
    fullRange: Boolean,
) {
    private val kg = 1 - kr - kb
    private val lumaOffset = if (fullRange) 0.0 else 16.0
    private val lumaScale = if (fullRange) 255.0 else 219.0
    private val chromaScale = if (fullRange) 255.0 else 224.0

    /** What a shader subtracts from a sampled (Y, U, V), each 0 to 1. */
    val offset = floatArrayOf(
        (lumaOffset / 255).toFloat(), (CHROMA_ZERO / 255).toFloat(), (CHROMA_ZERO / 255).toFloat(),
    )

    /** The column-major 3×3 matrix that then turns (Y, U, V) into RGB, each 0 to 1. */
    val toRgb: FloatArray = run {
        val y = 255 / lumaScale
        val c = 255 / chromaScale
        val redFromV = 2 * (1 - kr) * c
        val blueFromU = 2 * (1 - kb) * c
        floatArrayOf(
            y.toFloat(), y.toFloat(), y.toFloat(),
            0f, (-kb / kg * blueFromU).toFloat(), blueFromU.toFloat(),
            redFromV.toFloat(), (-kr / kg * redFromV).toFloat(), 0f,
        )
    }

    // Per 8-bit RGB step, scaled so three products add up to a stored value.
    private val yr = (kr * lumaScale / 255).toFloat()
    private val yg = (kg * lumaScale / 255).toFloat()
    private val yb = (kb * lumaScale / 255).toFloat()
    private val ur = (-kr / (2 * (1 - kb)) * chromaScale / 255).toFloat()
    private val ug = (-kg / (2 * (1 - kb)) * chromaScale / 255).toFloat()
    private val ub = (0.5 * chromaScale / 255).toFloat()
    private val vr = ub
    private val vg = (-kg / (2 * (1 - kr)) * chromaScale / 255).toFloat()
    private val vb = (-kb / (2 * (1 - kr)) * chromaScale / 255).toFloat()

    /**
     * Packs [rgba], [width]×[height] pixels as `glReadPixels` returns them
     * (rows from the bottom), as an upright I420 frame into [out].
     *
     * A chroma sample is the average of the 2×2 pixels it covers.
     */
    fun toI420(rgba: ByteArray, width: Int, height: Int, out: ByteArray) {
        val lumaBase = lumaOffset.toFloat()
        ClipTransitionEffects.forEachRow(height) { y ->
            var source = (height - 1 - y) * width * 4
            var target = y * width
            repeat(width) {
                val r = rgba[source].toInt() and 0xFF
                val g = rgba[source + 1].toInt() and 0xFF
                val b = rgba[source + 2].toInt() and 0xFF
                out[target++] = toByte(lumaBase + yr * r + yg * g + yb * b)
                source += 4
            }
        }

        val chromaWidth = width / 2
        val chromaHeight = height / 2
        val uBase = width * height
        val vBase = uBase + chromaWidth * chromaHeight
        val zero = CHROMA_ZERO.toFloat()
        ClipTransitionEffects.forEachRow(chromaHeight) { y ->
            val upper = (height - 1 - 2 * y) * width * 4
            val lower = upper - width * 4
            for (x in 0 until chromaWidth) {
                val left = x * 8
                fun average(channel: Int): Float {
                    val at = left + channel
                    return ((rgba[upper + at].toInt() and 0xFF) +
                            (rgba[upper + at + 4].toInt() and 0xFF) +
                            (rgba[lower + at].toInt() and 0xFF) +
                            (rgba[lower + at + 4].toInt() and 0xFF)) / 4f
                }
                val r = average(0)
                val g = average(1)
                val b = average(2)
                val target = y * chromaWidth + x
                out[uBase + target] = toByte(zero + ur * r + ug * g + ub * b)
                out[vBase + target] = toByte(zero + vr * r + vg * g + vb * b)
            }
        }
    }

    private fun toByte(value: Float): Byte = value.roundToInt().coerceIn(0, 255).toByte()

    companion object {
        private const val CHROMA_ZERO = 128.0

        // The values of MediaFormat.COLOR_STANDARD_* and COLOR_RANGE_FULL.
        private const val STANDARD_BT709 = 1
        private const val STANDARD_BT601_PAL = 2
        private const val STANDARD_BT601_NTSC = 4
        private const val STANDARD_BT2020 = 6
        private const val RANGE_FULL = 1

        /**
         * The colors of a [width]×[height] video tagged with the
         * `MediaFormat` color [standard] and [range], or null where it is not
         * tagged: then BT.601 up to standard definition and BT.709 above, as
         * Android's decoders assume, and video range.
         */
        fun of(standard: Int?, range: Int?, width: Int, height: Int): I420Colors {
            val fullRange = range == RANGE_FULL
            return when (standard) {
                STANDARD_BT709 -> bt709(fullRange)
                STANDARD_BT601_PAL, STANDARD_BT601_NTSC -> bt601(fullRange)
                STANDARD_BT2020 -> I420Colors(0.2627, 0.0593, fullRange)
                else ->
                    if (minOf(width, height) <= 576 && maxOf(width, height) <= 720) bt601(fullRange)
                    else bt709(fullRange)
            }
        }

        private fun bt601(fullRange: Boolean) = I420Colors(0.299, 0.114, fullRange)
        private fun bt709(fullRange: Boolean) = I420Colors(0.2126, 0.0722, fullRange)
    }
}
