package com.example.pro_video_editor_example

import android.opengl.GLES20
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

    /** Adds both clips up with blending, which it leaves on, as GL code often does. */
    const val ADDITIVE = "example.additive"

    /** Fails with an [Error], which `TODO()` throws, once it draws. */
    const val UNFINISHED = "example.unfinished"

    fun register() {
        CustomClipTransitions.register(BLINDS) { params -> BlindsTransition(params) }
        CustomClipTransitions.register(ADDITIVE) { AdditiveTransition() }
        CustomClipTransitions.register(UNFINISHED) { UnfinishedTransition() }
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

private class AdditiveTransition : CustomClipTransitionRenderer() {
    private val shader = CustomVideoEffectShader(
        """
        precision highp float;
        uniform sampler2D uFrame;
        uniform float uShare;
        varying vec2 vTexCoord;
        void main() {
          gl_FragColor = vec4(texture2D(uFrame, vTexCoord).rgb * uShare, 1.0);
        }
        """.trimIndent()
    )

    override fun render(frame: CustomClipTransitionFrame) {
        GLES20.glEnable(GLES20.GL_BLEND)
        GLES20.glBlendFunc(GLES20.GL_ONE, GLES20.GL_ONE)
        draw(frame.outgoingTextureId, 1f - frame.progress)
        draw(frame.incomingTextureId, frame.progress)
    }

    private fun draw(textureId: Int, share: Float) {
        shader.use()
        shader.setTexture("uFrame", textureId, 0)
        shader.setFloat("uShare", share)
        shader.draw()
    }

    override fun release() = shader.release()
}

private class UnfinishedTransition : CustomClipTransitionRenderer() {
    override fun render(frame: CustomClipTransitionFrame): Unit = TODO("draw the transition")
}
