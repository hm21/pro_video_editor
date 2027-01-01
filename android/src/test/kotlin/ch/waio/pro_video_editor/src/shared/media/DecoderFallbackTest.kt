package ch.waio.pro_video_editor.src.shared.media

import kotlin.test.Test
import kotlin.test.assertEquals

internal class DecoderFallbackTest {

    @Test
    fun decoderThatCannotDecodeTheTrack_isNoReplacement() {
        // A 10-bit HEVC video on a device whose software decoder knows 8 bits.
        assertEquals(
            listOf("hardware", "other hardware"),
            preferredAndCapable(
                listOf("hardware", "8-bit software", "other hardware"),
                preferred = "hardware",
            ) { it != "8-bit software" },
        )
    }

    @Test
    fun preferredDecoder_staysWhateverItSaysItSupports() {
        assertEquals(
            listOf("hardware", "software"),
            preferredAndCapable(
                listOf("hardware", "software"), preferred = "hardware",
            ) { it == "software" },
        )
    }
}
