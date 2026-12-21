package ch.waio.pro_video_editor.src.features.render.helpers

import android.media.MediaFormat
import androidx.media3.transformer.Composition
import ch.waio.pro_video_editor.src.features.render.models.RenderConfig
import ch.waio.pro_video_editor.src.features.render.models.TransitionConfig
import ch.waio.pro_video_editor.src.features.render.models.VideoClip
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import kotlin.test.fail

internal class HdrToneMappingTest {

    @Test
    fun notAsked_keepsHdrWithoutOpeningTheSourcesOrProbingTheGpu() {
        assertEquals(
            Composition.HDR_MODE_KEEP_HDR,
            HdrToneMapping.hdrMode(
                toneMapHdrToSdr = false,
                mayHaveHdrSource = { fail("the sources must not be opened") },
                supportsOpenGlToneMapping = { fail("the GPU must not be probed") },
            ),
        )
    }

    // Any tone-mapping mode makes Media3 encode the video, so an SDR clip that
    // could be copied must not get one.
    @Test
    fun askedForSdrSources_setsNoToneMapping() {
        assertEquals(
            Composition.HDR_MODE_KEEP_HDR,
            HdrToneMapping.hdrMode(
                toneMapHdrToSdr = true,
                mayHaveHdrSource = { false },
                supportsOpenGlToneMapping = { fail("the GPU must not be probed") },
            ),
        )
    }

    @Test
    fun asked_toneMapsThroughOpenGlWhereTheGpuCan() {
        assertEquals(
            Composition.HDR_MODE_TONE_MAP_HDR_TO_SDR_USING_OPEN_GL,
            HdrToneMapping.hdrMode(
                toneMapHdrToSdr = true,
                mayHaveHdrSource = { true },
                supportsOpenGlToneMapping = { true },
            ),
        )
    }

    @Test
    fun asked_toneMapsThroughTheDecoderWhereTheGpuCannot() {
        assertEquals(
            Composition.HDR_MODE_TONE_MAP_HDR_TO_SDR_USING_MEDIACODEC,
            HdrToneMapping.hdrMode(
                toneMapHdrToSdr = true,
                mayHaveHdrSource = { true },
                supportsOpenGlToneMapping = { false },
            ),
        )
    }

    private fun mayBeHdr(mime: String?, transfer: Int?) = HdrToneMapping.mayBeHdr(
        MediaInfoExtractor.VideoFormatInfo(
            isHevc = mime == "video/hevc",
            bitDepth = 8,
            isHdr = false,
            profile = null,
            mime = mime,
            colorTransfer = transfer,
        )
    )

    @Test
    fun aStatedTransferDecidesWhetherASourceIsHdr() {
        for (mime in listOf("video/avc", "video/hevc")) {
            assertTrue(mayBeHdr(mime, MediaFormat.COLOR_TRANSFER_HLG))
            assertTrue(mayBeHdr(mime, MediaFormat.COLOR_TRANSFER_ST2084))
            assertFalse(mayBeHdr(mime, MediaFormat.COLOR_TRANSFER_SDR_VIDEO))
        }
    }

    // Only an H.264 clip can be copied into an H.264 export, so only there
    // would a needless mode cost something.
    @Test
    fun withoutATransferOnlyH264CountsAsSdr() {
        assertFalse(mayBeHdr("video/avc", null))
        assertTrue(mayBeHdr("video/hevc", null))
        assertTrue(mayBeHdr(null, null))
    }

    private fun needsPreTranscode(toneMap: Boolean, vararg clips: VideoClip) =
        HdrToneMapping.needsPreTranscode(
            RenderConfig(
                videoClips = clips.toList(),
                outputFormat = "mp4",
                toneMapHdrToSdr = toneMap,
            )
        )

    private val plain = VideoClip("a.mp4", null, null)
    private val reversed = plain.copy(reverseVideo = true)
    private val looping = plain.copy(transition = TransitionConfig("dissolve", 500_000))

    @Test
    fun aPreRenderedClipIsConvertedBeforeThePreRender() {
        assertTrue(needsPreTranscode(true, reversed))
        assertTrue(needsPreTranscode(true, looping))
        assertTrue(needsPreTranscode(true, plain, reversed))
        assertFalse(needsPreTranscode(true, plain))
    }

    @Test
    fun withoutTheOptionPreRenderedClipsAreLeftAsTheyWere() {
        assertFalse(needsPreTranscode(false, reversed))
        assertFalse(needsPreTranscode(false, looping))
    }
}
