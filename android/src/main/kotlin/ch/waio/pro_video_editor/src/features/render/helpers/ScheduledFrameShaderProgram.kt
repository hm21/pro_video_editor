package ch.waio.pro_video_editor.src.features.render.helpers

import androidx.media3.common.C
import androidx.media3.common.GlObjectsProvider
import androidx.media3.common.GlTextureInfo
import androidx.media3.common.VideoFrameProcessingException
import androidx.media3.common.util.GlUtil
import androidx.media3.common.util.UnstableApi
import androidx.media3.effect.GlShaderProgram
import ch.waio.pro_video_editor.effects.CustomVideoEffectShader
import com.google.common.util.concurrent.MoreExecutors
import java.util.concurrent.Executor

/**
 * Where a [ScheduledFrameShaderProgram] puts its output frames, as its input
 * frames come in.
 */
internal interface OutputFrameSchedule {

    /**
     * The output frames between the input frames at [previousUs] and
     * [currentUs], each [BlendedFrame.weight] of the way from the first to
     * the second. [firstUs] is the time of the stream's first frame.
     */
    fun between(previousUs: Long, currentUs: Long, firstUs: Long): List<BlendedFrame>

    /**
     * The output frames the last input frame of a stream, at [lastUs], goes
     * out as, each a copy of it. [firstUs] is the time of the stream's first
     * frame. Asked once per stream, also for one without frames, when both
     * are `null`.
     */
    fun last(lastUs: Long?, firstUs: Long?): List<BlendedFrame>
}

/**
 * A [GlShaderProgram] that puts out frames where [schedule] places them
 * between its input frames, each a mix of the two around it: the one behind
 * [FrameBlendGlEffect], [ConstantFrameRateGlEffect] and
 * [MaxFrameRateGlEffect].
 *
 * Holds one input frame at a time: an output frame needs the input frame
 * after it, so frames go out one input late. The last frame of a stream goes
 * out where [OutputFrameSchedule.last] puts it when the stream ends.
 */
