package ch.waio.pro_video_editor.src.features.render.models

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertSame
import kotlin.test.assertTrue

internal class VideoEffectConfigTest {

    /** A table whose frame `i` has a pixel size of `i / 100`. */
    private fun table(count: Int): DoubleArray {
        val values = DoubleArray(count * VideoEffectFrame.STRIDE)
        for (i in 0 until count) values[i * VideoEffectFrame.STRIDE] = i / 100.0
        return values
    }

    private fun effect(
        count: Int,
        startUs: Long? = null,
        endUs: Long? = null,
        shapeMask: Map<String, Any?>? = null,
    ) = VideoEffectConfig.fromMap(
        mapOf(
            "startUs" to startUs,
            "endUs" to endUs,
            "frameRate" to 24,
            "stride" to VideoEffectFrame.STRIDE,
            "frames" to table(count),
            "shapeMask" to shapeMask,
        )
    )!!

    private val heart = mapOf("shape" to "heart", "x" to 0.3, "y" to 0.6, "invert" to true)
    private val star = mapOf("shape" to "star")

    @Test
    fun fromMap_readsTheShapeMask_andKeepsItAtTheVideosEnd() {
        val masked = effect(count = 1, shapeMask = heart)
        assertEquals(ShapeMaskConfig.from(heart), masked.shapeMask)
        assertTrue(masked.shapeMask!!.invert)
        assertEquals(masked.shapeMask, masked.withVideoEnd(5_000_000).shapeMask)
        assertNull(effect(count = 1).shapeMask)
    }

    @Test
    fun maskGroups_putsTheUnmaskedFirstThenEachMaskAndStartInOrder() {
        val starAt0 = effect(count = 1, shapeMask = star)
        val plain = effect(count = 1)
        val heartAt0 = effect(count = 1, shapeMask = heart)
        val heartAt2 = effect(count = 1, startUs = 2_000_000, shapeMask = heart)
        val starAlsoAt0 = effect(count = 1, startUs = 0, shapeMask = star)

        val groups = VideoEffectConfig.maskGroups(
            listOf(starAt0, plain, heartAt0, heartAt2, starAlsoAt0)
        )

        assertEquals(
            listOf(null, ShapeMaskConfig.from(star), ShapeMaskConfig.from(heart), ShapeMaskConfig.from(heart)),
            groups.map { it.mask },
        )
        assertEquals(listOf(0L, 0L, 0L, 2_000_000L), groups.map { it.originUs })
        assertEquals(listOf(plain), groups[0].effects)
        // No start counts as the start of the video.
        assertEquals(listOf(starAt0, starAlsoAt0), groups[1].effects)
        assertEquals(listOf(heartAt0), groups[2].effects)
        assertEquals(listOf(heartAt2), groups[3].effects)
    }

    @Test
    fun maskGroups_keepsAnEmptyUnmaskedGroupFirst() {
        val groups = VideoEffectConfig.maskGroups(listOf(effect(count = 1, shapeMask = star)))
        assertEquals(2, groups.size)
        assertNull(groups[0].mask)
        assertTrue(groups[0].effects.isEmpty())
    }

    @Test
    fun frameAt_countsBucketsFromTheEffectsStartAndLoops() {
        val effect = effect(count = 3, startUs = 1_000_000)
        // 24 buckets per second: 1 s + 1/24 s is bucket 1.
        assertEquals(0.0, effect.frameAt(1_000_000)!!.pixelSize)
        assertEquals(0.01, effect.frameAt(1_041_667)!!.pixelSize)
        // Bucket 3 wraps back to frame 0.
        assertEquals(0.0, effect.frameAt(1_125_000)!!.pixelSize)
    }

    @Test
    fun frameAt_isNullOutsideTheHalfOpenRange() {
        val effect = effect(count = 1, startUs = 500_000, endUs = 900_000)
        assertNull(effect.frameAt(499_999))
        assertEquals(0.0, effect.frameAt(500_000)!!.pixelSize)
        assertNull(effect.frameAt(900_000))
    }

