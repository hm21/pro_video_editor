package ch.waio.pro_video_editor.src.features.render.helpers

import RENDER_TAG
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.media.MediaFormat
import android.os.Build
import androidx.media3.common.util.UnstableApi
import androidx.media3.transformer.ExportException
import ch.waio.pro_video_editor.src.shared.logging.PluginLog as Log

/**
 * Starts the decoders of the stages that run ahead of the export and read their
 * frames from buffers: a reversed clip and an overlapping transition.
 */
@UnstableApi
object VideoDecoderStarter {
    /**
     * A started decoder for [format]: the device's default one, or the next one
     * that supports the video when that does not start, in the end a software
     * decoder. The export's own decoders fall back in the same way, see
     * [ch.waio.pro_video_editor.src.shared.media.decoderFallbackAssetLoaderFactory].
     *
     * Throws the error of the first one when none starts. A shortage of
     * decoders is an [ExportException], as it is from the export itself, so
     * that both are reported alike.
     */
    fun start(format: MediaFormat): MediaCodec {
        val mime = requireNotNull(format.getString(MediaFormat.KEY_MIME)) { "Video mime missing" }
        try {
            return firstToStart(
                sequence {
                    var default: String? = null
                    yield {
                        started(format) {
                            MediaCodec.createDecoderByType(mime).also { default = it.name }
                        }
                    }
                    // Only looked up once the default one did not start.
                    for (name in capableDecoders(format, mime) - setOfNotNull(default)) {
                        yield {
                            started(format) { MediaCodec.createByCodecName(name) }.also {
                                Log.w(RENDER_TAG, "Decoding with $name, as $default did not start")
                            }
                        }
                    }
                }
            )
        } catch (e: Exception) {
            throw namingTheCodec(e, isDecoder = true)
        }
    }

    /**
     * [error] as the export itself would report it when it is a shortage of
     * codecs, so that the app is told whether a decoder or an encoder was
     * missing. Any other error stays as it is.
     */
    fun namingTheCodec(error: Exception, isDecoder: Boolean): Exception {
        if (!EncoderFailureClassifier.isTransientResourceFailure(error)) return error
        return ExportException.createForCodec(
            error,
            if (isDecoder) {
                ExportException.ERROR_CODE_DECODER_INIT_FAILED
            } else {
                ExportException.ERROR_CODE_ENCODER_INIT_FAILED
            },
            ExportException.CodecInfo(
                "before the export", /* isVideo= */ true, isDecoder, /* name= */ null
            ),
        )
    }

    /** The codec [create] makes, started, or released again when it does not start. */
    private fun started(format: MediaFormat, create: () -> MediaCodec): MediaCodec {
        val codec = create()
        try {
            codec.configure(format, null, null, 0)
            codec.start()
            return codec
        } catch (e: Exception) {
            codec.release()
            throw e
        }
    }

    /**
     * The names of the device's decoders that support the profile and the size
     * of [format], in the device's order. The frame rate only sets the speed.
     * None when the device cannot be asked, so that the error of the decoder
     * that did not start stays the one that is thrown.
     */
    private fun capableDecoders(format: MediaFormat, mime: String): List<String> = try {
        val video = MediaFormat.createVideoFormat(
            mime, format.getInteger(MediaFormat.KEY_WIDTH), format.getInteger(MediaFormat.KEY_HEIGHT)
        )
        if (format.containsKey(MediaFormat.KEY_PROFILE)) {
            video.setInteger(
                MediaFormat.KEY_PROFILE, format.getInteger(MediaFormat.KEY_PROFILE)
            )
        }
        MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos
            .filter { !it.isEncoder && !it.isAliasName() && it.supports(video, mime) }
            .map { it.name }
    } catch (e: Exception) {
        Log.w(RENDER_TAG, "Could not look up other decoders for $mime: ${e.message}")
        emptyList()
    }

    private fun MediaCodecInfo.isAliasName() =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q && isAlias

    private fun MediaCodecInfo.supports(video: MediaFormat, mime: String): Boolean =
        supportedTypes.any { it.equals(mime, ignoreCase = true) } &&
                getCapabilitiesForType(mime).isFormatSupported(video)

    /**
     * What the first of [attempts] that succeeds returns. Throws the error of
     * the first one when none does.
     */
    internal fun <T> firstToStart(attempts: Sequence<() -> T>): T {
        var firstError: Exception? = null
        for (attempt in attempts) {
            try {
                return attempt()
            } catch (e: Exception) {
                firstError = firstError ?: e
            }
        }
        throw firstError ?: IllegalStateException("No decoder to start")
    }
}
