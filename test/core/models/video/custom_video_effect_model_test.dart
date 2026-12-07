import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:pro_video_editor/pro_video_editor.dart';

void main() {
  group(CustomVideoEffect, () {
    const effect = CustomVideoEffect(
      id: 'divine.echo',
      params: {'intensity': 0.7, 'copies': 5},
      startTime: Duration(seconds: 1),
      endTime: Duration(seconds: 3),
    );

    group('toChannelMap', () {
      test('sends the id, the params and the range in microseconds', () {
        expect(effect.toChannelMap(), {
          'id': 'divine.echo',
          'params': {'intensity': 0.7, 'copies': 5},
          'startUs': 1000000,
          'endUs': 3000000,
        });
      });

      test('leaves an open range null', () {
        final map = const CustomVideoEffect(id: 'a').toChannelMap();
        expect(map['startUs'], isNull);
        expect(map['endUs'], isNull);
        expect(map['params'], isEmpty);
      });
    });

    group('shapeMask', () {
      const mask = LayerShapeMask(
        shape: LayerShapeMaskShape.ellipse,
        size: Size(0.3, 0.3),
        keyframes: [LayerShapeMaskKeyframe(time: Duration(seconds: 2))],
      );
      const masked = CustomVideoEffect(id: 'divine.echo', shapeMask: mask);

      test('is sent to the renderers and saved, or left out without one', () {
        expect(masked.toChannelMap()['shapeMask'], mask.toMap());
        expect(masked.toMap()['shapeMask'], mask.toMap());
        expect(effect.toChannelMap().containsKey('shapeMask'), isFalse);
        expect(effect.toMap().containsKey('shapeMask'), isFalse);
      });

      test('is read back and compared', () {
        expect(CustomVideoEffect.fromMap(masked.toMap()), masked);
        expect(
          masked.hashCode,
          const CustomVideoEffect(id: 'divine.echo', shapeMask: mask).hashCode,
        );
        expect(masked, isNot(const CustomVideoEffect(id: 'divine.echo')));
      });
    });

    group('fromMap', () {
      test('reads back what toMap writes', () {
        expect(CustomVideoEffect.fromMap(effect.toMap()), effect);
      });

      test('defaults to no params', () {
        expect(
          CustomVideoEffect.fromMap(const {'id': 'a'}),
          const CustomVideoEffect(id: 'a'),
        );
      });
    });

    group('equality', () {
      test('compares params by value', () {
        expect(
          const CustomVideoEffect(id: 'a', params: {'x': 1}),
          CustomVideoEffect(id: 'a', params: Map.of({'x': 1})),
        );
        expect(
          const CustomVideoEffect(id: 'a', params: {'x': 1}).hashCode,
          CustomVideoEffect(id: 'a', params: Map.of({'x': 1})).hashCode,
        );
        expect(
          const CustomVideoEffect(id: 'a', params: {'x': 1}),
          isNot(const CustomVideoEffect(id: 'a', params: {'x': 2})),
        );
      });

      test('compares nested params by value', () {
        CustomVideoEffect build(int last) => CustomVideoEffect(
          id: 'a',
          params: {
            'colors': [1, 2, last],
            'box': const {'x': 1},
          },
        );
        expect(build(3), build(3));
        expect(build(3).hashCode, build(3).hashCode);
        expect(build(3), isNot(build(4)));
      });
    });
  });
}
