package ch.waio.pro_video_editor.src.features.render.models

import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * A horizontal slice of the frame that is shifted sideways.
 *
 * Mirrors the Dart `VideoEffectBand`. [top] and [bottom] are fractions of the
 * frame height from the top edge, [shift] a fraction of its width; positive
 * moves the content right.
 */
data class VideoEffectBand(val top: Double, val bottom: Double, val shift: Double)

/**
 * The pixel operations of one frame of a video effect.
 *
 * Mirrors the Dart `VideoEffectFrame`, which defines what every field means.
 * Dart decides what an effect looks like at each point in time and sends the
 * result as a table of these; this side only applies them. The per-pixel
 * definition is [ch.waio.pro_video_editor.src.features.render.helpers.VideoEffectMath].
 */
data class VideoEffectFrame(
    val pixelSize: Double = 0.0,
    val rgbShift: Double = 0.0,
    val scanlines: Double = 0.0,
    val scanlinePeriod: Double = 0.0,
    val noise: Double = 0.0,
    val noiseCellSize: Double = 0.0,
    val noiseOffsetX: Int = 0,
    val noiseOffsetY: Int = 0,
    val bands: List<VideoEffectBand> = emptyList(),
    val sepia: Double = 0.0,
    val brightness: Double = 0.0,
    val invert: Double = 0.0,
    val flash: Double = 0.0,
    val vignette: Double = 0.0,
    val vignetteRadius: Double = 0.0,
    val zoom: Double = 0.0,
    val offsetX: Double = 0.0,
    val offsetY: Double = 0.0,
    val mirrorX: Double = 0.0,
    val mirrorY: Double = 0.0,
    val tiles: Int = 0,
    val waveAmplitude: Double = 0.0,
    val wavePeriod: Double = 0.0,
    val wavePhase: Double = 0.0,
    val glow: Double = 0.0,
    val glowThreshold: Double = 0.0,
    val glowRadius: Double = 0.0,
) {
    /** Whether the frame leaves the picture unchanged. */
    val isIdentity: Boolean
        get() = pixelSize <= 0.0 && rgbShift == 0.0 && scanlines <= 0.0 &&
            noise <= 0.0 && bands.all { it.shift == 0.0 || it.bottom <= it.top } &&
            sepia <= 0.0 && brightness == 0.0 && invert <= 0.0 && flash <= 0.0 &&
            vignette <= 0.0 && !hasTransform && tiles < 2 && !hasWave && glow <= 0.0

    /** Whether the second geometry stage zooms, moves or mirrors the picture. */
    val hasTransform: Boolean
        get() = zoom > 0.0 || offsetX != 0.0 || offsetY != 0.0 || mirrorX > 0.0 || mirrorY > 0.0

    /** Whether the first geometry stage bends the rows. */
    val hasWave: Boolean
        get() = waveAmplitude != 0.0 && wavePeriod > 0.0

    /** How far the wave bends the rows, or 0 while it is off. */
    private val waveStrength: Double
        get() = if (hasWave) abs(waveAmplitude) else 0.0

    /**
     * Combines two frames of overlapping effects, exactly as the Dart
     * `VideoEffectFrame.merge` does.
     */
    fun merge(other: VideoEffectFrame): VideoEffectFrame {
        if (other.isIdentity) return this
        if (isIdentity) return other
        val strongerScanlines = if (other.scanlines > scanlines) other else this
        val strongerNoise = if (other.noise > noise) other else this
        val strongerVignette = if (other.vignette > vignette) other else this
        val strongerWave = if (other.waveStrength > waveStrength) other else this
        val strongerGlow = if (other.glow > glow) other else this
        return VideoEffectFrame(
            pixelSize = max(pixelSize, other.pixelSize),
            rgbShift = rgbShift + other.rgbShift,
            scanlines = strongerScanlines.scanlines,
            scanlinePeriod = strongerScanlines.scanlinePeriod,
            noise = strongerNoise.noise,
            noiseCellSize = strongerNoise.noiseCellSize,
            noiseOffsetX = strongerNoise.noiseOffsetX,
            noiseOffsetY = strongerNoise.noiseOffsetY,
            bands = (bands + other.bands).take(MAX_BANDS),
            sepia = max(sepia, other.sepia),
            brightness = brightness + other.brightness,
            invert = max(invert, other.invert),
            flash = max(flash, other.flash),
            vignette = strongerVignette.vignette,
            vignetteRadius = strongerVignette.vignetteRadius,
            zoom = zoom + other.zoom,
            offsetX = offsetX + other.offsetX,
            offsetY = offsetY + other.offsetY,
            mirrorX = max(mirrorX, other.mirrorX),
            mirrorY = max(mirrorY, other.mirrorY),
            tiles = max(tiles, other.tiles),
            waveAmplitude = strongerWave.waveAmplitude,
            wavePeriod = strongerWave.wavePeriod,
            wavePhase = strongerWave.wavePhase,
            glow = strongerGlow.glow,
            glowThreshold = strongerGlow.glowThreshold,
            glowRadius = strongerGlow.glowRadius,
        )
    }

    /**
     * This frame at [strength] of its strength, from 0, which leaves the
     * picture unchanged, to 1, this frame as it is; how an effect fades in
     * and out.
     *
     * Exactly as the Dart `VideoEffectFrame.faded`: every amount is scaled,
     * what only shapes an operation stays, and so do the [tiles]. This frame
     * itself from 1 up, [NONE] at 0, below and for NaN.
     */
    fun faded(strength: Double): VideoEffectFrame {
        if (strength >= 1.0) return this
        if (!(strength > 0.0)) return NONE
        return VideoEffectFrame(
            pixelSize = pixelSize * strength,
            rgbShift = rgbShift * strength,
            scanlines = scanlines * strength,
            scanlinePeriod = scanlinePeriod,
            noise = noise * strength,
            noiseCellSize = noiseCellSize,
            noiseOffsetX = noiseOffsetX,
            noiseOffsetY = noiseOffsetY,
            bands = bands.map { it.copy(shift = it.shift * strength) },
            sepia = sepia * strength,
            brightness = brightness * strength,
            invert = invert * strength,
            flash = flash * strength,
            vignette = vignette * strength,
            vignetteRadius = vignetteRadius,
            zoom = zoom * strength,
            offsetX = offsetX * strength,
            offsetY = offsetY * strength,
            mirrorX = mirrorX * strength,
            mirrorY = mirrorY * strength,
            tiles = tiles,
            waveAmplitude = waveAmplitude * strength,
            wavePeriod = wavePeriod,
            wavePhase = wavePhase,
            glow = glow * strength,
            glowThreshold = glowThreshold,
            glowRadius = glowRadius,
        )
    }

    companion object {
        /** The most bands a frame carries. */
        const val MAX_BANDS = 4

        /** The most times [tiles] repeats the picture across and down. */
        const val MAX_TILES = 2

        /** The straight segments each wave is drawn with. */
        const val WAVE_SEGMENTS = 16

        /** The shortest wave period drawn, as a fraction of the frame height. */
        const val MIN_WAVE_PERIOD = 0.1

        /** Where the tone values start in a frame of the table, after the bands. */
        private const val TONE_OFFSET = 9 + MAX_BANDS * 3

        /** Where the geometry values start in a frame of the table, after the tones. */
        private const val GEOMETRY_OFFSET = TONE_OFFSET + 6

        /** Where the glow values start in a frame of the table, after the geometry. */
        private const val GLOW_OFFSET = GEOMETRY_OFFSET + 9

        /** Values per frame in the table Dart sends. */
        const val STRIDE = GLOW_OFFSET + 3

        /** A frame that leaves the picture unchanged. */
        val NONE = VideoEffectFrame()

        /** Reads the frame that starts at [offset] of a Dart-built table. */
        fun fromArray(values: DoubleArray, offset: Int): VideoEffectFrame {
            val bandCount = values[offset + 8].toInt().coerceIn(0, MAX_BANDS)
            return VideoEffectFrame(
                pixelSize = values[offset],
                rgbShift = values[offset + 1],
                scanlines = values[offset + 2],
                scanlinePeriod = values[offset + 3],
                noise = values[offset + 4],
                noiseCellSize = values[offset + 5],
                noiseOffsetX = values[offset + 6].toInt(),
                noiseOffsetY = values[offset + 7].toInt(),
                bands = List(bandCount) { i ->
                    VideoEffectBand(
                        top = values[offset + 9 + i * 3],
                        bottom = values[offset + 10 + i * 3],
                        shift = values[offset + 11 + i * 3],
                    )
                },
                sepia = values[offset + TONE_OFFSET],
                brightness = values[offset + TONE_OFFSET + 1],
                invert = values[offset + TONE_OFFSET + 2],
                flash = values[offset + TONE_OFFSET + 3],
                vignette = values[offset + TONE_OFFSET + 4],
                vignetteRadius = values[offset + TONE_OFFSET + 5],
                zoom = values[offset + GEOMETRY_OFFSET],
                offsetX = values[offset + GEOMETRY_OFFSET + 1],
                offsetY = values[offset + GEOMETRY_OFFSET + 2],
                mirrorX = values[offset + GEOMETRY_OFFSET + 3],
                mirrorY = values[offset + GEOMETRY_OFFSET + 4],
                tiles = values[offset + GEOMETRY_OFFSET + 5].roundToInt(),
                waveAmplitude = values[offset + GEOMETRY_OFFSET + 6],
                wavePeriod = values[offset + GEOMETRY_OFFSET + 7],
                wavePhase = values[offset + GEOMETRY_OFFSET + 8],
                glow = values[offset + GLOW_OFFSET],
                glowThreshold = values[offset + GLOW_OFFSET + 1],
                glowRadius = values[offset + GLOW_OFFSET + 2],
            )
        }
    }
}

