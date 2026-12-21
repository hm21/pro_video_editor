package ch.waio.pro_video_editor.src.features.render.helpers

import android.content.Context
import android.opengl.GLES20
import androidx.media3.common.VideoFrameProcessingException
import androidx.media3.common.util.GlProgram
import androidx.media3.common.util.Size
import androidx.media3.common.util.UnstableApi
import androidx.media3.effect.BaseGlShaderProgram
import androidx.media3.effect.BitmapOverlay
import androidx.media3.effect.GlEffect
import androidx.media3.effect.GlShaderProgram
import ch.waio.pro_video_editor.src.features.render.models.LayerGlassConfig
import kotlin.math.abs
import kotlin.math.sqrt

/**
 * An image layer made of glass: the frame composed so far — the video and every
 * image layer before this one — shows through it, bent where the glass changes
 * its thickness.
 *
 * [map] is the overlay the layer would otherwise be drawn as, so the glass lands
 * exactly where that overlay would, animated and turned alike; see
 * [CensorMaskPlacement]. Its red channel is where the glass is and its green one
 * how thick it is. The slope of the thickness is measured across the frame's
 * pixels, so the shader never has to know how the layer is turned.
 *
 * [restScaleX] and [restScaleY] are the overlay's scale while no animation or
 * keyframe resizes the layer; the optics grow and shrink with it.
 *
 * `ApplyLayerGlass.swift` and the editor's preview compute the same formula.
 */
