package ch.waio.pro_video_editor.src.features.frames

import android.graphics.Bitmap
import java.nio.ByteBuffer

/**
 * Output format that makes [ch.waio.pro_video_editor.src.features.thumbnail.ThumbnailGenerator]
 * deliver raw luma instead of a compressed image. Internal to
 * [FrameStreamExtractor]; not a format callers can request.
 */
internal const val LUMA_FORMAT = "luma"

/**
 * Output format that makes [ch.waio.pro_video_editor.src.features.thumbnail.ThumbnailGenerator]
 * deliver raw RGB, three bytes a pixel, instead of a compressed image.
 * Internal to [FrameStreamExtractor]; not a format callers can request.
 */
internal const val RGB_FORMAT = "rgb"

/**
 * A decoded frame: [width] × [height] row-major pixels of [channels] bytes
 * each in [bytes], one for luma and three (red, green, blue) for RGB.
 */
internal class FramePayload(
    val width: Int,
    val height: Int,
    val channels: Int,
    val bytes: ByteArray,
)

/**
 * Converts [bitmap] to row-major 8-bit luma (BT.601 weights), prefixed with
 * its width and height as two big-endian ints. The size travels with the
 * bytes because the extraction strategies scale with slightly different
 * rounding.
 */
internal fun lumaWithHeader(bitmap: Bitmap): ByteArray {
    val (width, height, pixels) = argbPixels(bitmap)
    val out = ByteArray(HEADER_BYTES + pixels.size)
    ByteBuffer.wrap(out).putInt(width).putInt(height)
    for (i in pixels.indices) {
        val p = pixels[i]
        val r = (p shr 16) and 0xFF
        val g = (p shr 8) and 0xFF
        val b = p and 0xFF
        out[HEADER_BYTES + i] = ((r * 77 + g * 150 + b * 29) shr 8).toByte()
    }
    return out
}

/**
 * Converts [bitmap] to row-major 8-bit RGB, three bytes a pixel, prefixed
 * with its width and height like [lumaWithHeader].
 */
internal fun rgbWithHeader(bitmap: Bitmap): ByteArray {
    val (width, height, pixels) = argbPixels(bitmap)
    val out = ByteArray(HEADER_BYTES + pixels.size * RGB_CHANNELS)
    ByteBuffer.wrap(out).putInt(width).putInt(height)
    packRgb(pixels, out, HEADER_BYTES)
    return out
}

/**
 * Writes the red, green and blue bytes of the ARGB [pixels] into [out] from
 * [offset] on, three bytes a pixel; the alpha is dropped.
 */
internal fun packRgb(pixels: IntArray, out: ByteArray, offset: Int) {
    var o = offset
    for (p in pixels) {
        out[o] = (p shr 16).toByte()
        out[o + 1] = (p shr 8).toByte()
        out[o + 2] = p.toByte()
        o += RGB_CHANNELS
    }
}

private fun argbPixels(bitmap: Bitmap): Triple<Int, Int, IntArray> {
    val width = bitmap.width
    val height = bitmap.height
    val pixels = IntArray(width * height)
    bitmap.getPixels(pixels, 0, width, 0, 0, width, height)
    return Triple(width, height, pixels)
}

/**
 * This frame resampled bilinearly to [newWidth] × [newHeight], each channel
 * on its own; the frame itself when it already has that size.
 */
internal fun FramePayload.resized(newWidth: Int, newHeight: Int): FramePayload {
    if (newWidth == width && newHeight == height) return this
    val out = ByteArray(newWidth * newHeight * channels)
    val scaleX = width.toFloat() / newWidth
    val scaleY = height.toFloat() / newHeight
    for (y in 0 until newHeight) {
        val fy = ((y + 0.5f) * scaleY - 0.5f).coerceIn(0f, (height - 1).toFloat())
        val y0 = fy.toInt()
        val y1 = minOf(y0 + 1, height - 1)
        val wy = fy - y0
        for (x in 0 until newWidth) {
            val fx = ((x + 0.5f) * scaleX - 0.5f).coerceIn(0f, (width - 1).toFloat())
            val x0 = fx.toInt()
            val x1 = minOf(x0 + 1, width - 1)
            val wx = fx - x0
            for (c in 0 until channels) {
                val top = bytes.at((y0 * width + x0) * channels + c) * (1 - wx) +
                    bytes.at((y0 * width + x1) * channels + c) * wx
                val bottom = bytes.at((y1 * width + x0) * channels + c) * (1 - wx) +
                    bytes.at((y1 * width + x1) * channels + c) * wx
                out[(y * newWidth + x) * channels + c] =
                    (top * (1 - wy) + bottom * wy + 0.5f).toInt().toByte()
            }
        }
    }
    return FramePayload(newWidth, newHeight, channels, out)
}

private fun ByteArray.at(i: Int): Float = (this[i].toInt() and 0xFF).toFloat()

/**
 * Reads a payload written by [lumaWithHeader] (one channel) or
 * [rgbWithHeader] (three).
 */
internal fun parseFramePayload(bytes: ByteArray, channels: Int): FramePayload {
    require(bytes.size >= HEADER_BYTES) { "Frame payload is truncated" }
    val header = ByteBuffer.wrap(bytes, 0, HEADER_BYTES)
    val width = header.int
    val height = header.int
    require(width > 0 && height > 0 && bytes.size - HEADER_BYTES == width * height * channels) {
        "Frame payload of ${bytes.size} bytes does not hold a ${width}x$height frame " +
            "of $channels channels"
    }
    return FramePayload(width, height, channels, bytes.copyOfRange(HEADER_BYTES, bytes.size))
}

/** The bytes a pixel takes in [RGB_FORMAT]. */
internal const val RGB_CHANNELS = 3

private const val HEADER_BYTES = 8
