import 'package:flutter_test/flutter_test.dart';
import 'package:pro_video_editor/core/models/video/video_effect_strength_curve_model.dart';

void main() {
  group(VideoEffectStrengthCurve, () {
    VideoEffectStrengthPoint point(int ms, double strength) =>
        VideoEffectStrengthPoint(
          time: Duration(milliseconds: ms),
          strength: strength,
        );

    group('strengthAt', () {
      final curve = VideoEffectStrengthCurve([
        point(1000, 0.2),
        point(2000, 1),
        point(3000, 0),
      ]);

      test('runs in a straight line between points', () {
        expect(
          curve.strengthAt(const Duration(milliseconds: 1500)),
          closeTo(0.6, 1e-12),
        );
        expect(
          curve.strengthAt(const Duration(milliseconds: 2250)),
          closeTo(0.75, 1e-12),
        );
        expect(curve.strengthAt(const Duration(seconds: 2)), 1);
      });

      test('holds the first and the last point beyond them', () {
        expect(curve.strengthAt(Duration.zero), 0.2);
        expect(curve.strengthAt(const Duration(seconds: 9)), 0);
      });

      test('is full strength without points', () {
        expect(VideoEffectStrengthCurve(const []).strengthAt(Duration.zero), 1);
      });

      test('jumps where two points share a time', () {
        final step = VideoEffectStrengthCurve([
          point(0, 0.1),
          point(1000, 0.1),
          point(1000, 0.9),
          point(2000, 0.9),
        ]);
        expect(step.strengthAt(const Duration(milliseconds: 999)), 0.1);
        expect(step.strengthAt(const Duration(milliseconds: 1000)), 0.9);
      });
    });

    test('sorts its points by time and keeps the order of equal times', () {
      final curve = VideoEffectStrengthCurve([
        point(2000, 1),
        point(1000, 0.4),
        point(1000, 0.6),
      ]);
      expect(curve.points, [
        point(1000, 0.4),
        point(1000, 0.6),
        point(2000, 1),
      ]);
    });

    test('isFlat only at full strength everywhere', () {
      expect(VideoEffectStrengthCurve([point(0, 1), point(9, 1)]).isFlat, true);
      expect(
        VideoEffectStrengthCurve([point(0, 1), point(9, 0.5)]).isFlat,
        false,
      );
      expect(VideoEffectStrengthCurve(const []).isFlat, true);
    });

    group('serialization', () {
      test('survives toMap and fromMap', () {
        final curve = VideoEffectStrengthCurve([point(0, 0.25), point(16, 1)]);
        expect(VideoEffectStrengthCurve.fromMap(curve.toMap()), curve);
        expect(
          VideoEffectStrengthCurve.fromMap(curve.toMap()).hashCode,
          curve.hashCode,
        );
      });

      test('clamps a stored strength and reads one that is no number as '
          'full strength', () {
        final curve = VideoEffectStrengthCurve.fromMap(const {
          'points': [
            {'time': 0, 'strength': 2},
            {'time': 10, 'strength': -1},
            {'time': 20, 'strength': 'loud'},
          ],
        });
        expect(curve.points.map((point) => point.strength), [1, 0, 1]);
      });

      test('lays its points out for the native renderers in one piece', () {
        final curve = VideoEffectStrengthCurve([point(1, 0.5), point(2, 1)]);
        expect(curve.toChannelData(), [1000, 0.5, 2000, 1]);
      });
    });

    test('asserts that a strength lies between 0 and 1', () {
      expect(
        () => VideoEffectStrengthPoint(time: Duration.zero, strength: 1.5),
        throwsA(isA<AssertionError>()),
      );
    });
  });
}
