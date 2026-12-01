package ch.waio.pro_video_editor.src.features.render.helpers

import androidx.media3.common.Effect
import androidx.media3.common.util.UnstableApi
import ch.waio.pro_video_editor.src.features.render.models.VideoEffectConfig
import ch.waio.pro_video_editor.src.features.render.models.VideoEffectFrame
import org.mockito.Mockito.mock
import resolveOpenEndedVideoEffectFades
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertSame
import kotlin.test.assertTrue

/**
 * Pins that an effect which fades without an end of its own fades over a
 * window that runs to the end of the rendered video, and that working out
 * that end is skipped when no effect needs it.
 */
@UnstableApi
internal class OpenEndedVideoEffectFadesTest {

    private val frames = listOf(VideoEffectFrame(pixelSize = 0.05))

    @Test
    fun tellsAnOpenEndedFadeWhereTheVideoEnds() {
        val other = mock(Effect::class.java)
        val fading = VideoEffectGlEffect(
            listOf(VideoEffectConfig(null, null, 24, frames, fadeOutUs = 2_000_000))
        )
        assertTrue(fading.needsVideoEnd)

        var asked = 0
        val resolved = resolveOpenEndedVideoEffectFades(listOf(other, fading)) {
            asked++
            5_000_000
        }

        assertEquals(1, asked)
        assertSame(other, resolved[0])
        assertFalse(assertIs<VideoEffectGlEffect>(resolved[1]).needsVideoEnd)
    }

    @Test
    fun leavesEffectsThatNeedNoEndAsTheyAreWithoutAskingForIt() {
        val ended = VideoEffectGlEffect(
            listOf(
                VideoEffectConfig(
                    null, 3_000_000, 24, frames, fadeOutUs = 1_000_000, fadeEndUs = 3_000_000,
                ),
                VideoEffectConfig(null, null, 24, frames),
            )
        )
        val effects = listOf<Effect>(ended)

        val resolved = resolveOpenEndedVideoEffectFades(effects) {
            error("The end of the video is not needed")
        }

        assertSame(effects, resolved)
    }
}
