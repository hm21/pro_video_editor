package ch.waio.pro_video_editor.src.features.render.helpers

import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.pow
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

/**
 * Pins the meter to the EBU Tech 3341 reference signals for ITU-R BS.1770
 * integrated loudness, at the sample rates exports use, and its dual-mono
 * reading of a one-channel programme.
 */
internal class LoudnessMeterTest {

    @Test
    fun `reads a 1 kHz stereo sine at -23 dBFS as -23 LUFS`() {
        val meter = LoudnessMeter(48_000, 2)
        meter.addSine(48_000, 2, dbfs = -23.0, seconds = 20.0)

        assertNear(-23.0, meter.integratedLoudness())
    }

    @Test
    fun `reads a 1 kHz stereo sine at -33 dBFS as -33 LUFS`() {
        val meter = LoudnessMeter(48_000, 2)
        meter.addSine(48_000, 2, dbfs = -33.0, seconds = 20.0)

        assertNear(-33.0, meter.integratedLoudness())
    }

    @Test
    fun `gates out the quiet parts around a programme`() {
        // EBU Tech 3341 case 4: -72, -36, -23, -36 and -72 dBFS.
        val meter = LoudnessMeter(48_000, 2)
        meter.addSine(48_000, 2, dbfs = -72.0, seconds = 10.0)
        meter.addSine(48_000, 2, dbfs = -36.0, seconds = 10.0)
        meter.addSine(48_000, 2, dbfs = -23.0, seconds = 60.0)
        meter.addSine(48_000, 2, dbfs = -36.0, seconds = 10.0)
        meter.addSine(48_000, 2, dbfs = -72.0, seconds = 10.0)

        assertNear(-23.0, meter.integratedLoudness())
    }

    @Test
    fun `measures the same at 44_1 kHz`() {
        val meter = LoudnessMeter(44_100, 2)
        meter.addSine(44_100, 2, dbfs = -23.0, seconds = 20.0)

        assertNear(-23.0, meter.integratedLoudness())
    }

    @Test
    fun `reads one channel as the same sound on two`() {
        val mono = LoudnessMeter(48_000, 1)
        mono.addSine(48_000, 1, dbfs = -23.0, seconds = 20.0)

        assertNear(-23.0, mono.integratedLoudness())
    }

    @Test
    fun `measures the same however the samples are split into buffers`() {
        val whole = LoudnessMeter(48_000, 2)
        val split = LoudnessMeter(48_000, 2)
        val samples = sine(48_000, 2, dbfs = -18.0, seconds = 3.0)
        whole.add(samples)
        var start = 0
        while (start < samples.size) {
            // 511 frames: no divisor of a step, so steps span buffers.
            val count = minOf(1_022, samples.size - start)
            split.add(samples.copyOfRange(start, start + count))
            start += count
        }

        assertEquals(whole.integratedLoudness(), split.integratedLoudness(), 1e-9)
    }

    @Test
    fun `reads 16-bit PCM as the float samples it encodes`() {
        val samples = sine(48_000, 2, dbfs = -20.0, seconds = 3.0)
        val pcm = ByteArray(samples.size * 2)
        for (i in samples.indices) {
            val value = (samples[i] * 32768).roundToInt().coerceIn(-32768, 32767)
            pcm[2 * i] = value.toByte()
            pcm[2 * i + 1] = (value shr 8).toByte()
        }
        val float = LoudnessMeter(48_000, 2)
        float.add(samples)
        val pcm16 = LoudnessMeter(48_000, 2)
        pcm16.addPcm16(pcm)

        assertEquals(float.integratedLoudness(), pcm16.integratedLoudness(), 0.001)
    }

    @Test
    fun `has no loudness for silence or less than one block`() {
        val silent = LoudnessMeter(48_000, 2)
        silent.add(FloatArray(48_000 * 2 * 5))
        val short = LoudnessMeter(48_000, 2)
        short.addSine(48_000, 2, dbfs = -10.0, seconds = 0.3)

        assertEquals(Double.NEGATIVE_INFINITY, silent.integratedLoudness())
        assertEquals(Double.NEGATIVE_INFINITY, short.integratedLoudness())
    }

    private fun assertNear(expected: Double, actual: Double) {
        assertTrue(abs(expected - actual) <= 0.1, "expected $expected ±0.1 LUFS, got $actual")
    }

    private fun LoudnessMeter.addSine(
        sampleRate: Int,
        channels: Int,
        dbfs: Double,
        seconds: Double,
    ) = add(sine(sampleRate, channels, dbfs, seconds))

    /** A 1 kHz sine whose peak is [dbfs], the same on every channel. */
    private fun sine(sampleRate: Int, channels: Int, dbfs: Double, seconds: Double): FloatArray {
        val amplitude = 10.0.pow(dbfs / 20)
        val frames = (sampleRate * seconds).toInt()
        val samples = FloatArray(frames * channels)
        for (frame in 0 until frames) {
            val value = (amplitude * sin(2 * PI * 1_000 * frame / sampleRate)).toFloat()
            for (channel in 0 until channels) samples[frame * channels + channel] = value
        }
        return samples
    }
}
