package ch.waio.pro_video_editor.src.features.render.helpers

import kotlin.math.log10
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull

/** Pins that the ceiling only ever turns a mix down, and by how much. */
internal class LoudnessCeilingTest {

    @Test
    fun `turns a louder mix down to the ceiling`() {
        val gain = assertNotNull(LoudnessCeiling.gainFor(loudness = -8.0, maxLoudness = -14.0))

        assertEquals(-6.0, 20 * log10(gain.toDouble()), 1e-4)
    }

    @Test
    fun `leaves a mix at or under the ceiling as it is`() {
        assertNull(LoudnessCeiling.gainFor(loudness = -14.0, maxLoudness = -14.0))
        assertNull(LoudnessCeiling.gainFor(loudness = -30.0, maxLoudness = -14.0))
    }

    @Test
    fun `leaves a mix that only rounds above the ceiling as it is`() {
        assertNull(LoudnessCeiling.gainFor(loudness = -13.95, maxLoudness = -14.0))
        assertNotNull(LoudnessCeiling.gainFor(loudness = -13.8, maxLoudness = -14.0))
    }

    @Test
    fun `leaves silence as it is`() {
        assertNull(LoudnessCeiling.gainFor(Double.NEGATIVE_INFINITY, maxLoudness = -14.0))
        assertNull(LoudnessCeiling.gainFor(Double.NaN, maxLoudness = -14.0))
    }
}
