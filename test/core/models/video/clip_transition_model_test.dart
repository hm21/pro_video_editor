import 'package:flutter_test/flutter_test.dart';
import 'package:pro_video_editor/pro_video_editor.dart';

void main() {
  group('ClipTransition', () {
    const transition = ClipTransition(
      type: ClipTransitionType.dissolve,
      duration: Duration(milliseconds: 800),
      curve: AnimationCurve.easeInOut,
      direction: ClipTransitionDirection.right,
    );

    group('toMap', () {
      test('serializes all fields with enum names and microseconds', () {
        final map = transition.toMap();

        expect(map['type'], 'dissolve');
        expect(map['durationUs'], 800000);
        expect(map['curve'], 'easeInOut');
        expect(map['direction'], 'right');
      });
    });

    group('fromMap', () {
      test('deserializes all fields correctly', () {
        final restored = ClipTransition.fromMap(transition.toMap());
        expect(restored, transition);
      });

      test('defaults curve and direction when missing', () {
        final restored = ClipTransition.fromMap({
          'type': 'fadeToBlack',
          'durationUs': 500000,
        });

        expect(restored.type, ClipTransitionType.fadeToBlack);
        expect(restored.duration, const Duration(milliseconds: 500));
        expect(restored.curve, AnimationCurve.linear);
        expect(restored.direction, ClipTransitionDirection.left);
      });

      test('parses numeric strings safely', () {
        final restored = ClipTransition.fromMap({
          'type': 'wipe',
          'durationUs': '700000',
          'direction': 'up',
        });

        expect(restored.duration, const Duration(milliseconds: 700));
        expect(restored.direction, ClipTransitionDirection.up);
      });
    });

    test('copyWith creates copy with updated fields', () {
      final copy = transition.copyWith(type: ClipTransitionType.push);
      expect(copy.type, ClipTransitionType.push);
      expect(copy.duration, transition.duration);
      expect(copy.direction, transition.direction);
    });

    group('equality', () {
      test('equal instances are equal', () {
        expect(ClipTransition.fromMap(transition.toMap()), transition);
      });

      test('different instances are not equal', () {
        expect(transition.copyWith(duration: Duration.zero), isNot(transition));
      });
    });

    test('toString contains class name', () {
      expect(transition.toString(), contains('ClipTransition'));
    });

    group('custom', () {
      const custom = ClipTransition.custom(
        id: 'divine.ripple',
        params: {
          'rings': 3,
          'colors': [1, 2],
        },
        duration: Duration(milliseconds: 600),
        curve: AnimationCurve.easeOut,
        direction: ClipTransitionDirection.up,
      );

      test('sends the id and params beside the shared fields', () {
        expect(custom.toMap(), {
          'type': 'custom',
          'id': 'divine.ripple',
          'params': {
            'rings': 3,
            'colors': [1, 2],
          },
          'durationUs': 600000,
          'curve': 'easeOut',
          'direction': 'up',
        });
      });

      test('reads back what toMap writes', () {
        expect(ClipTransition.fromMap(custom.toMap()), custom);
        expect(
          ClipTransition.fromMap(const {
            'type': 'custom',
            'id': 'divine.ripple',
            'durationUs': 500000,
          }),
          const ClipTransition.custom(id: 'divine.ripple'),
        );
      });

      test('compares the id, and params by value', () {
        ClipTransition build(int rings) => ClipTransition.custom(
          id: 'divine.ripple',
          params: Map.of({
            'rings': rings,
            'colors': List.of([1, 2]),
          }),
          duration: custom.duration,
          curve: custom.curve,
          direction: custom.direction,
        );

        expect(build(3), custom);
        expect(build(3).hashCode, custom.hashCode);
        expect(build(4), isNot(custom));
        expect(custom.copyWith(id: 'divine.other'), isNot(custom));
      });

      test('blends the clips like any other overlap transition', () {
        expect(custom.type.isOverlap, isTrue);
        expect(custom.type.isDip, isFalse);
      });

      group('copyWith', () {
        test('keeps the id and params', () {
          final copy = custom.copyWith(duration: Duration.zero);
          expect(copy.id, custom.id);
          expect(copy.params, custom.params);
          expect(copy.duration, Duration.zero);
        });

        test('drops the id and params for a built-in type', () {
          final copy = custom.copyWith(type: ClipTransitionType.push);
          expect(copy.id, isNull);
          expect(copy.params, isEmpty);
          expect(copy.direction, custom.direction);
        });

        test('turns a built-in transition into a custom one with an id', () {
          final copy = transition.copyWith(id: 'divine.ripple');
          expect(copy.type, ClipTransitionType.custom);
          expect(copy.id, 'divine.ripple');
          expect(copy.duration, transition.duration);
        });

        test('refuses a custom type without an id', () {
          expect(
            () => transition.copyWith(type: ClipTransitionType.custom),
            throwsArgumentError,
          );
        });
      });

      test('needs its own constructor and an id', () {
        expect(
          () => ClipTransition(type: ClipTransitionType.custom),
          throwsAssertionError,
        );
        expect(() => ClipTransition.custom(id: ''), throwsAssertionError);
      });
    });

    group('VideoSegment integration', () {
      final video = EditorVideo.asset('assets/test.mp4');

      test('toMap includes the transition map', () {
        final segment = VideoSegment(video: video, transition: transition);
        final map = segment.toMap();

        expect(map['transition'], isA<Map<String, dynamic>>());
        expect((map['transition'] as Map)['type'], 'dissolve');
      });

      test('toMap/fromMap round-trips the transition', () {
        final segment = VideoSegment(video: video, transition: transition);
        final restored = VideoSegment.fromMap(segment.toMap());

        expect(restored.transition, transition);
        expect(restored, segment);
      });

      test('transition is null by default', () {
        final segment = VideoSegment(video: video);
        expect(segment.transition, isNull);
        expect(segment.toMap()['transition'], isNull);
      });
    });
  });

  group('ClipTransitionType', () {
    test('every built-in type round-trips through its map by name', () {
      for (final type in ClipTransitionType.values) {
        if (type == ClipTransitionType.custom) continue;
        final map = ClipTransition(type: type).toMap();
        expect(ClipTransition.fromMap(map).type, type);
        expect(map.keys, isNot(contains('id')), reason: type.name);
        expect(map.keys, isNot(contains('params')), reason: type.name);
      }
    });

    test('only the fades to a color are dips', () {
      expect(ClipTransitionType.values.where((type) => type.isDip), [
        ClipTransitionType.fadeToBlack,
        ClipTransitionType.fadeToWhite,
      ]);
      for (final type in ClipTransitionType.values) {
        expect(type.isOverlap, !type.isDip, reason: type.name);
      }
    });

    test('the moving transitions use the direction', () {
      expect(ClipTransitionType.values.where((type) => type.usesDirection), [
        ClipTransitionType.slide,
        ClipTransitionType.push,
        ClipTransitionType.wipe,
        ClipTransitionType.whipPan,
        ClipTransitionType.stretch,
        ClipTransitionType.diagonalWipe,
        ClipTransitionType.flip,
        ClipTransitionType.cube,
      ]);
    });

    test('the flash and the light leak flash', () {
      expect(ClipTransitionType.values.where((type) => type.flashes), [
        ClipTransitionType.flash,
        ClipTransitionType.lightLeak,
      ]);
    });
  });
}
