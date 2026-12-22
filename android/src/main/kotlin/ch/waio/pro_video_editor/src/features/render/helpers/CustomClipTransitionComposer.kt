package ch.waio.pro_video_editor.src.features.render.helpers

import android.opengl.EGL14
import android.opengl.EGLContext
import android.opengl.EGLDisplay
import android.opengl.EGLSurface
import android.opengl.GLES20
import android.opengl.GLES30
import androidx.media3.common.util.GlUtil
import androidx.media3.common.util.UnstableApi
import ch.waio.pro_video_editor.effects.CustomClipTransitionDirection
import ch.waio.pro_video_editor.effects.CustomClipTransitionFrame
import ch.waio.pro_video_editor.effects.CustomClipTransitionRenderer
import ch.waio.pro_video_editor.effects.CustomClipTransitions
import ch.waio.pro_video_editor.effects.CustomVideoEffectShader
import ch.waio.pro_video_editor.src.features.render.models.CustomClipTransitionConfig
import java.nio.ByteBuffer

/**
 * Draws the frames of a clip transition with the renderer the app registered
 * for it in [CustomClipTransitions].
 *
 * [ClipTransitionRenderer] blends on packed I420 frames, while an app writes its
 * transition as a shader. So this uploads both frames, turns them into RGB
 * textures, lets the renderer draw, and reads its picture back as I420.
 *
 * Owns a GL context of its own, current on the thread that created it: create,
 * use and [release] it on one thread that has no other context.
 */
