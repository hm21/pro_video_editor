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
 * draws the layers of the slice on screen (see [layerSlices]) into [target],
 * one image of the frame, when that slice comes on screen.
 *
 * Shown as an overlay each, or one per time range, every range cost Media3 an
 * effect with up to two textures of the whole frame for the whole render. A
 * drawing animated frame by frame has a range per video frame: 180 frames
 * took the render from one second to eleven, and over 5 GB. Drawn here, a run
 * holds [target] and the pictures [pictures] keeps, however many ranges it
 * has, and costs one effect.
 *
 * Media3 uploads [target] again whenever its pixels change, as they do when
 * the slice changes.
 *
 * @param slices the run's slices, in time order
 * @param pictures the pictures of the run's groups, built on demand
 * @param target the image of the frame the slice is drawn into, at its raster
 *   size; this overlay owns it
 * @param videoWidth width of the frame the pictures are laid out in
 * @param videoHeight height of the frame the pictures are laid out in
 * @param settings where [target] goes on the frame
 */
@UnstableApi
internal class TimeSlicedOverlay(
    private val slices: List<LayerSlice>,
    private val pictures: SlicePictures<PlacedPicture>,
    private val target: Bitmap,
    videoWidth: Int,
    videoHeight: Int,
    private val settings: OverlaySettings,
) : BitmapOverlay() {
    private val canvas = Canvas(target).apply {
        scale(target.width.toFloat() / videoWidth, target.height.toFloat() / videoHeight)
    }
    private val paint = Paint(Paint.FILTER_BITMAP_FLAG or Paint.ANTI_ALIAS_FLAG)

    /** Reused to unpremultiply [target] on every slice; see [unpremultiplyInPlace]. */
    private val pixels: ByteBuffer by lazy { ByteBuffer.allocateDirect(target.byteCount) }

    /** The slice [target] shows, `-1` for none, [NOT_DRAWN] before the first. */
    private var shownSlice = NOT_DRAWN

    override fun getBitmap(presentationTimeUs: Long): Bitmap {
        val index = sliceAt(slices, presentationTimeUs)
        if (index == shownSlice) return target
        shownSlice = index
        try {
            target.eraseColor(Color.TRANSPARENT)
            if (index >= 0) {
                pictures.forEach(slices[index].groups) { picture ->
                    canvas.drawBitmap(picture.bitmap, picture.matrix, paint)
                }
                unpremultiplyTarget()
            }
        } catch (e: OutOfMemoryError) {
            // Drawn mid-render, on the frame processing thread, where an Error
            // would take the process down.
            throw VideoFrameProcessingException("Overlay slice $index did not fit in memory", e)
        }
        return target
    }

    override fun getOverlaySettings(presentationTimeUs: Long): OverlaySettings = settings

    override fun release() {
        super.release()
        pictures.releaseAll()
        target.recycle()
    }

    /**
     * Turns [target]'s pixels to straight alpha, which Media3's overlay shader
     * multiplies by alpha again; the canvas draws them premultiplied.
     */
    private fun unpremultiplyTarget() {
        val buffer = pixels
        buffer.clear()
        target.copyPixelsToBuffer(buffer)
        unpremultiplyInPlace(buffer, target.byteCount)
        buffer.rewind()
        target.copyPixelsFromBuffer(buffer)
    }

    private companion object {
        const val NOT_DRAWN = -2
    }
}