/**
 * One video effect: a looping table of [VideoEffectFrame]s, played back at
 * [frameRate] from [startUs] until [endUs] (exclusive), faded in over
 * [fadeInUs] and out over [fadeOutUs], and scaled by [strengthCurve].
 *
 * Mirrors the Dart `VideoEffect`, whose `frameAt` picks the same frame for the
 * same time, so a preview and this render agree.
 *
 * The fades span the effect's own window, from [startUs] to [fadeEndUs]. Where
 * that is null the window runs to the end of the video, [videoEndUs], once
 * [withVideoEnd] has told it; without it the effect does not fade out. A
 * triggered effect's [endUs] is where its table ends, which can come before
 * its window does, so the two ends are kept apart.
 *
 * The [strengthCurve], the Dart `VideoEffect.strengthCurve`, gives the share
 * of the effect's strength at each time on the render timeline, the same
 * piecewise straight line as a [VolumeCurve]; null keeps it at full strength.
 *
 * With a [shapeMask] the effect only changes the picture inside the shape, or
 * outside it when inverted; see [maskGroups].
 */
class VideoEffectConfig(
    val startUs: Long?,
    val endUs: Long?,
    val frameRate: Int,
    val frames: List<VideoEffectFrame>,
    val fadeInUs: Long = 0L,
    val fadeOutUs: Long = 0L,
    val fadeEndUs: Long? = null,
    val videoEndUs: Long? = null,
    val strengthCurve: VolumeCurve? = null,
    val shapeMask: ShapeMaskConfig? = null,
) {
    /**
     * Whether the effect fades and its window runs to the end of the video,
     * which [withVideoEnd] has not told it yet.
     */
    val needsVideoEnd: Boolean
        get() = (fadeInUs > 0L || fadeOutUs > 0L) && fadeEndUs == null && videoEndUs == null

    /** A copy whose window runs to [videoEndUs] where it has no end of its own. */
    fun withVideoEnd(videoEndUs: Long): VideoEffectConfig = VideoEffectConfig(
        startUs = startUs,
        endUs = endUs,
        frameRate = frameRate,
        frames = frames,
        fadeInUs = fadeInUs,
        fadeOutUs = fadeOutUs,
        fadeEndUs = fadeEndUs,
        videoEndUs = videoEndUs,
        strengthCurve = strengthCurve,
        shapeMask = shapeMask,
    )

    /** The frame at [timeUs] on the render timeline, or null when inactive. */
    fun frameAt(timeUs: Long): VideoEffectFrame? {
        if (frames.isEmpty()) return null
        if (startUs != null && timeUs < startUs) return null
        if (endUs != null && timeUs >= endUs) return null
        val localUs = max(0L, timeUs - (startUs ?: 0L))
        val bucket = localUs * frameRate / 1_000_000L
        val frame = frames[(bucket % frames.size).toInt()]
        val curve = strengthCurve
        if (fadeInUs <= 0L && fadeOutUs <= 0L && curve == null) return frame
        val windowEndUs = fadeEndUs ?: videoEndUs
        val fade = fadeAt(
            localUs = localUs,
            fadeInUs = fadeInUs,
            fadeOutUs = fadeOutUs,
            windowUs = windowEndUs?.let { it - (startUs ?: 0L) },
        )
        // As the Dart `frameAt`: the fades times the curve at this time.
        return frame.faded(fade * (curve?.volumeAt(timeUs.toDouble()) ?: 1.0))
    }

    companion object {
        /** The combined frame of every effect active at [timeUs]. */
        fun resolve(effects: List<VideoEffectConfig>, timeUs: Long): VideoEffectFrame {
            var frame = VideoEffectFrame.NONE
            for (effect in effects) {
                val next = effect.frameAt(timeUs) ?: continue
                frame = frame.merge(next)
            }
            return frame
        }

        /**
         * [effects] grouped into the pictures they are drawn as, as the Dart
         * `videoEffectMaskGroupsOf` groups them: the effects without a mask
         * first, always, even when there are none, then one group per mask
         * and start, in the order the first effect of each appears. A group's
         * effects combine as [resolve] combines them, and its mask's
         * keyframes are timed from its start.
         */
        fun maskGroups(effects: List<VideoEffectConfig>): List<VideoEffectMaskGroup> {
            val unmasked = mutableListOf<VideoEffectConfig>()
            val masked = LinkedHashMap<Pair<ShapeMaskConfig, Long>, MutableList<VideoEffectConfig>>()
            for (effect in effects) {
                val mask = effect.shapeMask
                if (mask == null) {
                    unmasked += effect
                } else {
                    masked.getOrPut(mask to (effect.startUs ?: 0L)) { mutableListOf() } += effect
                }
            }
            return listOf(VideoEffectMaskGroup(null, 0L, unmasked)) +
                masked.map { (key, group) -> VideoEffectMaskGroup(key.first, key.second, group) }
        }

        /**
         * How far an effect's fades let it through [localUs] into its window,
         * from 0 (nothing) to 1 (its full strength).
         *
         * The same arithmetic, in the same order, as the Dart
         * `videoEffectFadeAt`, so the export fades every frame exactly as the
         * preview does: negative fades count as none, without a [windowUs]
         * that has a length only [fadeInUs] applies, fades longer than the
         * window together shrink in proportion until they fit it, and each
         * fade follows a smoothstep. Exactly 1 without fades and between them.
         */
        fun fadeAt(localUs: Long, fadeInUs: Long, fadeOutUs: Long, windowUs: Long?): Double {
            var fadeIn = max(0L, fadeInUs).toDouble()
            var fadeOut = max(0L, fadeOutUs).toDouble()
            val window = windowUs?.toDouble()
            if (window == null || window <= 0.0) {
                fadeOut = 0.0
            } else if (fadeIn + fadeOut > window) {
                val scale = window / (fadeIn + fadeOut)
                fadeIn *= scale
                fadeOut *= scale
            }
            if (fadeIn <= 0.0 && fadeOut <= 0.0) return 1.0
            val t = localUs.toDouble()
            var x = 1.0
            if (fadeIn > 0.0) x = min(x, t / fadeIn)
            if (fadeOut > 0.0 && window != null) x = min(x, (window - t) / fadeOut)
            x = min(max(x, 0.0), 1.0)
            return x * x * (3 - 2 * x)
        }

        /**
         * Parses one entry of the `effects` argument, or null when it carries no
         * usable table.
         */
        fun fromMap(map: Map<String, Any?>): VideoEffectConfig? {
            val stride = (map["stride"] as? Number)?.toInt() ?: return null
            if (stride != VideoEffectFrame.STRIDE) return null
            val values: DoubleArray = when (val raw = map["frames"]) {
                is DoubleArray -> raw
                is List<*> -> raw.map { (it as Number).toDouble() }.toDoubleArray()
                else -> return null
            }
            val count = values.size / stride
            if (count == 0) return null
            return VideoEffectConfig(
                startUs = (map["startUs"] as? Number)?.toLong(),
                endUs = (map["endUs"] as? Number)?.toLong(),
                frameRate = max(1, (map["frameRate"] as? Number)?.toInt() ?: 24),
                frames = List(count) { VideoEffectFrame.fromArray(values, it * stride) },
                fadeInUs = (map["fadeInUs"] as? Number)?.toLong() ?: 0L,
                fadeOutUs = (map["fadeOutUs"] as? Number)?.toLong() ?: 0L,
                fadeEndUs = (map["fadeEndUs"] as? Number)?.toLong(),
                strengthCurve = VolumeCurve.fromChannel(map["strengthCurve"]),
                shapeMask = ShapeMaskConfig.from(map["shapeMask"]),
            )
        }
    }
}

/**
 * Video effects drawn as one picture: all without a mask, or all limited to
 * [mask], whose keyframes are timed from [originUs]; see
 * [VideoEffectConfig.maskGroups].
 */
class VideoEffectMaskGroup(
    val mask: ShapeMaskConfig?,
    val originUs: Long,
    val effects: List<VideoEffectConfig>,
)
