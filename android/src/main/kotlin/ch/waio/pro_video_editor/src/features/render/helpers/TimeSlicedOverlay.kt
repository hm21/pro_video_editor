package ch.waio.pro_video_editor.src.features.render.helpers

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.Paint
import androidx.media3.common.OverlaySettings
import androidx.media3.common.VideoFrameProcessingException
import androidx.media3.common.util.UnstableApi
import androidx.media3.effect.BitmapOverlay
import java.nio.ByteBuffer

/** A picture to draw on a canvas laid out in frame pixels, where [matrix] puts it. */
internal class PlacedPicture(val bitmap: Bitmap, val matrix: Matrix)

/**
 * One overlay for a run of static layers shown over different time ranges: it
 * draws the layers of the slice on screen (see [layerSlices]) into one image of
 * the frame, [rasterWidth] x [rasterHeight], when that slice comes on screen.
 *
 * Shown as an overlay each, or one per time range, every range cost Media3 an
 * effect with up to two textures of the whole frame for the whole render. A
 * drawing animated frame by frame has a range per video frame: 180 frames
 * took the render from one second to eleven, and over 5 GB. Drawn here, a run
 * holds two images of the frame, a buffer of one, and the pictures [pictures]
 * keeps, however many ranges it has, and costs one effect.
 *
 * A slice is drawn into [composite], premultiplied as a canvas draws, and
 * handed to Media3 as [target], the same pixels with straight alpha. When a
 * slice only adds groups on top of the one before (see [sliceDrawing]), they
 * are drawn onto [composite] as it is, so layers that build up one after
 * another cost one decode each. Media3 uploads [target] again whenever its
 * pixels change, as they do when the slice changes.
 *
 * The images are made on the first frame and freed by [release].
 *
 * @param slices the run's slices, in time order
 * @param pictures the pictures of the run's groups, built on demand
 * @param videoWidth width of the frame the pictures are laid out in
 * @param videoHeight height of the frame the pictures are laid out in
 * @param settings where the image goes on the frame
 */
@UnstableApi
internal class TimeSlicedOverlay(
    private val slices: List<LayerSlice>,
    private val pictures: SlicePictures<PlacedPicture>,
    private val rasterWidth: Int,
    private val rasterHeight: Int,
    private val videoWidth: Int,
    private val videoHeight: Int,
    private val settings: OverlaySettings,
) : BitmapOverlay() {
    private val paint = Paint(Paint.FILTER_BITMAP_FLAG or Paint.ANTI_ALIAS_FLAG)

    private var target: Bitmap? = null
    private var composite: Bitmap? = null
    private var canvas: Canvas? = null

    /** Reused to turn [composite] into [target]; see [unpremultiplyInPlace]. */
    private var pixels: ByteBuffer? = null

    /** The slice [composite] holds, `-1` for none or one only partly drawn. */
    private var drawnSlice = -1

    /** The slice [target] shows, `-1` for none, [NOT_SHOWN] before the first. */
    private var shownSlice = NOT_SHOWN

    override fun getBitmap(presentationTimeUs: Long): Bitmap {
        val index = sliceAt(slices, presentationTimeUs)
        try {
            val target = target ?: newImage().also { target = it }
            if (index == shownSlice) return target
            shownSlice = index
            if (index < 0) {
                target.eraseColor(Color.TRANSPARENT)
            } else {
                drawSlice(index)
                copyUnpremultiplied(composite!!, target)
            }
            return target
        } catch (e: OutOfMemoryError) {
            // Drawn mid-render, on the frame processing thread, where an Error
            // would take the process down.
            shownSlice = NOT_SHOWN
            throw VideoFrameProcessingException("Overlay slice $index did not fit in memory", e)
        }
    }

    override fun getOverlaySettings(presentationTimeUs: Long): OverlaySettings = settings

    override fun release() {
        try {
            super.release()
        } finally {
            pictures.releaseAll()
            target?.recycle()
            composite?.recycle()
            target = null
            composite = null
            canvas = null
            pixels = null
            drawnSlice = -1
            shownSlice = NOT_SHOWN
        }
    }

    /** Draws slice [index] into [composite]. */
    private fun drawSlice(index: Int) {
        val composite = composite ?: newImage().also { image ->
            composite = image
            canvas = Canvas(image).apply {
                scale(rasterWidth.toFloat() / videoWidth, rasterHeight.toFloat() / videoHeight)
            }
        }
        val canvas = canvas!!
        val drawing = sliceDrawing(slices.getOrNull(drawnSlice)?.groups, slices[index].groups)
        // Set once the slice is drawn in full.
        drawnSlice = -1
        if (drawing.clear) composite.eraseColor(Color.TRANSPARENT)
        val next = slices.getOrNull(index + 1)?.groups.orEmpty()
        pictures.forEach(drawing.groups, keep = next) { picture ->
            canvas.drawBitmap(picture.bitmap, picture.matrix, paint)
        }
        drawnSlice = index
    }

    /**
     * Copies [from] into [to] with straight alpha, which Media3's overlay shader
     * multiplies by alpha again; a canvas draws premultiplied.
     */
    private fun copyUnpremultiplied(from: Bitmap, to: Bitmap) {
        val buffer = pixels ?: ByteBuffer.allocateDirect(from.byteCount).also { pixels = it }
        buffer.clear()
        from.copyPixelsToBuffer(buffer)
        unpremultiplyInPlace(buffer, from.byteCount)
        buffer.rewind()
        to.copyPixelsFromBuffer(buffer)
    }

    private fun newImage(): Bitmap =
        Bitmap.createBitmap(rasterWidth, rasterHeight, Bitmap.Config.ARGB_8888)

    private companion object {
        const val NOT_SHOWN = -2
    }
}
