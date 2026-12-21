package ch.waio.pro_video_editor.src.features.render.helpers

import androidx.media3.transformer.Composition
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.fail

internal class HdrToneMappingTest {

    @Test
    fun notAsked_keepsHdrWithoutProbingTheGpu() {
        assertEquals(
            Composition.HDR_MODE_KEEP_HDR,
            HdrToneMapping.hdrMode(toneMapHdrToSdr = false) {
                fail("the GPU must not be probed for a render that keeps HDR")
            },
        )
    }

    @Test
    fun asked_toneMapsThroughOpenGlWhereTheGpuCan() {
        assertEquals(
            Composition.HDR_MODE_TONE_MAP_HDR_TO_SDR_USING_OPEN_GL,
            HdrToneMapping.hdrMode(toneMapHdrToSdr = true) { true },
        )
    }

    @Test
    fun asked_toneMapsThroughTheDecoderWhereTheGpuCannot() {
        assertEquals(
            Composition.HDR_MODE_TONE_MAP_HDR_TO_SDR_USING_MEDIACODEC,
            HdrToneMapping.hdrMode(toneMapHdrToSdr = true) { false },
        )
    }
}
