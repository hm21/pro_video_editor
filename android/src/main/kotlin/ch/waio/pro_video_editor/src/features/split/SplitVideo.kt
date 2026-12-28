package ch.waio.pro_video_editor.src.features.split

import mapFormatToMimeType
import android.content.Context
import android.media.MediaMetadataRetriever
import android.os.Handler
import android.os.SystemClock
import androidx.media3.common.MediaItem
import androidx.media3.common.util.UnstableApi
import androidx.media3.transformer.Composition
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.Transformer
import ch.waio.pro_video_editor.src.features.render.helpers.ConfigurableInAppMp4Muxer
import ch.waio.pro_video_editor.src.features.render.helpers.ResilientVideoEncoderFactory
import ch.waio.pro_video_editor.src.features.render.models.RenderJobHandle
import ch.waio.pro_video_editor.src.shared.concurrency.ExportGate
import ch.waio.pro_video_editor.src.shared.concurrency.ExportGateGuard
import ch.waio.pro_video_editor.src.shared.concurrency.ExportRunner
import ch.waio.pro_video_editor.src.shared.concurrency.transformerRunner
import ch.waio.pro_video_editor.src.shared.logging.PluginLog as Log
import ch.waio.pro_video_editor.src.shared.media.ExportOutput
import ch.waio.pro_video_editor.src.shared.media.contentDataSource
import ch.waio.pro_video_editor.src.shared.media.contentUri
import ch.waio.pro_video_editor.src.shared.media.isContentUri
import java.io.File
import java.util.concurrent.CancellationException
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/**
 * Frame-accurate splitting of a single video into two files.
 *
 * Each half is exported with a Media3 [Transformer] and a
 * [MediaItem.ClippingConfiguration]. Without an explicit bitrate both halves
 * are **transmuxed** (no re-encode): the start half begins on a sync sample,
 * and the end half — which starts mid-GOP — keeps the samples from the
 * preceding sync sample with an MP4 edit list gating playback start at the
 * exact cut. The split is therefore lossless (codec, frame rate, bit depth
 * and HDR survive), frame-accurate on edit-list-honoring players (ExoPlayer,
 * AVPlayer, ffmpeg — verified pixel-exact for this plugin's own pipelines by
 * `editlist_probe_test.dart`), and bounded by I/O instead of encoder
 * throughput. With an explicit bitrate both halves are fully re-encoded to
 * the container's codec, which is equally frame-accurate because clipping at
 * an arbitrary (non-keyframe) position forces a transcode.
 *
 * The two halves run sequentially (one encoder at a time) and every half is
 * guarded by two watchdogs: an inner stall bound (no forward progress for
 * `stallTimeoutMs`) and an outer hard bound (`exportTimeoutMs`). Either one
 * force-cancels the export and fails with a diagnostic context (which half,
 * last progress, segment/total durations, mime, audio). A cancelled
 * [ExportRunner] reports nothing, so cancellation, stall and timeout deliver
 * the terminal result explicitly through a single job-level guard. The job
 * therefore always terminates — success, error, cancellation, stall or timeout —
 * and never leaves the method-channel result pending.
 *
 * All of that happens on the main [android.os.Looper]; only the [Transformer]
 * runs on a thread of its own, so a codec that never answers holds up neither
 * the cancel nor the watchdogs.
 *
 * Note on stalls: a genuine hang here is almost always contention for the
 * device's limited hardware [android.media.MediaCodec] encoder pool. A second
 * concurrent encoder can block at `progress == 0`, which the stall bound
 * catches.
 */
@UnstableApi
class SplitVideo(private val context: Context) {
    companion object {
        private const val TAG = "SplitVideo"

        /** Default hard upper bound before a half is force-cancelled. */
        const val DEFAULT_EXPORT_TIMEOUT_MS = 120_000L

        /** Default stall bound: no forward progress for this long → stalled. */
        const val DEFAULT_STALL_TIMEOUT_MS = 12_000L

        private const val POLL_INTERVAL_MS = 200L
    }

