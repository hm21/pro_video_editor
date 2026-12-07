package ch.waio.pro_video_editor.effects

import androidx.annotation.OptIn
import androidx.media3.common.util.UnstableApi
import ch.waio.pro_video_editor.src.features.render.helpers.ShapeMaskBlend
import ch.waio.pro_video_editor.src.features.render.models.ShapeMaskConfig

/**
 * Limits a GL effect to a shape mask the way a render limits an effect with
 * a `shapeMask`, so a preview outside this plugin, such as a video player's,
 * masks an effect as the exported file will.
 *
 * The effect draws its picture into [beginPicture]'s intermediate instead of
 * its output; [finish] then lays that picture over the effect's input through
 * the mask, `mix(input, picture, matte)`, into the output. The mask covers the
 * whole frame, drawn as the export draws it.
 *
 * [fromMap] can run on any thread; every other method runs on a GL thread
 * with a context current.
 */
@OptIn(UnstableApi::class)
class ShapeMaskEffectBlend private constructor(private val blend: ShapeMaskBlend) {

    /** Points the next draw at an intermediate of [width] x [height], cleared. */
    fun beginPicture(width: Int, height: Int) = blend.beginPicture(width, height)

    /**
     * Writes [inputTextureId] with the picture drawn since [beginPicture] laid
     * over it through the mask, as the mask is [keyframeTimeUs] into its
     * keyframes, to the framebuffer [outputFramebuffer].
     */
    fun finish(inputTextureId: Int, keyframeTimeUs: Long, outputFramebuffer: Int) =
        blend.finish(inputTextureId, keyframeTimeUs, outputFramebuffer)

    /** Releases the GL objects and the mask's bitmap. */
    fun release() = blend.release()

    companion object {
        /**
         * A blend for the mask in [map], as the Dart `LayerShapeMask.toMap`
         * writes it, or null when it holds none.
         */
        @JvmStatic
        fun fromMap(map: Map<*, *>?): ShapeMaskEffectBlend? =
            ShapeMaskConfig.from(map)?.let { ShapeMaskEffectBlend(ShapeMaskBlend(it)) }
    }
}
