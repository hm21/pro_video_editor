package ch.waio.pro_video_editor.src.shared.media

import android.content.Context
import androidx.media3.common.util.Clock
import androidx.media3.common.util.UnstableApi
import androidx.media3.transformer.AssetLoader
import androidx.media3.transformer.DefaultAssetLoaderFactory
import androidx.media3.transformer.DefaultDecoderFactory
import ch.waio.pro_video_editor.src.shared.logging.PluginLog as Log

private const val TAG = "DecoderFallback"

/**
 * The loader Media3's `Transformer` uses by default, except that a decoder that
 * does not start is replaced by the device's next one for the format, in the
 * end a software decoder.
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
): AssetLoader.Factory = DefaultAssetLoaderFactory(
    context,
    DefaultDecoderFactory.Builder(context)
        .setEnableDecoderFallback(true)
        .setListener { codecName, failures ->
            if (failures.isNotEmpty()) {
                Log.w(
                    TAG,
                    "Decoding with $codecName after ${failures.size} decoder(s) did not start: " +
                            failures.joinToString { "${it.codecInfo?.name}: ${it.cause}" },
                )
            }
        }
        .build(),
    clock,
    /* logSessionId= */ null,
)
