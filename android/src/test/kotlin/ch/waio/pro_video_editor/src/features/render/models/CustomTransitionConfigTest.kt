package ch.waio.pro_video_editor.src.features.render.models

import ch.waio.pro_video_editor.effects.CustomClipTransitionDirection
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

/** How a Dart `ClipTransition.custom` arrives on Android. */
internal class CustomTransitionConfigTest {

    @Test
    fun readsTheIdAndParamsAndOverlapsTheClips() {
        val config = TransitionConfig.fromMap(
            mapOf(
                "type" to "custom", "id" to "my.ripple", "params" to mapOf("rings" to 3),
                "durationUs" to 500_000, "curve" to "easeOut", "direction" to "up",
            )
        )!!

        assertEquals(CustomClipTransitionConfig("my.ripple", mapOf("rings" to 3)), config.custom)
        assertTrue(config.isOverlap)
    }

    @Test
    fun aBuiltInTransitionHasNoCustomPart() {
        val config = TransitionConfig.fromMap(mapOf("type" to "push", "durationUs" to 500_000))!!

        assertNull(config.custom)
    }

    @Test
    fun namesTheDirectionsAsDartDoes() {
        assertEquals(
            CustomClipTransitionDirection.entries,
            listOf("left", "right", "up", "down").map(CustomClipTransitionDirection::fromName),
        )
    }
}