@UnstableApi
internal class ScheduledFrameShaderProgram(
    private val schedule: OutputFrameSchedule,
    private val useHighPrecisionColorComponents: Boolean,
) : GlShaderProgram {

    private var inputListener: GlShaderProgram.InputListener =
        object : GlShaderProgram.InputListener {}
    private var outputListener: GlShaderProgram.OutputListener =
        object : GlShaderProgram.OutputListener {}
    private var errorListener: GlShaderProgram.ErrorListener =
        GlShaderProgram.ErrorListener { }
    private var errorExecutor: Executor = MoreExecutors.directExecutor()

    private var shader: CustomVideoEffectShader? = null
    private var width = 0
    private var height = 0

    /** Copy of the last input frame that left [held], and its time. */
    private var previous: GlTextureInfo? = null
    private var previousUs = C.TIME_UNSET

    /** The input frame being blended towards; owned until its frames are out. */
    private var held: GlTextureInfo? = null
    private var heldUs = C.TIME_UNSET

    /** The clip's first frame time. */
    private var originUs = C.TIME_UNSET

    /** Where the stream's last frame still goes out, once asked; see [drain]. */
    private val lastFrames = ArrayDeque<BlendedFrame>()
    private var lastFramesAsked = false

    /** Output frames still to draw, mixing [previous] towards [held]. */
    private val pending = ArrayDeque<BlendedFrame>()
    private var endOfStreamRequested = false

    private val freeOutputs = ArrayDeque<GlTextureInfo>()
    private val usedOutputs = mutableListOf<GlTextureInfo>()

    /** Output textures of an earlier size, deleted once they come back. */
    private val retiredOutputs = mutableListOf<GlTextureInfo>()

    override fun setInputListener(inputListener: GlShaderProgram.InputListener) {
        this.inputListener = inputListener
        inputListener.onReadyToAcceptInputFrame()
    }

    override fun setOutputListener(outputListener: GlShaderProgram.OutputListener) {
        this.outputListener = outputListener
    }

    override fun setErrorListener(executor: Executor, errorListener: GlShaderProgram.ErrorListener) {
        this.errorExecutor = executor
        this.errorListener = errorListener
    }

    override fun queueInputFrame(
        glObjectsProvider: GlObjectsProvider,
        inputTexture: GlTextureInfo,
        presentationTimeUs: Long,
    ) {
        try {
            ensureConfigured(glObjectsProvider, inputTexture.width, inputTexture.height)
            held = inputTexture
            heldUs = presentationTimeUs
            if (originUs == C.TIME_UNSET) originUs = presentationTimeUs
            if (previousUs != C.TIME_UNSET) {
                pending += schedule.between(previousUs, presentationTimeUs, originUs)
            }
            drain()
        } catch (e: Exception) {
            reportError(e, presentationTimeUs)
        }
    }

    override fun releaseOutputFrame(outputTexture: GlTextureInfo) {
        if (!usedOutputs.remove(outputTexture)) return
        try {
            if (retiredOutputs.remove(outputTexture)) {
                outputTexture.release()
            } else {
                freeOutputs += outputTexture
            }
            drain()
        } catch (e: Exception) {
            reportError(e, C.TIME_UNSET)
        }
    }

    override fun signalEndOfCurrentInputStream() {
        endOfStreamRequested = true
        try {
            drain()
        } catch (e: Exception) {
            reportError(e, C.TIME_UNSET)
        }
    }

    override fun flush() {
        pending.clear()
        held = null
        heldUs = C.TIME_UNSET
        previousUs = C.TIME_UNSET
        originUs = C.TIME_UNSET
        lastFrames.clear()
        lastFramesAsked = false
        endOfStreamRequested = false
        freeOutputs += usedOutputs.filterNot { it in retiredOutputs }
        usedOutputs.clear()
        inputListener.onFlush()
        inputListener.onReadyToAcceptInputFrame()
    }

    override fun release() {
        try {
            for (texture in (freeOutputs + usedOutputs + retiredOutputs).toSet()) texture.release()
            freeOutputs.clear()
            usedOutputs.clear()
            retiredOutputs.clear()
            previous?.release()
            previous = null
            shader?.release()
            shader = null
        } catch (e: GlUtil.GlException) {
            throw VideoFrameProcessingException(e)
        }
    }

    /**
     * Puts out what can go out with the output textures free now, then lets
     * the held frame go once nothing needs it any more.
     */
    private fun drain() {
        val held = held
        while (pending.isNotEmpty() && freeOutputs.isNotEmpty()) {
            val frame = pending.removeFirst()
            val output = freeOutputs.removeFirst()
            usedOutputs += output
            draw(output, previous!!.texId, held!!.texId, frame.weight)
            outputListener.onOutputFrameAvailable(output, frame.presentationTimeUs)
        }
        if (pending.isNotEmpty()) return

        if (held != null) {
            // The held frame becomes the one later frames blend from.
            draw(previous!!, held.texId, held.texId, 1f)
            previousUs = heldUs
            this.held = null
            heldUs = C.TIME_UNSET
            inputListener.onInputFrameProcessed(held)
            inputListener.onReadyToAcceptInputFrame()
        }

        if (!endOfStreamRequested) return
        // The last frame has no frame after it to blend towards, so it goes
        // out on its own, as often as the schedule says. Asked once, also for
        // a stream without frames: the schedule counts the streams.
        if (!lastFramesAsked) {
            val lastUs = previousUs.takeIf { it != C.TIME_UNSET }
            lastFrames += schedule.last(lastUs, lastUs?.let { originUs })
            lastFramesAsked = true
        }
        while (lastFrames.isNotEmpty() && freeOutputs.isNotEmpty()) {
            val frame = lastFrames.removeFirst()
            val output = freeOutputs.removeFirst()
            usedOutputs += output
            val texture = previous!!.texId
            draw(output, texture, texture, 0f)
            outputListener.onOutputFrameAvailable(output, frame.presentationTimeUs)
        }
        if (lastFrames.isNotEmpty()) return
        previousUs = C.TIME_UNSET
        originUs = C.TIME_UNSET
        lastFramesAsked = false
        endOfStreamRequested = false
        outputListener.onCurrentOutputStreamEnded()
    }

    private fun draw(target: GlTextureInfo, fromTexture: Int, toTexture: Int, weight: Float) {
        val shader = shader!!
        GlUtil.focusFramebufferUsingCurrentContext(target.fboId, target.width, target.height)
        shader.use()
        shader.setTexture("uFrom", fromTexture, 0)
        shader.setTexture("uTo", toTexture, 1)
        shader.setFloat("uWeight", weight)
        shader.draw()
    }

    /**
     * Sizes the copy of the previous frame and the output textures to the
     * input. Textures still out with the next stage are deleted once they
     * come back rather than under it.
     */
    private fun ensureConfigured(provider: GlObjectsProvider, inputWidth: Int, inputHeight: Int) {
        if (shader == null) shader = CustomVideoEffectShader(BLEND_SHADER)
        if (inputWidth == width && inputHeight == height && previous != null) return

        for (texture in freeOutputs) texture.release()
        freeOutputs.clear()
        retiredOutputs += usedOutputs
        previous?.release()

        width = inputWidth
        height = inputHeight
        previous = newTexture(provider)
        repeat(OUTPUT_CAPACITY) { freeOutputs += newTexture(provider) }
        // A frame of the old size cannot be blended with one of the new.
        previousUs = C.TIME_UNSET
    }

    private fun newTexture(provider: GlObjectsProvider): GlTextureInfo {
        val texture = GlUtil.createTexture(width, height, useHighPrecisionColorComponents)
        return provider.createBuffersForTexture(texture, width, height)
    }

    private fun reportError(e: Exception, presentationTimeUs: Long) {
        val error = VideoFrameProcessingException.from(e, presentationTimeUs)
        errorExecutor.execute { errorListener.onError(error) }
    }

    private companion object {
        /** Lets the next stage hold one frame while the next one is drawn. */
        const val OUTPUT_CAPACITY = 2

        // highp keeps the texture coordinate exact enough to land on texel
        // centers of a large frame, so a weight of 0 or 1 copies the pixels
        // as they are.
        const val BLEND_SHADER =
            "#ifdef GL_FRAGMENT_PRECISION_HIGH\n" +
                "precision highp float;\n" +
                "#else\n" +
                "precision mediump float;\n" +
                "#endif\n" +
                "uniform sampler2D uFrom;\n" +
                "uniform sampler2D uTo;\n" +
                "uniform float uWeight;\n" +
                "varying vec2 vTexCoord;\n" +
                "void main() {\n" +
                "  gl_FragColor = mix(texture2D(uFrom, vTexCoord), texture2D(uTo, vTexCoord), uWeight);\n" +
                "}"
    }
}