    /**
     * Starts a frame-accurate split. Writes `0 → splitUs` to [startOutputPath]
     * and `splitUs → end` to [endOutputPath], reporting both paths via
     * [onComplete].
     */
    fun split(
        inputPath: String,
        splitUs: Long,
        startOutputPath: String,
        endOutputPath: String,
        outputFormat: String,
        bitrate: Int?,
        enableAudio: Boolean,
        mainHandler: Handler,
        exportTimeoutMs: Long = DEFAULT_EXPORT_TIMEOUT_MS,
        stallTimeoutMs: Long = DEFAULT_STALL_TIMEOUT_MS,
        onProgress: (Double) -> Unit,
        onComplete: (List<String>) -> Unit,
        onError: (Throwable) -> Unit
    ): RenderJobHandle {
        val finished = AtomicBoolean(false)
        val pollStop = AtomicBoolean(false)
        // The half being exported, and the file it writes.
        val runnerRef = AtomicReference<ExportRunner?>(null)
        val outputRef = AtomicReference<ExportOutput?>(null)
        val timeoutRef = AtomicReference<Runnable?>(null)
        // The process-wide encoder slot. Both halves run under a single one; it
        // is released exactly once at job end.
        val exportGate = ExportGateGuard()

        fun disarmTimeout() {
            timeoutRef.getAndSet(null)?.let { mainHandler.removeCallbacks(it) }
        }

        fun finishSuccess(paths: List<String>) {
            if (!finished.compareAndSet(false, true)) return
            pollStop.set(true)
            disarmTimeout()
            exportGate.release()
            onProgress(1.0)
            onComplete(paths)
        }

        fun finishError(error: Throwable) {
            if (!finished.compareAndSet(false, true)) return
            pollStop.set(true)
            disarmTimeout()
            // Before the report, which a retry at the same path may follow at
            // once: from here on the half that is slow to stop cannot touch its
            // file any more. The half before it, if any, has ended, and what it
            // wrote stays.
            outputRef.get()?.discard()
            // The active encoder is torn down *before* the gate is released, so
            // the next queued job can't start a second one while it is live.
            val runner = runnerRef.get()
            exportGate.releaseAfterCancelling(runner)
            // A failure answers its call, at once. A cancel is answered before
            // it gets here, and its report only lets a job restarted under this
            // id begin. Like the gate, that waits for the codecs: such a job may
            // be a render, whose pre-render stages do not go through the gate.
            if (error is CancellationException && runner != null) {
                runner.cancel { onError(error) }
            } else {
                onError(error)
            }
        }

        val handle = RenderJobHandle {
            finishError(CancellationException("Split canceled"))
        }

        if (splitUs <= 0L) {
            finishError(IllegalArgumentException("splitUs must be greater than 0"))
            return handle
        }

        if (!inputPath.isContentUri() && !File(inputPath).exists()) {
            finishError(IllegalArgumentException("Input file not found: $inputPath"))
            return handle
        }

        // Validate the split position against the real source duration up
        // front (probed off the main thread — MediaMetadataRetriever is
        // blocking I/O). The transcode path used to reject an out-of-range
        // clip implicitly by failing the export; a transmuxed half instead
        // "succeeds" with bogus output, so Media3 can no longer be relied on
        // for this. Mirrors the equivalent guard on the Darwin side. An
        // unreadable duration (-1) skips the check and lets the export decide.
        Thread {
            val totalUs = probeDurationUs(inputPath)
            mainHandler.post {
                if (finished.get()) return@post
                if (totalUs > 0 && splitUs >= totalUs) {
                    finishError(
                        IllegalArgumentException(
                            "Split position ${splitUs}us is outside the video " +
                                    "duration (${totalUs}us)"
                        )
                    )
                    return@post
                }
                // Serialize against other encodes (concurrent renders/splits)
                // so they don't starve each other on the hardware encoder.
                // The wait is *before* exportHalf arms its stall watchdog, so
                // queueing never counts as a stall — a split behind a running
                // render waits instead of failing fast. onGranted always runs
                // on the main Looper (either synchronously here, or from
                // another job's release()).
                ExportGate.acquire {
                    exportGate.markHeld()
                    // Cancelled/failed while queued: hand the slot straight back.
                    if (finished.get()) {
                        exportGate.release()
                        return@acquire
                    }
                    // Half 1: 0 → split. On success, chain Half 2: split → end.
                    exportHalf(
                        inputPath = inputPath,
                        half = "start",
                        startUs = 0L,
                        endUs = splitUs,
                        splitUs = splitUs,
                        totalUs = totalUs,
                        outputPath = startOutputPath,
                        outputFormat = outputFormat,
                        bitrate = bitrate,
                        enableAudio = enableAudio,
                        mainHandler = mainHandler,
                        exportTimeoutMs = exportTimeoutMs,
                        stallTimeoutMs = stallTimeoutMs,
                        pollStop = pollStop,
                        runnerRef = runnerRef,
                        outputRef = outputRef,
                        timeoutRef = timeoutRef,
                        onProgress = { onProgress(it * 0.5) },
                        onHalfComplete = {
                            if (!finished.get()) {
                                pollStop.set(false)
                                exportHalf(
                                    inputPath = inputPath,
                                    half = "end",
                                    startUs = splitUs,
                                    endUs = null,
                                    splitUs = splitUs,
                                    totalUs = totalUs,
                                    outputPath = endOutputPath,
                                    outputFormat = outputFormat,
                                    bitrate = bitrate,
                                    enableAudio = enableAudio,
                                    mainHandler = mainHandler,
                                    exportTimeoutMs = exportTimeoutMs,
                                    stallTimeoutMs = stallTimeoutMs,
                                    pollStop = pollStop,
                                    runnerRef = runnerRef,
                                    outputRef = outputRef,
                                    timeoutRef = timeoutRef,
                                    onProgress = { onProgress(0.5 + it * 0.5) },
                                    onHalfComplete = {
                                        finishSuccess(
                                            listOf(startOutputPath, endOutputPath)
                                        )
                                    },
                                    onHalfError = { finishError(it) }
                                )
                            }
                        },
                        onHalfError = { finishError(it) }
                    )
                }
            }
        }.start()

        return handle
    }