    @Test
    fun fromMap_readsBandsAndRejectsAForeignLayout() {
        val values = DoubleArray(VideoEffectFrame.STRIDE)
        values[8] = 2.0
        values[9] = 0.1; values[10] = 0.2; values[11] = 0.3
        values[12] = 0.4; values[13] = 0.5; values[14] = -0.6
        val parsed = VideoEffectConfig.fromMap(
            mapOf("stride" to VideoEffectFrame.STRIDE, "frames" to values.toList())
        )!!
        assertEquals(
            listOf(VideoEffectBand(0.1, 0.2, 0.3), VideoEffectBand(0.4, 0.5, -0.6)),
            parsed.frameAt(0)!!.bands,
        )
        assertNull(VideoEffectConfig.fromMap(mapOf("stride" to 3, "frames" to DoubleArray(3))))
    }

    @Test
    fun resolve_mergesOverlappingEffectsLikeDart() {
        val pixelate = VideoEffectFrame(pixelSize = 0.05, rgbShift = 0.01)
        val vhs = VideoEffectFrame(
            rgbShift = 0.006,
            scanlines = 0.3,
            scanlinePeriod = 1 / 270.0,
            noise = 0.2,
            noiseCellSize = 1 / 540.0,
            noiseOffsetX = 9,
            noiseOffsetY = 4,
            bands = listOf(VideoEffectBand(0.1, 0.2, 0.01)),
        )
        val merged = VideoEffectConfig.resolve(
            listOf(
                VideoEffectConfig(null, null, 24, listOf(pixelate)),
                VideoEffectConfig(null, 1_000, 24, listOf(vhs)),
            ),
            timeUs = 0,
        )
        assertEquals(0.05, merged.pixelSize)
        assertEquals(0.016, merged.rgbShift, 1e-12)
        assertEquals(0.3, merged.scanlines)
        assertEquals(9, merged.noiseOffsetX)
        assertEquals(vhs.bands, merged.bands)

        // Past the second effect's end only the first applies.
        assertEquals(pixelate, VideoEffectConfig.resolve(
            listOf(
                VideoEffectConfig(null, null, 24, listOf(pixelate)),
                VideoEffectConfig(null, 1_000, 24, listOf(vhs)),
            ),
            timeUs = 1_000,
        ))
    }

    @Test
    fun merge_combinesTonesLikeDart() {
        val oldFilm = VideoEffectFrame(sepia = 0.8, brightness = 0.03, vignette = 0.5, vignetteRadius = 0.3)
        val strobe = VideoEffectFrame(brightness = -0.01, flash = 0.9, invert = 0.2)
        val vignette = VideoEffectFrame(vignette = 0.7, vignetteRadius = 0.4)
        val merged = oldFilm.merge(strobe).merge(vignette)
        assertEquals(0.8, merged.sepia)
        assertEquals(0.02, merged.brightness, 1e-12)
        assertEquals(0.2, merged.invert)
        assertEquals(0.9, merged.flash)
        assertEquals(0.7, merged.vignette)
        assertEquals(0.4, merged.vignetteRadius)
    }

    @Test
    fun fromArray_readsTheTonesTheGeometryAndTheGlowInOrder() {
        val values = DoubleArray(VideoEffectFrame.STRIDE) { (it + 1) / 100.0 }
        values[8] = 0.0
        values[32] = 2.0
        val frame = VideoEffectFrame.fromArray(values, 0)
        assertEquals(
            listOf(0.22, 0.23, 0.24, 0.25, 0.26, 0.27),
            listOf(frame.sepia, frame.brightness, frame.invert, frame.flash, frame.vignette, frame.vignetteRadius),
        )
        assertEquals(
            listOf(0.28, 0.29, 0.3, 0.31, 0.32, 0.34, 0.35, 0.36),
            listOf(
                frame.zoom, frame.offsetX, frame.offsetY, frame.mirrorX, frame.mirrorY,
                frame.waveAmplitude, frame.wavePeriod, frame.wavePhase,
            ),
        )
        assertEquals(2, frame.tiles)
        assertEquals(listOf(0.37, 0.38, 0.39), listOf(frame.glow, frame.glowThreshold, frame.glowRadius))
        assertEquals(39, VideoEffectFrame.STRIDE)
    }

