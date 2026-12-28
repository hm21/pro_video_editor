package ch.waio.pro_video_editor.src.shared.concurrency

import ch.waio.pro_video_editor.src.shared.JobRegistry
import java.util.PriorityQueue
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

/**
 * [ExportRunner] on two queues the test runs by hand, so every order in which
 * the export's end and a cancel can meet is one the test chooses. A stuck
 * codec is a worker queue nobody runs.
 */
internal class ExportRunnerTest {

    private class FakeQueue : TaskQueue {
        private class Task(val at: Long, val order: Int, val run: () -> Unit)

        private val tasks = PriorityQueue<Task>(compareBy({ it.at }, { it.order }))
        private var now = 0L
        private var posted = 0
        var hasQuit = false
            private set

        override fun post(task: () -> Unit) = postDelayed(0, task)

        override fun postDelayed(delayMs: Long, task: () -> Unit) {
            // As a looper does: a thread that has quit drops what comes after.
            if (!hasQuit) tasks.add(Task(now + delayMs, posted++, task))
        }

        override fun quit() = post { hasQuit = true }

        /** Runs what is due within the next [ms] milliseconds. */
        fun run(ms: Long = 0) {
            val until = now + ms
            while (!hasQuit) {
                val next = tasks.peek()?.takeIf { it.at <= until } ?: break
                tasks.poll()
                now = next.at
                next.run()
            }
            now = until
        }
    }

    private class FakeEngine : ExportRunner.Engine {
        var startError: Exception? = null
        var cancelError: Exception? = null
        var onCancel: () -> Unit = {}
        var sample = ExportProgress(percent = 0, trackable = true)
        val calls = mutableListOf<String>()
        lateinit var complete: () -> Unit
        lateinit var fail: (Throwable) -> Unit

        override fun start(onCompleted: () -> Unit, onError: (Throwable) -> Unit) {
            calls += "start"
            startError?.let { throw it }
            complete = onCompleted
            fail = onError
        }

        override fun progress() = sample

        override fun cancel() {
            calls += "cancel"
            onCancel()
            cancelError?.let { throw it }
        }
    }

    private val main = FakeQueue()
    private val worker = FakeQueue()
    private val engine = FakeEngine()
    private val runner = ExportRunner(main, worker, engine, releaseLimitMs = 10_000)
    private val events = mutableListOf<String>()

    private fun start() = runner.start(
        onCompleted = { events += "completed" },
        onError = { events += "error ${it.message}" },
    )

    private fun cancel(name: String = "released") = runner.cancel { events += name }

    /** Lets both threads work until neither has anything due. */
    private fun settle() = repeat(4) {
        worker.run()
        main.run()
    }

    @AfterTest
    fun drainGate() = repeat(4) { ExportGate.release() }

    @Test
    fun completionIsReportedOnceAndEndsTheThread() {
        start()
        settle()
        assertFalse(worker.hasQuit, "the export is still running")

        engine.complete()
        assertTrue(events.isEmpty(), "reported on the export's thread")
        settle()

        assertEquals(listOf("completed"), events)
        assertTrue(worker.hasQuit)
        assertEquals(listOf("start"), engine.calls)
    }

    @Test
    fun failureIsReportedOnceAndEndsTheThread() {
        start()
        settle()
        engine.fail(IllegalStateException("codec"))
        settle()

        assertEquals(listOf("error codec"), events)
        assertTrue(worker.hasQuit)
    }

    @Test
    fun aStartThatThrowsIsReportedAndCleanedUp() {
        engine.startError = IllegalStateException("bad config")
        start()
        settle()

        assertEquals(listOf("error bad config"), events)
        assertEquals(listOf("start", "cancel"), engine.calls)
        assertTrue(worker.hasQuit)
    }

    @Test
    fun cancelReportsTheReleaseOnlyOnceTheExportIsTornDown() {
        start()
        settle()
        cancel()
        main.run(9_999)
        assertTrue(events.isEmpty(), "released while the teardown still ran")

        settle()
        assertEquals(listOf("released"), events)
        assertEquals(listOf("start", "cancel"), engine.calls)
        assertTrue(worker.hasQuit)

        main.run(60_000)
        assertEquals(listOf("released"), events, "the limit reported it again")
    }

    @Test
    fun cancelGivesUpOnAnExportThatNeverEnds() {
        start()
        settle()
        cancel()
        main.run(9_999)
        assertTrue(events.isEmpty())
        main.run(1)
        assertEquals(listOf("released"), events)

        // The codec comes back after all: nobody hears of it, the thread ends.
        settle()
        assertEquals(listOf("released"), events)
        assertTrue(worker.hasQuit)
    }

