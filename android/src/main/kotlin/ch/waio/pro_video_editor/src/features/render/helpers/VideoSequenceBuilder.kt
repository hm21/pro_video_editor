package ch.waio.pro_video_editor.src.features.render.helpers

import RENDER_TAG
import android.content.Context
import applyChromaKey
import applyScale
import resolveOpenEndedVideoEffectFades
import androidx.media3.common.C
import androidx.media3.common.Effect
import androidx.media3.common.MediaItem
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.audio.SonicAudioProcessor
import androidx.media3.common.audio.SpeedChangingAudioProcessor
import androidx.media3.common.util.SpeedProviderUtil
import androidx.media3.common.util.UnstableApi
import androidx.media3.effect.OverlayEffect
import androidx.media3.effect.Presentation
import androidx.media3.effect.SpeedChangeEffect
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.EditedMediaItemSequence
import androidx.media3.transformer.Effects
import ch.waio.pro_video_editor.src.features.render.models.ChromaKeyConfig
import ch.waio.pro_video_editor.src.features.render.models.LayerAnimationConfig
import ch.waio.pro_video_editor.src.features.render.models.KeyframeClock
import ch.waio.pro_video_editor.src.features.render.models.ImageLayerFrameConfig
import ch.waio.pro_video_editor.src.features.render.models.KeyframeConfig
import ch.waio.pro_video_editor.src.features.render.models.LayerAudioVisualizerConfig
import ch.waio.pro_video_editor.src.features.render.models.LayerCensorConfig
import ch.waio.pro_video_editor.src.features.render.models.LayerGlassConfig
import ch.waio.pro_video_editor.src.features.render.models.ShapeMaskConfig
import ch.waio.pro_video_editor.src.features.render.models.VideoClip
import ch.waio.pro_video_editor.src.features.render.models.changesSpeed
import ch.waio.pro_video_editor.src.features.render.models.slowsDown
import ch.waio.pro_video_editor.src.features.thumbnail.SequentialFrameDecoder
import ch.waio.pro_video_editor.src.features.render.utils.getRotatedVideoDimensions
import ch.waio.pro_video_editor.src.shared.logging.PluginLog as Log
import ch.waio.pro_video_editor.src.shared.media.EncodedImage
import ch.waio.pro_video_editor.src.shared.media.contentUri
import ch.waio.pro_video_editor.src.shared.media.isContentUri
import java.io.File
import ch.waio.pro_video_editor.src.features.render.models.LayerBlendMode

/**
 * Builder class for creating video sequences with effects in video compositions.
 *
 * Handles multiple video clips, effects, audio normalization, volume control,
 * cropping, and image overlays.
 */