    @Test
    fun merge_combinesTheGeometryLikeDart() {
        val shake = VideoEffectFrame(zoom = 0.04, offsetX = 0.01, offsetY = -0.02)
        val split = VideoEffectFrame(zoom = 0.3, tiles = 2, mirrorX = 0.2)
        val wave = VideoEffectFrame(waveAmplitude = -0.03, wavePeriod = 0.5, wavePhase = 0.1)
        val weakWave = VideoEffectFrame(waveAmplitude = 0.01, wavePeriod = 0.9, wavePhase = 0.7, mirrorX = 0.5)
        val merged = shake.merge(split).merge(wave).merge(weakWave)
        assertEquals(0.34, merged.zoom, 1e-12)
        assertEquals(0.01, merged.offsetX, 1e-12)
        assertEquals(-0.02, merged.offsetY, 1e-12)
        assertEquals(0.5, merged.mirrorX)
        assertEquals(2, merged.tiles)
        assertEquals(listOf(-0.03, 0.5, 0.1), listOf(merged.waveAmplitude, merged.wavePeriod, merged.wavePhase))
        // A wave without a period is off, however strong.
        val off = VideoEffectFrame(zoom = 0.1, waveAmplitude = 0.05)
        for (frame in listOf(wave.merge(off), off.merge(wave))) {
            assertEquals(listOf(-0.03, 0.5, 0.1), listOf(frame.waveAmplitude, frame.wavePeriod, frame.wavePhase))
        }
    }

    @Test
    fun isIdentity_seesEveryGeometryStage() {
        assertEquals(false, VideoEffectFrame(zoom = 0.1).isIdentity)
        assertEquals(false, VideoEffectFrame(offsetY = -0.1).isIdentity)
        assertEquals(false, VideoEffectFrame(mirrorY = 0.5).isIdentity)
        assertEquals(false, VideoEffectFrame(tiles = 2).isIdentity)
        assertEquals(false, VideoEffectFrame(waveAmplitude = 0.1, wavePeriod = 0.5).isIdentity)
        assertEquals(true, VideoEffectFrame(tiles = 1, waveAmplitude = 0.1).isIdentity)
    }

    @Test
    fun merge_keepsTheStrongerGlowWithItsThresholdAndRadius() {
        val soft = VideoEffectFrame(glow = 0.4, glowThreshold = 0.7, glowRadius = 0.05)
        val strong = VideoEffectFrame(glow = 0.9, glowThreshold = 0.5, glowRadius = 0.02, sepia = 0.3)
        val merged = soft.merge(strong)
        assertEquals(listOf(0.9, 0.5, 0.02), listOf(merged.glow, merged.glowThreshold, merged.glowRadius))
        assertEquals(merged, strong.merge(soft).copy(sepia = 0.3))
        assertEquals(false, VideoEffectFrame(glow = 0.1).isIdentity)
    }

    /** [VideoEffectConfig.fadeAt] with the times in microseconds. */
    private fun fade(localUs: Long, fadeInUs: Long = 0, fadeOutUs: Long = 0, windowUs: Long? = null) =
        VideoEffectConfig.fadeAt(localUs, fadeInUs, fadeOutUs, windowUs)

    @Test
    fun fadeAt_isExactlyOneWithoutFades() {
        for (t in listOf(-5L, 0L, 300L, 10_000_000L)) {
            assertEquals(1.0, fade(t))
            assertEquals(1.0, fade(t, windowUs = 1_000))
        }
    }

