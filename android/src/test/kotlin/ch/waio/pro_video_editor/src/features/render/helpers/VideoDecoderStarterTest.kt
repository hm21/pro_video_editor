package ch.waio.pro_video_editor.src.features.render.helpers

import androidx.media3.common.util.UnstableApi
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertSame

@UnstableApi
internal class VideoDecoderStarterTest {

    @Test
    fun nextDecoder_replacesOneThatDoesNotStart() {
        val started = VideoDecoderStarter.firstToStart(
            sequenceOf({ throw IllegalStateException("out of decoders") }, { "software" })
        )
        assertEquals("software", started)
    }

    @Test
    fun otherDecoders_areNotLookedUpWhenTheFirstStarts() {
        val started = VideoDecoderStarter.firstToStart(
            sequence {
                yield { "hardware" }
                error("looked up the others")
            }
        )
        assertEquals("hardware", started)
    }

    @Test
    fun firstError_isThrownWhenNoneStarts() {
        // It names the shortage a retry gets around; a later one may only say
        // that the last resort does not support the video.
        val shortage = IllegalStateException("out of decoders")
        val thrown = assertFailsWith<IllegalStateException> {
            VideoDecoderStarter.firstToStart<String>(
                sequenceOf({ throw shortage }, { throw IllegalStateException("unsupported") })
            )
        }
        assertSame(shortage, thrown)
    }
}
