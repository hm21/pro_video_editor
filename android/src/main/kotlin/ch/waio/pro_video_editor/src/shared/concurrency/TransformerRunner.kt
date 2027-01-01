package ch.waio.pro_video_editor.src.shared.concurrency

import android.annotation.SuppressLint
import android.content.Context
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import androidx.media3.common.util.Clock
import androidx.media3.common.util.HandlerWrapper
import androidx.media3.common.util.UnstableApi
import androidx.media3.transformer.Composition
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.EditedMediaItemSequence
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.ProgressHolder
import androidx.media3.transformer.Transformer
import ch.waio.pro_video_editor.src.shared.media.decoderFallbackAssetLoaderFactory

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

/** As above, for an export of [item] alone. */
@UnstableApi
fun transformerRunner(
    context: Context,
    item: EditedMediaItem,
    outputPath: String,
    configure: Transformer.Builder.() -> Unit,
): ExportRunner = transformerRunner(
    context,
    // What Transformer.start() makes of a single item.
    Composition.Builder(EditedMediaItemSequence.Builder(item).build()).build(),
    outputPath,
    configure,
)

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

/**
 * Media3's own clock, which also tells the [exportThread]: Media3 has it create
 * the handler of the thread an export runs on, while starting the export on
 * [looper].
 */
@UnstableApi
private class ExportClock(private val looper: Looper) : Clock by Clock.DEFAULT {
    /** The thread that holds the codecs. Ends once the export is torn down. */
    var exportThread: Thread? = null
        private set

    override fun createHandler(looper: Looper, callback: Handler.Callback?): HandlerWrapper {
        // The last one created for another thread is the export's: those of its
        // players come before it.
        if (Looper.myLooper() === this.looper && looper !== this.looper) {
            exportThread = looper.thread
        }
        return Clock.DEFAULT.createHandler(looper, callback)
    }
}

@UnstableApi
private class TransformerEngine(
    private val context: Context,
    private val looper: Looper,
    private val composition: Composition,
    private val outputPath: String,
    private val configure: Transformer.Builder.() -> Unit,
) : ExportRunner.Engine {
    private val clock = ExportClock(looper)
    private var transformer: Transformer? = null
    private val progressHolder = ProgressHolder()

    @SuppressLint("VisibleForTests") // The clock is the default one but for a getter.
    override fun start(onCompleted: () -> Unit, onError: (Throwable) -> Unit) {
        transformer = Transformer.Builder(context)
            .setLooper(looper)
            .setClock(clock)
            .setAssetLoaderFactory(decoderFallbackAssetLoaderFactory(context, clock))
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
        val transformer = transformer ?: return
        try {
            transformer.cancel()
        } finally {
            // An export that is already ending by itself ignores the cancel. It
            // still holds its codecs then, and reports its end to this thread
            // later, which kills the app if the thread has quit by that time.
            clock.exportThread?.join()
        }
    }
}
