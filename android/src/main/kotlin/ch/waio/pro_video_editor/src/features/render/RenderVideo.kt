package ch.waio.pro_video_editor.src.features.render

import RENDER_TAG
import android.content.Context
import ch.waio.pro_video_editor.effects.CustomClipTransitions
import ch.waio.pro_video_editor.effects.CustomVideoEffects
import android.os.Handler
import android.os.Looper
import androidx.media3.common.util.UnstableApi
import androidx.media3.transformer.Composition
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.ProgressHolder
import androidx.media3.transformer.Transformer
import ch.waio.pro_video_editor.src.shared.logging.PluginLog as Log
import java.io.File
import java.util.UUID
import java.util.concurrent.CancellationException
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import mapFormatToMimeType
import ch.waio.pro_video_editor.src.features.render.helpers.BitrateCapPolicy
import ch.waio.pro_video_editor.src.features.render.helpers.EncoderFailureClassifier
import ch.waio.pro_video_editor.src.features.render.helpers.HdrToneMapping
import ch.waio.pro_video_editor.src.features.render.helpers.LoudnessCeiling
import ch.waio.pro_video_editor.src.features.render.helpers.RenderSourceFormats
import ch.waio.pro_video_editor.src.features.render.helpers.ResilientVideoEncoderFactory
import ch.waio.pro_video_editor.src.features.render.helpers.applyComposition
import ch.waio.pro_video_editor.src.features.render.helpers.ConfigurableInAppMp4Muxer
import ch.waio.pro_video_editor.src.features.render.helpers.VideoTranscoder
import ch.waio.pro_video_editor.src.features.render.helpers.VideoReverser
import ch.waio.pro_video_editor.src.features.render.helpers.reversedSegmentKeyframes
import ch.waio.pro_video_editor.src.features.render.helpers.ClipTransitionGeometry
import ch.waio.pro_video_editor.src.features.render.helpers.ClipTransitionRenderer
import ch.waio.pro_video_editor.src.features.render.helpers.MediaInfoExtractor
import ch.waio.pro_video_editor.src.features.render.helpers.PictureStartSnapping
import ch.waio.pro_video_editor.src.features.render.models.ChromaKeyConfig
import ch.waio.pro_video_editor.src.features.render.models.CodecResourceExhaustedException
import ch.waio.pro_video_editor.src.features.render.models.RenderConfig
import ch.waio.pro_video_editor.src.features.render.models.RenderJobHandle
import ch.waio.pro_video_editor.src.features.render.models.VideoClip
import ch.waio.pro_video_editor.src.features.render.models.averageSpeed
import ch.waio.pro_video_editor.src.features.render.models.croppedSpeedRamp
import ch.waio.pro_video_editor.src.features.render.models.headSpeed
import ch.waio.pro_video_editor.src.features.render.models.tailSpeed
import ch.waio.pro_video_editor.src.features.render.models.VideoEncoderConfigurationException
import ch.waio.pro_video_editor.src.shared.concurrency.ExportGate
import ch.waio.pro_video_editor.src.shared.concurrency.ExportGateGuard
import android.os.SystemClock
import ch.waio.pro_video_editor.src.features.render.models.LayerBlendMode

/**
 * Service for rendering video with applied effects and transformations.
 *
 * This class handles the complete video rendering pipeline using AndroidX Media3 Transformer:
 * - Applies visual and audio effects based on configuration
 * - Manages output file handling (both temporary and permanent)
 * - Provides progress tracking during rendering
 * - Supports cancellation of active render jobs
 * - Pre-transcodes HEVC 10-bit HDR videos when GPU effects are needed
 */
@UnstableApi
class RenderVideo(private val context: Context) {

    companion object {
        /**
         * Stall bound for a render encode. A gated render that makes no forward
         * progress for this long (a wedged [android.media.MediaCodec] session at
         * `progress == 0`) is force-cancelled so it releases its [ExportGate]
         * slot instead of holding it forever and deadlocking every later export.
         * Renders have no fixed upper length, so only the stall bound applies —
         * a slow-but-progressing long render is never killed. More generous than
         * the split's default because a heavy composited frame can legitimately
         * take longer between progress ticks.
         */
        private const val RENDER_STALL_TIMEOUT_MS = 20_000L

        private const val RENDER_POLL_INTERVAL_MS = 200L

        /**
         * The share of a render's progress the export gets when a loudness
         * ceiling follows it; measuring the export takes it up to
         * [LOUDNESS_TURN_DOWN_PROGRESS], and turning it down, when it has to
         * be, the rest of the way.
         */
        private const val LOUDNESS_EXPORT_PROGRESS = 0.85

        /** Where the progress stands when an export starts to be turned down. */
        private const val LOUDNESS_TURN_DOWN_PROGRESS = 0.9

        /**
         * Media3 error codes that mean "a codec could not be brought up". Each
         * can be either transient resource pressure or a permanent
         * incompatibility, so the cause chain decides (see [mapExportException]).
         */
        private val CODEC_INIT_ERROR_CODES = setOf(
            ExportException.ERROR_CODE_ENCODER_INIT_FAILED,
            ExportException.ERROR_CODE_ENCODING_FORMAT_UNSUPPORTED,
            // A starved *decoder* (a preview player still holding one, a
            // concurrent export) is exactly as transient as a starved encoder.
            ExportException.ERROR_CODE_DECODER_INIT_FAILED,
        )
    }

    private val effectsProcessor = EffectsProcessor()
    private val mediaInfoExtractor = MediaInfoExtractor(context)

    private val videoTranscoder = VideoTranscoder(context)

    /**
     * Checks if the render configuration includes GPU-intensive effects
     * that are incompatible with HEVC 10-bit HDR videos.
     */
    private fun hasGpuEffects(config: RenderConfig): Boolean {
        // These effects use GPU surfaces and fail with HEVC 10-bit HDR
        val hasImageLayers = config.imageLayers.isNotEmpty()
        val hasBlur = config.blur != null && config.blur > 0.0
        val hasColorFilters = config.colorFilters.isNotEmpty()

        // The chroma key is an ES 2.0 SDR shader, so a 10-bit HDR source has to
        // be transcoded down first. Checked at every level it can be set:
        // globally, per clip, and — for the layered path — per layer and per
        // layer clip.
        val hasChromaKey = config.chromaKey != null ||
                config.videoClips.any { it.chromaKey != null } ||
                config.composition?.layers?.any { layer ->
                    layer.chromaKey != null || layer.clips.any { it.chromaKey != null }
                } == true

        // The video effects shader is ES 2.0 SDR too, and so is every custom
        // effect's history and pass-through.
        val hasEffects = config.effects.isNotEmpty() || config.customEffects.isNotEmpty()

        // So are a layer mask's shaders; they only exist on the layered path.
        val hasLayerMask = config.composition?.layers?.any {
            it.mask != null || it.shapeMask != null
        } == true

        // And the shaders that capture and blend the layers from the lowest
        // blended one up (see CapturedVideoLayers).
        val hasLayerBlend = config.composition?.layers?.any {
            it.blendMode != LayerBlendMode.NORMAL
        } == true

        return hasImageLayers || hasBlur || hasColorFilters || hasChromaKey || hasEffects ||
                hasLayerMask || hasLayerBlend
    }

