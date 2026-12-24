import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pro_video_editor/features/video_effects/utils/shape_mask_matte.dart';
import 'package:pro_video_editor/pro_video_editor.dart';

void main() {
  group('layerShapeMaskAt', () {
    const mask = LayerShapeMask(
      shape: LayerShapeMaskShape.ellipse,
      invert: true,
      keyframes: [
        LayerShapeMaskKeyframe(
          time: Duration(seconds: 2),
          center: Offset(0.8, 0.2),
          size: Size(0.2, 0.2),
          rotation: 1,
          feather: 0.2,
        ),
        LayerShapeMaskKeyframe(
          time: Duration.zero,
          center: Offset(0.2, 0.8),
          size: Size(0.6, 0.4),
          curve: AnimationCurve.easeIn,
        ),
      ],
    );

    test('returns a mask without keyframes as it is', () {
      const still = LayerShapeMask(shape: LayerShapeMaskShape.star);
      expect(layerShapeMaskAt(still, const Duration(seconds: 5)), still);
    });

    test('holds the first and the last keyframe outside their span', () {
      final before = layerShapeMaskAt(mask, const Duration(seconds: -1));
      expect(before.center, const Offset(0.2, 0.8));
      expect(before.size, const Size(0.6, 0.4));
      expect(before.keyframes, isEmpty);
      expect(before.invert, isTrue);

      final after = layerShapeMaskAt(mask, const Duration(seconds: 3));
      expect(after.center, const Offset(0.8, 0.2));
      expect(after.rotation, 1);
      expect(after.feather, 0.2);
    });

    test('eases between two keyframes along the earlier one\'s curve', () {
      final half = layerShapeMaskAt(mask, const Duration(seconds: 1));
      // easeIn at 0.5 is 0.25.
      expect(half.center.dx, moreOrLessEquals(0.2 + 0.6 * 0.25));
      expect(half.center.dy, moreOrLessEquals(0.8 - 0.6 * 0.25));
      expect(half.size.width, moreOrLessEquals(0.6 - 0.4 * 0.25));
      expect(half.rotation, moreOrLessEquals(0.25));
      expect(half.feather, moreOrLessEquals(0.05));
      expect(half.keyframes, isEmpty);
    });

    test('keeps the size and the softness at 0 or more past an overshoot', () {
      const shrinking = LayerShapeMask(
        shape: LayerShapeMaskShape.rectangle,
        keyframes: [
          LayerShapeMaskKeyframe(
            time: Duration.zero,
            size: Size(0.1, 0.1),
            feather: 0.01,
            curve: AnimationCurve.elasticIn,
          ),
          LayerShapeMaskKeyframe(
            time: Duration(seconds: 1),
            size: Size(0.5, 0.5),
            feather: 0.5,
          ),
        ],
      );
      final overshot = layerShapeMaskAt(
        shrinking,
        const Duration(milliseconds: 200),
      );
      expect(overshot.size.width, greaterThanOrEqualTo(0));
      expect(overshot.feather, greaterThanOrEqualTo(0));
    });
  });

  group('easeAnimationCurve', () {
    test('starts at 0 and ends at 1 on every curve', () {
      for (final curve in AnimationCurve.values) {
        expect(
          easeAnimationCurve(curve, 0),
          moreOrLessEquals(0),
          reason: '$curve',
        );
        expect(
          easeAnimationCurve(curve, 1),
          moreOrLessEquals(1),
          reason: '$curve',
        );
      }
    });
  });

  group('renderShapeMaskMatte', () {
    Future<int> alphaAt(ui.Image image, int x, int y) async {
      final bytes = (await image.toByteData())!;
      return bytes.getUint8((y * image.width + x) * 4 + 3);
    }

    testWidgets('shows the shape and hides what lies outside it', (
      tester,
    ) async {
      final image = renderShapeMaskMatte(
        const LayerShapeMask(shape: LayerShapeMaskShape.ellipse),
        Duration.zero,
        width: 40,
        height: 20,
      );
      addTearDown(image.dispose);

      expect(image.width, 40);
      expect(image.height, 20);
      expect(await tester.runAsync(() => alphaAt(image, 20, 10)), 255);
      expect(await tester.runAsync(() => alphaAt(image, 1, 1)), 0);
    });

    testWidgets('an inverted mask shows everything but the shape', (
      tester,
    ) async {
      final image = renderShapeMaskMatte(
        const LayerShapeMask(shape: LayerShapeMaskShape.ellipse, invert: true),
        Duration.zero,
        width: 40,
        height: 20,
      );
      addTearDown(image.dispose);

      expect(await tester.runAsync(() => alphaAt(image, 20, 10)), 0);
      expect(await tester.runAsync(() => alphaAt(image, 1, 1)), 255);
    });

    // An arrow head pointing right, its notch in the middle of its left side.
    const arrow = LayerShapeMask(
      shape: LayerShapeMaskShape.custom,
      size: Size(1, 1),
      points: [Offset(0, 0), Offset(1, 0.5), Offset(0, 1), Offset(0.4, 0.5)],
    );

    testWidgets('draws a custom shape through its points, mirrored with the '
        'mask', (tester) async {
      for (final (mask, shown, hidden) in [
        (arrow, (60, 50), (15, 50)),
        (arrow.copyWith(mirrored: true), (40, 50), (85, 50)),
      ]) {
        final image = renderShapeMaskMatte(
          mask,
          Duration.zero,
          width: 100,
          height: 100,
        );
        addTearDown(image.dispose);

        expect(
          await tester.runAsync(() => alphaAt(image, shown.$1, shown.$2)),
          255,
        );
        expect(
          await tester.runAsync(() => alphaAt(image, hidden.$1, hidden.$2)),
          0,
        );
      }
    });

    testWidgets('rounds the corners of a custom shape', (tester) async {
      final square = arrow.copyWith(
        points: const [Offset(0, 0), Offset(1, 0), Offset(1, 1), Offset(0, 1)],
      );
      for (final (roundness, corner) in [(0.0, 255), (1.0, 0)]) {
        final image = renderShapeMaskMatte(
          square.copyWith(cornerRadius: roundness),
          Duration.zero,
          width: 100,
          height: 100,
        );
        addTearDown(image.dispose);

        expect(await tester.runAsync(() => alphaAt(image, 4, 4)), corner);
        // The curve touches the middle of every edge.
        expect(await tester.runAsync(() => alphaAt(image, 50, 2)), 255);
      }
    });

    testWidgets('rounds the corners part of the way, in the mask\'s box', (
      tester,
    ) async {
      // A square from 50 to 150 on both axes. At 0.4 the corner is cut 20 px
      // along each edge, and the curve passes 5 px from both of them.
      final image = renderShapeMaskMatte(
        arrow.copyWith(
          size: const Size(0.5, 0.5),
          cornerRadius: 0.4,
          points: const [
            Offset(0, 0),
            Offset(1, 0),
            Offset(1, 1),
            Offset(0, 1),
          ],
        ),
        Duration.zero,
        width: 200,
        height: 200,
      );
      addTearDown(image.dispose);

      expect(await tester.runAsync(() => alphaAt(image, 52, 52)), 0);
      // A straight cut or a rounder corner would leave this out.
      expect(await tester.runAsync(() => alphaAt(image, 57, 57)), 255);
    });

    testWidgets('shows the middle of a star drawn in one line', (tester) async {
      for (final roundness in [0.0, 0.3]) {
        final image = renderShapeMaskMatte(
          arrow.copyWith(
            cornerRadius: roundness,
            points: const [
              Offset(0.5, 0),
              Offset(0.8, 0.9),
              Offset(0, 0.35),
              Offset(1, 0.35),
              Offset(0.2, 0.9),
            ],
          ),
          Duration.zero,
          width: 100,
          height: 100,
        );
        addTearDown(image.dispose);

        expect(
          await tester.runAsync(() => alphaAt(image, 50, 50)),
          255,
          reason: 'corners $roundness',
        );
        expect(await tester.runAsync(() => alphaAt(image, 50, 90)), 0);
      }
    });

    testWidgets('shows nothing through a custom shape without points', (
      tester,
    ) async {
      final image = renderShapeMaskMatte(
        const LayerShapeMask(shape: LayerShapeMaskShape.custom),
        Duration.zero,
        width: 10,
        height: 10,
      );
      addTearDown(image.dispose);

      expect(await tester.runAsync(() => alphaAt(image, 5, 5)), 0);
    });

    testWidgets('draws the mask as it is at the keyframe time', (tester) async {
      const moving = LayerShapeMask(
        shape: LayerShapeMaskShape.rectangle,
        keyframes: [
          LayerShapeMaskKeyframe(
            time: Duration.zero,
            center: Offset(0.25, 0.5),
            size: Size(0.4, 0.8),
          ),
          LayerShapeMaskKeyframe(
            time: Duration(seconds: 1),
            center: Offset(0.75, 0.5),
            size: Size(0.4, 0.8),
          ),
        ],
      );
      final start = renderShapeMaskMatte(
        moving,
        Duration.zero,
        width: 40,
        height: 20,
      );
      final end = renderShapeMaskMatte(
        moving,
        const Duration(seconds: 1),
        width: 40,
        height: 20,
      );
      addTearDown(start.dispose);
      addTearDown(end.dispose);

      expect(await tester.runAsync(() => alphaAt(start, 10, 10)), 255);
      expect(await tester.runAsync(() => alphaAt(start, 30, 10)), 0);
      expect(await tester.runAsync(() => alphaAt(end, 10, 10)), 0);
      expect(await tester.runAsync(() => alphaAt(end, 30, 10)), 255);
    });
  });
}
