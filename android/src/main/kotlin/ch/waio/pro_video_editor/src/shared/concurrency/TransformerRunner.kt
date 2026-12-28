package ch.waio.pro_video_editor.src.shared.concurrency

import android.content.Context
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import androidx.media3.common.util.UnstableApi
import androidx.media3.transformer.Composition
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.ProgressHolder
import androidx.media3.transformer.Transformer

/**
 * An [ExportRunner] for a Media3 [Transformer] that writes [composition] to
 * [outputPath], set up by [configure]. Create and use it on the main thread.
 */
@UnstableApi
fun transformerRunner(
    context: Context,
    composition: Composition,
    outputPath: String,
    configure: Transformer.Builder.() -> Unit,
): ExportRunner {
    val thread = HandlerThread("ProVideoEditor:Export").apply { start() }
    return ExportRunner(
        owner = LooperTaskQueue(Looper.getMainLooper()),
        worker = LooperTaskQueue(thread.looper),
        engine = TransformerEngine(context, thread.looper, composition, outputPath, configure),
    )
}

/**
 * A [TaskQueue] on a handler of its own, so clearing another handler of the
 * same looper leaves its tasks alone.
 */
private class LooperTaskQueue(private val looper: Looper) : TaskQueue {
    private val handler = Handler(looper)

    override fun post(task: () -> Unit) {
        handler.post(task)
    }

    override fun postDelayed(delayMs: Long, task: () -> Unit) {
        handler.postDelayed(task, delayMs)
    }

    // Posted, not called: Media3 may still post to the looper while it reports
    // the end of an export, which is where the runner ends the thread.
    override fun quit() = post(looper::quitSafely)
}

@UnstableApi
private class TransformerEngine(
    private val context: Context,
    private val looper: Looper,
    private val composition: Composition,
    private val outputPath: String,
    private val configure: Transformer.Builder.() -> Unit,
) : ExportRunner.Engine {
    private var transformer: Transformer? = null
    private val progressHolder = ProgressHolder()

    override fun start(onCompleted: () -> Unit, onError: (Throwable) -> Unit) {
        transformer = Transformer.Builder(context)
            .setLooper(looper)
            .apply(configure)
            .addListener(object : Transformer.Listener {
                override fun onCompleted(composition: Composition, result: ExportResult) {
                    onCompleted()
                }

                override fun onError(
                    composition: Composition,
                    result: ExportResult,
                    exception: ExportException,
                ) {
                    onError(exception)
                }
            })
            .build()
            .also { it.start(composition, outputPath) }
    }

    override fun progress(): ExportProgress {
        val state = transformer?.getProgress(progressHolder)
        return ExportProgress(
            percent = progressHolder.progress,
            trackable = state != Transformer.PROGRESS_STATE_UNAVAILABLE,
        )
    }

    override fun cancel() {
        transformer?.cancel()
    }
}