    /**
     * Exports a single clipped range to [outputPath]. Must be called on the
     * [mainHandler] thread.
     *
     * [half] is `"start"` or `"end"`, [splitUs] the absolute split position and
     * [totalUs] the source duration, or -1 if unknown; they are used only to
     * build the diagnostic context of a stall/timeout failure.
     *
     * A half that fails leaves cancelling its export and discarding its file to
     * [onHalfError].
     */
    private fun exportHalf(
        inputPath: String,
        half: String,
        startUs: Long,
        endUs: Long?,
        splitUs: Long,
        totalUs: Long,
        outputPath: String,
        outputFormat: String,
        bitrate: Int?,
        enableAudio: Boolean,
        mainHandler: Handler,
        exportTimeoutMs: Long,
        stallTimeoutMs: Long,
        pollStop: AtomicBoolean,
        runnerRef: AtomicReference<ExportRunner?>,
        outputRef: AtomicReference<ExportOutput?>,
        timeoutRef: AtomicReference<Runnable?>,
        onProgress: (Double) -> Unit,
        onHalfComplete: () -> Unit,
        onHalfError: (Throwable) -> Unit
    ) {
        val outputFile = File(outputPath)
        outputFile.parentFile?.mkdirs()
        if (outputFile.exists()) outputFile.delete()
        val output = ExportOutput(outputFile)
        outputRef.set(output)

        // Fast path (no explicit bitrate): keep the source video codec so a
        // half that needs no processing is transmuxed instead of transcoded —
        // codec, frame rate and bit depth (HDR) of the source survive the
        // split. An explicit bitrate keeps the previous behavior: force the
        // container's codec and fully re-encode both halves to the target.
        val targetMimeType = if (bitrate == null) null else mapFormatToMimeType(outputFormat)
        val encoderFactory = ResilientVideoEncoderFactory(
            context = context,
            mimeType = targetMimeType,
            bitrate = bitrate,
        )

        // Frame-accurate clipping: a non-keyframe start forces Media3 to
        // transcode, cutting at the exact requested microsecond.
        val clipping = MediaItem.ClippingConfiguration.Builder()
            .setStartPositionUs(startUs)
        if (endUs != null) clipping.setEndPositionUs(endUs)

        val mediaItem = MediaItem.Builder()
            .contentUri(inputPath)
            .setClippingConfiguration(clipping.build())
            .build()
        val editedMediaItem = EditedMediaItem.Builder(mediaItem)
            .setRemoveAudio(!enableAudio)
            .build()

        val halfDone = AtomicBoolean(false)
        // Last progress percentage (0..100) reported by the encoder, or -1 if
        // none yet. Read by the watchdogs to enrich the failure message.
        val lastPercent = java.util.concurrent.atomic.AtomicInteger(-1)

        val runner = transformerRunner(context, editedMediaItem, outputPath) {
            setEncoderFactory(encoderFactory)
            // The halves keep what the source says about itself, like its codec.
            setMuxerFactory(ConfigurableInAppMp4Muxer.Factory(output, keepMetadata = true))
            // Only an explicit bitrate forces a video MIME type (and with it a
            // full re-encode). Without one both halves are transmuxed: the
            // start half begins on a sync sample anyway, and the edit-list
            // trim lets the mid-GOP end half stream-copy too — samples are
            // kept from the preceding sync sample and an MP4 edit list gates
            // playback start at the exact cut (the same mechanism as the
            // Darwin passthrough path). Verified frame-accurate down to the
            // pixel by `editlist_probe_test.dart`.
            //
            // Deliberately NOT experimentalSetTrimOptimizationEnabled (which
            // re-encodes the boundary GOP instead): measured on a Galaxy S26,
            // its stitched GOP failed with a format mismatch on every
            // foreign-encoded source and the abandoned attempts made splits
            // *slower* than a plain export.
            if (targetMimeType != null) {
                setVideoMimeType(targetMimeType)
            } else {
                experimentalSetMp4EditListTrimEnabled(true)
            }
            // Runs on the export's thread, so it only logs.
            addListener(object : Transformer.Listener {
                override fun onCompleted(composition: Composition, result: ExportResult) {
                    Log.d(
                        TAG,
                        "[$half] split export completed " +
                                "(video: ${conversionName(result.videoConversionProcess)})"
                    )
                }
            })
        }
        runnerRef.set(runner)

        /** Claims the end of this half, for the first that gets here. */
        fun endHalf(): Boolean {
            if (!halfDone.compareAndSet(false, true)) return false
            pollStop.set(true)
            timeoutRef.getAndSet(null)?.let { mainHandler.removeCallbacks(it) }
            return true
        }

        val diagnostics = SplitExportDiagnostics(
            half = half,
            segmentUs = when {
                endUs != null -> endUs - startUs
                totalUs > 0 -> totalUs - startUs
                else -> -1L
            },
            splitUs = splitUs,
            totalUs = totalUs,
            mimeType = targetMimeType ?: "source",
            enableAudio = enableAudio,
        )

        fun failByWatchdog(message: String) {
            if (!endHalf()) return
            Log.e(TAG, message)
            onHalfError(IllegalStateException(message))
        }

        fun lastFraction(): Double = lastPercent.get().coerceAtLeast(0) / 100.0

        // Outer hard watchdog: a still-progressing but never-finishing export is
        // force-cancelled and surfaced as an error instead of hanging.
        val timeout = Runnable {
            failByWatchdog(
                diagnostics.timeoutMessage(Math.round(exportTimeoutMs / 1000.0), lastFraction())
            )
        }
        timeoutRef.set(timeout)
        mainHandler.postDelayed(timeout, exportTimeoutMs)

        runner.start(
            onCompleted = {
                if (endHalf()) {
                    onProgress(1.0)
                    onHalfComplete()
                }
            },
            onError = { if (endHalf()) onHalfError(it) },
        )

        // Progress polling + inner stall watchdog. `lastAdvanceAt` marks the
        // last time progress moved forward; if it never does for stallTimeoutMs
        // (the reported "stuck at 0%" case) the half is failed early.
        mainHandler.post(object : Runnable {
            private var lastProgress = -1
            private var lastAdvanceAt = SystemClock.uptimeMillis()

            override fun run() {
                if (pollStop.get() || halfDone.get()) return
                val now = SystemClock.uptimeMillis()
                // Null when the export's thread has not answered, which counts
                // as no progress.
                val percent = runner.takeProgress()?.percent ?: -1
                if (percent >= 0) {
                    lastPercent.set(percent)
                    onProgress(percent / 100.0)
                    if (percent > lastProgress) {
                        lastProgress = percent
                        lastAdvanceAt = now
                    }
                }
                // Media3 reports progress in whole percent, so "forward
                // progress" only ticks per 1%. A healthy encode that advances
                // slower than 1% per stallTimeout would be misread as stalled;
                // in practice that means a single encode longer than ~100×
                // stallTimeout, which the outer hard bound already caps and
                // which the ExportGate now keeps free of pool contention.
                if (stallTimeoutMs > 0 && now - lastAdvanceAt >= stallTimeoutMs) {
                    failByWatchdog(
                        diagnostics.stallMessage(
                            Math.round(stallTimeoutMs / 1000.0), lastFraction()
                        )
                    )
                    return
                }
                mainHandler.postDelayed(this, POLL_INTERVAL_MS)
            }
        })
    }

    /** Human-readable name of an [ExportResult.videoConversionProcess] value. */
    private fun conversionName(process: Int): String = when (process) {
        ExportResult.CONVERSION_PROCESS_TRANSMUXED -> "transmuxed"
        ExportResult.CONVERSION_PROCESS_TRANSCODED -> "transcoded"
        ExportResult.CONVERSION_PROCESS_TRANSMUXED_AND_TRANSCODED -> "transmuxed+transcoded"
        ExportResult.CONVERSION_PROCESS_NA -> "n/a"
        else -> "unknown ($process)"
    }

    /** Best-effort source duration in microseconds, or -1 if it cannot be read. */
    private fun probeDurationUs(path: String): Long {
        val retriever = MediaMetadataRetriever()
        return try {
            retriever.contentDataSource(context, path)
            val ms = retriever
                .extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
                ?.toLongOrNull() ?: 0L
            if (ms > 0L) ms * 1000L else -1L
        } catch (e: Exception) {
            Log.w(TAG, "Failed to probe the duration of the split source: ${e.message}")
            -1L
        } finally {
            try {
                retriever.release()
            } catch (_: Exception) {
            }
        }
    }
}
