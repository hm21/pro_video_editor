import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:pro_video_editor/core/models/image/layer_audio_visualizer_model.dart';
import 'package:pro_video_editor/features/audio_visualizer/audio_visualizer_shapes.dart';

/// The numbers in this file are repeated in the native tests,
/// `AudioVisualizerShapesTest.kt` and the darwin `RunnerTests`, so all three
/// renderers draw the same shapes. Change them together.
void main() {
  Matcher bar(
    double left,
    double top,
    double right,
    double bottom,
    double radius, {
    double pivotX = 0,
    double pivotY = 0,
    double rotation = 0,
  }) => isA<AudioVisualizerBar>()
      .having((b) => b.left, 'left', closeTo(left, 1e-9))
      .having((b) => b.top, 'top', closeTo(top, 1e-9))
      .having((b) => b.right, 'right', closeTo(right, 1e-9))
      .having((b) => b.bottom, 'bottom', closeTo(bottom, 1e-9))
      .having((b) => b.radius, 'radius', closeTo(radius, 1e-9))
      .having((b) => b.pivotX, 'pivotX', closeTo(pivotX, 1e-9))
      .having((b) => b.pivotY, 'pivotY', closeTo(pivotY, 1e-9))
      .having((b) => b.rotation, 'rotation', closeTo(rotation, 1e-9));

  group('audioVisualizerShapes', () {
    test('bars stand on the bottom, a silent one as a dot', () {
      final shapes = audioVisualizerShapes(
        style: AudioVisualizerStyle.bars,
        width: 100,
        height: 50,
        levels: const [0, 0.5, 1, 0.2],
      );

      expect(shapes.outline, isNull);
      expect(shapes.bars, [
        bar(3.75, 32.5, 21.25, 50, 8.75),
        bar(28.75, 25, 46.25, 50, 8.75),
        bar(53.75, 0, 71.25, 50, 8.75),
        bar(78.75, 32.5, 96.25, 50, 8.75),
      ]);
    });

    test('mirrored bars grow from the middle', () {
      final shapes = audioVisualizerShapes(
        style: AudioVisualizerStyle.mirroredBars,
        width: 100,
        height: 50,
        levels: const [0, 0.5, 1, 0.2],
      );

      expect(shapes.bars, [
        bar(3.75, 16.25, 21.25, 33.75, 8.75),
        bar(28.75, 12.5, 46.25, 37.5, 8.75),
        bar(53.75, 0, 71.25, 50, 8.75),
        bar(78.75, 16.25, 96.25, 33.75, 8.75),
      ]);
    });

    test('a circle mirrors the bands down both sides of its ring', () {
      final shapes = audioVisualizerShapes(
        style: AudioVisualizerStyle.circle,
        width: 200,
        height: 100,
        levels: const [1, 0],
      );

      expect(shapes.bars, [
        bar(
          -6.25,
          -50,
          6.25,
          -25,
          6.25,
          pivotX: 100,
          pivotY: 50,
          rotation: math.pi / 4,
        ),
        bar(
          -6.25,
          -37.5,
          6.25,
          -25,
          6.25,
          pivotX: 100,
          pivotY: 50,
          rotation: 3 * math.pi / 4,
        ),
        bar(
          -6.25,
          -37.5,
          6.25,
          -25,
          6.25,
          pivotX: 100,
          pivotY: 50,
          rotation: 5 * math.pi / 4,
        ),
        bar(
          -6.25,
          -50,
          6.25,
          -25,
          6.25,
          pivotX: 100,
          pivotY: 50,
          rotation: 7 * math.pi / 4,
        ),
      ]);
    });

    test('a bar fills the share of its slot it is given', () {
      final shapes = audioVisualizerShapes(
        style: AudioVisualizerStyle.bars,
        width: 100,
        height: 50,
        levels: const [1, 0],
        barFill: 0.5,
      );

      expect(shapes.bars, [
        bar(12.5, 0, 37.5, 50, 12.5),
        bar(62.5, 25, 87.5, 50, 12.5),
      ]);
    });

    test('a bar fill out of range takes the style\'s own', () {
      for (final style in [
        AudioVisualizerStyle.bars,
        AudioVisualizerStyle.circle,
        AudioVisualizerStyle.blocks,
      ]) {
        final own = audioVisualizerShapes(
          style: style,
          width: 100,
          height: 50,
          levels: const [1, 0],
        ).bars;
        for (final barFill in [0.0, -0.5, 1.5, double.nan]) {
          expect(
            audioVisualizerShapes(
              style: style,
              width: 100,
              height: 50,
              levels: const [1, 0],
              barFill: barFill,
            ).bars,
            own,
            reason: '${style.name}, $barFill',
          );
        }
      }
    });

    test('a ring of bars fills the share of the ring it is given', () {
      final shapes = audioVisualizerShapes(
        style: AudioVisualizerStyle.circle,
        width: 200,
        height: 100,
        levels: const [1, 0],
        barFill: 0.2,
      );
      // 2 pi 25 / 4 * 0.2 wide, leaving 25 - that for the loudest bar.
      const barWidth = 7.853981633974483;

      expect(shapes.bars, [
        bar(
          -barWidth / 2,
          -50,
          barWidth / 2,
          -25,
          barWidth / 2,
          pivotX: 100,
          pivotY: 50,
          rotation: math.pi / 4,
        ),
        bar(
          -barWidth / 2,
          -(25 + barWidth),
          barWidth / 2,
          -25,
          barWidth / 2,
          pivotX: 100,
          pivotY: 50,
          rotation: 3 * math.pi / 4,
        ),
        bar(
          -barWidth / 2,
          -(25 + barWidth),
          barWidth / 2,
          -25,
          barWidth / 2,
          pivotX: 100,
          pivotY: 50,
          rotation: 5 * math.pi / 4,
        ),
        bar(
          -barWidth / 2,
          -50,
          barWidth / 2,
          -25,
          barWidth / 2,
          pivotX: 100,
          pivotY: 50,
          rotation: 7 * math.pi / 4,
        ),
      ]);
    });

    test('a wave tapers at the edges and stays inside the box', () {
      final shapes = audioVisualizerShapes(
        style: AudioVisualizerStyle.wave,
        width: 40,
        height: 20,
        levels: const [0.5, 1],
      );

      expect(shapes.bars, isEmpty);
      expect(shapes.outline, [
        for (final value in const [
          0, 10, //
          1.6666666667, 9.1666666667, 5, 6.6666666667, 10, 5,
          15, 3.3333333333, 25, 0, 30, 0,
          35, 0.8333333333, 38.3333333333, 8.3333333333, 40, 10,
          38.3333333333, 11.6666666667, 35, 19.1666666667, 30, 20,
          25, 20, 15, 16.6666666667, 10, 15,
          5, 13.3333333333, 1.6666666667, 10.8333333333, 0, 10,
        ])
          closeTo(value, 1e-9),
      ]);
    });

    test('a silent wave keeps a thin line', () {
      final wave = audioVisualizerShapes(
        style: AudioVisualizerStyle.wave,
        width: 10,
        height: 100,
        levels: const [0],
      ).outline!;

      // The point of the band, on the top and on the bottom.
      expect(wave[6], 5);
      expect(wave[7], closeTo(48, 1e-9));
      expect(wave[19], closeTo(52, 1e-9));
    });

    test('blocks stack up from the bottom, a silent band as one block', () {
      final shapes = audioVisualizerShapes(
        style: AudioVisualizerStyle.blocks,
        width: 120,
        height: 60,
        levels: const [0, 0.5, 1],
      );

      expect(shapes.outline, isNull);
      expect(shapes.bars, hasLength(1 + 6 + 12));
      expect(shapes.bars[0], bar(6, 55.75, 34, 59.25, 0.7));
      expect(shapes.bars[1], bar(46, 55.75, 74, 59.25, 0.7));
      expect(shapes.bars[6], bar(46, 30.75, 74, 34.25, 0.7));
      expect(shapes.bars[18], bar(86, 0.75, 114, 4.25, 0.7));
    });

    test('a stack is as high as its level, to the nearest block', () {
      final shapes = audioVisualizerShapes(
        style: AudioVisualizerStyle.blocks,
        width: 80,
        height: 60,
        // 0.48, 0.6, 1.5, 2.4, 4.5, 7.5, 11.4 and 11.52 blocks.
        levels: const [0.04, 0.05, 0.125, 0.2, 0.375, 0.625, 0.95, 0.96],
      );

      expect(
        [
          for (var band = 0; band < 8; band++)
            shapes.bars.where((block) => block.left ~/ 10 == band).length,
        ],
        [1, 1, 2, 2, 5, 8, 11, 12],
      );
    });

    test('a block fills the share of its slot it is given', () {
      final shapes = audioVisualizerShapes(
        style: AudioVisualizerStyle.blocks,
        width: 120,
        height: 60,
        levels: const [0],
        barFill: 0.5,
      );

      expect(shapes.bars, [bar(30, 55.75, 90, 59.25, 0.7)]);
    });

    test('a blob bulges where a band is louder than the rest', () {
      final shapes = audioVisualizerShapes(
        style: AudioVisualizerStyle.blob,
        width: 200,
        height: 100,
        levels: const [1, 0],
      );

      expect(shapes.bars, isEmpty);
      expect(shapes.outline, [
        for (final value in const [
          100.0000000000, 7.6232616094, //
          110.0931669597,
          7.6232616094,
          116.8963460975,
          22.7630120489,
          124.4662213172,
          35.8744205365,
          132.0360965370,
          48.9858290240,
          141.7459154557,
          62.4474302036,
          136.6993319758,
          71.1883691953,
          131.6527484960,
          79.9293081870,
          115.1397504395,
          78.2511589271,
          100.0000000000,
          78.2511589271,
          84.8602495605,
          78.2511589271,
          68.3472515040,
          79.9293081870,
          63.3006680242,
          71.1883691953,
          58.2540845443,
          62.4474302036,
          67.9639034630,
          48.9858290240,
          75.5337786828,
          35.8744205365,
          83.1036539025,
          22.7630120489,
          89.9068330403,
          7.6232616094,
          100.0000000000,
          7.6232616094,
        ])
          closeTo(value, 1e-9),
      ]);
    });

    test('a blob puts bands of the lower half next to the upper half', () {
      // Every band at its own level, more of them than share a full bulge.
      final outline = audioVisualizerShapes(
        style: AudioVisualizerStyle.blob,
        width: 100,
        height: 100,
        levels: [for (var band = 0; band < 15; band++) band / 16],
      ).outline!;

      // How far each point lies from the middle: bands 0, 8, 1, 9, 2 and so on.
      expect(
        [
          for (var i = 0; i < 15 * 6; i += 6)
            math.sqrt(
              math.pow(outline[i] - 50, 2) + math.pow(outline[i + 1] - 50, 2),
            ),
        ],
        [
          for (final value in const [
            29.8128437969, 36.4149960564, 30.6381128293, 37.2402650888, //
            31.4633818618, 38.0655341213, 32.2886508942, 38.8908031537,
            33.1139199266, 39.7160721861, 33.9391889591, 40.5413412186,
            34.7644579915, 41.3666102510, 35.5897270239,
          ])
            closeTo(value, 1e-9),
        ],
      );
    });

    test('a loud blob stays in its box beside a silent band', () {
      // Band 6 is the point right of the top, and tilts the curve through the
      // top up out of the box.
      final outline = audioVisualizerShapes(
        style: AudioVisualizerStyle.blob,
        width: 100,
        height: 100,
        levels: [for (var band = 0; band < 12; band++) band == 6 ? 0 : 1],
      ).outline!;

      // The control point left of the top, held to the circle in the box.
      expect(outline[outline.length - 4], closeTo(42.9624439405, 1e-9));
      expect(outline[outline.length - 3], closeTo(0.4977494985, 1e-9));
    });

    test('a blob of one loudness is a round circle that fits the box', () {
      for (final (level, radius) in [(0.0, 25.0), (1.0, 50.0)]) {
        for (final bands in [1, 6, 12, 48]) {
          final outline = audioVisualizerShapes(
            style: AudioVisualizerStyle.blob,
            width: 100,
            height: 100,
            levels: List.filled(bands, level),
          ).outline!;
          final distances = [
            for (var i = 0; i < outline.length; i += 6)
              // Each point, and the middle of the curve that starts there.
              for (final (x, y) in [
                (outline[i], outline[i + 1]),
                if (i + 7 < outline.length)
                  (
                    (outline[i] +
                            3 * (outline[i + 2] + outline[i + 4]) +
                            outline[i + 6]) /
                        8,
                    (outline[i + 1] +
                            3 * (outline[i + 3] + outline[i + 5]) +
                            outline[i + 7]) /
                        8,
                  ),
              ])
                math.sqrt(math.pow(x - 50, 2) + math.pow(y - 50, 2)),
          ];

          final reason = '$bands bands at $level';
          final smallest = distances.reduce(math.min);
          final largest = distances.reduce(math.max);
          expect(largest - smallest, lessThan(0.05), reason: reason);
          expect(largest, lessThanOrEqualTo(radius), reason: reason);
          expect(smallest, greaterThan(radius * 0.93), reason: reason);
        }
      }
    });

    test('a blob never leaves its box', () {
      final random = math.Random(7);
      for (var round = 0; round < 200; round++) {
        final outline = audioVisualizerShapes(
          style: AudioVisualizerStyle.blob,
          width: 100,
          height: 60,
          levels: [
            for (var band = 0; band < 6 + round % 43; band++)
              // Mostly loud: a quiet band among them tilts the curve most.
              random.nextInt(8) > 0 ? 1 : random.nextDouble(),
          ],
        ).outline!;
        // A curve stays within its control points.
        for (var i = 0; i < outline.length; i += 2) {
          expect(outline[i], inInclusiveRange(20 - 1e-9, 80 + 1e-9));
          expect(outline[i + 1], inInclusiveRange(-1e-9, 60 + 1e-9));
        }
      }
    });

    test('a NaN level counts as silent', () {
      for (final style in AudioVisualizerStyle.values) {
        final silent = audioVisualizerShapes(
          style: style,
          width: 100,
          height: 50,
          levels: const [0, 1],
        );
        final broken = audioVisualizerShapes(
          style: style,
          width: 100,
          height: 50,
          levels: const [double.nan, 1],
        );
        expect(broken.bars, silent.bars, reason: style.name);
        expect(broken.outline, silent.outline, reason: style.name);
      }
    });

    test('draws nothing without bands or without a box', () {
      for (final style in AudioVisualizerStyle.values) {
        final empty = audioVisualizerShapes(
          style: style,
          width: 0,
          height: 10,
          levels: const [1],
        );
        expect(empty.bars, isEmpty);
        expect(empty.outline, isNull);
        expect(
          audioVisualizerShapes(
            style: style,
            width: 10,
            height: 10,
            levels: const [],
          ).bars,
          isEmpty,
        );
      }
    });
  });
}
