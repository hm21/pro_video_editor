package ch.waio.pro_video_editor.src.features.frames

import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertSame

internal class FramePayloadTest {

    @Test
    fun resized_keepsAFrameOfTheRequestedSize() {
        val frame = FramePayload(2, 2, 1, byteArrayOf(0, 50, 100, 200.toByte()))
        assertSame(frame, frame.resized(2, 2))
    }

    @Test
    fun resized_bringsAFramePixelOffToTheStreamsSize() {
        // A 4 x 3 ramp resampled to 4 x 2, as a fallback a pixel taller than
        // the first frame would be.
        val ramp = ByteArray(12) { (it % 4 * 60).toByte() }
        val resized = FramePayload(4, 3, 1, ramp).resized(4, 2)
        assertEquals(4, resized.width)
        assertEquals(2, resized.height)
        val row = byteArrayOf(0, 60, 120, 180.toByte())
        assertContentEquals(row + row, resized.bytes)
    }

    @Test
    fun resized_interpolatesBetweenPixels() {
        val resized = FramePayload(2, 1, 1, byteArrayOf(0, 200.toByte())).resized(4, 1)
        assertContentEquals(
            listOf(0, 50, 150, 200),
            resized.bytes.map { it.toInt() and 0xFF },
        )
    }

    @Test
    fun resized_interpolatesEachColorChannelOnItsOwn() {
        // Pure red next to pure blue.
        val resized = FramePayload(
            2, 1, RGB_CHANNELS,
            byteArrayOf(200.toByte(), 0, 0, 0, 0, 200.toByte()),
        ).resized(4, 1)
        assertEquals(RGB_CHANNELS, resized.channels)
        assertContentEquals(
            listOf(200, 0, 0, 150, 0, 50, 50, 0, 150, 0, 0, 200),
            resized.bytes.map { it.toInt() and 0xFF },
        )
    }

    @Test
    fun packRgb_dropsAlphaAndKeepsTheChannelOrder() {
        val out = ByteArray(1 + 2 * RGB_CHANNELS)
        packRgb(intArrayOf(0x80FF2010.toInt(), 0xFF0000FF.toInt()), out, 1)
        assertContentEquals(
            listOf(0, 0xFF, 0x20, 0x10, 0, 0, 0xFF),
            out.map { it.toInt() and 0xFF },
        )
    }

    @Test
    fun parseFramePayload_readsTheSizeAndThePixels() {
        val bytes = byteArrayOf(0, 0, 0, 2, 0, 0, 0, 1, 1, 2, 3, 4, 5, 6)
        val payload = parseFramePayload(bytes, RGB_CHANNELS)
        assertEquals(2, payload.width)
        assertEquals(1, payload.height)
        assertContentEquals(byteArrayOf(1, 2, 3, 4, 5, 6), payload.bytes)
    }

    @Test
    fun parseFramePayload_rejectsBytesThatDoNotFitTheChannels() {
        // A 2 x 1 luma frame read as RGB.
        val bytes = byteArrayOf(0, 0, 0, 2, 0, 0, 0, 1, 1, 2)
        assertFailsWith<IllegalArgumentException> {
            parseFramePayload(bytes, RGB_CHANNELS)
        }
    }
}
