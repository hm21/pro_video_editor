package ch.waio.pro_video_editor.effects

import kotlin.test.Test
import kotlin.test.assertNotNull
import kotlin.test.assertNull

internal class ShapeMaskEffectBlendTest {

    // A player may parse its effects off the GL thread; the blend compiles
    // its shader only when it first draws. Without a GL context here, a
    // shader compiled right away would fail.
    @Test
    fun fromMap_needsNoGlContext() {
        val blend = ShapeMaskEffectBlend.fromMap(mapOf("shape" to "heart", "x" to 0.3))
        assertNotNull(blend)
        blend.release()
    }

    @Test
    fun fromMap_isNullWithoutAMask() {
        assertNull(ShapeMaskEffectBlend.fromMap(null))
    }
}
