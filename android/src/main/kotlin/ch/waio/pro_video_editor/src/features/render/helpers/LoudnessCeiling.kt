package ch.waio.pro_video_editor.src.features.render.helpers

import RENDER_TAG
import android.content.Context
import android.media.MediaExtractor
import android.media.MediaFormat
import android.net.Uri
import androidx.media3.common.MediaItem
import androidx.media3.common.util.UnstableApi
import androidx.media3.transformer.Composition
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.EditedMediaItemSequence
import androidx.media3.transformer.Effects
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.Transformer
import ch.waio.pro_video_editor.src.shared.logging.PluginLog as Log
import ch.waio.pro_video_editor.src.shared.media.PcmRangeDecoder
import java.io.File
import kotlin.math.pow

/**
 * Keeps an export's sound at or under a loudness ceiling by turning the whole
 * mix down, never up.
 *
 * Android measures the finished file. Media3 mixes in 16-bit and reads a mix
 * only while it encodes the whole video, and a meter inside the export would
 * force the audio of a one-clip export to be encoded again where it is
 * otherwise copied. So the export runs as it always does, its sound is decoded
 * and measured ([measure]), and only a file louder than the ceiling gets a
 * second pass ([turnDown]) that copies the video track unchanged and encodes
 * the sound again at the lower level. The iOS and macOS export measure the mix
 * before encoding instead and lower it there.
 */
@UnstableApi
internal object LoudnessCeiling {

    /**
     * How far over the ceiling a mix may measure and still count as at it, so
     * a mix that only rounds above it is not encoded a second time.
     */
    const val TOLERANCE_LU = 0.1

    /**
     * The linear gain that brings a mix at [loudness] LUFS down to
     * [maxLoudness], or null when it is at or under it (within
     * [TOLERANCE_LU]) or has no loudness to measure.
     */
    fun gainFor(loudness: Double, maxLoudness: Double): Float? {
        if (!loudness.isFinite() || loudness <= maxLoudness + TOLERANCE_LU) return null
        return 10.0.pow((maxLoudness - loudness) / 20).toFloat()
    }

    /**
     * The integrated loudness of [file]'s first audio track in LUFS, or
     * [Double.NEGATIVE_INFINITY] when it has none or nothing in it passes the
     * meter's gates; see [LoudnessMeter].
     *
     * Decodes the whole track, so call it off the main thread.
     *
     * @param shouldStop Polled while decoding; a stopped measurement returns
     *   what it read so far.
     * @param onProgress The fraction of the track decoded so far.
     * @param stallTimeoutMs How long the decoder may go without handing back
     *   any sound before the measurement gives up.
     * @throws IllegalStateException when the decoder stalls.
     */
    fun measure(
        file: File,
        shouldStop: () -> Boolean = { false },
        onProgress: (Double) -> Unit = {},
        stallTimeoutMs: Long = Long.MAX_VALUE,
    ): Double {
        val extractor = MediaExtractor()
        try {
            extractor.setDataSource(file.absolutePath)
            val track = (0 until extractor.trackCount).firstOrNull {
                extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)
                    ?.startsWith("audio/") == true
            } ?: return Double.NEGATIVE_INFINITY
            val trackFormat = extractor.getTrackFormat(track)
            val durationUs =
                if (trackFormat.containsKey(MediaFormat.KEY_DURATION)) {
                    trackFormat.getLong(MediaFormat.KEY_DURATION)
                } else {
                    0L
                }

            var lastSoundAtNs = System.nanoTime()
            var stalled = false
            var meter: LoudnessMeter? = null
            var meterFormat: PcmRangeDecoder.OutputFormat? = null
            PcmRangeDecoder.decode(
                extractor = extractor,
                audioTrackIndex = track,
                inputFormat = trackFormat,
                startUs = 0,
                endUs = Long.MAX_VALUE,
                onFormat = {},
                onPcm = { pcm, bufferStartUs, format ->
                    lastSoundAtNs = System.nanoTime()
                    if (durationUs > 0) {
                        onProgress((bufferStartUs.toDouble() / durationUs).coerceIn(0.0, 1.0))
                    }
                    val current = meterFormat
                    if (current == null || current.sampleRate != format.sampleRate ||
                        current.channelCount != format.channelCount
                    ) {
                        // A decoder settles its format before the sound
                        // starts; what came before was read as the wrong one.
                        if (current != null) {
                            Log.w(RENDER_TAG, "Loudness: decoder format changed to $format")
                        }
                        meter = LoudnessMeter(format.sampleRate, format.channelCount)
                        meterFormat = format
                    }
                    meter?.addPcm16(pcm)
                },
                shouldStop = {
                    stalled = (System.nanoTime() - lastSoundAtNs) / 1_000_000 >= stallTimeoutMs
                    stalled || shouldStop()
                },
            )
            check(!stalled) { "The decoder stalled after ${stallTimeoutMs / 1000}s" }
            return meter?.integratedLoudness() ?: Double.NEGATIVE_INFINITY
        } finally {
            extractor.release()
        }
    }

    /**
     * Writes [input] to [output] with its sound at [gain] and its video track
     * copied unchanged.
     *
     * Call it on a thread with a looper, such as the main thread: the
     * transformer reports there, through [onDone], with null when the file is
     * written. [onStarted] receives the transformer before it starts, so the
     * caller can cancel it.
     *
     * @return The started transformer, for its progress.
     */
    fun turnDown(
        context: Context,
        input: File,
        output: File,
        gain: Float,
        streamable: Boolean,
        onStarted: (Transformer) -> Unit,
        onDone: (ExportException?) -> Unit,
    ): Transformer {
        val item = EditedMediaItem.Builder(MediaItem.fromUri(Uri.fromFile(input)))
            .setEffects(Effects(listOf(VolumeAudioProcessor(gain)), emptyList()))
            .build()
        val composition = Composition.Builder(EditedMediaItemSequence.Builder(item).build())
            .setTransmuxVideo(true)
            .build()
        val transformer = Transformer.Builder(context)
            .setMuxerFactory(
                ConfigurableInAppMp4Muxer.Factory(attemptStreamableOutput = streamable)
            )
            .addListener(object : Transformer.Listener {
                override fun onCompleted(composition: Composition, result: ExportResult) {
                    onDone(null)
                }

                override fun onError(
                    composition: Composition,
                    result: ExportResult,
                    exception: ExportException,
                ) {
                    onDone(exception)
                }
            })
            .build()
        onStarted(transformer)
        transformer.start(composition, output.absolutePath)
        return transformer
    }
}
