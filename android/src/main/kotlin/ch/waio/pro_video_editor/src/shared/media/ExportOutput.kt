package ch.waio.pro_video_editor.src.shared.media

import java.io.File
import java.io.FileNotFoundException
import java.io.FileOutputStream

/**
 * The file one export writes, which [discard] takes away from it for good.
 *
 * A cancelled export can go on for a while, with a stuck codec for as long as
 * the app lives, and a retry often writes to the same path. Left alone, the
 * old export could still write into the new one's file, or empty it by opening
 * its output only then.
 */
class ExportOutput(val file: File) {
    private val lock = Any()
    private var opened = false
    private var discarded = false

    /** Opens the file for writing, emptying it. Fails once it was discarded. */
    @Throws(FileNotFoundException::class)
    fun open(): FileOutputStream = open { FileOutputStream(it) }

    /** As above, for a writer that opens the file by itself, in [opener]. */
    @Throws(FileNotFoundException::class)
    fun <T> open(opener: (File) -> T): T = synchronized(lock) {
        if (discarded) throw FileNotFoundException("The export to $file was discarded")
        opener(file).also { opened = true }
    }

    /**
     * Removes what the export has written and keeps it from writing more.
     *
     * An export that still has the file open goes on writing to the removed
     * one, never to a file created at the path from now on. A file the export
     * had not opened yet is not its own and stays.
     */
    fun discard(): Unit = synchronized(lock) {
        if (discarded) return
        discarded = true
        if (opened) file.delete()
    }
}
