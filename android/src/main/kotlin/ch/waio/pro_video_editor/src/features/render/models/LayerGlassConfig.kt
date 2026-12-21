package ch.waio.pro_video_editor.src.features.render.models

/**
 * Turns an image layer into glass that bends the picture beneath it instead of
 * drawing its image; see `LayerGlass` on the Dart side. Lengths are in pixels of
 * the frame the layer is laid out in.
 *
 * @property refraction How far away a straight edge shows the picture from:
 *   further inside the glass when positive, beyond its edge when negative.
 * @property bevel The standard deviation of the blur behind the map's green
 *   channel.
 * @property blur How far the picture behind the glass blurs.
 * @property dispersion How far the colors part, as a share of [refraction].
 */
data class LayerGlassConfig(
    val refraction: Double,
    val bevel: Double,
    val blur: Double = 0.0,
    val dispersion: Double = 0.0,
) {

    /** This glass for a layer whose frame is [scale] times as large. */
    fun scaled(scale: Double): LayerGlassConfig =
        if (scale == 1.0) this
        else copy(refraction = refraction * scale, bevel = bevel * scale, blur = blur * scale)

    companion object {
        /**
         * Parses the `glass` entry of an image layer, or `null` when the layer
         * has none and is drawn as an image.
         *
         * Any glass map yields glass, so a layer never shows its map instead;
         * without a usable refraction the glass leaves the picture as it is.
         */
        fun fromMap(map: Map<*, *>?): LayerGlassConfig? {
            map ?: return null
            fun number(key: String): Double =
                (map[key] as? Number)?.toDouble()?.takeIf { it.isFinite() } ?: 0.0
            return LayerGlassConfig(
                refraction = number("refraction"),
                bevel = number("bevel").takeIf { it > 0 } ?: 1.0,
                blur = number("blur").coerceAtLeast(0.0),
                dispersion = number("dispersion").coerceIn(0.0, 1.0),
            )
        }
    }
}
