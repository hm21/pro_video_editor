package ch.waio.pro_video_editor.src.features.render.helpers

import kotlin.math.PI
import kotlin.math.log10
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.tan

/**
 * Measures the integrated loudness of a programme in LUFS, as ITU-R BS.1770-4
 * defines it: K-weighted, in 400 ms blocks that overlap by 75 %, gated at
 * -70 LUFS and then 10 LU below the level of the blocks that passed.
 *
 * Feed it interleaved samples in order with [add], then read
 * [integratedLoudness]. The iOS and macOS export measure with the same
 * algorithm.
 *
 * A one-channel programme counts as the same sound on two channels (dual
 * mono): that is what a viewer hears from it on a phone or a pair of
 * speakers, and it makes a mono render read the same as its stereo twin.
 * BS.1770 alone weights a lone channel once, which reads 3 dB lower.
 *
 * @param sampleRate Frames per second of the samples.
 * @param channelCount Channels per frame of the samples.
 */
class LoudnessMeter(sampleRate: Int, private val channelCount: Int) {

    private val weights = channelWeights(channelCount)
    private val filters = Array(channelCount.coerceAtLeast(1)) { KWeighting(sampleRate) }

    /** Frames in one 100 ms step; a block is [STEPS_PER_BLOCK] of them. */
    private val stepFrames = (sampleRate / 10.0).roundToInt().coerceAtLeast(1)

    /** The weighted energy of the step in progress and its frame count. */
    private var stepEnergy = 0.0
    private var stepFill = 0

    /** The energies of the last [STEPS_PER_BLOCK] whole steps, oldest first. */
    private val recentSteps = ArrayDeque<Double>(STEPS_PER_BLOCK)

    /** The mean square, channels weighted, of every whole block so far. */
    private var blocks = DoubleArray(64)
    private var blockCount = 0

    /**
     * Adds the first [sampleCount] interleaved [samples], at full scale ±1.
     *
     * A trailing partial frame is ignored.
     */
    fun add(samples: FloatArray, sampleCount: Int = samples.size) {
        val channels = channelCount.coerceAtLeast(1)
        val end = sampleCount.coerceAtMost(samples.size) / channels * channels
        var index = 0
        while (index < end) {
            var energy = 0.0
            for (channel in 0 until channels) {
                val weighted = filters[channel].process(samples[index + channel].toDouble())
                energy += weights[channel] * weighted * weighted
            }
            addFrame(energy)
            index += channels
        }
    }

    /**
     * Adds interleaved 16-bit signed little-endian samples, the PCM the
     * decoders hand on (see `PcmRangeDecoder`).
     */
    fun addPcm16(pcm: ByteArray) {
        val count = pcm.size / 2
        if (pcm16Samples.size < count) pcm16Samples = FloatArray(count)
        val samples = pcm16Samples
        for (i in 0 until count) {
            val low = pcm[2 * i].toInt() and 0xFF
            val high = pcm[2 * i + 1].toInt()
            samples[i] = ((high shl 8) or low).toShort() / 32768f
        }
        add(samples, count)
    }

    /** The samples [addPcm16] converts into, kept so a buffer allocates nothing. */
    private var pcm16Samples = FloatArray(0)

    /**
     * The integrated loudness of everything added so far, in LUFS, or
     * [Double.NEGATIVE_INFINITY] when nothing passed the gates: silence, or
     * less than one 400 ms block.
     */
    fun integratedLoudness(): Double {
        val absolute = gatedMean { loudnessOf(it) > ABSOLUTE_GATE_LUFS }
            ?: return Double.NEGATIVE_INFINITY
        val relativeGate = loudnessOf(absolute) + RELATIVE_GATE_LU
        val gated = gatedMean {
            val loudness = loudnessOf(it)
            loudness > ABSOLUTE_GATE_LUFS && loudness > relativeGate
        } ?: return Double.NEGATIVE_INFINITY
        return loudnessOf(gated)
    }

    private fun addFrame(energy: Double) {
        stepEnergy += energy
        stepFill++
        if (stepFill < stepFrames) return

        if (recentSteps.size == STEPS_PER_BLOCK) recentSteps.removeFirst()
        recentSteps.addLast(stepEnergy)
        stepEnergy = 0.0
        stepFill = 0
        if (recentSteps.size == STEPS_PER_BLOCK) {
            addBlock(recentSteps.sum() / (STEPS_PER_BLOCK * stepFrames))
        }
    }

