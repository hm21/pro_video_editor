package com.example.pro_video_editor_example

import ch.waio.pro_video_editor.effects.CustomClipTransitionDirection
import ch.waio.pro_video_editor.effects.CustomClipTransitionFrame
import ch.waio.pro_video_editor.effects.CustomClipTransitionRenderer
import ch.waio.pro_video_editor.effects.CustomClipTransitions
import ch.waio.pro_video_editor.effects.CustomVideoEffectShader

/**
 * Custom clip transitions of the example app, which
 * `integration_test/custom_clip_transition_test.dart` renders.
 */
object ExampleClipTransitions {
    /**
     * Opens the incoming clip like a blind: `count` (default 8) slats that each
     * widen in the transition's direction.
     */
    const val BLINDS = "example.blinds"

    fun register() {
        CustomClipTransitions.register(BLINDS) { params -> BlindsTransition(params) }
    }
}

private class BlindsTransition(params: Map<String, Any?>) : CustomClipTransitionRenderer() {
    private val count = (params["count"] as? Number)?.toFloat() ?: 8f

    private val shader = CustomVideoEffectShader(
        """
        precision highp float;
        uniform sampler2D uOutgoing;
        uniform sampler2D uIncoming;
        uniform vec3 uAxis;
        uniform float uCount;
        uniform float uProgress;
        varying vec2 vTexCoord;
        void main() {
          // 0 to 1 along the direction the slats open in.
          float along = dot(vec3(vTexCoord, 1.0), uAxis);
          bool open = fract(along * uCount) < uProgress;
          gl_FragColor = open
              ? texture2D(uIncoming, vTexCoord)
              : texture2D(uOutgoing, vTexCoord);
        }
        """.trimIndent()
    )

    override fun render(frame: CustomClipTransitionFrame) {
        shader.use()
        shader.setTexture("uOutgoing", frame.outgoingTextureId, 0)
        shader.setTexture("uIncoming", frame.incomingTextureId, 1)
        shader.setFloats(
            "uAxis",
            // The textures' origin is at the bottom left.
            when (frame.direction) {
                CustomClipTransitionDirection.LEFT -> floatArrayOf(-1f, 0f, 1f)
                CustomClipTransitionDirection.RIGHT -> floatArrayOf(1f, 0f, 0f)
                CustomClipTransitionDirection.UP -> floatArrayOf(0f, 1f, 0f)
                CustomClipTransitionDirection.DOWN -> floatArrayOf(0f, -1f, 1f)
            }
        )
        shader.setFloat("uCount", count)
        shader.setFloat("uProgress", frame.progress)
        shader.draw()
    }

    override fun release() {
        shader.release()
    }
}
