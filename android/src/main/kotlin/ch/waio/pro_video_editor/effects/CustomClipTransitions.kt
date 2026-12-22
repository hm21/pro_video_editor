package ch.waio.pro_video_editor.effects

import java.util.concurrent.ConcurrentHashMap

/**
 * The clip transitions an app implements itself, by id.
 *
 * A Dart `ClipTransition.custom` names one of these ids; every render that
 * plays it asks the registered [CustomClipTransitionFactory] for a renderer and
 * draws each frame of the transition with it. Register before the first render,
 * for example in `MainActivity.configureFlutterEngine`:
 *
 * ```kotlin
 * CustomClipTransitions.register("my.ripple") { params -> Ripple(params) }
 * ```
 *
 * A render that names an id nothing is registered under fails.
 */
object CustomClipTransitions {
    private val factories = ConcurrentHashMap<String, CustomClipTransitionFactory>()

    /** Registers [factory] under [id], replacing whatever was registered there. */
    @JvmStatic
    fun register(id: String, factory: CustomClipTransitionFactory) {
        require(id.isNotEmpty()) { "A custom clip transition id must not be empty" }
        factories[id] = factory
    }

    /** Removes what is registered under [id]; transitions that already started keep it. */
    @JvmStatic
    fun unregister(id: String) {
        factories.remove(id)
    }

    /** Whether something is registered under [id]. */
    @JvmStatic
    fun isRegistered(id: String): Boolean = factories.containsKey(id)

    internal fun factory(id: String): CustomClipTransitionFactory? = factories[id]
}

/** Creates the renderer of a custom clip transition for one transition. */
fun interface CustomClipTransitionFactory {
    /**
     * Returns a new renderer for one transition.
     *
     * Called on the transition's GL thread with its context current, so the
     * renderer may compile its shaders right away. [params] are the Dart
     * `ClipTransition.params`, as the platform channel decoded them.
     */
    fun create(params: Map<String, Any?>): CustomClipTransitionRenderer
}

/**
 * Draws one custom clip transition, frame by frame, on the GPU.
 *
 * Every method runs on the transition's GL thread with its context current.
 * Whatever one of them throws before the last frame is drawn leaves a hard cut
 * in place of the transition.
 */
abstract class CustomClipTransitionRenderer {
    /** Called once with the frame size, before the first frame. */
    open fun configure(width: Int, height: Int) {}

    /**
     * Draws [frame] into the bound framebuffer, which is the size of the frame,
     * already focused and cleared to black. Blending, culling and the scissor,
     * depth and stencil tests are off, whatever the frame before left on.
     *
     * Leave the framebuffer binding as it is. [CustomVideoEffectShader] draws a
     * quad over it.
     */
    abstract fun render(frame: CustomClipTransitionFrame)

    /** Releases the renderer's GL objects, once the transition is done with it. */
    open fun release() {}
}

/** One frame of a transition a [CustomClipTransitionRenderer] draws. */
class CustomClipTransitionFrame internal constructor(
    /**
     * The outgoing clip's frame, upright, a `GL_TEXTURE_2D` with its origin at
     * the bottom left.
     */
    val outgoingTextureId: Int,
    /** The incoming clip's frame, likewise. */
    val incomingTextureId: Int,
    /** Width of both frames in pixels. */
    val width: Int,
    /** Height of both frames in pixels. */
    val height: Int,
    /**
     * The transition's progress after its Dart `ClipTransition.curve`: 0 on its
     * first frame, which should show only the outgoing clip, and 1 on its last,
     * which should show only the incoming one. An elastic curve overshoots that
     * range.
     */
    val progress: Float,
    /** The progress before the curve, always from 0 to 1. */
    val linearProgress: Float,
    /** Time since the transition's start, in microseconds. */
    val timeUs: Long,
    /** How long the transition lasts, in microseconds. */
    val durationUs: Long,
    /** The Dart `ClipTransition.direction`. */
    val direction: CustomClipTransitionDirection,
)

/** The direction a transition moves toward; see the Dart `ClipTransitionDirection`. */
enum class CustomClipTransitionDirection {
    LEFT, RIGHT, UP, DOWN;

    internal companion object {
        /** The direction with the Dart enum [name]; [LEFT], its default, for any other. */
        fun fromName(name: String): CustomClipTransitionDirection =
            entries.firstOrNull { it.name.equals(name, ignoreCase = true) } ?: LEFT
    }
}