@UnstableApi
internal class CustomClipTransitionComposer(
    config: CustomClipTransitionConfig,
    direction: String,
    private val width: Int,
    private val height: Int,
    private val colors: I420Colors,
) {
    private val direction = CustomClipTransitionDirection.fromName(direction)

    private var display: EGLDisplay? = null
    private var context: EGLContext? = null
    private var surface: EGLSurface? = null

    /** Whether the context is ES 3, where a bound vertex array takes over the attributes. */
    private var hasVertexArrays = false

    private var toRgb: CustomVideoEffectShader? = null
    private var renderer: CustomClipTransitionRenderer? = null

    /** The Y, U and V plane of the frame being turned into RGB. */
    private val planes = IntArray(3)
    private lateinit var outgoing: Target
    private lateinit var incoming: Target
    private lateinit var output: Target

    private val pixels = ByteArray(width * height * 4)

    init {
        try {
            val factory = requireNotNull(CustomClipTransitions.factory(config.id)) {
                "No custom clip transition is registered under \"${config.id}\""
            }
            val display = GlUtil.getDefaultEglDisplay().also { display = it }
            val context = createContext(display).also { context = it }
            surface = GlUtil.createFocusedPlaceholderEglSurface(context, display)

            toRgb = CustomVideoEffectShader(I420_TO_RGB_SHADER)
            createPlanes()
            outgoing = Target(width, height)
            incoming = Target(width, height)
            output = Target(width, height)
            GlUtil.checkGlError()

            runApp {
                renderer = factory.create(config.params)
                renderer!!.configure(width, height)
            }
        } catch (e: Exception) {
            // A renderer that is only half set up may well fail to release.
            try { release() } catch (suppressed: Exception) { e.addSuppressed(suppressed) }
            throw e
        }
    }

    /**
     * An OpenGL ES 3 context, as Media3 gives the app's custom video effects,
     * or ES 2 where the device has no other.
     */
    private fun createContext(display: EGLDisplay): EGLContext = try {
        GlUtil.createEglContext(
            EGL14.EGL_NO_CONTEXT, display, /* openGlVersion= */ 3,
            GlUtil.EGL_CONFIG_ATTRIBUTES_RGBA_8888,
        ).also { hasVertexArrays = true }
    } catch (e: GlUtil.GlException) {
        // Failing terminated the display, so initialize it again.
        GlUtil.createEglContext(GlUtil.getDefaultEglDisplay())
    }

    /**
     * Draws one frame of the transition from outgoing frame [a] into incoming
     * frame [b], both packed I420, and returns it as packed I420.
     *
     * @param progress Eased progress, 0 = only [a], 1 = only [b]; an elastic
     *  curve overshoots it.
     * @param linearProgress Progress before easing, 0..1.
     * @param timeUs Time since the transition's start.
     * @param durationUs Output duration of the transition.
     */
    fun compose(
        a: ByteArray, b: ByteArray,
        progress: Double, linearProgress: Double, timeUs: Long, durationUs: Long,
    ): ByteArray {
        resetState()
        drawRgb(a, outgoing)
        drawRgb(b, incoming)

        output.focus()
        GLES20.glClearColor(0f, 0f, 0f, 1f)
        GLES20.glClear(GLES20.GL_COLOR_BUFFER_BIT)
        val frame = CustomClipTransitionFrame(
            outgoingTextureId = outgoing.texture,
            incomingTextureId = incoming.texture,
            width = width,
            height = height,
            progress = progress.toFloat(),
            linearProgress = linearProgress.toFloat(),
            timeUs = timeUs,
            durationUs = durationUs,
            direction = direction,
        )
        runApp { renderer!!.render(frame) }
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        GlUtil.checkGlError()

        GLES20.glPixelStorei(GLES20.GL_PACK_ALIGNMENT, 1)
        GLES20.glReadPixels(
            0, 0, width, height, GLES20.GL_RGBA, GLES20.GL_UNSIGNED_BYTE, ByteBuffer.wrap(pixels)
        )
        GlUtil.checkGlError()
        return ByteArray(a.size).also { colors.toI420(pixels, width, height, it) }
    }

    /**
     * Turns off what the app's renderer may have left on after the frame
     * before, which would blend, clip or drop the draws of this one.
     */
    private fun resetState() {
        for (capability in LEFTOVER_CAPABILITIES) GLES20.glDisable(capability)
        GLES20.glColorMask(true, true, true, true)
        if (hasVertexArrays) GLES30.glBindVertexArray(0)
    }

    /** Releases the renderer, every GL object and the context. */
    fun release() {
        try {
            runApp { renderer?.release() }
        } finally {
            renderer = null
            // Destroying the context frees the textures, buffers and programs
            // left in it.
            toRgb = null
            val display = display ?: return
            GlUtil.destroyEglSurface(display, surface)
            GlUtil.destroyEglContext(display, context)
            surface = null
            context = null
            this.display = null
        }
    }

    /**
     * Runs the app's own code. What it throws may only cost the transition, but
     * an [Error], such as the one of a `TODO()`, passes every `catch` for an
     * [Exception] on the way and would take the app down with it.
     */
    private inline fun runApp(block: () -> Unit) {
        try {
            block()
        } catch (e: Error) {
            throw IllegalStateException("The custom clip transition failed: $e", e)
        }
    }

    /** Uploads the packed I420 [frame] and draws it as RGB into [target]. */
    private fun drawRgb(frame: ByteArray, target: Target) {
        val chromaWidth = width / 2
        val chromaHeight = height / 2
        val lumaSize = width * height
        GLES20.glPixelStorei(GLES20.GL_UNPACK_ALIGNMENT, 1)
        upload(planes[0], frame, 0, width, height)
        upload(planes[1], frame, lumaSize, chromaWidth, chromaHeight)
        upload(planes[2], frame, lumaSize + chromaWidth * chromaHeight, chromaWidth, chromaHeight)

        target.focus()
        toRgb!!.apply {
            use()
            setTexture("uLuma", planes[0], 0)
            setTexture("uChromaU", planes[1], 1)
            setTexture("uChromaV", planes[2], 2)
            setFloats("uChromaSize", floatArrayOf(chromaWidth.toFloat(), chromaHeight.toFloat()))
            setFloats("uOffset", colors.offset)
            setFloats("uToRgb", colors.toRgb)
            draw()
        }
    }

    private fun upload(texture: Int, frame: ByteArray, offset: Int, width: Int, height: Int) {
        GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
        GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, texture)
        GLES20.glTexSubImage2D(
            GLES20.GL_TEXTURE_2D, 0, 0, 0, width, height,
            GLES20.GL_LUMINANCE, GLES20.GL_UNSIGNED_BYTE,
            ByteBuffer.wrap(frame, offset, width * height),
        )
    }

    private fun createPlanes() {
        GLES20.glGenTextures(planes.size, planes, 0)
        planes.forEachIndexed { index, texture ->
            // Filter and wrap are set whenever the shader binds the texture.
            GLES20.glBindTexture(GLES20.GL_TEXTURE_2D, texture)
            GLES20.glTexImage2D(
                GLES20.GL_TEXTURE_2D, 0, GLES20.GL_LUMINANCE,
                if (index == 0) width else width / 2, if (index == 0) height else height / 2,
                0, GLES20.GL_LUMINANCE, GLES20.GL_UNSIGNED_BYTE, null,
            )
        }
    }

    /** An RGBA texture of the frame's size and the framebuffer that draws into it. */
    private class Target(private val width: Int, private val height: Int) {
        val texture = GlUtil.createTexture(
            width, height, /* useHighPrecisionColorComponents= */ false
        )
        private val framebuffer = GlUtil.createFboForTexture(texture)

        fun focus() = GlUtil.focusFramebufferUsingCurrentContext(framebuffer, width, height)
    }

    private companion object {
        val LEFTOVER_CAPABILITIES = intArrayOf(
            GLES20.GL_BLEND, GLES20.GL_SCISSOR_TEST, GLES20.GL_CULL_FACE,
            GLES20.GL_DEPTH_TEST, GLES20.GL_STENCIL_TEST,
        )

        // I420 rows run from the top and GL textures from the bottom, hence the
        // flipped sampling. highp lands on the texel centers of a large frame.
        //
        // Media3 filters every texture it binds, which would mix the chroma of
        // neighboring samples into each other. Read at the center of its own
        // sample, each pixel takes the chroma as it is and I420Colors.toI420
        // gets it back unchanged: a frame the app's transition leaves alone
        // matches the clip beside it.
        const val I420_TO_RGB_SHADER =
            "#ifdef GL_FRAGMENT_PRECISION_HIGH\n" +
            "precision highp float;\n" +
            "#else\n" +
            "precision mediump float;\n" +
            "#endif\n" +
            "uniform sampler2D uLuma;\n" +
            "uniform sampler2D uChromaU;\n" +
            "uniform sampler2D uChromaV;\n" +
            "uniform vec2 uChromaSize;\n" +
            "uniform vec3 uOffset;\n" +
            "uniform mat3 uToRgb;\n" +
            "varying vec2 vTexCoord;\n" +
            "void main() {\n" +
            "  vec2 at = vec2(vTexCoord.x, 1.0 - vTexCoord.y);\n" +
            "  vec2 chromaAt = (floor(at * uChromaSize) + 0.5) / uChromaSize;\n" +
            "  vec3 yuv = vec3(texture2D(uLuma, at).r, texture2D(uChromaU, chromaAt).r,\n" +
            "      texture2D(uChromaV, chromaAt).r);\n" +
            "  gl_FragColor = vec4(clamp(uToRgb * (yuv - uOffset), 0.0, 1.0), 1.0);\n" +
            "}"
    }
}
