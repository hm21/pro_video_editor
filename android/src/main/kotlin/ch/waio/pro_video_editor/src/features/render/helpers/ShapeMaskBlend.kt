package ch.waio.pro_video_editor.src.features.render.helpers

import android.opengl.GLES20
import androidx.media3.common.util.GlProgram
import androidx.media3.common.util.GlUtil
import androidx.media3.common.util.UnstableApi
import ch.waio.pro_video_editor.src.features.render.models.ShapeMaskConfig

/**
 * Limits what one video effect stage draws to a shape mask: the stage draws
 * its picture into [beginPicture]'s intermediate instead of the output, and
 * [finish] lays that picture over the stage's input through the mask,
 * `mix(input, picture, matte)`, into the output.
 *
 * The mask is drawn over the whole frame the stage sees by a
 * [ShapeMaskPainter], the same drawing a layer's shape mask gets, and drawn
 * again only when its keyframes change it. Only the stage's output is
 * blended, so an effect that keeps earlier frames still keeps them as they
 * came in.
 *
 * Creates its GL objects on first use, so it can be made without a GL
 * context; every method runs with one current.
 */
@UnstableApi
internal class ShapeMaskBlend(private val mask: ShapeMaskConfig) {

    private var program: GlProgram? = null

    private var painter: ShapeMaskPainter? = null
    private var matteTexture = NONE

    private var width = 0
    private var height = 0
    private var pictureTexture = NONE

    /** The intermediate the stage draws into, set by [beginPicture]. */
    var pictureFbo = NONE
        private set

    /** Points the next draw at an intermediate of [width] x [height], cleared. */
    fun beginPicture(width: Int, height: Int) {
        if (width != this.width || height != this.height || pictureTexture == NONE) {
            deletePicture()
            pictureTexture = GlUtil.createTexture(width, height, /* useHighPrecisionColorComponents= */ false)
            pictureFbo = GlUtil.createFboForTexture(pictureTexture)
            this.width = width
            this.height = height
        }
        GlUtil.focusFramebufferUsingCurrentContext(pictureFbo, width, height)
        GlUtil.clearFocusedBuffers()
    }

    /**
     * Writes [inputTexId] with the picture drawn since [beginPicture] laid
     * over it through the mask, as it is [keyframeTimeUs] into its keyframes,
     * to the framebuffer [outputFbo].
     */
    fun finish(inputTexId: Int, keyframeTimeUs: Long, outputFbo: Int) {
        updateMatte(keyframeTimeUs)
        GlUtil.focusFramebufferUsingCurrentContext(outputFbo, width, height)
        GLES20.glDisable(GLES20.GL_BLEND)
        val program = program
            ?: GlProgram(VideoEffectGlow.VERTEX_SHADER, BLEND_SHADER).also { program = it }
        program.use()
        program.setSamplerTexIdUniform("uSource", inputTexId, 0)
        program.setSamplerTexIdUniform("uPicture", pictureTexture, 1)
        program.setSamplerTexIdUniform("uMatte", matteTexture, 2)
        program.setFloatsUniform("uSize", floatArrayOf(width.toFloat(), height.toFloat()))
        DownscaledGaussian.draw(program)
        // The picture and the matte were bound on later units; hand the first
        // back active.
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
    }

    fun release() {
        try {
            deletePicture()
            if (matteTexture != NONE) GlUtil.deleteTexture(matteTexture)
            matteTexture = NONE
        } finally {
            painter?.recycle()
            painter = null
            program?.delete()
            program = null
        }
    }

    /** Draws the mask into its texture when it changed, at the frame's size. */
    private fun updateMatte(keyframeTimeUs: Long) {
        val painter = painter?.takeIf { it.width == matteWidth() && it.height == matteHeight() }
            ?: newPainter()
        if (painter.paint(mask.stateAt(keyframeTimeUs)) || matteTexture == NONE) {
            if (matteTexture == NONE) {
                matteTexture = GlUtil.createTexture(painter.bitmap)
            } else {
                GlUtil.setTexture(matteTexture, painter.bitmap)
            }
        }
    }

    /**
     * A painter as large as the frame, held within the GPU's largest texture:
     * the mask is a fraction of the frame however many pixels it is drawn at.
     */
    private fun newPainter(): ShapeMaskPainter {
        painter?.recycle()
        if (matteTexture != NONE) GlUtil.deleteTexture(matteTexture)
        matteTexture = NONE
        return ShapeMaskPainter(matteWidth(), matteHeight()).also { painter = it }
    }

    private fun matteWidth() = width.coerceIn(1, maxTextureSize)

    private fun matteHeight() = height.coerceIn(1, maxTextureSize)

    private val maxTextureSize: Int by lazy {
        val value = IntArray(1)
        GLES20.glGetIntegerv(GLES20.GL_MAX_TEXTURE_SIZE, value, 0)
        if (value[0] > 0) value[0] else 2048
    }

    private fun deletePicture() {
        if (pictureFbo != NONE) GlUtil.deleteFbo(pictureFbo)
        if (pictureTexture != NONE) GlUtil.deleteTexture(pictureTexture)
        pictureFbo = NONE
        pictureTexture = NONE
    }

    private companion object {
        const val NONE = -1

        // The frame textures put t = 0 at the bottom, as gl_FragCoord does, so
        // both are read where the pixel lies. The mask's first row is uploaded
        // at t = 0, so it is read with t flipped, as in ShapeMaskEffect.
        const val BLEND_SHADER = VideoEffectGlow.PRECISION +
            "uniform sampler2D uSource;\n" +
            "uniform sampler2D uPicture;\n" +
            "uniform sampler2D uMatte;\n" +
            "uniform vec2 uSize;\n" +
            "void main() {\n" +
            "  vec2 uv = gl_FragCoord.xy / uSize;\n" +
            "  float matte = texture2D(uMatte, vec2(uv.x, 1.0 - uv.y)).a;\n" +
            "  gl_FragColor = mix(texture2D(uSource, uv), texture2D(uPicture, uv), matte);\n" +
            "}"
    }
}
