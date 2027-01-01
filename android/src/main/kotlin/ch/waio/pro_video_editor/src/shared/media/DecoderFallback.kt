package ch.waio.pro_video_editor.src.shared.media

import android.content.Context
import android.os.Looper
import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.Clock
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.mediacodec.MediaCodecInfo
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector
import androidx.media3.exoplayer.mediacodec.MediaCodecUtil
import androidx.media3.transformer.AssetLoader
import androidx.media3.transformer.DefaultAssetLoaderFactory
import androidx.media3.transformer.DefaultDecoderFactory
import androidx.media3.transformer.EditedMediaItem
import ch.waio.pro_video_editor.src.shared.logging.PluginLog as Log

private const val TAG = "DecoderFallback"

/**
 * The loader Media3's `Transformer` uses by default, except that a decoder that
 * does not start is replaced by the device's next one that can decode the
 * track, in the end a software decoder. It also leaves out the log session id
 * Media3 hands its decoders on Android 15 and later, which only system
 * diagnostics read.
 *
 * Media3 gives up on the first one. A composition needs a decoder per video
 * layer at the same time, and a phone has only so many hardware decoders, which
 * it shares with every open player: with too few left the export failed, and
 * every retry did too. A software decoder is slower but has no such limit.
 *
 * When none starts, the export fails with the error of the first, as before.
 *
 * @param clock The clock of the `Transformer` the loader is for.
 */
@UnstableApi
fun decoderFallbackAssetLoaderFactory(
    context: Context,
    clock: Clock = Clock.DEFAULT,
): AssetLoader.Factory {
    // Images need no decoder, and every factory that loads one starts a thread.
    val images = DefaultAssetLoaderFactory(
        context, DefaultDecoderFactory.Builder(context).build(), clock, /* logSessionId= */ null
    )
    return AssetLoader.Factory { item, looper, listener, settings ->
        if (item.isImage()) {
            images.createAssetLoader(item, looper, listener, settings)
        } else {
            decoderFallbackAssetLoader(context, clock, item, looper, listener, settings)
        }
    }
}

@UnstableApi
private fun EditedMediaItem.isImage(): Boolean =
    mediaItem.localConfiguration.let { it != null && it.imageDurationMs != C.TIME_UNSET }

@UnstableApi
private fun decoderFallbackAssetLoader(
    context: Context,
    clock: Clock,
    item: EditedMediaItem,
    looper: Looper,
    listener: AssetLoader.Listener,
    settings: AssetLoader.CompositionSettings,
): AssetLoader {
    // One factory per item, because Media3 only tells a selector the MIME type, and
    // which decoders can take over depends on the track. A decoder factory of
    // our own would know it, but Media3 schedules an export differently with
    // any other than its own.
    val tracks = TrackFormats(listener)
    return DefaultAssetLoaderFactory(
        context,
        DefaultDecoderFactory.Builder(context)
            .setEnableDecoderFallback(true)
            .setMediaCodecSelector(CapableDecoders(context, tracks))
            .setListener { codecName, failures ->
                if (failures.isNotEmpty()) {
                    Log.w(
                        TAG,
                        "Decoding with $codecName after ${failures.size} decoder(s) did not " +
                                "start: " +
                                failures.joinToString { "${it.codecInfo?.name}: ${it.cause}" },
                    )
                }
            }
            .build(),
        clock,
        /* logSessionId= */ null,
    ).createAssetLoader(item, looper, tracks, settings)
}

/**
 * Passes everything on to [listener] and remembers the formats of an item's
 * tracks, which Media3 reports before it asks for their decoders.
 */
@UnstableApi
private class TrackFormats(
    private val listener: AssetLoader.Listener,
) : AssetLoader.Listener by listener {
    @Volatile
    private var video: Format? = null

    @Volatile
    private var audio: Format? = null

    /** The format of the track a decoder for [mimeType] is for, once known. */
    fun forDecoder(mimeType: String): Format? = if (MimeTypes.isVideo(mimeType)) video else audio

    override fun onTrackAdded(inputFormat: Format, supportedOutputTypes: Int): Boolean {
        if (MimeTypes.isVideo(inputFormat.sampleMimeType)) {
            video = inputFormat
        } else {
            audio = inputFormat
        }
        return listener.onTrackAdded(inputFormat, supportedOutputTypes)
    }
}

/**
 * The device's decoders for a track, without the ones that could start but not
 * decode it.
 *
 * Media3 tries every decoder of the MIME type. Android's own software HEVC
 * decoder, for one, takes a 10-bit video although it only knows 8 bits, and the
 * export then failed while decoding, no longer with the shortage that a retry
 * gets around.
 */
@UnstableApi
private class CapableDecoders(
    private val context: Context,
    private val tracks: TrackFormats,
) : MediaCodecSelector {
    override fun getDecoderInfos(
        mimeType: String,
        requiresSecureDecoder: Boolean,
        requiresTunnelingDecoder: Boolean,
    ): List<MediaCodecInfo> {
        val decoders = MediaCodecSelector.DEFAULT.getDecoderInfos(
            mimeType, requiresSecureDecoder, requiresTunnelingDecoder
        )
        val format = tracks.forDecoder(mimeType) ?: return decoders
        val preferred = MediaCodecUtil
            .getDecoderInfosSortedByFullFormatSupport(context, decoders, format)
            .firstOrNull()
        return preferredAndCapable(decoders, preferred) { it.canDecode(format) }
    }

    /** Whether the profile and the size fit. The frame rate only sets the speed. */
    private fun MediaCodecInfo.canDecode(format: Format): Boolean =
        isFormatFunctionallySupported(context, format) &&
                (format.width <= 0 || format.height <= 0 || isVideoSizeAndRateSupportedV21(
                    format.width, format.height, Format.NO_VALUE.toDouble()
                ))
}

/**
 * [decoders] without those that are not [isCapable]. The [preferred] one always
 * stays: it was used before there was a fallback, whatever it says it supports.
 */
internal fun <T> preferredAndCapable(
    decoders: List<T>,
    preferred: T?,
    isCapable: (T) -> Boolean,
): List<T> = decoders.filter { it == preferred || isCapable(it) }