@UnstableApi
internal class LayerGlassEffect(
    private val map: BitmapOverlay,
    private val glass: LayerGlassConfig,
    private val restScaleX: Float,
    private val restScaleY: Float,
) : GlEffect {

    override fun toGlShaderProgram(context: Context, useHdr: Boolean): GlShaderProgram {
        if (useHdr) {
            // An ES 2.0 SDR program, like the censor and the blend modes.
            // RenderVideo pre-transcodes HDR sources whenever there are image
            // layers, so this guards that gate rather than an expected path.
            throw VideoFrameProcessingException("A glass layer does not support HDR input")
        }
        return GlassShaderProgram()
    }

    @UnstableApi
    private inner class GlassShaderProgram :
        BaseGlShaderProgram(/* useHighPrecisionColorComponents= */ false, /* texturePoolCapacity= */ 1) {

        private val program = GlProgram(VideoEffectGlow.VERTEX_SHADER, SHADER)

        private var width = 0
        private var height = 0

        override fun configure(inputWidth: Int, inputHeight: Int): Size {
            width = inputWidth
            height = inputHeight
            map.configure(Size(inputWidth, inputHeight))
            return Size(inputWidth, inputHeight)
        }

        override fun drawFrame(inputTexId: Int, presentationTimeUs: Long) {
            try {
                val settings = map.getOverlaySettings(presentationTimeUs)
                val mapTexId = map.getTextureId(presentationTimeUs)
                val placement = CensorMaskPlacement.of(
                    settings, map.getTextureSize(presentationTimeUs),
                    frameWidth = width, frameHeight = height,
                )
                // Nothing is bent while the layer is faded out, scaled down to
                // nothing or wholly off the frame; the shader then copies the
                // frame without dividing by the zero extent.
                val alpha = if (placement.coversFrame()) settings.alphaScale else 0f
                val optics = glass.scaled(
                    layerScale(
                        settings.scale.first, settings.scale.second, restScaleX, restScaleY
                    )
                )

                program.use()
                program.setSamplerTexIdUniform("uPicture", inputTexId, 0)
                program.setSamplerTexIdUniform("uMap", mapTexId, 1)
                program.setFloatsUniform(
                    "uPictureSize", floatArrayOf(width.toFloat(), height.toFloat())
                )
                program.setFloatsUniform("uMapOrigin", placement.origin)
                program.setFloatsUniform("uMapExtent", placement.extent)
                program.setFloatUniform("uMapRotation", placement.rotation)
                program.setFloatUniform("uMapAspect", placement.aspect)
                program.setFloatUniform("uAlpha", alpha)
                program.setFloatsUniform(
                    "uGlass",
                    floatArrayOf(
                        optics.refraction.toFloat(),
                        optics.bevel.toFloat(),
                        optics.blur.toFloat(),
                        optics.dispersion.toFloat(),
                    )
                )
                DownscaledGaussian.draw(program)
                // The map was bound on a later unit; hand the first back active.
                GLES20.glActiveTexture(GLES20.GL_TEXTURE0)
            } catch (e: Exception) {
                throw VideoFrameProcessingException(e, presentationTimeUs)
            }
        }

        override fun release() {
            super.release()
            try {
                // The overlay owns its texture, as it would inside an
                // OverlayEffect, whose program releases it the same way.
                map.release()
            } catch (e: Exception) {
                throw VideoFrameProcessingException(e)
            } finally {
                try {
                    program.delete()
                } catch (e: Exception) {
                    throw VideoFrameProcessingException(e)
                }
            }
        }
    }

    internal companion object {
        /**
         * How large a layer drawn at [scaleX] by [scaleY] is, next to the same
         * layer at rest: the mean of both axes by area, so a squash that keeps
         * the area keeps the optics.
         */
        fun layerScale(scaleX: Float, scaleY: Float, restX: Float, restY: Float): Double {
            val rest = abs(restX * restY)
            return if (rest > 0f) sqrt(abs(scaleX * scaleY) / rest).toDouble() else 1.0
        }

        // The map at a pixel, in GL's bottom-up pixel space, placed on the
        // overlay quad as the censor mask is (see LayerCensorEffect). The
        // texture holds straight alpha, which is 1 on the map itself and 0 in
        // the corners a turned layer leaves empty. Outside the quad there is no
        // glass at all.
        //
        // The slope is the difference across `reach` pixels on either side.
        // A straight edge blurred by the bevel has the slope
        // 1 / (bevel * sqrt(2 * pi)), which the bend is measured against.
        private const val SHADER = VideoEffectGlow.PRECISION +
            "uniform sampler2D uPicture;\n" +
            "uniform vec2 uPictureSize;\n" +
            "uniform sampler2D uMap;\n" +
            "uniform vec2 uMapOrigin;\n" +
            "uniform vec2 uMapExtent;\n" +
            "uniform float uMapRotation;\n" +
            "uniform float uMapAspect;\n" +
            "uniform float uAlpha;\n" +
            "uniform vec4 uGlass;\n" +
            "vec4 mapAt(vec2 p) {\n" +
            "  vec2 v = (2.0 * p / uPictureSize - 1.0 - uMapOrigin) / uMapExtent;\n" +
            "  if (uMapRotation != 0.0) {\n" +
            "    float c = cos(uMapRotation);\n" +
            "    float s = sin(uMapRotation);\n" +
            "    vec2 q = vec2(v.x * uMapAspect, v.y);\n" +
            "    v = vec2((c * q.x + s * q.y) / uMapAspect, c * q.y - s * q.x);\n" +
            "  }\n" +
            "  vec2 st = vec2(0.5 * v.x + 0.5, 0.5 - 0.5 * v.y);\n" +
            "  if (st.x < 0.0 || st.x > 1.0 || st.y < 0.0 || st.y > 1.0) return vec4(0.0);\n" +
            "  return texture2D(uMap, st);\n" +
            "}\n" +
            "vec3 pictureAt(vec2 p) {\n" +
            "  return texture2D(uPicture, clamp(p / uPictureSize, 0.0, 1.0)).rgb;\n" +
            "}\n" +
            "void main() {\n" +
            "  vec2 p = floor(gl_FragCoord.xy) + 0.5;\n" +
            "  vec4 picture = texture2D(uPicture, p / uPictureSize);\n" +
            "  gl_FragColor = picture;\n" +
            "  if (uAlpha <= 0.0) return;\n" +
            "  vec4 here = mapAt(p);\n" +
            "  float cover = here.r * here.a * uAlpha;\n" +
            "  if (cover <= 0.0) return;\n" +
            "  float reach = max(1.0, uGlass.y * 0.35);\n" +
            "  vec2 slope = vec2(\n" +
            "      mapAt(p + vec2(reach, 0.0)).g - mapAt(p - vec2(reach, 0.0)).g,\n" +
            "      mapAt(p + vec2(0.0, reach)).g - mapAt(p - vec2(0.0, reach)).g) / (2.0 * reach);\n" +
            "  vec2 bend = slope * uGlass.y * 2.5066 * uGlass.x;\n" +
            "  vec3 seen = vec3(0.0);\n" +
            "  for (int i = 0; i < 9; i++) {\n" +
            "    float angle = float(i) * 0.7853982;\n" +
            "    vec2 at = p;\n" +
            "    float weight = 0.2;\n" +
            "    if (i < 8) {\n" +
            "      at += vec2(cos(angle), sin(angle)) * uGlass.z;\n" +
            "      weight = 0.1;\n" +
            "    }\n" +
            "    seen += weight * vec3(\n" +
            "        pictureAt(at + bend * (1.0 - uGlass.w)).r,\n" +
            "        pictureAt(at + bend).g,\n" +
            "        pictureAt(at + bend * (1.0 + uGlass.w)).b);\n" +
            "  }\n" +
            "  gl_FragColor = vec4(mix(picture.rgb, seen, cover), picture.a);\n" +
            "}"
    }
}