@UnstableApi
class VideoSequenceBuilder(
    private val videoClips: List<VideoClip>,
    private val context: Context,
) {
    private val mediaInfoExtractor = MediaInfoExtractor(context)

    private companion object {
        /** Channels of the silence Media3 plays for a clip without audio. */
        const val SILENCE_CHANNEL_COUNT = 2

        /** The frame step of a blended clip whose frame rate cannot be read. */
        const val DEFAULT_FRAME_US = 1_000_000L / 30
    }

    /**
     * Paths to temp files produced while building the sequence (currently:
     * reversed-segment MP4s pre-rendered by [VideoReverser]). The caller MUST
     * delete these after the Transformer export finishes.
     */
    val temporaryFiles: MutableList<java.io.File> = mutableListOf()

    private var videoEffects: List<Effect> = emptyList()
    private var audioEffects: List<AudioProcessor> = emptyList()
    private var rotationDegrees: Float = 0f
    private var flipX: Boolean = false
    private var flipY: Boolean = false
    private var cropConfig: CropConfig? = null
    private var timedImageLayers: List<ImageLayerConfig> = emptyList()
    private var enableAudio: Boolean = true
    private var needsAudioNormalization: Boolean = false
    private var forceRemoveAudio: Boolean = false
    private var globalStartUs: Long? = null
    private var globalEndUs: Long? = null
    private var globalPlaybackSpeed: Float? = null
    private var scaleX: Float? = null
    private var scaleY: Float? = null
    private var outputWidth: Int? = null
    private var outputHeight: Int? = null
    private var globalChromaKey: ChromaKeyConfig? = null
    private val rotatedDimensionsCache = mutableMapOf<String, Triple<Int, Int, Int>>()

    data class CropConfig(
        val width: Int?,
        val height: Int?,
        val x: Int?,
        val y: Int?
    )

    data class ImageLayerConfig(
        val image: EncodedImage?,
        val scaleX: Float?,
        val scaleY: Float?,
        val withCropping: Boolean = false,
        val startUs: Long = 0,
        val endUs: Long = -1,
        val x: Int? = null,
        val y: Int? = null,
        val width: Double? = null,
        val height: Double? = null,
        /** Clockwise rotation around the layer center, in radians. */
        val rotation: Double = 0.0,
        /** Whether an animated image (GIF) repeats while the layer is visible. */
        val loop: Boolean = true,
        /** How far into an animated image (GIF) playback begins, in µs. */
        val animationOffsetUs: Long = 0L,
        val animations: List<LayerAnimationConfig> = emptyList(),
        /** Where [animations] count from, when not [startUs] (-1 = [startUs]). */
        val animationStartUs: Long = -1L,
        /** Where [animations] end, when not [endUs] (-1 = [endUs]). */
        val animationEndUs: Long = -1L,
        /**
         * Size a positioned layer without an explicit [width]/[height] is laid
         * out at, relative to its image's own pixels. Only a clip of another
         * size than the composition frame sets it; see [scaledToClipFrame].
         */
        val naturalSizeScale: Double = 1.0,
        /**
         * Blurs or pixelates the picture beneath the layer instead of drawing
         * [image]; `null` draws the image. See [LayerCensorEffect].
         */
        val censor: LayerCensorConfig? = null,
        /**
         * The layer's placement over time, sorted by time; they replace [x],
         * [y] and [rotation]. See [keyframePlacementAt].
         */
        val keyframes: List<KeyframeConfig> = emptyList(),
        /** The clock [keyframes] are timed on; see [KeyframeClock]. */
        val keyframeClock: KeyframeClock = KeyframeClock.OUTPUT,
        /**
         * Draws bars or a shape that move with the sound in the layer's box
         * instead of [image]; see [AudioVisualizerOverlay].
         */
        val audioVisualizer: LayerAudioVisualizerConfig? = null,
        /**
         * How the layer combines with the picture beneath it; see
         * [LayerBlendEffect]. A censor layer ignores it.
         */
        val blendMode: LayerBlendMode = LayerBlendMode.NORMAL,
        /**
         * A shape the image shows through, drawn on every frame in the image's
         * own box; see [AnimatedBitmapOverlay]. A censor or an audio
         * visualizer layer ignores it.
         */
        val shapeMask: ShapeMaskConfig? = null,
        /**
         * Images shown one after the other instead of [image], each for its
         * duration, the way an animated GIF's frames are; empty draws [image].
         * A censor or an audio visualizer layer ignores them.
         */
        val frames: List<ImageLayerFrameConfig> = emptyList(),
        /**
         * Bends the picture beneath the layer through glass instead of drawing
         * [image], which is then a map of the glass; see [LayerGlassEffect].
         */
        val glass: LayerGlassConfig? = null
    )

    /**
     * Sets the video effects to apply to all clips.
     */
    fun setVideoEffects(effects: List<Effect>): VideoSequenceBuilder {
        this.videoEffects = effects
        return this
    }

    /**
     * Sets the scale factors to apply after overlay and crop.
     */
    fun setScale(scaleX: Float?, scaleY: Float?): VideoSequenceBuilder {
        this.scaleX = scaleX
        this.scaleY = scaleY
        return this
    }

    /**
     * Sets the chroma key applied to every clip that carries none of its own.
     *
     * A [VideoClip.chromaKey] overrides this per clip; the two are never merged.
     */
    fun setChromaKey(chromaKey: ChromaKeyConfig?): VideoSequenceBuilder {
        this.globalChromaKey = chromaKey
        return this
    }

    /**
     * Sets the exact output canvas size. When set, each clip is scaled to fit
     * inside it (preserving aspect ratio), centered, and padded with black.
     */
    fun setOutputResolution(width: Int?, height: Int?): VideoSequenceBuilder {
        this.outputWidth = width
        this.outputHeight = height
        return this
    }

    /**
     * Sets the audio effects to apply to all clips.
     */
    fun setAudioEffects(effects: List<AudioProcessor>): VideoSequenceBuilder {
        this.audioEffects = effects
        return this
    }

    /**
     * Sets rotation in degrees (0, 90, 180, 270).
     */
    fun setRotation(degrees: Float): VideoSequenceBuilder {
        this.rotationDegrees = degrees
        return this
    }

    /**
     * Sets flip configuration.
     */
    fun setFlip(flipX: Boolean, flipY: Boolean): VideoSequenceBuilder {
        this.flipX = flipX
        this.flipY = flipY
        return this
    }

    /**
     * Sets crop configuration.
     */
    fun setCrop(width: Int?, height: Int?, x: Int?, y: Int?): VideoSequenceBuilder {
        this.cropConfig = CropConfig(width, height, x, y)
        return this
    }

    /**
     * Sets time-based image layer overlays configuration.
     */
    fun setTimedImageLayers(layers: List<ImageLayerConfig>): VideoSequenceBuilder {
        this.timedImageLayers = layers
        return this
    }

    /**
     * Enables or disables audio in the output.
     */
    fun setEnableAudio(enabled: Boolean): VideoSequenceBuilder {
        this.enableAudio = enabled
        return this
    }

    /**
     * Enables audio channel normalization (convert all to stereo).
     *
     * Should be enabled when clips have different channel counts.
     */
    fun setAudioNormalization(enabled: Boolean): VideoSequenceBuilder {
        this.needsAudioNormalization = enabled
        return this
    }

    /**
     * Forces removal of audio from all clips.
     *
     * Used when custom audio sample rate is incompatible with video audio.
     */
    fun setForceRemoveAudio(enabled: Boolean): VideoSequenceBuilder {
        this.forceRemoveAudio = enabled
        return this
    }

    /**
     * Sets global trim for the entire composition output.
     *
     * This trims the final concatenated result, not individual clips.
     * @param startUs Start time in microseconds (null = from beginning)
     * @param endUs End time in microseconds (null = until end)
     */
    fun setGlobalTrim(startUs: Long?, endUs: Long?): VideoSequenceBuilder {
        this.globalStartUs = startUs
        this.globalEndUs = endUs
        return this
    }

    /**
     * Sets the composition-wide playback speed.
     *
     * The global trim window is expressed in OUTPUT time, so [applyGlobalTrim]
     * needs the composition-wide speed (combined with each clip's own
     * [VideoClip.playbackSpeed]) to map the trim onto the source timeline.
     *
     * @param speed Speed multiplier applied to the whole composition (null/<=0 = 1x)
     */
    fun setGlobalPlaybackSpeed(speed: Float?): VideoSequenceBuilder {
        this.globalPlaybackSpeed = speed
        return this
    }

    /**
     * Detects if audio normalization is needed across video clips.
     *
     * A muted clip, whose audio is removed, and a clip without audio count as
     * stereo: Media3 fills them with stereo silence, and a 5.1 clip after one
     * of them failed the export ("No mixing matrix for input channel count")
     * unless every clip is folded to stereo.
     *
     * @return true if clips have different audio channel counts
     */
    fun detectAudioNormalizationNeeded(): Boolean {
        if (!enableAudio || videoClips.size <= 1) {
            return false
        }

        val audioChannelCounts = videoClips.map { clip ->
            if (clip.volume == 0.0f) {
                SILENCE_CHANNEL_COUNT
            } else {
                mediaInfoExtractor.getAudioChannelCount(clip.inputPath) ?: SILENCE_CHANNEL_COUNT
            }
        }

        val needsNormalization = audioChannelCounts.isNotEmpty() &&
                audioChannelCounts.toSet().size > 1

        if (needsNormalization) {
            Log.d(
                RENDER_TAG,
                "Audio normalization needed - detected different channel counts: $audioChannelCounts"
            )
        } else if (audioChannelCounts.isNotEmpty()) {
            Log.d(
                RENDER_TAG,
                "Audio normalization NOT needed - all videos have same channel count: ${audioChannelCounts.firstOrNull()}"
            )
        }

        return needsNormalization
    }

    /**
     * Calculates total duration of all video clips combined after global trim.
     * Playback speed is included so parallel custom audio sequences are
     * constrained to the rendered video timeline, not the source timeline.
     *
     * Uses the composition-wide speed set via [setGlobalPlaybackSpeed].
     *
     * @return Total duration in microseconds
     */
    fun calculateTotalDuration(): Long {
        // Apply global trim first to get accurate duration
        val trimmedClips = applyGlobalTrim(videoClips)

        var totalDurationUs = 0L
        trimmedClips.forEach { clip ->
            totalDurationUs += VideoTimelineDurationCalculator.renderedClipDurationUs(
                sourceDurationUs = clipSourceDurationUs(clip),
                clipPlaybackSpeed = clip.playbackSpeed,
                globalPlaybackSpeed = globalPlaybackSpeed,
                clipSpeedRamp = clip.speedRamp,
            )
        }
        Log.d(
            RENDER_TAG,
            "Total rendered video duration (after trim/speed): ${totalDurationUs / 1000} ms"
        )
        return totalDurationUs
    }

    /**
     * Builds the video sequence with all configured effects and settings.
     *
     * @return EditedMediaItemSequence for video clips
     */
    fun build(): EditedMediaItemSequence {
        Log.d(RENDER_TAG, "Building video sequence with ${videoClips.size} clips")
        Log.d(RENDER_TAG, "Audio enabled: $enableAudio")

        // Apply global trim to clips if set
        val trimmedClips = applyGlobalTrim(videoClips)
        Log.d(RENDER_TAG, "After global trim: ${trimmedClips.size} clips (was ${videoClips.size})")
        val timelineClips = expandReversedClips(trimmedClips)
        Log.d(RENDER_TAG, "After reverse expansion: ${timelineClips.size} timeline clips")

        // Resolve layers that run "until the end" (endUs == -1) with an out-phase
        // animation to a concrete end so their animateOut can play. Only for a
        // single-clip sequence, where "until end" == that clip's output duration
        // is unambiguous; multi-clip sequences keep their prior behavior.
        if (timelineClips.size == 1) {
            timedImageLayers = resolveOpenEndedOutAnimations(
                timedImageLayers, clipOutputDurationUs(timelineClips[0])
            )
        }

        // Effects that fade without an end of their own fade over a window
        // that runs to the end of the rendered video, which their frames'
        // times run up to.
        videoEffects = resolveOpenEndedVideoEffectFades(videoEffects) { calculateTotalDuration() }

        // A constant frame rate holds each clip's last frame up to the clip's
        // end, which only the clips tell: where Media3 starts the next one.
        val constantFrameRates = videoEffects.filterIsInstance<ConstantFrameRateGlEffect>()
        if (constantFrameRates.isNotEmpty()) {
            var endUs = 0L
            val clipEndsUs = timelineClips.map { clip ->
                endUs += clipPlayedOutputUs(clip)
                endUs
            }
            constantFrameRates.forEach { it.setStreamEnds(clipEndsUs) }
        }

        // Prepare normalized audio effects with channel mixing if needed
        val normalizedAudioEffects = if (needsAudioNormalization) {
            Log.d(RENDER_TAG, "Adding ChannelMixingAudioProcessor to normalize audio to stereo")
            buildChannelNormalizationEffects()
        } else {
            audioEffects.toList()
        }

        // Compute per-clip fade-to-black windows from clip transitions.
        val fadeInfos = computeFadeInfos(timelineClips)

        // The frame the image layers' pixel values are laid out in. Only read
        // when there are layers, since it costs a metadata read per clip.
        // Every clip counts, also one the global trim drops: iOS and macOS
        // size the composition before they trim it.
        val layerFrame = if (timedImageLayers.isEmpty()) {
            null
        } else {
            LayerReferenceFrame.of(
                videoClips.map { clip ->
                    val (width, height) = rotatedDimensions(clip.inputPath)
                    Pair(width, height)
                }
            )
        }

        // Build EditedMediaItems for each clip
        val editedMediaItems = timelineClips.mapIndexed { index, clip ->
            buildEditedMediaItem(
                index, clip, normalizedAudioEffects, fadeInfos[index], layerFrame
            )
        }

        Log.d(RENDER_TAG, "Total EditedMediaItems created: ${editedMediaItems.size}")

        // Handle forced audio removal (sample rate mismatch)
        val finalVideoItems = if (forceRemoveAudio) {
            Log.w(
                RENDER_TAG,
                "Force removing original audio from all clips due to sample rate mismatch"
            )
            editedMediaItems.map { item ->
                EditedMediaItem.Builder(item.mediaItem)
                    .setEffects(item.effects)
                    .setRemoveAudio(true)
                    .build()
            }
        } else {
            editedMediaItems
        }

        // Determine track types for the sequence
        val trackTypes = mutableSetOf<@C.TrackType Int>(C.TRACK_TYPE_VIDEO)
        if (enableAudio) {
            trackTypes.add(C.TRACK_TYPE_AUDIO)
        }

        return EditedMediaItemSequence.Builder(trackTypes)
            .addItems(finalVideoItems)
            .setIsLooping(false)
            .build()
    }

    /**
     * Builds channel normalization effects: a stereo fold ([StereoDownmix])
     * followed by the global audio processors, so clips with different channel
     * layouts and custom tracks all reach the mix as stereo.
     */
    private fun buildChannelNormalizationEffects(): List<AudioProcessor> {
        return mutableListOf<AudioProcessor>(StereoDownmix.processor()).apply {
            addAll(audioEffects)
        }
    }

    /**
     * Per-clip dip (fade-to-black / fade-to-white) windows, expressed in
     * output-local time.
     *
     * @property clipDurationUs Output duration of the clip (after per-clip speed)
     * @property fadeInUs Fade-in-from-color window at the clip's head (0 = none)
     * @property fadeOutUs Fade-out-to-color window at the clip's tail (0 = none)
     * @property curve Easing curve for the fade
     * @property dipColor ARGB color the clip dips to/from
     */
    private data class ClipFadeInfo(
        val clipDurationUs: Long,
        val fadeInUs: Long,
        val fadeOutUs: Long,
        val curve: String,
        val dipColor: Int
    )

    /** Returns the dip color for a "fadeTo*" transition, or null otherwise. */
    private fun dipColorFor(transition: ch.waio.pro_video_editor.src.features
        .render.models.TransitionConfig?): Int? = when (transition?.type) {
        "fadeToBlack" -> android.graphics.Color.BLACK
        "fadeToWhite" -> android.graphics.Color.WHITE
        else -> null
    }

    /**
     * Source duration of a clip after trimming (microseconds). A clip with a
     * start but no end plays from its start to the end of the file.
     */
    private fun clipSourceDurationUs(clip: VideoClip): Long {
        val endUs = clip.endUs ?: mediaInfoExtractor.getVideoDuration(clip.inputPath)
        return (endUs - (clip.startUs ?: 0L)).coerceAtLeast(0L)
    }

    /**
     * How long Media3 plays a clip from its source, before any speed change
     * (microseconds): up to its end, or else to the end of its longest track,
     * and never past that. A clip whose audio runs past its video takes that
     * long: the next clip only starts after the audio.
     */
    private fun clipPlayedDurationUs(clip: VideoClip): Long {
        val fileUs = mediaInfoExtractor.getMediaDuration(clip.inputPath)
        if (fileUs <= 0L) return clipSourceDurationUs(clip)
        val endUs = clip.endUs?.coerceAtMost(fileUs) ?: fileUs
        return (endUs - (clip.startUs ?: 0L)).coerceAtLeast(0L)
    }

    /**
     * How long a clip takes on the output timeline as Media3 lays it out
     * (microseconds): its played length ([clipPlayedDurationUs]) after its own
     * speed change, with a ramp's steps placed over its source as the
     * [SpeedChangeEffect] has them and any audio past them at the last step's
     * speed, and then the render-wide speed.
     */
    private fun clipPlayedOutputUs(clip: VideoClip): Long {
        val playedUs = clipPlayedDurationUs(clip)
        val ramp = clip.speedRamp
            ?: return VideoTimelineDurationCalculator.renderedClipDurationUs(
                sourceDurationUs = playedUs,
                clipPlaybackSpeed = clip.playbackSpeed,
                globalPlaybackSpeed = globalPlaybackSpeed,
            )
        val rampedUs = SpeedProviderUtil.getDurationAfterSpeedProviderApplied(
            RampSpeedProvider(ramp, clipSourceDurationUs(clip)),
            playedUs,
        )
        return VideoTimelineDurationCalculator.renderedClipDurationUs(
            sourceDurationUs = rampedUs,
            clipPlaybackSpeed = null,
            globalPlaybackSpeed = globalPlaybackSpeed,
        )
    }

    /**
     * Output duration of a clip after per-clip playback speed (microseconds).
     */
    private fun clipOutputDurationUs(clip: VideoClip): Long {
        val src = clipSourceDurationUs(clip)
        clip.speedRamp?.let { return it.outputDurationUs(src) }
        val speed = clip.playbackSpeed?.takeIf { it > 0f } ?: 1.0f
        return (src / speed).toLong()
    }

    /**
     * Computes dip (fade-to-black / fade-to-white) windows for each timeline
     * clip.
     *
     * A `fadeToBlack`/`fadeToWhite` transition on clip *i* dips the boundary
     * between clip *i* and *i+1*: clip *i* fades out to the color over its last
     * `duration/2`, and clip *i+1* fades in from the color over its first
     * `duration/2`. Overlap transitions (dissolve/slide/push/wipe) are handled
     * separately by [ClipTransitionRenderer] and never reach this method.
     *
     * A dip transition on the **last** clip is the loop wrap: it fades that clip
     * out to the color at the very end AND fades the **first** clip in from the
     * color at the very start, so a looping player dips through the color at the
     * restart seam. (Overlap wraps are baked into an appended blend clip by
     * [ClipTransitionRenderer], so by the time they reach here the last entry is
     * that blend and carries no transition.)
     */
    private fun computeFadeInfos(clips: List<VideoClip>): List<ClipFadeInfo?> {
        return clips.indices.map { i ->
            val clip = clips[i]
            val prev = clips.getOrNull(i - 1)
            // The first clip has no previous clip; its fade-in is seeded by the
            // loop wrap (the last clip's dip transition) instead.
            val incomingTransition =
                prev?.transition ?: if (i == 0) clips.lastOrNull()?.transition else null

            val outgoingColor = dipColorFor(clip.transition)
            val incomingColor = dipColorFor(incomingTransition)

            val outgoingUs = if (outgoingColor != null) clip.transition!!.durationUs else 0L
            val incomingUs = if (incomingColor != null) incomingTransition!!.durationUs else 0L

            if (outgoingColor == null && incomingColor == null) {
                null
            } else {
                val outDur = clipOutputDurationUs(clip)
                // When a clip both ends and starts with a dip, the outgoing
                // (this clip's) transition wins for color/curve.
                val curve = if (outgoingColor != null) {
                    clip.transition!!.curve
                } else {
                    incomingTransition!!.curve
                }
                ClipFadeInfo(
                    clipDurationUs = outDur,
                    fadeInUs = (incomingUs / 2).coerceAtMost(outDur),
                    fadeOutUs = (outgoingUs / 2).coerceAtMost(outDur),
                    curve = curve,
                    dipColor = outgoingColor ?: incomingColor!!
                )
            }
        }
    }

    /**
     * Width, height and total rotation of [inputPath] once the configured
     * rotation is applied, read once per file.
     */
    private fun rotatedDimensions(inputPath: String): Triple<Int, Int, Int> {
        val key = "$inputPath|$rotationDegrees"
        return rotatedDimensionsCache.getOrPut(key) {
            getRotatedVideoDimensions(context, inputPath, rotationDegrees)
        }
    }

    /**
     * Where a clip trimmed to [startUs] anchors its stabilization and motion
     * keyframes: the presentation time of the first frame of [inputPath] at or
     * after [startUs], the frame the clip starts with, and the source's median
     * frame duration.
     */
    private fun sourceAnchor(inputPath: String, startUs: Long): Pair<Long, Long> {
        val samples = SequentialFrameDecoder(context).scan(inputPath).samplePts
        val index = samples.binarySearch(startUs).let { if (it >= 0) it else -it - 1 }
        val frameUs = (1 until samples.size)
            .map { samples[it] - samples[it - 1] }
            .sorted()
            .let { gaps -> if (gaps.isEmpty()) 0L else gaps[gaps.size / 2] }
        return samples.getOrElse(index) { samples.last() } to frameUs
    }

    /**
     * Builds an EditedMediaItem for a single video clip with all effects.
     *
     * @param layerFrame The composition frame the image layers are laid out
     *   in (see [LayerReferenceFrame]); `null` when there are no layers or no
     *   clip size could be read.
     */
    private fun buildEditedMediaItem(
        index: Int,
        clip: VideoClip,
        normalizedAudioEffects: List<AudioProcessor>,
        fadeInfo: ClipFadeInfo?,
        layerFrame: Pair<Int, Int>?
    ): EditedMediaItem {
        Log.d(RENDER_TAG, "Processing clip $index: ${clip.inputPath}")
        if (!clip.inputPath.isContentUri()) {
            val inputFile = File(clip.inputPath)
            if (!inputFile.exists()) {
                Log.e(RENDER_TAG, "ERROR: Video file does not exist: ${clip.inputPath}")
            } else {
                Log.d(RENDER_TAG, "Video file exists, size: ${inputFile.length()} bytes")
            }
        }

        // Build MediaItem with optional trimming
        val mediaItemBuilder = MediaItem.Builder().contentUri(clip.inputPath)

        if (clip.startUs != null || clip.endUs != null) {
            val startUs = clip.startUs ?: 0L
            val endUs = clip.endUs ?: C.TIME_END_OF_SOURCE
            val expectedDurationMs = if (clip.endUs != null && clip.startUs != null) {
                (clip.endUs - clip.startUs) / 1000
            } else if (clip.endUs != null) {
                clip.endUs / 1000
            } else {
                -1L
            }

            Log.d(
                RENDER_TAG,
                "Applying trim to clip ${clip.inputPath}: start=${startUs / 1000} ms, end=${if (endUs == C.TIME_END_OF_SOURCE) "source end" else "${endUs / 1000} ms"}, expectedDuration=$expectedDurationMs ms"
            )

            val clippingConfigBuilder = MediaItem.ClippingConfiguration.Builder()
                .setStartPositionUs(startUs)
            if (clip.endUs != null) {
                clippingConfigBuilder.setEndPositionUs(clip.endUs)
            } else {
                clippingConfigBuilder.setEndPositionMs(C.TIME_END_OF_SOURCE)
            }
            val clippingConfig = clippingConfigBuilder.build()

            mediaItemBuilder.setClippingConfiguration(clippingConfig)
        }

        val mediaItem = mediaItemBuilder.build()

        // Build video effects
        val clipVideoEffects = mutableListOf<Effect>()

        // Stabilization and the keyframed motion first: both are keyed by
        // source frame, so they must see the frames as decoded, before
        // anything moves or crops them, and ahead of the speed change, which
        // retimes every frame after it. Stabilization steadies the shot the
        // motion then moves.
        val anchor by lazy { sourceAnchor(clip.inputPath, clip.startUs ?: 0L) }
        clip.stabilization?.let { stabilization ->
            if (clip.changesSpeed || clip.reverseVideo) {
                Log.w(
                    RENDER_TAG,
                    "Clip $index: stabilization is not supported with a playback " +
                            "speed or reverse yet and is skipped"
                )
            } else {
                val (firstPts, frameUs) = anchor
                Log.d(
                    RENDER_TAG,
                    "Clip $index stabilization from source $firstPts us, frames $frameUs us apart"
                )
                clipVideoEffects += StabilizationTransformation(stabilization, firstPts, frameUs)
            }
        }
        if (clip.keyframes.isNotEmpty()) {
            val firstPts = anchor.first
            Log.d(
                RENDER_TAG,
                "Clip $index: ${clip.keyframes.size} keyframe(s) from source $firstPts us"
            )
            clipVideoEffects += SegmentMotionTransformation(clip.keyframes, firstPts)
        }

        // The clip's speed change goes next, so every effect after it sees
        // the frame on the output timeline: image layers, their animations and
        // keyframes, timed color filters, the video effects and the frame
        // rate cap all time themselves on it, as on iOS and in the preview.
        // The render-wide speed and the cap lead the global effects below.
        val clipSpeed = clip.playbackSpeed?.takeIf { it > 0f && it != 1.0f }
        val rampSpeed = clip.speedRamp?.let { RampSpeedProvider(it, clipSourceDurationUs(clip)) }
        if (rampSpeed != null) {
            Log.d(RENDER_TAG, "Clip $index speed ramp: ${clip.speedRamp?.steps?.size} step(s)")
            clipVideoEffects += SpeedChangeEffect(rampSpeed)
        } else if (clipSpeed != null) {
            Log.d(RENDER_TAG, "Clip $index playback speed: ${clipSpeed}x")
            clipVideoEffects += SpeedChangeEffect(clipSpeed)
        }

        // Right after the speed change, on the frames it retimed: the blend
        // fills a slowed-down stretch with mixes of its source frames, and
        // every effect after it sees those as frames of their own.
        if (clip.frameBlending && clip.slowsDown) {
            // The scan behind the anchor can fail on a file Media3 still
            // plays; the blend then falls back to 30 fps rather than failing
            // the render.
            val frameUs = runCatching { anchor.second }
                .onFailure { Log.w(RENDER_TAG, "Clip $index: frame rate unreadable, $it") }
                .getOrNull()?.takeIf { it > 0 } ?: DEFAULT_FRAME_US
            Log.d(RENDER_TAG, "Clip $index: frame blending on a ${frameUs} us grid")
            clipVideoEffects += FrameBlendGlEffect(frameUs)
        }

        // Chroma key next, so it sees the original decoded colors — before
        // rotation, flip, the color LUT and blur. A clip's own key wins over
        // the global one; they are never merged.
        //
        // flattenTransparency is on because this is the single-track path:
        // there is no layer underneath, so a key without a background is filled
        // with opaque black instead (see applyChromaKey for why).
        applyChromaKey(
            clipVideoEffects,
            if (clip.suppressChromaKey) null else clip.chromaKey ?: globalChromaKey,
            flattenTransparency = true,
        )

        clipVideoEffects.addAll(videoEffects)

        // Calculate video dimensions for image layer positioning
        // This must be done before applying any effects
        var (videoWidth, videoHeight, videoRotation) = rotatedDimensions(clip.inputPath)

        // Adjust dimensions based on rotation
        val isRotated90Deg = videoRotation == 90 || videoRotation == 270

        // If crop is applied, update dimensions for AFTER crop scenario
        val croppedWidth: Int?
        val croppedHeight: Int?
        val crop = cropConfig
        if (crop != null) {
            croppedWidth = if (isRotated90Deg) crop.height else crop.width
            croppedHeight = if (isRotated90Deg) crop.width else crop.height
        } else {
            croppedWidth = null
            croppedHeight = null
        }

        // Layer pixel values are laid out in the composition frame. Drawn onto
        // this clip's own, uncropped frame they are converted into its pixels
        // first (see LayerReferenceFrame); unchanged when the clip has the
        // frame's size, as every clip of a single-resolution render does.
        val layerScale = LayerReferenceFrame.layoutScale(videoWidth, videoHeight, layerFrame)
        val layersOnClipFrame = if (layerScale == 1.0) {
            timedImageLayers
        } else {
            Log.d(
                RENDER_TAG,
                "Clip $index: ${videoWidth}x$videoHeight in the " +
                        "${layerFrame?.first}x${layerFrame?.second} layer frame, " +
                        "laying image layers out at ${layerScale}x"
            )
            timedImageLayers.map { it.scaledToClipFrame(layerScale) }
        }

        // Apply timed image layers BEFORE crop if withCropping is enabled
        // This makes the images get cropped together with the video
        val hasWithCropping = timedImageLayers.any { it.withCropping }
        if (hasWithCropping && timedImageLayers.isNotEmpty()) {
            applyTimedImageLayers(
                clipVideoEffects, layersOnClipFrame, videoWidth, videoHeight,
                outputWidth, outputHeight,
                // The crop below throws away everything outside its rectangle,
                // so only that rectangle is scaled into the output. The raster
                // ceiling is the output against the cropped frame, not the full
                // one — sizing it against the full frame would raster these
                // overlays below what the export can still show.
                frameWidth = croppedWidth ?: videoWidth,
                frameHeight = croppedHeight ?: videoHeight
            )
        }

        // Apply crop if configured
        cropConfig?.let { crop ->
            applyCrop(
                context,
                clipVideoEffects,
                clip.inputPath,
                rotationDegrees,
                flipX,
                flipY,
                crop.width,
                crop.height,
                crop.x,
                crop.y
            )

            // Update dimensions after crop for image layers applied AFTER crop
            if (croppedWidth != null) videoWidth = croppedWidth
            if (croppedHeight != null) videoHeight = croppedHeight
        }

        // Apply timed image layers AFTER crop if withCropping is disabled (default)
        // This makes the images stretch to the final cropped size
        if (!hasWithCropping && timedImageLayers.isNotEmpty()) {
            // A crop frame is sized by the crop values on every platform, so
            // layers drawn onto it keep theirs.
            val cropReplacedFrame = croppedWidth != null || croppedHeight != null
            applyTimedImageLayers(
                clipVideoEffects,
                if (cropReplacedFrame) timedImageLayers else layersOnClipFrame,
                videoWidth, videoHeight,
                outputWidth, outputHeight
            )
        }

        // Apply scale AFTER overlay and crop to match the iOS/macOS pipeline.
        // This prevents the overlay from being distorted by a pre-applied scale.
        applyScale(clipVideoEffects, scaleX, scaleY)

        // Letterbox to the exact output canvas (after scale/crop/overlay) when a
        // custom resolution was requested. SCALE_TO_FIT preserves aspect ratio
        // and pads the remaining space with black.
        val outW = outputWidth
        val outH = outputHeight
        if (outW != null && outH != null) {
            clipVideoEffects += Presentation.createForWidthAndHeight(
                outW, outH, Presentation.LAYOUT_SCALE_TO_FIT
            )
        }

        // Per-clip equalizer and volume, applied to this clip's own audio
        // before it reaches the mixer, so they hold whether or not custom audio
        // tracks are mixed in. The equalizer comes first: a boost it limits
        // still follows the volume from there.
        val clipVolume = clip.volume
        if (clip.equalizer != null || (clipVolume != null && clipVolume != 1.0f)) {
            Log.d(
                RENDER_TAG,
                "Clip $index audio: volume ${clipVolume ?: 1.0f}x, equalizer ${clip.equalizer}"
            )
        }
        val perClipAudioProcessors = mutableListOf<AudioProcessor>().apply {
            addAll(normalizedAudioEffects)
            addAll(ClipAudioChain.processors(clipVolume, clip.equalizer))
        }

        // Per-clip playback speed on this clip's own audio; the video's
        // SpeedChangeEffect leads the effects above. A constant speed keeps
        // the pitch; under a speed ramp the pitch follows the speed, like a
        // tape, as on iOS.
        val finalAudioEffects: List<AudioProcessor> = when {
            rampSpeed != null -> perClipAudioProcessors.apply {
                add(SpeedChangingAudioProcessor(rampSpeed))
            }
            clipSpeed != null -> perClipAudioProcessors.apply {
                add(SonicAudioProcessor().apply { setSpeed(clipSpeed) })
            }
            else -> perClipAudioProcessors
        }

        // Attach the dip (fade-to-black/white) overlay LAST so the entire
        // composed frame — including any image-layer overlays and the
        // letterbox a custom output resolution adds — dips to the transition
        // color at the clip boundary. The overlay sizes itself to the frame it
        // is drawn onto, whatever scale, crop or Presentation came before it.
        fadeInfo?.let { info ->
            clipVideoEffects += OverlayEffect(
                listOf(
                    ClipFadeOverlay(
                        dipColor = info.dipColor,
                        clipDurationUs = info.clipDurationUs,
                        fadeInUs = info.fadeInUs,
                        fadeOutUs = info.fadeOutUs,
                        curve = info.curve,
                    )
                )
            )
            Log.d(
                RENDER_TAG,
                "Clip $index dip transition: fadeInUs=${info.fadeInUs}, " +
                        "fadeOutUs=${info.fadeOutUs}, color=${info.dipColor}"
            )
        }

        val effects = Effects(finalAudioEffects, clipVideoEffects)

        // Determine if audio should be removed
        val shouldRemoveAudio = !enableAudio ||
                (clipVolume != null && clipVolume == 0.0f)

        if (shouldRemoveAudio) {
            Log.d(
                RENDER_TAG,
                "Removing audio from clip $index (enableAudio=$enableAudio, clipVolume=${clipVolume ?: 1.0f})"
            )
        } else {
            Log.d(RENDER_TAG, "Keeping audio for clip $index (for mixing or normal playback)")
        }

        return EditedMediaItem.Builder(mediaItem)
            .setEffects(effects)
            .setRemoveAudio(shouldRemoveAudio)
            .build()
    }

    /**
     * Applies global trim to clips by adjusting their start/end times.
     *
     * This method calculates which portions of each clip fall within the
     * global trim range and adjusts the clip boundaries accordingly.
     * Clips that fall completely outside the range are excluded.
     *
     * @param clips Original list of video clips
     * @return List of clips with adjusted trim boundaries
     */
    private fun applyGlobalTrim(clips: List<VideoClip>): List<VideoClip> {
        if (globalStartUs == null && globalEndUs == null) {
            return clips
        }

        Log.d(
            RENDER_TAG,
            "Applying global trim: start=${globalStartUs?.div(1000)}ms, " +
                    "end=${globalEndUs?.div(1000)}ms, globalSpeed=$globalPlaybackSpeed"
        )

        // Resolve each clip's source range here (MediaInfoExtractor is Android-only)
        // and hand pure values to the dependency-free calculator, which resolves the
        // trim against the OUTPUT (post-speed) timeline and maps it back to source.
        val inputs = clips.map { clip ->
            VideoGlobalTrimCalculator.ClipInput(
                sourceStartUs = clip.startUs ?: 0L,
                sourceEndUs = clip.endUs ?: mediaInfoExtractor.getVideoDuration(clip.inputPath),
                playbackSpeed = clip.playbackSpeed,
                reverseVideo = clip.reverseVideo,
                speedRamp = clip.speedRamp,
            )
        }

        val trims = VideoGlobalTrimCalculator.applyGlobalTrim(
            clips = inputs,
            globalStartUs = globalStartUs,
            globalEndUs = globalEndUs,
            globalPlaybackSpeed = globalPlaybackSpeed,
        )

        val result = mutableListOf<VideoClip>()
        clips.forEachIndexed { index, clip ->
            val trim = trims[index]
            if (trim == null) {
                Log.d(RENDER_TAG, "Skipping clip (outside global trim range): ${clip.inputPath}")
            } else {
                result.add(
                    clip.copy(
                        startUs = trim.sourceStartUs,
                        endUs = trim.sourceEndUs,
                        speedRamp = trim.speedRamp,
                    )
                )
                Log.d(
                    RENDER_TAG,
                    "Added trimmed clip: start=${trim.sourceStartUs / 1000}ms, " +
                            "end=${trim.sourceEndUs / 1000}ms, " +
                            "duration=${(trim.sourceEndUs - trim.sourceStartUs) / 1000}ms"
                )
            }
        }

        return result
    }

    /**
     * Materializes any clip still flagged as reversed. In normal operation
     * [RenderVideo] pre-renders reversed clips BEFORE the sequence is built
     * (so it can report progress on the slow MediaCodec pre-render). This
     * fallback only triggers if a reversed clip somehow reaches the builder
     * directly (e.g. tests bypassing [RenderVideo]).
     */
    private fun expandReversedClips(clips: List<VideoClip>): List<VideoClip> {
        if (clips.none { it.reverseVideo }) return clips
        Log.w(
            RENDER_TAG,
            "Reversed clip reached VideoSequenceBuilder — pre-render fallback engaged " +
                    "(progress will NOT be reported for this stage)."
        )

        val result = mutableListOf<VideoClip>()
        for (clip in clips) {
            if (!clip.reverseVideo) {
                result.add(clip)
                continue
            }
            val sourceStartUs = clip.startUs ?: 0L
            val sourceEndUs = clip.endUs ?: mediaInfoExtractor.getVideoDuration(clip.inputPath)
            if (sourceEndUs <= sourceStartUs) {
                Log.w(RENDER_TAG, "Skipping reversed clip with invalid range: ${clip.inputPath}")
                continue
            }
            try {
                val reversed = VideoReverser.reverseSync(
                    context = context,
                    inputPath = clip.inputPath,
                    segmentStartUs = sourceStartUs,
                    segmentEndUs = sourceEndUs,
                    includeAudio = enableAudio && (clip.volume ?: 1.0f) > 0f,
                )
                temporaryFiles.add(java.io.File(reversed.outputPath))
                if (clip.stabilization != null) {
                    Log.w(
                        RENDER_TAG,
                        "Stabilization is not supported with reverse yet and is skipped: " +
                                clip.inputPath
                    )
                }
                result.add(
                    clip.copy(
                        inputPath = reversed.outputPath,
                        startUs = 0L,
                        endUs = reversed.durationUs.takeIf { it > 0 },
                        reverseVideo = false,
                        // Not blended in reverse, as on iOS.
                        frameBlending = false,
                        // Its keyframes belong to the forward source's timestamps.
                        stabilization = null,
                        keyframes = reversedSegmentKeyframes(
                            clip.keyframes, reversed.firstSourcePtsUs
                        ),
                    )
                )
            } catch (e: Exception) {
                // See RenderVideo.preReverseClips.
                if (EncoderFailureClassifier.isTransientResourceFailure(e)) {
                    temporaryFiles.forEach { it.delete() }
                    throw e
                }
                Log.e(
                    RENDER_TAG,
                    "Reverse pre-render failed for ${clip.inputPath}: ${e.message}. " +
                            "Falling back to forward playback."
                )
                // The ramp runs in the order the clip was to play, so it
                // turns round with it.
                result.add(
                    clip.copy(
                        reverseVideo = false,
                        frameBlending = false,
                        speedRamp = clip.speedRamp?.reversed(),
                    )
                )
            }
        }
        return result
    }
}
