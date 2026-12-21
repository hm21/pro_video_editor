package ch.waio.pro_video_editor.src.features.render.helpers

import androidx.media3.common.util.GlUtil
import androidx.media3.common.util.UnstableApi
import androidx.media3.transformer.Composition

/**
 * Picks how a render treats an HDR source, for [Composition.Builder.setHdrMode].
 */
@UnstableApi
internal object HdrToneMapping {

    /**
     * The HDR mode of a render: HDR kept unless [toneMapHdrToSdr] asks for SDR.
     *
     * Media3's OpenGL tone-mapper reads the decoder's 10-bit YUV through
     * `GL_EXT_YUV_target` and fails the export on a GPU without it, so there
     * the decoder is asked to tone-map instead (Android 12 and later, on
     * devices whose decoder can).
     *
     * @param supportsOpenGlToneMapping Whether the GPU has the extension. It is
     *   only read when [toneMapHdrToSdr] is set, as reading it makes an EGL
     *   context.
     */
    fun hdrMode(
        toneMapHdrToSdr: Boolean,
        supportsOpenGlToneMapping: () -> Boolean = GlUtil::isYuvTargetExtensionSupported,
    ): Int = when {
        !toneMapHdrToSdr -> Composition.HDR_MODE_KEEP_HDR
        supportsOpenGlToneMapping() -> Composition.HDR_MODE_TONE_MAP_HDR_TO_SDR_USING_OPEN_GL
        else -> Composition.HDR_MODE_TONE_MAP_HDR_TO_SDR_USING_MEDIACODEC
    }
}
