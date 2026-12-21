package ch.waio.pro_video_editor.src.features.render.models

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertSame

internal class LayerGlassConfigTest {

    @Test
    fun aLayerWithoutGlassIsDrawnAsAnImage() {
        assertNull(LayerGlassConfig.fromMap(null))
    }

    @Test
    fun parsesTheOptics() {
        assertEquals(
            LayerGlassConfig(refraction = -16.0, bevel = 6.0, blur = 1.5, dispersion = 0.05),
            LayerGlassConfig.fromMap(
                mapOf("refraction" to -16, "bevel" to 6, "blur" to 1.5, "dispersion" to 0.05)
            ),
        )
    }

    @Test
    fun anIncompleteGlassNeverShowsItsMap() {
        // Drawing the map instead would put a red and green shape on the video.
        assertEquals(
            LayerGlassConfig(refraction = 0.0, bevel = 1.0, blur = 0.0, dispersion = 1.0),
            LayerGlassConfig.fromMap(
                mapOf("refraction" to Double.NaN, "bevel" to -3, "blur" to -1, "dispersion" to 4)
            ),
        )
    }

    @Test
    fun theLengthsGrowWithTheFrameAndTheDispersionStays() {
        val glass = LayerGlassConfig(refraction = -16.0, bevel = 6.0, blur = 1.5, dispersion = 0.05)

        assertSame(glass, glass.scaled(1.0))
        assertEquals(
            LayerGlassConfig(refraction = -8.0, bevel = 3.0, blur = 0.75, dispersion = 0.05),
            glass.scaled(0.5),
        )
    }
}
