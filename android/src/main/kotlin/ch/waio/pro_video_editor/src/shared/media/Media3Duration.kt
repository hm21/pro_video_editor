package ch.waio.pro_video_editor.src.shared.media

import RENDER_TAG
import android.content.Context
import android.net.Uri
import androidx.media3.common.C
import androidx.media3.common.util.UnstableApi
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.extractor.DefaultExtractorInput
import androidx.media3.extractor.DefaultExtractorsFactory
import androidx.media3.extractor.DiscardingTrackOutput
import androidx.media3.extractor.Extractor
import androidx.media3.extractor.ExtractorInput
import androidx.media3.extractor.ExtractorOutput
import androidx.media3.extractor.PositionHolder
import androidx.media3.extractor.SeekMap
import androidx.media3.extractor.TrackOutput
import ch.waio.pro_video_editor.src.shared.logging.PluginLog as Log
import java.io.EOFException

/**
 * How long Media3 plays a file: the duration its extractor reports, which is
 * the one a Transformer sequence lays the file out with before the next item
 * starts. For an MP4 that is its longest track by the track header, which
 * counts what plays, without the samples an edit list skips such as AAC
 * priming. Android's own MP4 extractor reports the full media length on older
 * media modules, so its durations can run tens of milliseconds longer.
 *
 * Reads no further than the extractor needs to know the duration: for an MP4
 * its `moov` box.
 *
 * @return Duration in microseconds, or [C.TIME_UNSET] if it cannot be read
 */
@UnstableApi
fun media3DurationUs(context: Context, path: String): Long {
    val uri = path.toContentOrFileUri()
    val dataSource = DefaultDataSource.Factory(context).createDataSource()
    val output = SeekMapOutput()
    var extractor: Extractor? = null
    try {
        var input = open(dataSource, uri, 0L)
        extractor = DefaultExtractorsFactory().createExtractors(uri, emptyMap())
            .firstOrNull { candidate -> sniffs(candidate, input) }
            ?: return C.TIME_UNSET.also { Log.w(RENDER_TAG, "No extractor reads $path") }
        extractor.init(output)
        val positionHolder = PositionHolder()
        while (output.seekMap == null) {
            when (extractor.read(input, positionHolder)) {
                Extractor.RESULT_CONTINUE -> Unit
                Extractor.RESULT_SEEK -> {
                    if (output.seekMap != null) break
                    dataSource.close()
                    input = open(dataSource, uri, positionHolder.position)
                }
                else -> break
            }
        }
        return output.seekMap?.durationUs ?: C.TIME_UNSET.also {
            Log.w(RENDER_TAG, "No duration in $path")
        }
    } catch (e: Exception) {
        Log.w(RENDER_TAG, "Failed to read the duration of $path: ${e.message}")
        return C.TIME_UNSET
    } finally {
        extractor?.release()
        try {
            dataSource.close()
        } catch (_: Exception) {
            // Closing after a failed read: nothing left to release.
        }
    }
}

@UnstableApi
private fun open(dataSource: DataSource, uri: Uri, position: Long): ExtractorInput {
    val length = dataSource.open(DataSpec.Builder().setUri(uri).setPosition(position).build())
    return DefaultExtractorInput(
        dataSource,
        position,
        if (length == C.LENGTH_UNSET.toLong()) C.LENGTH_UNSET.toLong() else position + length,
    )
}

/** Whether [extractor] reads [input], leaving the input where it was. */
@UnstableApi
private fun sniffs(extractor: Extractor, input: ExtractorInput): Boolean =
    try {
        extractor.sniff(input)
    } catch (_: EOFException) {
        false
    } finally {
        input.resetPeekPosition()
    }

/** Keeps the extractor's seek map, which carries the duration, and nothing else. */
@UnstableApi
private class SeekMapOutput : ExtractorOutput {
    var seekMap: SeekMap? = null

    override fun track(id: Int, type: Int): TrackOutput = DiscardingTrackOutput()

    override fun endTracks() = Unit

    override fun seekMap(seekMap: SeekMap) {
        this.seekMap = seekMap
    }
}
