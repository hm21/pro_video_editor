import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pro_video_editor/pro_video_editor.dart';

void main() {
  group('VideoEffectPreview', () {
    late _Position position;

    setUp(() => position = _Position(Duration.zero));
    tearDown(() => position.dispose());

    Widget build(List<VideoEffect> effects) {
      return Directionality(
        textDirection: TextDirection.ltr,
        child: VideoEffectPreview(
          effects: effects,
          position: position,
          child: const _Player(),
        ),
      );
    }

    testWidgets('keeps the player mounted while effects come and go', (
      tester,
    ) async {
      _Player.mounts = 0;
      await tester.pumpWidget(build(const []));
      await tester.pumpWidget(build(const [VideoEffect.glitch()]));
      for (final ms in [40, 90, 500, 1200]) {
        position.value = Duration(milliseconds: ms);
        await tester.pump();
      }
      await tester.pumpWidget(build(const []));

      expect(find.byType(_Player), findsOneWidget);
      expect(_Player.mounts, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('keeps the player mounted while a masked effect comes and '
        'goes', (tester) async {
      const masked = VideoEffect.vhs(
        shapeMask: LayerShapeMask(shape: LayerShapeMaskShape.heart),
      );
      _Player.mounts = 0;
      // Each layer has one glow, so they count the layers.
      await tester.pumpWidget(build(const [VideoEffect.glitch()]));
      expect(find.byType(BackdropFilter), findsOneWidget);

      await tester.pumpWidget(build(const [VideoEffect.glitch(), masked]));
      position.value = const Duration(milliseconds: 500);
      await tester.pump();
      // The masked effect is drawn on a layer of its own.
      expect(find.byType(BackdropFilter), findsNWidgets(2));

      await tester.pumpWidget(build(const [VideoEffect.glitch()]));
      expect(find.byType(BackdropFilter), findsOneWidget);
      expect(find.byType(_Player), findsOneWidget);
      expect(_Player.mounts, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('fades an effect without an end out towards the video '
        'duration', (tester) async {
      const effect = VideoEffect.pixelate(fadeOut: Duration(seconds: 2));
      Widget preview(Duration? videoDuration) => Directionality(
        textDirection: TextDirection.ltr,
        child: VideoEffectPreview(
          effects: const [effect],
          position: position,
          videoDuration: videoDuration,
          child: const _Player(),
        ),
      );

      position.value = const Duration(seconds: 4);
      await tester.pumpWidget(preview(const Duration(seconds: 5)));
      await tester.pumpWidget(preview(null));
      await tester.pumpWidget(preview(const Duration(seconds: 4)));

      expect(
        effect.frameAt(
          position.value,
          videoDuration: const Duration(seconds: 5),
        ),
        const VideoEffect.pixelate().frameAt(Duration.zero).faded(0.5),
      );
      // At the end of the video the effect has faded out completely.
      expect(
        effect.frameAt(
          position.value,
          videoDuration: const Duration(seconds: 4),
        ),
        VideoEffectFrame.none,
      );
      expect(find.byType(_Player), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('follows a replaced position notifier', (tester) async {
      await tester.pumpWidget(build(const [VideoEffect.vhs()]));
      final replaced = _Position(const Duration(seconds: 3));
      addTearDown(replaced.dispose);
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: VideoEffectPreview(
            effects: const [VideoEffect.vhs()],
            position: replaced,
            child: const _Player(),
          ),
        ),
      );
      replaced.value = const Duration(seconds: 4);
      await tester.pump();
      position.value = const Duration(seconds: 1);
      await tester.pump();

      expect(position.isListenedTo, isFalse);
      expect(replaced.isListenedTo, isTrue);
      expect(tester.takeException(), isNull);
    });
  });
}

class _Player extends StatefulWidget {
  const _Player();

  static int mounts = 0;

  @override
  State<_Player> createState() => _PlayerState();
}

class _PlayerState extends State<_Player> {
  @override
  void initState() {
    super.initState();
    _Player.mounts++;
  }

  @override
  Widget build(BuildContext context) => const SizedBox(width: 90, height: 160);
}

class _Position extends ValueNotifier<Duration> {
  _Position(super.value);

  bool get isListenedTo => hasListeners;
}