    @Test
    fun fadeAt_risesAlongASmoothstepAndFallsBackLikeDart() {
        // The values the Dart test pins for `videoEffectFadeAt`.
        fun at(t: Long) = fade(t, fadeInUs = 1_000_000, fadeOutUs = 2_000_000, windowUs = 4_000_000)
        assertEquals(0.0, at(0))
        assertEquals(0.15625, at(250_000))
        assertEquals(0.5, at(500_000))
        assertEquals(1.0, at(1_000_000))
        assertEquals(1.0, at(1_500_000))
        assertEquals(1.0, at(2_000_000))
        assertEquals(0.5, at(3_000_000))
        assertEquals(0.0, at(4_000_000))
        assertEquals(0.0, at(-1))
        assertEquals(0.0, at(4_000_001))
    }

    @Test
    fun fadeAt_shrinksFadesLongerThanTheWindowInProportion() {
        // 3 s and 1 s in a 2 s window: 1.5 s and 0.5 s.
        fun at(t: Long) = fade(t, fadeInUs = 3_000_000, fadeOutUs = 1_000_000, windowUs = 2_000_000)
        assertEquals(0.5, at(750_000))
        assertEquals(1.0, at(1_500_000))
        assertEquals(0.5, at(1_750_000))
        assertEquals(0.0, at(2_000_000))
    }

    @Test
    fun fadeAt_onlyFadesInWithoutAWindowAndCountsNegativeFadesAsNone() {
        for (window in listOf(null, 0L, -1_000L)) {
            fun at(t: Long) = fade(t, fadeInUs = 1_000_000, fadeOutUs = 1_000_000, windowUs = window)
            assertEquals(0.5, at(500_000))
            assertEquals(1.0, at(100_000_000))
        }
        assertEquals(1.0, fade(0, fadeInUs = -1_000_000, windowUs = 2_000_000))
        assertEquals(1.0, fade(2_000_000, fadeOutUs = -1_000_000, windowUs = 2_000_000))
    }

    @Test
    fun faded_scalesEveryAmountAndKeepsWhatShapesAnOperation() {
        val frame = VideoEffectFrame(
            pixelSize = 0.03, rgbShift = -0.01, scanlines = 0.25, scanlinePeriod = 1 / 270.0,
            noise = 0.1, noiseCellSize = 1 / 540.0, noiseOffsetX = 17, noiseOffsetY = 120,
            bands = listOf(VideoEffectBand(0.1, 0.2, 0.05)),
            sepia = 0.5, brightness = -0.02, invert = 0.25, flash = 0.75,
            vignette = 0.6, vignetteRadius = 0.3,
            zoom = 0.2, offsetX = 0.01, offsetY = -0.02, mirrorX = 0.5, mirrorY = 0.25, tiles = 2,
            waveAmplitude = -0.03, wavePeriod = 0.5, wavePhase = 0.4,
            glow = 0.8, glowThreshold = 0.55, glowRadius = 0.02,
        )
        assertEquals(
            VideoEffectFrame(
                pixelSize = 0.015, rgbShift = -0.005, scanlines = 0.125, scanlinePeriod = 1 / 270.0,
                noise = 0.05, noiseCellSize = 1 / 540.0, noiseOffsetX = 17, noiseOffsetY = 120,
                bands = listOf(VideoEffectBand(0.1, 0.2, 0.025)),
                sepia = 0.25, brightness = -0.01, invert = 0.125, flash = 0.375,
                vignette = 0.3, vignetteRadius = 0.3,
                zoom = 0.1, offsetX = 0.005, offsetY = -0.01, mirrorX = 0.25, mirrorY = 0.125, tiles = 2,
                waveAmplitude = -0.015, wavePeriod = 0.5, wavePhase = 0.4,
                glow = 0.4, glowThreshold = 0.55, glowRadius = 0.02,
            ),
            frame.faded(0.5),
        )
        assertSame(frame, frame.faded(1.0))
        for (strength in listOf(0.0, -0.5, Double.NaN)) {
            assertEquals(VideoEffectFrame.NONE, frame.faded(strength))
        }
    }

