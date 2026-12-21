package ch.waio.pro_video_editor.src.features.render.helpers

import kotlin.test.Test
import kotlin.test.assertEquals

internal class LayerGlassEffectTest {

    @Test
    fun aLayerAtRestKeepsItsOptics() {
        assertEquals(1.0, LayerGlassEffect.layerScale(1f, 1f, 1f, 1f), 1e-6)
        // A raster below the layout size is scaled back up while it rests.
        assertEquals(1.0, LayerGlassEffect.layerScale(2f, 2.01f, 2f, 2.01f), 1e-6)
    }

    @Test
    fun theOpticsFollowAnAnimatedScale() {
        assertEquals(0.5, LayerGlassEffect.layerScale(1f, 1f, 2f, 2f), 1e-6)
        assertEquals(0.0, LayerGlassEffect.layerScale(0f, 0f, 1f, 1f), 1e-6)
        // A flip mirrors an axis, which turns its scale negative.
        assertEquals(1.5, LayerGlassEffect.layerScale(-1.5f, 1.5f, 1f, 1f), 1e-6)
    }
}
