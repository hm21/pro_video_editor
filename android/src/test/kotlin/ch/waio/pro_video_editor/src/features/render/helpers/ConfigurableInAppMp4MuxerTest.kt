package ch.waio.pro_video_editor.src.features.render.helpers

import androidx.media3.common.C
import androidx.media3.common.Format
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.UnstableApi
import androidx.media3.container.Mp4TimestampData
import androidx.media3.muxer.BufferInfo
import ch.waio.pro_video_editor.src.shared.media.ExportOutput
import java.io.File
import java.nio.ByteBuffer
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotEquals

@UnstableApi
internal class ConfigurableInAppMp4MuxerTest {

    private val file = File.createTempFile("muxer", ".mp4")

    @AfterTest
    fun cleanUp() {
        file.delete()
    }

    /** Muxes one second of made-up AAC from a source created at [CREATED]. */
    private fun creationTimeWritten(factory: ConfigurableInAppMp4Muxer.Factory): Long {
        val muxer = factory.create(file.path)
        val track = muxer.addTrack(
            Format.Builder()
                .setSampleMimeType(MimeTypes.AUDIO_AAC)
                .setSampleRate(44_100)
                .setChannelCount(1)
                .setInitializationData(listOf(byteArrayOf(0x12, 0x08)))
                .build()
        )
        muxer.addMetadataEntry(Mp4TimestampData(CREATED, CREATED))
        for (i in 0L..1L) {
            muxer.writeSampleData(
                track,
                ByteBuffer.allocateDirect(8),
                BufferInfo(i * 500_000, 8, C.BUFFER_FLAG_KEY_FRAME),
            )
        }
        muxer.close()

        // mvhd: version and flags, then the creation time in seconds since 1904.
        val bytes = file.readBytes()
        val mvhd = String(bytes, Charsets.ISO_8859_1).indexOf("mvhd")
        val box = ByteBuffer.wrap(bytes, mvhd + 4, 12)
        return if (box.int ushr 24 == 0) box.int.toLong() and 0xFFFFFFFFL else box.long
    }

    @Test
    fun keepsTheDateOfTheSourceWhenAsked() {
        val factory =
            ConfigurableInAppMp4Muxer.Factory(ExportOutput(file), keepMetadata = true)
        assertEquals(CREATED, creationTimeWritten(factory))
    }

    @Test
    fun dropsTheDateOfTheSourceByDefault() {
        val factory = ConfigurableInAppMp4Muxer.Factory(ExportOutput(file))
        assertNotEquals(CREATED, creationTimeWritten(factory))
    }

    private companion object {
        /** 2015-08-07 09:13:02 UTC. */
        const val CREATED = 3_521_783_582L
    }
}