    /**
     * Checks if transcoding is needed for video compatibility.
     * 
     * Transcoding is needed when:
     * 1. GPU effects are used with HEVC 10-bit HDR videos
     * 2. Multiple videos are being merged and at least one is HEVC 10-bit
     *    (mixing different codecs in a composition can cause frame processing errors)
     * 3. SDR is asked for and a pre-render would read an HDR clip before the
     *    export pass could tone-map it
     */
    private fun needsPreTranscoding(config: RenderConfig): Boolean {
        // Check for GPU effects
        if (hasGpuEffects(config)) {
            return true
        }

        if (HdrToneMapping.needsPreTranscode(config)) {
            return true
        }

        // When multiple clips are being merged, check if any need transcoding
        // Mixing different codecs (HEVC + H.264) can cause frame processing errors
        if (config.videoClips.size > 1) {
            val hasAnyHevc10bit = config.videoClips.any { clip ->
                videoTranscoder.needsTranscoding(clip.inputPath)
            }
            if (hasAnyHevc10bit) {
                Log.d(
                    RENDER_TAG, "Multiple video clips with HEVC 10-bit detected, " +
                            "pre-transcoding to ensure codec compatibility"
                )
                return true
            }
        }

        return false
    }

    /**
     * Starts an asynchronous video render job.
     *
     * This method configures and starts a Media3 Transformer to process the video
     * with the specified effects. The operation runs asynchronously and provides
     * callbacks for progress updates, completion, and errors.
     *
     * @param config Complete render configuration including input, output, and effects
     * @param onProgress Callback invoked with progress updates (0.0 to 1.0)
     * @param onComplete Callback invoked on success with output bytes (null if saved to file)
     * @param onError Callback invoked if rendering fails
     * @return RenderJobHandle that can be used to cancel the render job
     */
    fun render(
        config: RenderConfig,
        onProgress: (Double) -> Unit,
        onComplete: (ByteArray?) -> Unit,
        onError: (Throwable) -> Unit
    ): RenderJobHandle {
        if (!PictureStartSnapping.isNeeded(config)) {
            return startRender(config, onProgress, onComplete, onError)
        }
        // Every stage reads the clips' trims, so they move onto the pictures
        // they name once, first. That reads the samples around each trim,
        // which is too slow for the main thread this is called on.
        val lock = Any()
        var canceled = false
        var started: RenderJobHandle? = null
        Thread {
            val snapped = PictureStartSnapping.snapped(context, config)
            Handler(Looper.getMainLooper()).post {
                synchronized(lock) {
                    if (!canceled) {
                        started = startRender(snapped, onProgress, onComplete, onError)
                    }
                }
            }
        }.start()
        return RenderJobHandle {
            val handle = synchronized(lock) {
                canceled = true
                started
            }
            if (handle != null) {
                handle.cancel()
            } else {
                // Cancelled before it started, the job has nothing to tear
                // down but must still report its end, as a started one does.
                onError(CancellationException("Render canceled"))
            }
        }
    }

    private fun startRender(
        config: RenderConfig,
        onProgress: (Double) -> Unit,
        onComplete: (ByteArray?) -> Unit,
        onError: (Throwable) -> Unit
    ): RenderJobHandle {
        // Before any pre-transcode, reverse or transition pass: a misspelled id
        // should not cost minutes of work first.
        config.customEffects.firstOrNull { !CustomVideoEffects.isRegistered(it.id) }?.let {
            onError(
                IllegalArgumentException(
                    "No custom video effect is registered under \"${it.id}\""
                )
            )
            return RenderJobHandle {}
        }

        // A transition that cannot be rendered turns into a hard cut, which
        // would hide a misspelled id.
        config.videoClips.firstNotNullOfOrNull { clip ->
            clip.transition?.custom?.takeUnless { CustomClipTransitions.isRegistered(it.id) }
        }?.let {
            onError(
                IllegalArgumentException(
                    "No custom clip transition is registered under \"${it.id}\""
                )
            )
            return RenderJobHandle {}
        }

        val shouldStopPolling = AtomicBoolean(false)
        // Set only by the cancel handle: once the transformer has finished,
        // [shouldStopPolling] is set too, and the loudness pass after it still
        // has to tell a cancel apart.
        val canceled = AtomicBoolean(false)
        val mainHandler = Handler(Looper.getMainLooper())
        var transcodedFiles: List<String> = emptyList()
        var reversedFiles: List<String> = emptyList()
        var transitionFiles: List<String> = emptyList()
        val transformerRef = AtomicReference<Transformer?>(null)
        val outputFileRef = AtomicReference<File?>(null)
        // The turned-down copy a loudness ceiling is writing, if any, so a
        // cancel can delete it.
        val loudnessScratchRef = AtomicReference<File?>(null)
        // Holds the process-wide encoder slot for this render's transformer
        // phase; released on every terminal path (success, error, stall, cancel).
        val exportGate = ExportGateGuard()
        // Pre-rendered audio WAV temps for the active composition, exposed so the
        // external-cancel terminal (which is listener-silent) can delete them too.
        val audioTempFilesRef = AtomicReference<List<File>>(emptyList())

        val needsPreTranscode = needsPreTranscoding(config)
        val needsPreReverse = config.videoClips.any { it.reverseVideo }
        // An overlap transition on a non-last clip blends into the next clip; on
        // the last (or only) clip it wraps into the first for a seamless loop.
        // Both are baked by [preRenderTransitions], so either needs the stage.
        val needsPreTransitions =
                config.videoClips.any { it.transition?.isOverlap == true }

        // Progress split across the slow pre-render stages and the transformer.
        // Reverse + overlap-transition pre-renders each get a share; whatever is
        // left belongs to the transformer phase.
        val reverseShare = if (needsPreReverse) 0.4 else 0.0
        val transitionShare = if (needsPreTransitions) 0.4 else 0.0
        val transformShare = 1.0 - reverseShare - transitionShare
        val reverseProgress: (Double) -> Unit = { p ->
            onProgress((p * reverseShare).coerceIn(0.0, 1.0))
        }
        val transitionProgress: (Double) -> Unit = { p ->
            onProgress((reverseShare + p * transitionShare).coerceIn(0.0, 1.0))
        }
        val transformProgress: (Double) -> Unit = { p ->
            onProgress(
                (reverseShare + transitionShare + p * transformShare).coerceIn(0.0, 1.0)
            )
        }

        val cleanupAllPreFiles: () -> Unit = {
            videoTranscoder.cleanupTranscodedFiles(transcodedFiles)
            VideoReverser.cleanupReversedFiles(reversedFiles)
            ClipTransitionRenderer.cleanupFiles(transitionFiles)
        }

        if (!needsPreTranscode && !needsPreReverse && !needsPreTransitions) {
            // Fast path: nothing to pre-process.
            renderInternal(
                config = config,
                onProgress = onProgress,
                onComplete = onComplete,
                onError = onError,
                shouldStopPolling = shouldStopPolling,
                canceled = canceled,
                mainHandler = mainHandler,
                transformerRef = transformerRef,
                outputFileRef = outputFileRef,
                loudnessScratchRef = loudnessScratchRef,
                exportGate = exportGate,
                audioTempFilesRef = audioTempFilesRef
            )
        } else {
            Thread {
                try {
                    var workingConfig = config

                    // 1) Pre-transcode HEVC 10-bit clips (if needed).
                    if (needsPreTranscode) {
                        Log.d(RENDER_TAG, "Pre-transcoding HEVC 10-bit videos...")
                        // Both paths, not just the single-track one: a GPU
                        // effect on a composition layer needs its clips
                        // transcoded too. ChromaKeyEffect is an ES 2.0 SDR
                        // shader and hard-fails on an HDR input, so leaving the
                        // layered clips untouched here aborted the export.
                        val inputPaths = RenderSourceFormats.inputPaths(workingConfig)
                        val transcodeMap = if (config.toneMapHdrToSdr) {
                            videoTranscoder.transcodeClipsIfNeeded(
                                inputPaths, HdrToneMapping.toneMappingMode()
                            )
                        } else {
                            videoTranscoder.transcodeClipsIfNeeded(inputPaths)
                        }
                        transcodedFiles = transcodeMap.values
                            .filter { it.contains("transcoded_") }
                        if (transcodedFiles.isNotEmpty()) {
                            Log.i(
                                RENDER_TAG,
                                "Pre-transcoded ${transcodedFiles.size} HEVC 10-bit videos to H.264"
                            )
                        }
                        fun retarget(clip: VideoClip): VideoClip {
                            val newPath = transcodeMap[clip.inputPath] ?: clip.inputPath
                            return if (newPath != clip.inputPath) {
                                clip.copy(inputPath = newPath)
                            } else clip
                        }
                        workingConfig = workingConfig.copy(
                            videoClips = workingConfig.videoClips.map(::retarget),
                            composition = workingConfig.composition?.let { composition ->
                                composition.copy(
                                    layers = composition.layers.map { layer ->
                                        layer.copy(clips = layer.clips.map(::retarget))
                                    }
                                )
                            }
                        )
                    }

                    // 2) Pre-render reversed clips into single forward MP4 temp files.
                    if (needsPreReverse && !shouldStopPolling.get()) {
                        Log.d(
                            RENDER_TAG,
                            "Pre-rendering reversed segments (" +
                                    "${workingConfig.videoClips.count { it.reverseVideo }} clip(s))"
                        )
                        val reversedPaths = mutableListOf<String>()
                        val reversedClips = preReverseClips(
                            workingConfig.videoClips,
                            enableAudio = workingConfig.enableAudio,
                            shouldStop = shouldStopPolling,
                            collectPath = { reversedPaths.add(it) },
                            onProgress = { f -> reverseProgress(f.toDouble()) },
                        )
                        reversedFiles = reversedPaths
                        workingConfig = workingConfig.copy(videoClips = reversedClips)
                        // Make sure the bar fully fills the reverse share before
                        // the transformer phase starts.
                        reverseProgress(1.0)
                    }

                    // 3) Pre-render overlap transitions (dissolve/slide/push/wipe)
                    //    into short blended clips spliced between the neighbours.
                    if (needsPreTransitions && !shouldStopPolling.get()) {
                        Log.d(RENDER_TAG, "Pre-rendering overlap clip transitions")
                        val paths = mutableListOf<String>()
                        val transitionedClips = preRenderTransitions(
                            workingConfig.videoClips,
                            enableAudio = workingConfig.enableAudio,
                            globalChromaKey = workingConfig.chromaKey,
                            endUs = ClipTransitionGeometry.clipTimelineEndUs(
                                workingConfig.endUs, workingConfig.playbackSpeed
                            ),
                            shouldStop = shouldStopPolling,
                            collectPath = { paths.add(it) },
                            onProgress = { f -> transitionProgress(f.toDouble()) },
                        )
                        transitionFiles = paths
                        workingConfig = workingConfig.copy(videoClips = transitionedClips)
                        transitionProgress(1.0)
                    }

                    val finalConfig = workingConfig
                    mainHandler.post {
                        if (shouldStopPolling.get()) {
                            cleanupAllPreFiles()
                            return@post
                        }
                        renderInternal(
                            config = finalConfig,
                            onProgress = transformProgress,
                            onComplete = { result ->
                                cleanupAllPreFiles()
                                onComplete(result)
                            },
                            onError = { error ->
                                cleanupAllPreFiles()
                                onError(error)
                            },
                            shouldStopPolling = shouldStopPolling,
                            canceled = canceled,
                            mainHandler = mainHandler,
                            transformerRef = transformerRef,
                            outputFileRef = outputFileRef,
                            loudnessScratchRef = loudnessScratchRef,
                            exportGate = exportGate,
                            audioTempFilesRef = audioTempFilesRef
                        )
                    }
                } catch (e: Exception) {
                    mainHandler.post {
                        cleanupAllPreFiles()
                        onError(e)
                    }
                }
            }.start()
        }

        // Return cancellation handle
        return RenderJobHandle {
            canceled.set(true)
            shouldStopPolling.set(true)
            mainHandler.removeCallbacksAndMessages(null)
            transformerRef.get()?.cancel()
            // Transformer.cancel() is listener-silent, so no terminal callback
            // will run — release the encoder slot and clean up here so a
            // cancelled render neither leaves the gate held nor leaks its
            // pre-rendered audio WAV temps.
            exportGate.release()
            cleanupAudioTempFiles(audioTempFilesRef.get())
            videoTranscoder.cleanupTranscodedFiles(transcodedFiles)
            VideoReverser.cleanupReversedFiles(reversedFiles)
            ClipTransitionRenderer.cleanupFiles(transitionFiles)
            loudnessScratchRef.get()?.delete()
            if (config.outputPath == null) {
                outputFileRef.get()?.delete()
            }
            // The teardown above is the whole of this job's unwinding, and
            // nothing else will report it: the transformer is silent and its
            // queued callbacks are gone. Say so — the caller holds a job
            // restarted under this id until the cancelled one has reported.
            onError(CancellationException("Render canceled"))
        }
    }