    private fun addBlock(meanSquare: Double) {
        if (blockCount == blocks.size) blocks = blocks.copyOf(blocks.size * 2)
        blocks[blockCount++] = meanSquare
    }

    /** The mean of the blocks that pass [gate], or null when none does. */
    private inline fun gatedMean(gate: (Double) -> Boolean): Double? {
        var sum = 0.0
        var count = 0
        for (i in 0 until blockCount) {
            if (gate(blocks[i])) {
                sum += blocks[i]
                count++
            }
        }
        return if (count == 0) null else sum / count
    }

    /** One channel's two-stage K-weighting filter, in direct form II transposed. */
    private class KWeighting(sampleRate: Int) {
        private val shelf: DoubleArray
        private val highPass: DoubleArray
        private var s1 = 0.0
        private var s2 = 0.0
        private var h1 = 0.0
        private var h2 = 0.0

        init {
            val rate = sampleRate.coerceAtLeast(1).toDouble()

            // The high shelf of stage 1, as BS.1770 gives it for 48 kHz,
            // derived for any rate by the bilinear transform.
            var k = tan(PI * SHELF_HZ / rate)
            val vh = 10.0.pow(SHELF_GAIN_DB / 20)
            val vb = vh.pow(SHELF_VB_EXPONENT)
            var a0 = 1 + k / SHELF_Q + k * k
            shelf = doubleArrayOf(
                (vh + vb * k / SHELF_Q + k * k) / a0,
                2 * (k * k - vh) / a0,
                (vh - vb * k / SHELF_Q + k * k) / a0,
                2 * (k * k - 1) / a0,
                (1 - k / SHELF_Q + k * k) / a0,
            )

            // The high pass of stage 2 (RLB weighting).
            k = tan(PI * HIGH_PASS_HZ / rate)
            a0 = 1 + k / HIGH_PASS_Q + k * k
            highPass = doubleArrayOf(
                1.0,
                -2.0,
                1.0,
                2 * (k * k - 1) / a0,
                (1 - k / HIGH_PASS_Q + k * k) / a0,
            )
        }

        fun process(input: Double): Double {
            val shelved = shelf[0] * input + s1
            s1 = shelf[1] * input - shelf[3] * shelved + s2
            s2 = shelf[2] * input - shelf[4] * shelved
            val output = highPass[0] * shelved + h1
            h1 = highPass[1] * shelved - highPass[3] * output + h2
            h2 = highPass[2] * shelved - highPass[4] * output
            return output
        }
    }

    companion object {
        /** Blocks quieter than this never count. */
        const val ABSOLUTE_GATE_LUFS = -70.0

        /** Blocks this far under the level of the louder blocks do not count. */
        const val RELATIVE_GATE_LU = -10.0

        private const val STEPS_PER_BLOCK = 4

        private const val SHELF_HZ = 1681.974450955533
        private const val SHELF_GAIN_DB = 3.999843853973347
        private const val SHELF_Q = 0.7071752369554196
        private const val SHELF_VB_EXPONENT = 0.4996667741545416
        private const val HIGH_PASS_HZ = 38.13547087602444
        private const val HIGH_PASS_Q = 0.5003270373238773

        /** The loudness, in LUFS, of a weighted mean square. */
        fun loudnessOf(meanSquare: Double): Double =
            if (meanSquare <= 0) Double.NEGATIVE_INFINITY else -0.691 + 10 * log10(meanSquare)

        /**
         * The BS.1770 weight of each channel: 1 for the front channels, 1.41
         * for the surrounds and 0 for the LFE of a 5.1 layout in Android's
         * order (L R C LFE Ls Rs), and 2 for a lone channel; see the class.
         */
        private fun channelWeights(channelCount: Int): DoubleArray = when (channelCount) {
            1 -> doubleArrayOf(2.0)
            6 -> doubleArrayOf(1.0, 1.0, 1.0, 0.0, 1.41, 1.41)
            else -> DoubleArray(channelCount.coerceAtLeast(1)) { 1.0 }
        }
    }
}
