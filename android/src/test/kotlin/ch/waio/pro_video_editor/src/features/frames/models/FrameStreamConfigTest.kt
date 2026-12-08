package ch.waio.pro_video_editor.src.features.frames.models

import io.flutter.plugin.common.MethodCall
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue

internal class FrameStreamConfigTest {

    private fun call(format: String?): MethodCall = MethodCall(
        "startFrameStream",
        buildMap {
            put("id", "frames-1")
            put("inputPath", "/tmp/clip.mp4")
            put("outputWidth", 128)
            put("outputHeight", 256)
            if (format != null) put("format", format)
        },
    )

    @Test
    fun fromMethodCall_readsLumaWithoutAFormat() {
        assertEquals(FrameStreamFormat.LUMA, FrameStreamConfig.fromMethodCall(call(null)).format)
    }

    @Test
    fun fromMethodCall_readsTheNamedFormat() {
        assertEquals(FrameStreamFormat.LUMA, FrameStreamConfig.fromMethodCall(call("luma")).format)
        assertEquals(FrameStreamFormat.RGB, FrameStreamConfig.fromMethodCall(call("rgb")).format)
    }

    @Test
    fun fromMethodCall_rejectsAnUnknownFormatByName() {
        val error = assertFailsWith<IllegalArgumentException> {
            FrameStreamConfig.fromMethodCall(call("bgra"))
        }
        assertTrue(error.message!!.contains("'bgra'"), error.message)
    }
}