    @Test
    fun frameAt_fadesEachFrameOverTheEffectsOwnWindow() {
        val frames = listOf(VideoEffectFrame(noise = 0.2))
        val effect = VideoEffectConfig.fromMap(
            mapOf(
                "startUs" to 2_000_000L,
                "endUs" to 6_000_000L,
                "frameRate" to 24,
                "stride" to VideoEffectFrame.STRIDE,
                "frames" to DoubleArray(VideoEffectFrame.STRIDE).also { it[4] = 0.2 },
                "fadeInUs" to 1_000_000L,
                "fadeOutUs" to 2_000_000L,
                "fadeEndUs" to 6_000_000L,
            )
        )!!
        assertEquals(VideoEffectFrame.NONE, effect.frameAt(2_000_000))
        assertEquals(frames[0].faded(0.5), effect.frameAt(2_500_000))
        assertEquals(frames[0], effect.frameAt(4_000_000))
        assertEquals(frames[0].faded(0.5), effect.frameAt(5_000_000))
        assertNull(effect.frameAt(6_000_000))
        // Without fades a frame comes out of the table as it is.
        val plain = VideoEffectConfig(null, null, 24, frames)
        assertSame(frames[0], plain.frameAt(123_456))
    }

    @Test
    fun frameAt_fadesAWindowWithoutAnEndOutOnlyOnceTheVideoEndIsKnown() {
        val frame = VideoEffectFrame(pixelSize = 0.05)
        // A triggered effect's table can end before its window does.
        val effect = VideoEffectConfig(
            startUs = 1_000_000,
            endUs = 4_500_000,
            frameRate = 120,
            frames = listOf(frame),
            fadeOutUs = 2_000_000,
        )
        assertTrue(effect.needsVideoEnd)
        assertEquals(frame, effect.frameAt(4_000_000))

        val resolved = effect.withVideoEnd(5_000_000)
        assertFalse(resolved.needsVideoEnd)
        assertEquals(frame.faded(0.5), resolved.frameAt(4_000_000))
        assertNull(resolved.frameAt(4_500_000))

        // An end of its own wins over the video's.
        val ended = VideoEffectConfig(1_000_000, 3_000_000, 24, listOf(frame), fadeOutUs = 2_000_000, fadeEndUs = 3_000_000)
        assertFalse(ended.needsVideoEnd)
        assertEquals(frame.faded(0.5), ended.withVideoEnd(9_000_000).frameAt(2_000_000))
        // An effect that only fades in still needs the end, which can shrink its fade.
        assertTrue(VideoEffectConfig(null, null, 24, listOf(frame), fadeInUs = 1).needsVideoEnd)
        assertFalse(VideoEffectConfig(null, null, 24, listOf(frame)).needsVideoEnd)
    }

    @Test
    fun frameAt_scalesEachFrameByTheStrengthCurveAtItsTimeTimesTheFades() {
        val frame = VideoEffectFrame(noise = 0.2)
        val effect = VideoEffectConfig.fromMap(
            mapOf(
                "startUs" to 2_000_000L,
                "endUs" to 6_000_000L,
                "frameRate" to 24,
                "stride" to VideoEffectFrame.STRIDE,
                "frames" to DoubleArray(VideoEffectFrame.STRIDE).also { it[4] = 0.2 },
                "fadeOutUs" to 2_000_000L,
                "fadeEndUs" to 6_000_000L,
                // On the render timeline, as the Dart curve's points are.
                "strengthCurve" to doubleArrayOf(2_000_000.0, 0.0, 4_000_000.0, 1.0),
            )
        )!!
        assertEquals(VideoEffectFrame.NONE, effect.frameAt(2_000_000))
        assertEquals(frame.faded(0.5), effect.frameAt(3_000_000))
        // The curve is at full strength here, halfway through the fade out.
        assertEquals(frame.faded(0.5), effect.frameAt(5_000_000))
        // A curve survives the copy that learns where the video ends.
        assertEquals(frame.faded(0.5), effect.withVideoEnd(9_000_000).frameAt(3_000_000))
        // An effect without a curve comes out of the table as it is.
        val plain = VideoEffectConfig(null, null, 24, listOf(frame))
        assertSame(plain.frames[0], plain.frameAt(3_000_000))
    }
}
