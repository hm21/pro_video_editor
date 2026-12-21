package ch.waio.pro_video_editor.src.features.render.helpers

import android.media.MediaFormat
import android.opengl.EGL14
import android.opengl.EGLContext
import android.opengl.EGLSurface
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.GlUtil
import androidx.media3.common.util.UnstableApi
import androidx.media3.transformer.Composition
import ch.waio.pro_video_editor.src.features.render.models.RenderConfig

/**
 * Picks how a render treats an HDR source, for [Composition.Builder.setHdrMode].
 */
@UnstableApi
internal object HdrToneMapping {

    /**
     * The HDR mode of a render: HDR kept unless [toneMapHdrToSdr] asks for SDR
     * and there may be HDR to convert.
     *
     * Media3 encodes every video it is given a tone-mapping mode for, SDR ones
     * too, so an SDR clip with nothing to change would lose its lossless copy.
     *
     * Must not run on the main thread: with [toneMapHdrToSdr] set it opens the
     * sources and makes an EGL context.
     *
     * @param mayHaveHdrSource Whether a source may be HDR; see [mayBeHdr].
     */
    fun hdrMode(
        toneMapHdrToSdr: Boolean,
        mayHaveHdrSource: () -> Boolean,
        supportsOpenGlToneMapping: () -> Boolean = ::isYuvTargetSupported,
    ): Int = if (toneMapHdrToSdr && mayHaveHdrSource()) {
        toneMappingMode(supportsOpenGlToneMapping)
    } else {
        Composition.HDR_MODE_KEEP_HDR
    }

    /**
     * The mode that converts HDR to SDR on this device.
     *
     * Media3's OpenGL tone-mapper reads the decoder's 10-bit YUV through
     * `GL_EXT_YUV_target` and fails the export on a GPU without it, so there
     * the decoder is asked to tone-map instead (Android 12 and later, on
     * devices whose decoder can).
     */
    fun toneMappingMode(
        supportsOpenGlToneMapping: () -> Boolean = ::isYuvTargetSupported,
    ): Int = if (supportsOpenGlToneMapping()) {
        Composition.HDR_MODE_TONE_MAP_HDR_TO_SDR_USING_OPEN_GL
    } else {
        Composition.HDR_MODE_TONE_MAP_HDR_TO_SDR_USING_MEDIACODEC
    }

    /**
     * Whether Media3 may find HDR in a source.
     *
     * A file that states no transfer counts as HDR unless it is H.264: Media3
     * may still read one from the bitstream, and any other codec is encoded
     * for an H.264 export anyway, so the mode costs it nothing.
     */
    fun mayBeHdr(info: MediaInfoExtractor.VideoFormatInfo): Boolean =
        when (info.colorTransfer) {
            MediaFormat.COLOR_TRANSFER_HLG, MediaFormat.COLOR_TRANSFER_ST2084 -> true
            null -> info.mime != MimeTypes.VIDEO_H264
            else -> false
        }

    /**
     * Whether [config]'s HDR clips have to be converted before the export pass.
     *
     * The reverse and overlap-transition pre-renders decode their clips
     * themselves and write the HDR values as SDR, so by the export pass there
     * is no HDR left to recognize.
     */
    fun needsPreTranscode(config: RenderConfig): Boolean =
        config.toneMapHdrToSdr && config.videoClips.any {
            it.reverseVideo || it.transition?.isOverlap == true
        }

    /**
     * Whether the GPU has `GL_EXT_YUV_target`, read in an OpenGL ES 3 context
     * as the tone-mapper runs in one. The extension needs ES 3, so a driver may
     * leave it out of the ES 2 context [GlUtil.isYuvTargetExtensionSupported]
     * makes when none is current.
     */
    private fun isYuvTargetSupported(): Boolean {
        var context: EGLContext? = null
        var surface: EGLSurface? = null
        return try {
            val display = GlUtil.getDefaultEglDisplay()
            try {
                context = GlUtil.createEglContext(
                    EGL14.EGL_NO_CONTEXT,
                    display,
                    /* openGlVersion= */ 3,
                    GlUtil.EGL_CONFIG_ATTRIBUTES_RGBA_8888,
                )
                surface = GlUtil.createFocusedPlaceholderEglSurface(context, display)
                GlUtil.isYuvTargetExtensionSupported()
            } finally {
                GlUtil.destroyEglContext(display, context)
                GlUtil.destroyEglSurface(display, surface)
            }
        } catch (e: GlUtil.GlException) {
            false
        }
    }
}
