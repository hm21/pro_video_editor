package ch.waio.pro_video_editor.src.features.render.helpers

import ch.waio.pro_video_editor.src.features.render.models.LayerAudioVisualizerConfig
import kotlin.math.PI
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sin
import kotlin.math.sqrt
import kotlin.math.tan

/*
 * The shapes of an audio visualizer, computed exactly as the Dart
 * `audioVisualizerShapes` computes them, so the editor's preview and the
 * export draw the same thing. Change both together.
 */

/** How much of its slot a bar fills; Dart `audioVisualizerBarFill`. */
internal const val AUDIO_VISUALIZER_BAR_FILL = 0.7

/** The level a wave band never drops below; Dart `audioVisualizerWaveMinLevel`. */
internal const val AUDIO_VISUALIZER_WAVE_MIN_LEVEL = 0.04

/** The ring's radius against the box's circle; Dart `audioVisualizerCircleInnerRadius`. */
internal const val AUDIO_VISUALIZER_CIRCLE_INNER_RADIUS = 0.5

/** How much of its share of the ring a bar fills; Dart `audioVisualizerCircleBarFill`. */
internal const val AUDIO_VISUALIZER_CIRCLE_BAR_FILL = 0.6

/** How many blocks a full stack holds; Dart `audioVisualizerBlockRows`. */
internal const val AUDIO_VISUALIZER_BLOCK_ROWS = 12

/** How much of its row a block fills; Dart `audioVisualizerBlockRowFill`. */
internal const val AUDIO_VISUALIZER_BLOCK_ROW_FILL = 0.7

/** A block's corner radius against its shorter side; Dart `audioVisualizerBlockCornerRadius`. */
internal const val AUDIO_VISUALIZER_BLOCK_CORNER_RADIUS = 0.2

/** A silent blob's radius against the box's circle; Dart `audioVisualizerBlobRestRadius`. */
internal const val AUDIO_VISUALIZER_BLOB_REST_RADIUS = 0.5

/** How far one band moves a blob's edge; Dart `audioVisualizerBlobBulge`. */
internal const val AUDIO_VISUALIZER_BLOB_BULGE = 0.6

/** How many bands' worth of bulge a blob shares; Dart `audioVisualizerBlobBulgeBands`. */
internal const val AUDIO_VISUALIZER_BLOB_BULGE_BANDS = 8.0

/** The fewest points a blob is drawn through; Dart `audioVisualizerBlobMinPoints`. */
internal const val AUDIO_VISUALIZER_BLOB_MIN_POINTS = 6

/**
 * A rounded bar: a box with fully rounded corners of [radius], turned
 * [rotation] radians clockwise about ([pivotX], [pivotY]) of the layer's box,
 * its own coordinates measured from that point.
 */
internal data class AudioVisualizerBar(
    val left: Double,
    val top: Double,
    val right: Double,
    val bottom: Double,
    val radius: Double,
    val pivotX: Double = 0.0,
    val pivotY: Double = 0.0,
    val rotation: Double = 0.0,
)

/**
 * The shapes one set of levels fills: [bars], or the closed [outline] of a
 * wave or a blob — a start point followed by cubic Bézier curves of six
 * values each.
 */
internal class AudioVisualizerShapes(
    val bars: List<AudioVisualizerBar> = emptyList(),
    val outline: DoubleArray? = null,
)

/**
 * The shapes [style] draws for [levels], one per band from 0 to 1, in a box
 * of [width] by [height] whose top-left corner is the origin. [barFill] is how
 * much of its share a bar fills, `null` for the style's own.
 */
