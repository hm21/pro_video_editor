import androidx.media3.common.Effect
import androidx.media3.common.util.UnstableApi
import ch.waio.pro_video_editor.src.features.render.helpers.VideoEffectGlEffect
import ch.waio.pro_video_editor.src.features.render.models.VideoEffectConfig
import ch.waio.pro_video_editor.src.shared.logging.PluginLog as Log

/**
 * Adds the video effects (glitch, VHS, pixelate, …) to an effect chain: one
 * stage for the effects without a mask, then one per mask
 * ([VideoEffectConfig.maskGroups]), each laid over the picture before it
 * through its mask.
 *
 * Must be added right **before** the color LUT, so a color filter colors the
 * distorted picture — the order the Flutter preview and Apple's compositor use.
 *
 * @param videoEffects List to add the effect to
 * @param effects The effects of the render, each with its time range
 */
@UnstableApi
fun applyVideoEffects(
    videoEffects: MutableList<Effect>,
    effects: List<VideoEffectConfig>,
) {
    if (effects.isEmpty()) return
    val groups = VideoEffectConfig.maskGroups(effects).filter { it.effects.isNotEmpty() }
    Log.d(RENDER_TAG, "Applying ${effects.size} video effect(s) in ${groups.size} stage(s)")
    for (group in groups) {
        videoEffects += VideoEffectGlEffect(group.effects, group.mask, group.originUs)
    }
}

/**
 * [effects] with every video effect that fades without an end of its own told
 * where the rendered video ends, so its window, and with it its fade out,
 * ends there, as it does in the preview.
 *
 * [videoEndUs] gives that end on the timeline the effects see, and is only
 * asked for when an effect needs it, since working it out can read every
 * clip's metadata. Every other effect is returned as it is.
 */
@UnstableApi
fun resolveOpenEndedVideoEffectFades(effects: List<Effect>, videoEndUs: () -> Long): List<Effect> {
    if (effects.none { it is VideoEffectGlEffect && it.needsVideoEnd }) return effects
    val endUs = videoEndUs()
    Log.d(RENDER_TAG, "Video effects fade towards the end of the video at $endUs us")
    return effects.map {
        if (it is VideoEffectGlEffect && it.needsVideoEnd) it.withVideoEnd(endUs) else it
    }
}
