import 'package:flutter/foundation.dart';

import '/core/models/image/layer_shape_mask_model.dart';
import '/core/models/video/video_effect_model.dart';
import '/core/utils/video_effect_frames.dart';

/// Effects drawn as one picture: all without a mask, or all limited to the
/// same [mask] and timed from the same [origin].
@immutable
class VideoEffectMaskGroup {
  /// Creates a group of [effects] limited to [mask], `null` for none.
  const VideoEffectMaskGroup({
    required this.mask,
    required this.origin,
    required this.effects,
  });

  /// The shape the group's picture is limited to, or `null` for the whole
  /// frame.
  final LayerShapeMask? mask;

  /// Where [mask]'s keyframes count from: the start of the group's effects.
  final Duration origin;

  /// The group's effects, in list order, combined as [VideoEffect.resolve]
  /// combines them.
  final List<VideoEffect> effects;
}

/// [effects] grouped the way the renderers draw them (see
/// [VideoEffect.shapeMask]): the effects without a mask first, always, even
/// when there are none, then one group per mask and start, in the order the
/// first effect of each appears.
///
/// Effects a render leaves out ([videoEffectIsDrawn]) are left out here too,
/// so one of them cannot put its mask ahead of where the renderers draw it.
/// Masks are compared with their keyframes in time order, as the renderers
/// read them, so the same keyframes in another order make one group.
List<VideoEffectMaskGroup> videoEffectMaskGroupsOf(List<VideoEffect> effects) {
  final unmasked = <VideoEffect>[];
  final masked = <(LayerShapeMask, Duration), List<VideoEffect>>{};
  for (final effect in effects) {
    if (!videoEffectIsDrawn(effect)) continue;
    var mask = effect.shapeMask;
    if (mask == null) {
      unmasked.add(effect);
    } else {
      mask = mask.copyWith(
        keyframes: sortLayerShapeMaskKeyframes(mask.keyframes),
      );
      final origin = effect.startTime ?? Duration.zero;
      masked.putIfAbsent((mask, origin), () => []).add(effect);
    }
  }
  return [
    VideoEffectMaskGroup(mask: null, origin: Duration.zero, effects: unmasked),
    for (final MapEntry(key: (mask, origin), value: group) in masked.entries)
      VideoEffectMaskGroup(mask: mask, origin: origin, effects: group),
  ];
}