    /**
     * Pre-renders all clips with `reverseVideo == true` into single forward
     * MP4 temp files using [VideoReverser], and returns the rewritten clip
     * list. Forward clips pass through unchanged.
     */
    private fun preReverseClips(
        clips: List<VideoClip>,
        enableAudio: Boolean,
        shouldStop: AtomicBoolean,
        collectPath: (String) -> Unit,
        onProgress: (Float) -> Unit,
    ): List<VideoClip> {
        val reversedClipIndices = clips.withIndex()
            .filter { it.value.reverseVideo }
            .map { it.index }
        if (reversedClipIndices.isEmpty()) return clips
        val totalReversed = reversedClipIndices.size
        val result = clips.toMutableList()
        reversedClipIndices.forEachIndexed { progressIdx, clipIdx ->
            if (shouldStop.get()) return result
            val clip = clips[clipIdx]
            val startUs = clip.startUs ?: 0L
            val endUs = clip.endUs
                ?: mediaInfoExtractor.getVideoDuration(clip.inputPath)
            try {
                val reversed = VideoReverser.reverseSync(
                    context = context,
                    inputPath = clip.inputPath,
                    segmentStartUs = startUs,
                    segmentEndUs = endUs,
                    includeAudio = enableAudio && (clip.volume ?: 1.0f) > 0f,
                    onProgress = { clipFraction ->
                        // Map per-clip progress into the overall reverse phase.
                        val overall = (progressIdx + clipFraction) / totalReversed
                        onProgress(overall.coerceIn(0f, 1f))
                    },
                )
                collectPath(reversed.outputPath)
                if (clip.stabilization != null) {
                    Log.w(
                        RENDER_TAG,
                        "Clip $clipIdx: stabilization is not supported with reverse yet " +
                                "and is skipped"
                    )
                }
                result[clipIdx] = clip.copy(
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
            } catch (e: Exception) {
                Log.e(
                    RENDER_TAG,
                    "Reverse pre-render failed for ${clip.inputPath}: ${e.message}. " +
                            "Falling back to forward playback."
                )
                // The ramp runs in the order the clip was to play, so it
                // turns round with it.
                result[clipIdx] = clip.copy(
                    reverseVideo = false,
                    frameBlending = false,
                    speedRamp = clip.speedRamp?.reversed(),
                )
            }
        }
        return result
    }

    /**
     * Pre-renders overlap transitions (dissolve/slide/push/wipe) into short
     * blended MP4 clips and rewrites the clip list so the main pipeline sees
     * plain forward clips:
     *
     * For a transition between clip *i* and *i+1*, [ClipTransitionGeometry]
     * resolves the blend in OUTPUT (post-speed) time: clip *i* is shortened by
     * `output * speed_i` of source, the blended clip (output duration) is
     * inserted, and clip *i+1*'s head is trimmed by `output * speed_{i+1}` of
     * source. The blend itself is rendered at the requested speed for each side,
     * so footage inside the transition plays at the same speed as the rest of
     * the clip. If a transition cannot be rendered (e.g. dimension mismatch or
     * not enough content) it degrades to a hard cut.
     *
     * A blend that would start at or after [endUs] (the render's end on the
     * clips' timeline) never reaches the output, so it is not rendered: the
     * outgoing tail stands in for it at the same length, which keeps every later
     * clip where the blend would have put it.
     */
    private fun preRenderTransitions(
        clips: List<VideoClip>,
        enableAudio: Boolean,
        globalChromaKey: ChromaKeyConfig?,
        endUs: Long?,
        shouldStop: AtomicBoolean,
        collectPath: (String) -> Unit,
        onProgress: (Float) -> Unit,
    ): List<VideoClip> {
        // An overlap transition on the last/only clip loops back into the first
        // clip (seamless loop). Captured before the between-clip pass clears it.
        val wrapTransition = clips.lastOrNull()?.transition?.takeIf {
            it.isOverlap && !clips.last().reverseVideo && !clips.first().reverseVideo
        }
        val betweenCount = if (clips.size >= 2) {
            (0 until clips.size - 1).count { clips[it].transition?.isOverlap == true }
        } else 0
        if (betweenCount == 0 && wrapTransition == null) return clips

        // The planning below and the pass after it both need every source's
        // length; probe each one once.
        val sourceDurations = HashMap<String, Long>()
        fun sourceEndUs(clip: VideoClip): Long = clip.endUs
            ?: sourceDurations.getOrPut(clip.inputPath) {
                mediaInfoExtractor.getVideoDuration(clip.inputPath)
            }
        fun outputUs(clip: VideoClip): Long = ClipTransitionGeometry.outputDurationUs(
            sourceEndUs(clip) - (clip.startUs ?: 0L), clip.averageSpeed()
        )

        // Each blend is a full encode, so on a long timeline cut short by the
        // render's end most of the pass would go into blends nobody sees.
        val pastEnd = if (endUs == null) BooleanArray(clips.size) else {
            ClipTransitionGeometry.blendsPastEnd(
                clips = clips.mapIndexed { index, clip ->
                    val next = clips.getOrNull(index + 1)
                    ClipTransitionGeometry.TimelineClip(
                        sourceDurationUs = sourceEndUs(clip) - (clip.startUs ?: 0L),
                        // A speed ramp lays out at its average speed: good
                        // enough to tell which blends start past the end,
                        // which only a few milliseconds could change.
                        speed = clip.averageSpeed(),
                        blendDurationUs = clip.transition?.takeIf {
                            it.isOverlap && next != null &&
                                    !clip.reverseVideo && !next.reverseVideo
                        }?.durationUs,
                    )
                },
                endUs = endUs,
                startOffsetUs = -(wrapTransition?.durationUs ?: 0L),
            )
        }
        val skippedCount = pastEnd.count { it }
        if (skippedCount > 0) {
            Log.d(RENDER_TAG, "Transition: $skippedCount blend(s) start after the render end")
        }
        // A skipped blend takes no time, so progress leaves it out.
        val total = (betweenCount - skippedCount + (if (wrapTransition != null) 1 else 0))
            .coerceAtLeast(1)

        val work = clips.toMutableList()
        val result = mutableListOf<VideoClip>()
        // Append an original clip only if it still has positive duration. A blend
        // can consume a neighbouring clip entirely (two adjacent transitions
        // sharing a clip), leaving a zero-length body — drop it and let the blend
        // clip take its place rather than feed a zero-length clip to the composer.
        fun addClip(clip: VideoClip) {
            val start = clip.startUs ?: 0L
            val end = clip.endUs
            if (end == null || end > start) result.add(clip)
        }
        var doneCount = 0
        var i = 0

        while (i < work.size) {
            val current = work[i]
            val next = work.getOrNull(i + 1)
            val transition = current.transition

            val canOverlap = next != null && transition != null && transition.isOverlap &&
                    !current.reverseVideo && !next.reverseVideo

            if (shouldStop.get() || !canOverlap) {
                // Clear an overlap transition so it is not reinterpreted later.
                addClip(if (transition?.isOverlap == true) current.copy(transition = null) else current)
                i++
                continue
            }

            val curStart = current.startUs ?: 0L
            val curEnd = sourceEndUs(current)
            val nextStart = next.startUs ?: 0L
            val nextEnd = sourceEndUs(next)
            val curDur = curEnd - curStart
            val nextDur = nextEnd - nextStart

            // Resolve the overlap geometry in OUTPUT (post-speed) time so the
            // requested transition duration matches the non-transition timeline
            // and each side consumes `output * speed` of its own source. A
            // ramp's side is averaged over the blend as it will play, which a
            // shorter clip cuts below the requested duration.
            val blendUs = minOf(transition.durationUs, outputUs(current), outputUs(next))
            val plan = ClipTransitionGeometry.planOverlap(
                outgoingSourceDurationUs = curDur,
                incomingSourceDurationUs = nextDur,
                transitionDurationUs = transition.durationUs,
                outgoingSpeed = current.tailSpeed(blendUs, curDur),
                incomingSpeed = next.headSpeed(blendUs, nextDur),
            )

            if (plan == null) {
                Log.w(RENDER_TAG, "Transition: not enough content for boundary $i, hard cut")
                addClip(current.copy(transition = null))
                doneCount++
                onProgress((doneCount.toFloat() / total).coerceIn(0f, 1f))
                i++
                continue
            }

            val tailSrc = plan.outgoingTailSourceUs
            val headSrc = plan.incomingHeadSourceUs

            if (pastEnd[i]) {
                // The outgoing tail stands in for the blend nobody sees. It is
                // split off so the first and last clips, which a loop wrap
                // reads, end up as they would beside a blend.
                addClip(
                    current.copy(
                        endUs = curEnd - tailSrc,
                        transition = null,
                        speedRamp = current.croppedSpeedRamp(0L, curDur - tailSrc, curDur),
                    )
                )
                addClip(
                    current.copy(
                        startUs = curEnd - tailSrc,
                        endUs = curEnd,
                        transition = null,
                        speedRamp = current.croppedSpeedRamp(curDur - tailSrc, curDur, curDur),
                    )
                )
                work[i + 1] = next.copy(
                    startUs = nextStart + headSrc,
                    speedRamp = next.croppedSpeedRamp(headSrc, nextDur, nextDur),
                )
                i++
                continue
            }

            val rendered = ClipTransitionRenderer.renderSync(
                context = context,
                outgoingPath = current.inputPath,
                outTailStartUs = curEnd - tailSrc,
                outTailEndUs = curEnd,
                incomingPath = next.inputPath,
                inHeadStartUs = nextStart,
                inHeadEndUs = nextStart + headSrc,
                outputDurationUs = plan.outputDurationUs,
                type = transition.type,
                direction = transition.direction,
                curve = transition.curve,
                custom = transition.custom,
                // A muted side still lets the other fade in or out.
                includeAudio = enableAudio &&
                        ((current.volume ?: 1.0f) > 0f || (next.volume ?: 1.0f) > 0f),
                outgoingVolume = current.volume,
                outgoingEqualizer = current.equalizer,
                incomingVolume = next.volume,
                incomingEqualizer = next.equalizer,
                outgoingKeyframes = current.keyframes,
                incomingKeyframes = next.keyframes,
                outgoingFrameBlending = current.frameBlending,
                incomingFrameBlending = next.frameBlending,
                onProgress = { f ->
                    onProgress(((doneCount + f) / total).coerceIn(0f, 1f))
                },
            )

            if (rendered != null) {
                collectPath(rendered.outputPath)
                // Keep the outgoing clip's speed; it now ends `tailSrc` of source
                // earlier (those frames moved into the speed-adjusted blend).
                addClip(
                    current.copy(
                        endUs = curEnd - tailSrc,
                        transition = null,
                        speedRamp = current.croppedSpeedRamp(0L, curDur - tailSrc, curDur),
                    )
                )
                val blendKey = blendChromaKey(current, next, globalChromaKey, "$i")
                result.add(
                    VideoClip(
                        inputPath = rendered.outputPath,
                        startUs = 0L,
                        endUs = rendered.durationUs.takeIf { it > 0 },
                        chromaKey = blendKey.config,
                        suppressChromaKey = blendKey.suppressed,
                    )
                )
                // Trim the incoming head in place; it keeps its own speed/transition.
                work[i + 1] = next.copy(
                    startUs = nextStart + headSrc,
                    speedRamp = next.croppedSpeedRamp(headSrc, nextDur, nextDur),
                )
            } else {
                Log.w(RENDER_TAG, "Transition render failed for boundary $i, hard cut")
                addClip(current.copy(transition = null))
            }

            doneCount++
            onProgress((doneCount.toFloat() / total).coerceIn(0f, 1f))
            i++
        }

        // Wrap pass: render the last clip's tail dissolving into the first
        // clip's head and append it, so any looping player restarts seamlessly.
        // Overlap transitions between clips already rewrote `result`, so its
        // first/last entries are the original first/last clips (blends only ever
        // sit between them).
        if (wrapTransition != null && !shouldStop.get() && result.isNotEmpty()) {
            val lastIdx = result.size - 1
            val first = result[0]
            val last = result[lastIdx]
            val singleClip = lastIdx == 0

            val firstStart = first.startUs ?: 0L
            val firstEnd = sourceEndUs(first)
            val firstDur = firstEnd - firstStart
            val lastStart = last.startUs ?: 0L
            val lastEnd = sourceEndUs(last)
            val lastDur = lastEnd - lastStart

            // Single-clip loops carve the head and tail from the same source, so
            // they need the stricter head+tail<L guard; multi-clip loops keep two
            // independent sources and reuse the ordinary overlap geometry.
            var headSpeed = first.playbackSpeed
            var tailSpeed = last.playbackSpeed
            val lastRamp = last.speedRamp
            val plan = if (singleClip && lastRamp != null) {
                // A ramp plays its head and its tail at different speeds; the
                // blend takes at most half of the clip's output, like planWrap.
                val blendUs = minOf(
                    wrapTransition.durationUs,
                    lastRamp.outputDurationUs(lastDur) / 2,
                )
                headSpeed = last.headSpeed(blendUs, lastDur)
                tailSpeed = last.tailSpeed(blendUs, lastDur)
                ClipTransitionGeometry.planWrap(
                    sourceDurationUs = lastDur,
                    transitionDurationUs = blendUs,
                    tailSpeed = tailSpeed,
                    headSpeed = headSpeed,
                )
            } else if (singleClip) {
                ClipTransitionGeometry.planWrap(
                    sourceDurationUs = lastDur,
                    transitionDurationUs = wrapTransition.durationUs,
                    speed = last.playbackSpeed,
                )
            } else {
                val blendUs = minOf(wrapTransition.durationUs, outputUs(first), outputUs(last))
                headSpeed = first.headSpeed(blendUs, firstDur)
                tailSpeed = last.tailSpeed(blendUs, lastDur)
                ClipTransitionGeometry.planOverlap(
                    outgoingSourceDurationUs = lastDur,
                    incomingSourceDurationUs = firstDur,
                    transitionDurationUs = wrapTransition.durationUs,
                    outgoingSpeed = tailSpeed,
                    incomingSpeed = headSpeed,
                )
            }

            // Where the wrap blend would start: after every clip, less the head
            // it moves from the first clip and the tail it takes from the last.
            fun wrapStartUs(plan: ClipTransitionGeometry.OverlapPlan): Long =
                result.sumOf { outputUs(it) } -
                        ClipTransitionGeometry.outputDurationUs(
                            plan.incomingHeadSourceUs, headSpeed
                        ) -
                        ClipTransitionGeometry.outputDurationUs(
                            plan.outgoingTailSourceUs, tailSpeed
                        )

            if (plan == null) {
                Log.w(RENDER_TAG, "Loop wrap: not enough content, seamless loop skipped")
            } else if (endUs != null && wrapStartUs(plan) >= endUs) {
                // The render ends before the wrap blend would start. The first
                // clip still gives up its head, so everything inside the render
                // stays where the wrap puts it; the last keeps its tail in place
                // of the blend.
                Log.d(RENDER_TAG, "Loop wrap: starts after the render end, not rendered")
                result[0] = first.copy(
                    startUs = firstStart + plan.incomingHeadSourceUs,
                    speedRamp = first.croppedSpeedRamp(
                        plan.incomingHeadSourceUs, firstDur, firstDur
                    ),
                )
            } else {
                val tailSrc = plan.outgoingTailSourceUs
                val headSrc = plan.incomingHeadSourceUs
                val rendered = ClipTransitionRenderer.renderSync(
                    context = context,
                    outgoingPath = last.inputPath,
                    outTailStartUs = lastEnd - tailSrc,
                    outTailEndUs = lastEnd,
                    incomingPath = first.inputPath,
                    inHeadStartUs = firstStart,
                    inHeadEndUs = firstStart + headSrc,
                    outputDurationUs = plan.outputDurationUs,
                    type = wrapTransition.type,
                    direction = wrapTransition.direction,
                    curve = wrapTransition.curve,
                    custom = wrapTransition.custom,
                    includeAudio = enableAudio &&
                            ((last.volume ?: 1.0f) > 0f || (first.volume ?: 1.0f) > 0f),
                    outgoingVolume = last.volume,
                    outgoingEqualizer = last.equalizer,
                    incomingVolume = first.volume,
                    incomingEqualizer = first.equalizer,
                    outgoingKeyframes = last.keyframes,
                    incomingKeyframes = first.keyframes,
                    outgoingFrameBlending = last.frameBlending,
                    incomingFrameBlending = first.frameBlending,
                    onProgress = { f ->
                        onProgress(((doneCount + f) / total).coerceIn(0f, 1f))
                    },
                )
                if (rendered != null) {
                    collectPath(rendered.outputPath)
                    if (singleClip) {
                        // Trim both ends of the one clip; the carved head/tail
                        // moved into the appended blend.
                        result[0] = first.copy(
                            startUs = firstStart + headSrc,
                            endUs = lastEnd - tailSrc,
                            speedRamp = first.croppedSpeedRamp(
                                headSrc, lastDur - tailSrc, lastDur
                            ),
                        )
                    } else {
                        result[0] = first.copy(
                            startUs = firstStart + headSrc,
                            speedRamp = first.croppedSpeedRamp(headSrc, firstDur, firstDur),
                        )
                        result[lastIdx] = last.copy(
                            endUs = lastEnd - tailSrc,
                            speedRamp = last.croppedSpeedRamp(0L, lastDur - tailSrc, lastDur),
                        )
                    }
                    val wrapKey =
                        blendChromaKey(last, first, globalChromaKey, "loop wrap")
                    result.add(
                        VideoClip(
                            inputPath = rendered.outputPath,
                            startUs = 0L,
                            endUs = rendered.durationUs.takeIf { it > 0 },
                            chromaKey = wrapKey.config,
                            suppressChromaKey = wrapKey.suppressed,
                        )
                    )
                } else {
                    Log.w(RENDER_TAG, "Loop wrap render failed, seamless loop skipped")
                }
            }
            doneCount++
            onProgress((doneCount.toFloat() / total).coerceIn(0f, 1f))
        }

        return result
    }

    /**
     * The chroma key to apply to a pre-rendered overlap blend.
     *
     * The blend is composed from the raw sources by [ClipTransitionRenderer],
     * which knows nothing about keying, so the key has to be re-applied to its
     * output. That only has a defined meaning when both sides key the same way:
     * blending a keyed clip with an unkeyed one produces mixed colors that no
     * single key can undo. Mismatched sides are therefore left unkeyed and
     * reported, rather than silently keyed with one side's settings.
     */
    private fun blendChromaKey(
        outgoing: VideoClip,
        incoming: VideoClip,
        global: ChromaKeyConfig?,
        boundary: String,
    ): BlendChromaKey {
        // Compare the *effective* keys. A clip that leaves its own key null
        // still inherits the global one, so comparing the raw per-clip fields
        // reported a mismatch for two clips that in fact key identically.
        val outgoingKey = outgoing.chromaKey ?: global
        val incomingKey = incoming.chromaKey ?: global
        if (outgoingKey == incomingKey) return BlendChromaKey(outgoingKey, false)

        Log.w(
            RENDER_TAG,
            "Chroma key: the two clips at boundary $boundary use different keys; " +
                "the pre-rendered transition blend is emitted unkeyed"
        )
        // A null key alone would mean "inherit", and `VideoSequenceBuilder`
        // would then fall back to the global key — applying to the blend the
        // very thing this warning promises it will not. The suppress flag is
        // what makes "unkeyed" actually mean unkeyed.
        return BlendChromaKey(null, true)
    }

    /** The key for a pre-rendered blend, and whether it opts out of the global one. */
    private data class BlendChromaKey(
        val config: ChromaKeyConfig?,
        val suppressed: Boolean,
    )

    /**
     * Internal render implementation after optional pre-transcoding.
     */
    private fun renderInternal(
        config: RenderConfig,
        onProgress: (Double) -> Unit,
        onComplete: (ByteArray?) -> Unit,
        onError: (Throwable) -> Unit,
        shouldStopPolling: AtomicBoolean,
        canceled: AtomicBoolean,
        mainHandler: Handler,
        transformerRef: AtomicReference<Transformer?>,
        outputFileRef: AtomicReference<File?>,
        loudnessScratchRef: AtomicReference<File?>,
        exportGate: ExportGateGuard,
        audioTempFilesRef: AtomicReference<List<File>>
    ) {
        // Determine output file location
        val outputFile =
            if (config.outputPath != null) {
                File(config.outputPath)
            } else {
                File(
                    context.cacheDir,
                    // A UUID keeps concurrent renders from colliding on the same
                    // millisecond timestamp.
                    "video_output_${System.currentTimeMillis()}_" +
                        "${java.util.UUID.randomUUID()}.${config.outputFormat}"
                )
            }
        outputFileRef.set(outputFile)

        // Process effects from configuration. A custom effect nothing is
        // registered under fails the render here, before it holds anything.
        val (videoEffects, audioEffects) = try {
            effectsProcessor.process(config)
        } catch (e: IllegalArgumentException) {
            onError(e)
            return
        }

        val outputMimeType = mapFormatToMimeType(config.outputFormat)
        // Resilient factory tries Media3's fast default first (operating-rate =
        // MAX, so working devices keep their speed) and only retries through a
        // fallback chain (capped operating-rate → unset → Main/Baseline profile
        // → software encoder as the slow last resort) when the encoder rejects
        // it — the cause of the codec exception on many Qualcomm c2 encoders. It
        // also keeps Media3's own per-encoder fallback for bitrate/profile/level
        // adjustments.
        val encoderFactory = ResilientVideoEncoderFactory(
            context = context,
            mimeType = outputMimeType,
            bitrate = config.bitrate,
            forceVideoEncoding = shouldForceVideoEncodeForBitrateCap(config),
        )

        // Declare transformer before listener to make it accessible
        lateinit var transformer: Transformer

        val maxLoudness = config.maxLoudness?.takeIf { config.enableAudio }
        // A loudness ceiling measures the export afterwards, so the export
        // leaves the end of the progress bar to it.
        val exportProgressShare = if (maxLoudness == null) 1.0 else LOUDNESS_EXPORT_PROGRESS

        // Single terminal guard for the transformer phase: whichever of
        // completion, error or the stall watchdog fires first wins, releases the
        // encoder slot and delivers the result exactly once.
        val renderFinished = AtomicBoolean(false)

        // Build transformer with callbacks
        val transformerBuilder = Transformer.Builder(context)
            .setEncoderFactory(encoderFactory)
            .setVideoMimeType(outputMimeType)

        // Configure muxer for streaming optimization (moov atom placement)
        // true = moov at start (streamable), false = moov at end (smaller file)
        val muxerFactory = ConfigurableInAppMp4Muxer.Factory(
            attemptStreamableOutput = config.shouldOptimizeForNetworkUse
        )
        transformerBuilder.setMuxerFactory(muxerFactory)

        // Every volume, a clip's and a custom track's, is applied to that
        // source's own audio before mixing, so Media3's default mixer sums all
        // sources at unity. A mixer that assigned volumes by the order sources
        // register put them on the wrong sources: Media3 does not guarantee
        // that order, and it changed between identical renders.

        transformer = transformerBuilder
            .addListener(object : Transformer.Listener {
                override fun onCompleted(composition: Composition, result: ExportResult) {
                    if (!renderFinished.compareAndSet(false, true)) return
                    shouldStopPolling.set(true)
                    exportGate.release()

                    fun deliver() {
                        // Ensure 100% progress is always reported before completion
                        onProgress(1.0)
                        try {
                            if (config.outputPath != null) {
                                // Output saved to file, return null
                                onComplete(null)
                            } else {
                                // Read temporary file and return bytes
                                val resultBytes = outputFile.readBytes()
                                onComplete(resultBytes)
                            }
                        } catch (e: Exception) {
                            onError(e)
                        } finally {
                            mainHandler.removeCallbacksAndMessages(null)
                            if (config.outputPath == null) outputFile.delete()
                        }
                    }

                    if (maxLoudness == null) {
                        deliver()
                    } else {
                        enforceLoudnessCeiling(
                            outputFile = outputFile,
                            maxLoudness = maxLoudness,
                            streamable = config.shouldOptimizeForNetworkUse,
                            mainHandler = mainHandler,
                            transformerRef = transformerRef,
                            scratchRef = loudnessScratchRef,
                            canceled = canceled,
                            onProgress = onProgress,
                            deliver = ::deliver,
                        )
                    }
                }

                override fun onError(
                    composition: Composition,
                    result: ExportResult,
                    exception: ExportException
                ) {
                    if (!renderFinished.compareAndSet(false, true)) return
                    shouldStopPolling.set(true)
                    exportGate.release()
                    onError(mapExportException(exception))
                    if (config.outputPath == null) outputFile.delete()
                }
            })
            .build()
        transformerRef.set(transformer)

        // Watchdog terminal: a render whose encoder wedges (no forward progress
        // for the stall bound) is force-cancelled so it releases its gate slot
        // instead of deadlocking every later export.
        fun failRenderStalled(progressFraction: Double) {
            if (!renderFinished.compareAndSet(false, true)) return
            shouldStopPolling.set(true)
            try {
                transformer.cancel()
            } catch (_: Exception) {
            }
            exportGate.release()
            // transformer.cancel() is listener-silent, so the audio-temp cleanup
            // listener never runs — clean up here instead.
            cleanupAudioTempFiles(audioTempFilesRef.get())
            if (config.outputPath == null) outputFile.delete()
            val seconds = RENDER_STALL_TIMEOUT_MS / 1000
            val message = String.format(
                java.util.Locale.US,
                "Render export stalled after %ds with no progress " +
                    "[progress=%.2f format=%s bitrate=%s]",
                seconds, progressFraction, config.outputFormat,
                config.bitrate?.let { "${it / 1000}kbps" } ?: "preset"
            )
            Log.e(RENDER_TAG, message)
            onError(IllegalStateException(message))
        }

        // Create composition (now fast - no manual audio mixing needed, Media3 handles it natively)
        Thread {
            try {
                val compositionResult = applyComposition(
                    context = context,
                    config = config,
                    videoEffects = videoEffects,
                    audioEffects = audioEffects
                )

                mainHandler.post {
                    if (compositionResult != null) {
                        val composition = compositionResult.composition
                        val audioTempFiles = compositionResult.temporaryFiles

                        transformer.addListener(object : Transformer.Listener {
                            override fun onCompleted(
                                composition: Composition,
                                result: ExportResult
                            ) {
                                cleanupAudioTempFiles(audioTempFiles)
                            }

                            override fun onError(
                                composition: Composition,
                                result: ExportResult,
                                exception: ExportException
                            ) {
                                cleanupAudioTempFiles(audioTempFiles)
                            }
                        })

                        // Serialize against other encodes (concurrent splits/
                        // renders). The wait is before the transformer starts and
                        // before the stall watchdog arms, so queueing never counts
                        // as a stall.
                        audioTempFilesRef.set(audioTempFiles)
                        ExportGate.acquire {
                            exportGate.markHeld()
                            if (shouldStopPolling.get() || renderFinished.get()) {
                                // Cancelled/finished while queued: hand the slot back.
                                exportGate.release()
                                cleanupAudioTempFiles(audioTempFiles)
                                return@acquire
                            }

                            // Transformer.start() can throw synchronously (illegal
                            // output/encoder config); on that path no listener fires,
                            // so release the slot and surface the error here or the
                            // gate would leak and deadlock every later export.
                            try {
                                transformer.start(composition, outputFile.absolutePath)
                            } catch (e: Exception) {
                                if (renderFinished.compareAndSet(false, true)) {
                                    shouldStopPolling.set(true)
                                    exportGate.release()
                                    cleanupAudioTempFiles(audioTempFiles)
                                    if (config.outputPath == null) outputFile.delete()
                                    onError(e)
                                }
                                return@acquire
                            }

                            // Progress tracking loop + stall watchdog. `lastAdvanceAt`
                            // marks the last whole-percent advance; if progress
                            // never moves for the stall bound (a wedged encoder at
                            // 0%) the render is failed and the slot released.
                            val progressHolder = ProgressHolder()
                            mainHandler.post(object : Runnable {
                                private var lastProgress = -1
                                private val startedAt = SystemClock.uptimeMillis()
                                private var lastAdvanceAt = startedAt

                                override fun run() {
                                    if (shouldStopPolling.get()) return

                                    val progressState =
                                        transformer.getProgress(progressHolder)
                                    val now = SystemClock.uptimeMillis()
                                    val percent = progressHolder.progress
                                    if (percent >= 0) {
                                        onProgress(percent / 100.0 * exportProgressShare)
                                        if (percent > lastProgress) {
                                            lastProgress = percent
                                            lastAdvanceAt = now
                                        }
                                    }

                                    // Progress can't be determined for some exports
                                    // (e.g. image inputs report UNAVAILABLE); don't
                                    // count those as a stall.
                                    val trackable = progressState !=
                                        Transformer.PROGRESS_STATE_UNAVAILABLE
                                    if (!trackable) lastAdvanceAt = now

                                    val bound = stallBoundMs(startedAt, now, lastProgress)
                                    if (trackable && now - lastAdvanceAt >= bound) {
                                        failRenderStalled(lastProgress.coerceAtLeast(0) / 100.0)
                                        return
                                    }

                                    mainHandler.postDelayed(this, RENDER_POLL_INTERVAL_MS)
                                }
                            })
                        }
                    } else {
                        onError(IllegalStateException("Failed to create composition"))
                    }
                }
            } catch (e: Exception) {
                mainHandler.post {
                    onError(e)
                }
            }
        }.start()
    }

    /**
     * Turns [outputFile]'s sound down to [maxLoudness] when the export came out
     * louder, then calls [deliver] on the main thread; see [LoudnessCeiling].
     *
     * A measurement or a second pass that fails or stalls leaves the export
     * as it was: a finished, playable video, only louder than asked. A
     * canceled render delivers nothing, since its handle has already reported
     * it. Reports progress from [LOUDNESS_EXPORT_PROGRESS] on.
     */
    private fun enforceLoudnessCeiling(
        outputFile: File,
        maxLoudness: Double,
        streamable: Boolean,
        mainHandler: Handler,
        transformerRef: AtomicReference<Transformer?>,
        scratchRef: AtomicReference<File?>,
        canceled: AtomicBoolean,
        onProgress: (Double) -> Unit,
        deliver: () -> Unit,
    ) {
        Thread {
            val measureStartedAt = SystemClock.uptimeMillis()
            var reportedPercent = -1
            val loudness = try {
                LoudnessCeiling.measure(
                    outputFile,
                    shouldStop = canceled::get,
                    onProgress = { fraction ->
                        // Once per whole percent, not once per audio buffer.
                        val percent = (fraction * 100).toInt()
                        if (percent > reportedPercent) {
                            reportedPercent = percent
                            val progress = LOUDNESS_EXPORT_PROGRESS + percent / 100.0 *
                                (LOUDNESS_TURN_DOWN_PROGRESS - LOUDNESS_EXPORT_PROGRESS)
                            mainHandler.post { if (!canceled.get()) onProgress(progress) }
                        }
                    },
                    stallTimeoutMs = RENDER_STALL_TIMEOUT_MS,
                )
            } catch (e: Exception) {
                Log.w(RENDER_TAG, "Loudness: measuring the export failed; level kept", e)
                null
            }
            val measureMs = SystemClock.uptimeMillis() - measureStartedAt
            mainHandler.post {
                if (canceled.get()) return@post
                val gain = loudness?.let { LoudnessCeiling.gainFor(it, maxLoudness) }
                Log.i(
                    RENDER_TAG,
                    String.format(
                        java.util.Locale.US,
                        "Loudness: export at %.2f LUFS, ceiling %.2f LUFS, measured in %d ms%s",
                        loudness ?: Double.NaN, maxLoudness, measureMs,
                        if (gain == null) "" else ", turning down by %.2f dB".format(
                            java.util.Locale.US, maxLoudness - loudness!!
                        ),
                    )
                )
                if (gain == null) {
                    deliver()
                    return@post
                }
                turnDown(
                    outputFile = outputFile,
                    gain = gain,
                    streamable = streamable,
                    mainHandler = mainHandler,
                    transformerRef = transformerRef,
                    scratchRef = scratchRef,
                    canceled = canceled,
                    onProgress = onProgress,
                    deliver = deliver,
                )
            }
        }.start()
    }

    /**
     * Replaces [outputFile] with a copy whose sound is at [gain], then calls
     * [deliver]. Runs on the main thread. A second pass that fails or stalls
     * keeps the export at its level.
     */
    private fun turnDown(
        outputFile: File,
        gain: Float,
        streamable: Boolean,
        mainHandler: Handler,
        transformerRef: AtomicReference<Transformer?>,
        scratchRef: AtomicReference<File?>,
        canceled: AtomicBoolean,
        onProgress: (Double) -> Unit,
        deliver: () -> Unit,
    ) {
        // Named apart from anything a caller could keep next to its output.
        val lowered = File(
            outputFile.parentFile,
            "${outputFile.nameWithoutExtension}_loudness_${UUID.randomUUID()}" +
                ".${outputFile.extension}"
        )
        scratchRef.set(lowered)
        val startedAt = SystemClock.uptimeMillis()
        var finished = false
        val finish: (Throwable?) -> Unit = finish@{ error ->
            if (finished) return@finish
            finished = true
            scratchRef.set(null)
            if (canceled.get()) {
                lowered.delete()
                return@finish
            }
            if (error == null && lowered.renameTo(outputFile)) {
                Log.i(
                    RENDER_TAG,
                    "Loudness: export turned down in ${SystemClock.uptimeMillis() - startedAt} ms"
                )
            } else {
                lowered.delete()
                Log.w(
                    RENDER_TAG,
                    "Loudness: turning the export down failed; level kept",
                    error ?: IllegalStateException("Could not replace $outputFile")
                )
            }
            deliver()
        }
        val transformer = try {
            LoudnessCeiling.turnDown(
                context = context,
                input = outputFile,
                output = lowered,
                gain = gain,
                streamable = streamable,
                onStarted = { transformerRef.set(it) },
                onDone = finish,
            )
        } catch (e: Exception) {
            finish(e)
            return
        }

        // Progress, and the same stall bound as the export: a second pass
        // that stops moving is cancelled and the export kept at its level.
        val progressHolder = ProgressHolder()
        mainHandler.post(object : Runnable {
            private var lastProgress = -1
            private var lastAdvanceAt = startedAt

            override fun run() {
                if (finished || canceled.get()) return
                val state = transformer.getProgress(progressHolder)
                val now = SystemClock.uptimeMillis()
                val percent = progressHolder.progress
                if (percent >= 0) {
                    onProgress(
                        LOUDNESS_TURN_DOWN_PROGRESS +
                            percent / 100.0 * (1 - LOUDNESS_TURN_DOWN_PROGRESS)
                    )
                    if (percent > lastProgress) {
                        lastProgress = percent
                        lastAdvanceAt = now
                    }
                }
                if (state == Transformer.PROGRESS_STATE_UNAVAILABLE) lastAdvanceAt = now
                if (now - lastAdvanceAt >= stallBoundMs(startedAt, now, lastProgress)) {
                    try {
                        transformer.cancel()
                    } catch (_: Exception) {
                    }
                    finish(
                        IllegalStateException(
                            "Turning the export down stalled at ${lastProgress.coerceAtLeast(0)}%"
                        )
                    )
                    return
                }
                mainHandler.postDelayed(this, RENDER_POLL_INTERVAL_MS)
            }
        })
    }

    /**
     * How long an encode that reached [lastProgress] percent after starting at
     * [startedAt] may go without advancing before it counts as stalled.
     *
     * Media3 reports whole-percent progress, so a fixed bound would false-kill
     * any render slower than 1% per bound (a ~34-min render at the 20s floor).
     * It tolerates 3× the average time per percent seen so far — a slow long
     * render is never killed — but at least [RENDER_STALL_TIMEOUT_MS], so a
     * stuck-at-0 wedge is still caught quickly and releases the gate.
     */
    private fun stallBoundMs(startedAt: Long, now: Long, lastProgress: Int): Long =
        if (lastProgress > 0) {
            maxOf(RENDER_STALL_TIMEOUT_MS, 3 * (now - startedAt) / lastProgress)
        } else {
            RENDER_STALL_TIMEOUT_MS
        }

    /**
     * Decides whether the requested bitrate cap forces the video track through
     * the encoder (see [BitrateCapPolicy]).
     *
     * Called with the final (post pre-transcode/reverse/transition) config, so
     * the probed files are exactly what the transformer will read. Sources
     * already within cap × tolerance keep Media3's lossless transmux fast
     * path; anything over budget — or unprobeable — is re-encoded so
     * [ResilientVideoEncoderFactory] actually applies the bitrate.
     */
    private fun shouldForceVideoEncodeForBitrateCap(config: RenderConfig): Boolean {
        val cap = config.bitrate ?: return false
        val clipPaths = buildList {
            config.videoClips.forEach { add(it.inputPath) }
            config.composition?.layers?.forEach { layer ->
                layer.clips.forEach { add(it.inputPath) }
            }
        }.distinct()
        if (clipPaths.isEmpty()) return false

        val sourceBitrates = clipPaths.map { mediaInfoExtractor.getVideoBitrate(it) }
        val forceEncode = BitrateCapPolicy.shouldForceEncode(cap, sourceBitrates)
        Log.i(
            RENDER_TAG,
            "Bitrate cap ${cap / 1000} kbps: source bitrate(s) " +
                    sourceBitrates.joinToString { "${(it ?: -1) / 1000} kbps" } +
                    if (forceEncode) {
                        " exceed cap × ${BitrateCapPolicy.TOLERANCE} — forcing video re-encode"
                    } else {
                        " within cap × ${BitrateCapPolicy.TOLERANCE} — transmux fast path allowed"
                    }
        )
        return forceEncode
    }

    /**
     * Translates a Media3 [ExportException] into a more specific, descriptive
     * error where possible.
     *
     * Media3 reports two very different failures under the same error codes, so
     * the cause chain is inspected ([EncoderFailureClassifier]) to tell them
     * apart:
     *
     *  - transient codec-resource pressure (exhausted codec pool / reclaimed
     *    session) on either the encoder or a decoder — the same export succeeds
     *    on a retry, so it becomes a [CodecResourceExhaustedException],
     *  - a genuinely incompatible encoder configuration (which survived the
     *    [ResilientVideoEncoderFactory] fallback chain) — retrying is pointless,
     *    so it becomes a [VideoEncoderConfigurationException].
     *
     * Both are typed so the Flutter layer can show a proper error state instead
     * of a generic render failure. All other failures — including a *permanent*
     * decoder failure, which is a source-media problem rather than an encoder
     * one — are passed through unchanged.
     */
    private fun mapExportException(exception: ExportException): Throwable {
        if (exception.errorCode !in CODEC_INIT_ERROR_CODES) return exception

        val detail = "Underlying error: ${exception.getErrorCodeName()} - " +
                "${exception.message}"

        if (EncoderFailureClassifier.isTransientResourceFailure(exception)) {
            return CodecResourceExhaustedException(
                "The video codec could not be acquired: the device's codec " +
                        "resources are exhausted or the codec session was " +
                        "reclaimed. This is transient — retrying once other " +
                        "codec sessions are released is expected to succeed. " +
                        detail,
                exception,
            )
        }

        // A permanent decoder failure says nothing about the encoder, so it is
        // not dressed up as an encoder-configuration problem.
        if (exception.errorCode == ExportException.ERROR_CODE_DECODER_INIT_FAILED) {
            return exception
        }

        return VideoEncoderConfigurationException(
            "The video encoder rejected the export configuration after " +
                    "exhausting all fallbacks (operating-rate cap/removal, " +
                    "software encoder, profile downgrade). " + detail,
            exception,
        )
    }

    /**
     * Deletes pre-rendered audio temp files (typically WAVs from
     * AudioPreRenderer) created while building the composition.
     */
    private fun cleanupAudioTempFiles(files: List<File>) {
        for (file in files) {
            try {
                if (file.exists()) {
                    val deleted = file.delete()
                    Log.d(
                        RENDER_TAG,
                        "Cleanup pre-rendered audio file: ${file.name}, deleted=$deleted"
                    )
                }
            } catch (e: Exception) {
                Log.w(
                    RENDER_TAG,
                    "Failed to delete pre-rendered audio file ${file.name}: ${e.message}"
                )
            }
        }
    }
}
