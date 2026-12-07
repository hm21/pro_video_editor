// Limits the glow of a masked effect to its shape, for `VideoEffectPreview`:
// the halo times the matte, so outside the shape the screen blend leaves the
// picture as it is.

#include <flutter/runtime_effect.glsl>

// Engine-set: the size of the bound texture. Must be the first uniform.
uniform vec2 uSize;

// Engine-set: the filter input, the halo.
uniform sampler2D uTexture;

// The shape, stretched over the preview: its alpha is how much of the halo
// shows at each pixel.
uniform sampler2D uMatte;

out vec4 fragColor;

void main() {
  vec2 uv = FlutterFragCoord().xy / uSize;
  vec2 texUv = uv;
// Impeller's OpenGLES backend hands the texture over y-flipped.
#ifdef IMPELLER_TARGET_OPENGLES
  texUv.y = 1.0 - texUv.y;
#endif
  fragColor = texture(uTexture, texUv) * texture(uMatte, uv).a;
}
