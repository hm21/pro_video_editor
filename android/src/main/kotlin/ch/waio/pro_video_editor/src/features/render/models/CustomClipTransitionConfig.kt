package ch.waio.pro_video_editor.src.features.render.models

/**
 * The custom part of a clip transition: the id its implementation is registered
 * under and its settings.
 *
 * Mirrors `id` and `params` of the Dart `ClipTransition`.
 */
data class CustomClipTransitionConfig(
    val id: String,
    val params: Map<String, Any?>,
) {
    companion object {
        /**
         * Reads the custom part of a transition map. Without an id it stays
         * empty, which nothing is registered under and so fails the render.
         */
        fun fromMap(map: Map<String, Any?>): CustomClipTransitionConfig =
            CustomClipTransitionConfig(
                id = map["id"] as? String ?: "",
                params = (map["params"] as? Map<*, *>)
                    ?.entries
                    ?.associate { (key, value) -> key.toString() to value }
                    ?: emptyMap(),
            )
    }
}