internal fun audioVisualizerShapes(
    style: LayerAudioVisualizerConfig.Style,
    width: Double,
    height: Double,
    levels: FloatArray,
    barFill: Double? = null,
): AudioVisualizerShapes {
    val count = levels.size
    if (count == 0 || width <= 0 || height <= 0) return AudioVisualizerShapes()
    fun level(band: Int): Double = LayerAudioVisualizerConfig.unitLevel(levels[band])

    return when (style) {
        LayerAudioVisualizerConfig.Style.BARS,
        LayerAudioVisualizerConfig.Style.MIRRORED_BARS -> {
            val slot = width / count
            val barWidth = slot * (barFill ?: AUDIO_VISUALIZER_BAR_FILL)
            // A silent bar is a dot as wide as the bar.
            val minHeight = min(barWidth, height)
            val mirrored = style == LayerAudioVisualizerConfig.Style.MIRRORED_BARS
            AudioVisualizerShapes(
                bars = List(count) { band ->
                    val barHeight = min(height, max(minHeight, level(band) * height))
                    val left = band * slot + (slot - barWidth) / 2
                    val top = if (mirrored) (height - barHeight) / 2 else height - barHeight
                    AudioVisualizerBar(
                        left = left,
                        top = top,
                        right = left + barWidth,
                        bottom = top + barHeight,
                        radius = min(barWidth, barHeight) / 2,
                    )
                }
            )
        }

        LayerAudioVisualizerConfig.Style.CIRCLE -> {
            val radius = min(width, height) / 2
            val bars = count * 2
            val ring = radius * AUDIO_VISUALIZER_CIRCLE_INNER_RADIUS
            val barWidth = min(
                2 * PI * ring / bars * (barFill ?: AUDIO_VISUALIZER_CIRCLE_BAR_FILL),
                (radius - ring) / 2,
            )
            val maxLength = max(0.0, radius - ring - barWidth)
            AudioVisualizerShapes(
                bars = List(bars) { bar ->
                    // The bands run from the top down both sides of the ring.
                    val band = if (bar < count) bar else bars - 1 - bar
                    AudioVisualizerBar(
                        left = -barWidth / 2,
                        top = -(ring + barWidth + level(band) * maxLength),
                        right = barWidth / 2,
                        bottom = -ring,
                        radius = barWidth / 2,
                        pivotX = width / 2,
                        pivotY = height / 2,
                        rotation = 2 * PI * (bar + 0.5) / bars,
                    )
                }
            )
        }

        LayerAudioVisualizerConfig.Style.WAVE ->
            AudioVisualizerShapes(outline = waveOutline(width, height, levels))

        LayerAudioVisualizerConfig.Style.BLOCKS -> {
            val slot = width / count
            val blockWidth = slot * (barFill ?: AUDIO_VISUALIZER_BAR_FILL)
            val row = height / AUDIO_VISUALIZER_BLOCK_ROWS
            val blockHeight = row * AUDIO_VISUALIZER_BLOCK_ROW_FILL
            val radius = min(blockWidth, blockHeight) * AUDIO_VISUALIZER_BLOCK_CORNER_RADIUS
            AudioVisualizerShapes(
                bars = (0 until count).flatMap { band ->
                    // A silent band keeps its lowest block.
                    val blocks = max(1, (level(band) * AUDIO_VISUALIZER_BLOCK_ROWS).roundToInt())
                    List(blocks) { block ->
                        AudioVisualizerBar(
                            left = band * slot + (slot - blockWidth) / 2,
                            top = height - block * row - (row + blockHeight) / 2,
                            right = band * slot + (slot + blockWidth) / 2,
                            bottom = height - block * row - (row - blockHeight) / 2,
                            radius = radius,
                        )
                    }
                }
            )
        }

        LayerAudioVisualizerConfig.Style.BLOB ->
            AudioVisualizerShapes(outline = blobOutline(width, height, levels))
    }
}

/**
 * The outline of a wave: a Catmull-Rom curve through one point per band along
 * the top, mirrored along the bottom.
 */
