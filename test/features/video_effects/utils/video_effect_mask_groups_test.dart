import 'package:flutter_test/flutter_test.dart';
import 'package:pro_video_editor/features/video_effects/utils/video_effect_mask_groups.dart';
import 'package:pro_video_editor/pro_video_editor.dart';

void main() {
  group('videoEffectMaskGroupsOf', () {
    const heart = LayerShapeMask(shape: LayerShapeMaskShape.heart);
    const star = LayerShapeMask(shape: LayerShapeMaskShape.star);

    test(
      'keeps an empty unmasked group first when every effect has a mask',
      () {
        final groups = videoEffectMaskGroupsOf(const [
          VideoEffect.vhs(shapeMask: heart),
        ]);
        expect(groups, hasLength(2));
        expect(groups[0].mask, isNull);
        expect(groups[0].effects, isEmpty);
        expect(groups[1].mask, heart);
      },
    );

    test('groups by mask and start, in the order each first appears', () {
      const pixelate = VideoEffect.pixelate();
      const vhsInStar = VideoEffect.vhs(shapeMask: star);
      const glitchInHeart = VideoEffect.glitch(shapeMask: heart);
      const laterHeart = VideoEffect.crt(
        shapeMask: heart,
        startTime: Duration(seconds: 2),
      );
      const grainInStar = VideoEffect.filmGrain(
        shapeMask: star,
        startTime: Duration.zero,
      );

      final groups = videoEffectMaskGroupsOf(const [
        vhsInStar,
        pixelate,
        glitchInHeart,
        laterHeart,
        grainInStar,
      ]);

      expect(groups.map((group) => group.mask), [null, star, heart, heart]);
      expect(groups.map((group) => group.origin), const [
        Duration.zero,
        Duration.zero,
        Duration.zero,
        Duration(seconds: 2),
      ]);
      expect(groups[0].effects, const [pixelate]);
      // No start counts as the start of the video.
      expect(groups[1].effects, const [vhsInStar, grainInStar]);
      expect(groups[2].effects, const [glitchInHeart]);
      expect(groups[3].effects, const [laterHeart]);
    });

    // A render leaves these out, so the natives see the star's effect
    // first; a heart ahead of it would stack the two masks the other way
    // round in the preview.
    test('leaves out effects a render does not draw', () {
      const silentHeart = VideoEffect.strobe(intensity: 0, shapeMask: heart);
      const neverHeart = VideoEffect.negativeFlash(
        triggers: [Duration(seconds: 3)],
        endTime: Duration(seconds: 2),
        shapeMask: heart,
      );
      const vhsInStar = VideoEffect.vhs(shapeMask: star);
      const glitchInHeart = VideoEffect.glitch(shapeMask: heart);

      final groups = videoEffectMaskGroupsOf(const [
        silentHeart,
        neverHeart,
        vhsInStar,
        glitchInHeart,
      ]);

      expect(groups.map((group) => group.mask), [null, star, heart]);
      expect(groups[2].effects, const [glitchInHeart]);
    });

    test('groups a mask whose keyframes come in another order with it', () {
      const early = LayerShapeMaskKeyframe(time: Duration.zero);
      const late = LayerShapeMaskKeyframe(
        time: Duration(seconds: 1),
        center: Offset(0.25, 0.75),
      );
      const forward = LayerShapeMask(
        shape: LayerShapeMaskShape.heart,
        keyframes: [early, late],
      );
      const backward = LayerShapeMask(
        shape: LayerShapeMaskShape.heart,
        keyframes: [late, early],
      );
      const vhs = VideoEffect.vhs(shapeMask: backward);
      const glitch = VideoEffect.glitch(shapeMask: star);
      const crt = VideoEffect.crt(shapeMask: forward);

      final groups = videoEffectMaskGroupsOf(const [vhs, glitch, crt]);

      // As on Android and Darwin, which sort the keyframes they read: the
      // heart's group draws before the star's.
      expect(groups.map((group) => group.mask), [null, forward, star]);
      expect(groups[1].effects, const [vhs, crt]);
    });
  });
}
