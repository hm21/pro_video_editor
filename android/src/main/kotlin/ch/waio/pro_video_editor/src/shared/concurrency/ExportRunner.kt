package ch.waio.pro_video_editor.src.shared.concurrency

import ch.waio.pro_video_editor.src.shared.logging.PluginLog as Log

/** The tasks of one thread, as much of them as [ExportRunner] needs. */
interface TaskQueue {
    fun post(task: () -> Unit)

    fun postDelayed(delayMs: Long, task: () -> Unit)

    /** Ends the thread once the tasks already posted have run. */
    fun quit()
}

/** How far an export is, in whole percent. */
data class ExportProgress(
    val percent: Int,
    /** False for an export that cannot tell, such as one of still images. */
    val trackable: Boolean,
)

/**
 * Runs one export on a thread of its own, so that a codec which never answers
 * cannot freeze the app.
 *
 * Media3's `Transformer.cancel()` blocks its caller until the export is torn
 * down, with no time limit, and has to be called on the thread the transformer
 * belongs to. On the main thread a stuck codec therefore froze the app: at the
 * cancel, and at the stall watchdog that cancels a stuck export.
 *
 * Only the [engine] lives on the [worker] thread. Everything else, including
 * every callback, stays on the [owner] thread, where the pipelines keep their
 * state, so an export that completes just as it is cancelled needs no locks:
 * whichever reaches the owner first wins, and the other is dropped.
 *
 * A runner is for one export, and its worker for one runner: on a shared
 * thread one stuck export would hold up all the later ones.
 */
class ExportRunner(
    private val owner: TaskQueue,
    private val worker: TaskQueue,
    private val engine: Engine,
    private val releaseLimitMs: Long = RELEASE_LIMIT_MS,
) {
    /** The export itself. Only ever called on the worker thread. */
    interface Engine {
        /**
         * Starts the export. Calls one of the two back, on the worker thread,
         * when it has ended and holds no codec any more, or throws.
         */
        fun start(onCompleted: () -> Unit, onError: (Throwable) -> Unit)

        fun progress(): ExportProgress

        /**
         * Tears the export down. Returns only once it holds no codec and has
         * nothing more to post to the worker thread, however long that takes.
         * One that was ending by itself may still have called back.
         */
        fun cancel()
    }

    companion object {
        /**
         * How long a cancelled export may take to let go of its codecs before
         * the next one stops waiting for it. Media3 gives its own teardown
         * 5 s for the frame processor and 0.5 s for each player, so a teardown
         * that gets that far still ends within the limit.
         */
        const val RELEASE_LIMIT_MS = 10_000L

        private const val TAG = "ExportRunner"
    }

    /** Set by a cancel, for a start the worker has not come to yet. */
    @Volatile
    private var canceled = false

    // Owner thread only, like every public method.
    private var ended = false
    private var released = false
    private var sampling = false
    private var progress: ExportProgress? = null
    private val releaseCallbacks = mutableListOf<() -> Unit>()

    /**
     * Starts the export. Exactly one of the two callbacks runs, unless the
     * export is cancelled first: then neither does.
     */
    fun start(onCompleted: () -> Unit, onError: (Throwable) -> Unit) {
        worker.post {
            if (canceled) return@post
            try {
                engine.start(
                    onCompleted = {
                        worker.quit()
                        end(onCompleted)
                    },
                    onError = { error ->
                        worker.quit()
                        end { onError(error) }
                    },
                )
            } catch (e: Exception) {
                end { onError(e) }
                // Whatever the failed start left behind still needs the thread.
                cancelEngine()
                worker.quit()
            }
        }
    }

    /** The export has ended by itself; called on the worker. */
    private fun end(report: () -> Unit) = owner.post {
        val canceledFirst = ended
        ended = true
        // A cancel that came in the meantime waits for exactly this.
        release()
        if (!canceledFirst) report()
    }

    /** Called on the worker. */
    private fun cancelEngine() {
        try {
            engine.cancel()
        } catch (e: Exception) {
            Log.w(TAG, "Cancelling the export failed", e)
        }
    }

    /**
     * The export's progress, or null when it has told none since the last
     * call. An export whose thread is stuck tells none, which is how a stall
     * watchdog notices it. Asks for the next one.
     */
    fun takeProgress(): ExportProgress? {
        val current = progress
        progress = null
        if (!sampling && !ended) {
            sampling = true
            worker.post {
                val sample = try {
                    engine.progress()
                } catch (e: Exception) {
                    Log.w(TAG, "Reading the export's progress failed", e)
                    null
                }
                owner.post {
                    sampling = false
                    progress = sample
                }
            }
        }
        return current
    }

    /**
     * Cancels the export and returns at once. From here on it reports nothing.
     *
     * [onReleased] runs once the export has let go of its codecs, or after the
     * release limit when it has not: right away for an export that had already
     * ended. An export given up on may still be running and still hold them,
     * so whatever it could do later has to be harmless by then; for its file
     * see [ch.waio.pro_video_editor.src.shared.media.ExportOutput].
     */
    fun cancel(onReleased: () -> Unit) {
        if (released) {
            onReleased()
            return
        }
        releaseCallbacks += onReleased
        if (ended) return
        ended = true
        canceled = true
        worker.post {
            cancelEngine()
            worker.quit()
            owner.post(::release)
        }
        owner.postDelayed(releaseLimitMs) {
            if (released) return@postDelayed
            Log.e(TAG, "A cancelled export did not end within $releaseLimitMs ms; moving on without it")
            release()
        }
    }

    private fun release() {
        if (released) return
        released = true
        val callbacks = releaseCallbacks.toList()
        releaseCallbacks.clear()
        callbacks.forEach { it() }
    }
}