    @Test
    fun anEngineThatFailsToCancelStillReleases() {
        engine.cancelError = IllegalStateException("release failed")
        start()
        settle()
        cancel()
        settle()

        assertEquals(listOf("released"), events)
        assertTrue(worker.hasQuit)
    }

    @Test
    fun anExportCancelledBeforeItStartedNeverStarts() {
        start()
        cancel()
        settle()

        assertEquals(listOf("cancel"), engine.calls)
        assertEquals(listOf("released"), events)
    }

    @Test
    fun aCompletionThatLosesToACancelIsDroppedAndReleases() {
        start()
        settle()
        // Completes on its thread, while the main thread cancels first.
        engine.complete()
        cancel()
        settle()

        assertEquals(listOf("released"), events)
    }

    @Test
    fun aCompletionThatLosesToACancelReleasesEvenWhenItsThreadIsGone() {
        start()
        settle()
        engine.complete()
        worker.run()
        assertTrue(worker.hasQuit)
        // The worker can no longer run the cancel, so only the completion on
        // its way to the main thread can release.
        cancel()
        main.run()

        assertEquals(listOf("released"), events)
        assertEquals(listOf("start"), engine.calls)
    }

    @Test
    fun anExportThatEndsByItselfWhileCancelledIsDroppedAndReleases() {
        start()
        settle()
        engine.onCancel = { engine.complete() }
        cancel()
        settle()

        assertEquals(listOf("released"), events)
        assertTrue(worker.hasQuit)
    }

    @Test
    fun cancellingAFinishedExportReleasesAtOnce() {
        start()
        settle()
        engine.complete()
        settle()
        cancel()

        assertEquals(listOf("completed", "released"), events)
        assertEquals(listOf("start"), engine.calls)
    }

    @Test
    fun aSecondCancelWaitsForTheSameTeardown() {
        start()
        settle()
        cancel("stalled")
        cancel("canceled")
        assertTrue(events.isEmpty())
        settle()

        assertEquals(listOf("stalled", "canceled"), events)
        assertEquals(listOf("start", "cancel"), engine.calls)
    }

    @Test
    fun progressIsHandedOutOnceAndAskedForAgain() {
        start()
        engine.sample = ExportProgress(percent = 7, trackable = true)
        assertNull(runner.takeProgress(), "nothing was read yet")
        settle()
        assertEquals(7, runner.takeProgress()?.percent)
        assertNull(runner.takeProgress(), "the same reading twice")
        settle()
        assertEquals(7, runner.takeProgress()?.percent)
    }

    @Test
    fun aStuckThreadTellsNoProgress() {
        start()
        settle()
        runner.takeProgress()
        settle()
        runner.takeProgress()
        // From here on the worker is stuck.
        repeat(5) {
            main.run(200)
            assertNull(runner.takeProgress())
        }
    }

    /** What render and split do with the gate, with a codec that never answers. */
    @Test
    fun theNextExportStartsOnceAStuckOneIsGivenUpOn() {
        val guard = ExportGateGuard()
        ExportGate.acquire { guard.markHeld() }
        start()
        settle()
        ExportGate.acquire { events += "next export" }

        guard.releaseAfterCancelling(runner)
        main.run(9_999)
        assertTrue(events.isEmpty(), "the stuck export may still hold the encoder")
        main.run(1)
        assertEquals(listOf("next export"), events)

        // The stuck one ending late must not free the slot the next one holds.
        settle()
        ExportGate.acquire { events += "third export" }
        assertEquals(listOf("next export"), events)
    }

    /**
     * What the render does with its registry. The restarted job's pre-render
     * stages do not wait for the gate, so its start has to wait for the codecs.
     */
    @Test
    fun aRestartUnderACancelledIdWaitsForTheTeardown() {
        lateinit var jobs: JobRegistry<ExportRunner>
        jobs = JobRegistry { job -> job.cancel { jobs.settle("x", job) } }
        jobs.start("x", runner, ::start)
        settle()

        jobs.cancel("x")
        val restarted = ExportRunner(FakeQueue(), FakeQueue(), FakeEngine())
        jobs.start("x", restarted) { events += "restart" }
        engine.onCancel = {
            main.run()
            assertTrue(events.isEmpty(), "restarted while the teardown still ran")
        }
        main.run(9_999)
        assertTrue(events.isEmpty(), "restarted before the teardown began")

        settle()
        assertEquals(listOf("restart"), events)
    }
}
