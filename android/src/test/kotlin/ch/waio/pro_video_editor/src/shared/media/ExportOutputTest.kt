package ch.waio.pro_video_editor.src.shared.media

import java.io.File
import java.io.FileNotFoundException
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse

internal class ExportOutputTest {

    private val file = File.createTempFile("export_output", ".mp4").apply { delete() }

    @AfterTest
    fun cleanUp() {
        file.delete()
    }

    @Test
    fun discardRemovesWhatTheExportWrote() {
        val output = ExportOutput(file)
        output.open().use { it.write(1) }
        output.discard()
        assertFalse(file.exists())
    }

    @Test
    fun aLateWriteDoesNotReachTheNextExportsFile() {
        val stuck = ExportOutput(file)
        stuck.open().use { late ->
            late.write("half a video".toByteArray())
            stuck.discard()
            file.writeText("the next export")

            late.write("the rest, much later".toByteArray())
        }
        assertEquals("the next export", file.readText())
    }

    @Test
    fun aLateOpenDoesNotEmptyTheNextExportsFile() {
        val stuck = ExportOutput(file)
        stuck.discard()
        file.writeText("the next export")

        assertFailsWith<FileNotFoundException> { stuck.open() }
        stuck.discard()
        assertEquals("the next export", file.readText())
    }

    /** Android's MediaMuxer, for one, takes a path and empties the file there. */
    @Test
    fun aWriterThatOpensTheFileItselfIsKeptOutOnceDiscarded() {
        val stuck = ExportOutput(file)
        stuck.discard()
        file.writeText("the next export")

        assertFailsWith<FileNotFoundException> { stuck.open { it.writeText("") } }
        assertEquals("the next export", file.readText())
    }

    @Test
    fun discardRemovesWhatAWriterThatOpensTheFileItselfWrote() {
        val output = ExportOutput(file)
        output.open { it.writeText("half the audio") }
        output.discard()
        assertFalse(file.exists())
    }

    @Test
    fun discardLeavesAFileTheExportNeverOpened() {
        file.writeText("an earlier export")
        ExportOutput(file).discard()
        assertEquals("an earlier export", file.readText())
    }

    @Test
    fun aSecondDiscardLeavesTheNextExportsFile() {
        val output = ExportOutput(file)
        output.open().use { it.write(1) }
        output.discard()
        file.writeText("the next export")
        output.discard()
        assertEquals("the next export", file.readText())
    }
}