private fun waveOutline(width: Double, height: Double, levels: FloatArray): DoubleArray {
    val count = levels.size
    val middle = height / 2
    // Each point's x and its distance from the middle line, with a point of no
    // height at either edge so the wave tapers there.
    val xs = DoubleArray(count + 2)
    val amplitudes = DoubleArray(count + 2)
    xs[count + 1] = width
    for (band in 0 until count) {
        xs[band + 1] = (band + 0.5) * width / count
        amplitudes[band + 1] = max(
            AUDIO_VISUALIZER_WAVE_MIN_LEVEL,
            LayerAudioVisualizerConfig.unitLevel(levels[band]),
        ) * middle
    }

    val last = count + 1
    // The control points of the curve from point i to point i + 1, kept
    // between the middle line and the edge of the box, so the curve can
    // neither cross the middle line nor leave the box.
    fun controls(i: Int): DoubleArray {
        val before = max(0, i - 1)
        val after = min(last, i + 2)
        return doubleArrayOf(
            xs[i] + (xs[i + 1] - xs[before]) / 6,
            (amplitudes[i] + (amplitudes[i + 1] - amplitudes[before]) / 6).coerceIn(0.0, middle),
            xs[i + 1] - (xs[after] - xs[i]) / 6,
            (amplitudes[i + 1] - (amplitudes[after] - amplitudes[i]) / 6).coerceIn(0.0, middle),
        )
    }

    val outline = DoubleArray(2 + last * 12)
    outline[0] = 0.0
    outline[1] = middle
    var at = 2
    // Along the top, left to right.
    for (i in 0 until last) {
        val c = controls(i)
        for (value in doubleArrayOf(
            c[0], middle - c[1], c[2], middle - c[3], xs[i + 1], middle - amplitudes[i + 1],
        )) outline[at++] = value
    }
    // Back along the bottom, right to left, through the same control points.
    for (i in last - 1 downTo 0) {
        val c = controls(i)
        for (value in doubleArrayOf(
            c[2], middle + c[3], c[0], middle + c[1], xs[i], middle + amplitudes[i],
        )) outline[at++] = value
    }
    return outline
}

/**
 * The outline of a blob: a closed Catmull-Rom curve around the middle of the
 * box, clockwise from the top through one point per band.
 */
private fun blobOutline(width: Double, height: Double, levels: FloatArray): DoubleArray {
    val count = levels.size
    val points = max(count, AUDIO_VISUALIZER_BLOB_MIN_POINTS)
    val radius = min(width, height) / 2
    // How far a control point lies from its point on a circle of radius 1, so
    // that points of one loudness draw a round circle, and the radius that
    // keeps the control points of a full circle inside the box.
    val handle = 4.0 / 3 * tan(PI / (2 * points))
    val pull = handle / (2 * sin(2 * PI / points))
    val fullRadius = radius / sqrt(1 + handle * handle)
    val bulge = min(AUDIO_VISUALIZER_BLOB_BULGE, AUDIO_VISUALIZER_BLOB_BULGE_BANDS / count)
    var sum = 0.0
    for (level in levels) sum += LayerAudioVisualizerConfig.unitLevel(level)
    val mean = sum / count

    // Each point from the middle of the box. A band of the lower half of the
    // bands sits next to one of the upper half, so a loud bass bulges the blob
    // all around instead of on one side.
    val xs = DoubleArray(points)
    val ys = DoubleArray(points)
    for (i in 0 until points) {
        val at = i % count
        val band = if (at % 2 == 0) at / 2 else (count + 1) / 2 + at / 2
        val level = mean + bulge * (LayerAudioVisualizerConfig.unitLevel(levels[band]) - mean)
        val reach = fullRadius *
            (AUDIO_VISUALIZER_BLOB_REST_RADIUS + (1 - AUDIO_VISUALIZER_BLOB_REST_RADIUS) * level)
        val angle = 2 * PI * i / points
        xs[i] = reach * sin(angle)
        ys[i] = -reach * cos(angle)
    }

    val middleX = width / 2
    val middleY = height / 2
    val outline = DoubleArray(2 + points * 6)
    outline[0] = middleX + xs[0]
    outline[1] = middleY + ys[0]
    var at = 2
    // The control point `by` along the line between the neighbours of point
    // `i`, kept inside the circle so the curve cannot leave the box.
    fun addControl(i: Int, by: Double) {
        val before = (i + points - 1) % points
        val after = (i + 1) % points
        val x = xs[i] + (xs[after] - xs[before]) * by
        val y = ys[i] + (ys[after] - ys[before]) * by
        val distance = sqrt(x * x + y * y)
        val inside = if (distance > radius) radius / distance else 1.0
        outline[at++] = middleX + x * inside
        outline[at++] = middleY + y * inside
    }
    for (i in 0 until points) {
        val next = (i + 1) % points
        addControl(i, pull)
        addControl(next, -pull)
        outline[at++] = middleX + xs[next]
        outline[at++] = middleY + ys[next]
    }
    return outline
}
