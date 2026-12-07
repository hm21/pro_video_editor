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
// Before Flutter 3.47, Impeller's OpenGLES backend stored render targets, the
// halo and the matte alike, bottom-up.
#if defined(IMPELLER_TARGET_OPENGLES) && !defined(IMPELLER_OPENGLES_UNFLIPPED_DEPRECATED)
  uv.y = 1.0 - uv.y;
#endif
  fragColor = texture(uTexture, uv) * texture(uMatte, uv).a;
}
