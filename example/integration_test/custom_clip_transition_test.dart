import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:pro_video_editor/pro_video_editor.dart';

/// End-to-end verification that a render draws a transition with the
/// implementation the app registered natively, with its params, direction and
/// curve, on the platform the test runs on.
///
/// `example.blinds` is the example app's own (Android
/// `ExampleClipTransitions.kt`, iOS `AppDelegate.swift`, macOS
/// `MainFlutterWindow.swift`): `count` slats that each widen in the
/// transition's direction. Sources are solid colors, so every pixel is known.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final pve = ProVideoEditor.instance;

  const canvas = Size(640, 360);
  const orange = Color(0xFFCC7722);
  const teal = Color(0xFF227788);
  const ms = Duration(milliseconds: 1);

  /// A picture of [color], with every other two columns in [stripes].
  Future<Uint8List> png(Color color, {Color? stripes}) async {
    final recorder = PictureRecorder();
    final picture = Canvas(recorder)
      ..drawRect(Offset.zero & canvas, Paint()..color = color);
    if (stripes != null) {
      for (var x = 2.0; x < canvas.width; x += 4) {
        picture.drawRect(
          Rect.fromLTWH(x, 0, 2, canvas.height),
          Paint()..color = stripes,
        );
      }
    }
    final image = await recorder.endRecording().toImage(
      canvas.width.toInt(),
      canvas.height.toInt(),
    );
    final data = await image.toByteData(format: ImageByteFormat.png);
    return data!.buffer.asUint8List();
  }

  /// A two-second clip of the [png] of [color] and [stripes].
  Future<EditorVideo> still(Color color, {Color? stripes}) async {
    final bytes = await pve.renderVideo(
      VideoRenderData(
        videoSegments: [
          VideoSegment(video: EditorVideo.asset('assets/tests/test_d.mp4')),
        ],
        imageLayers: [
          ImageLayer(
            image: EditorLayerImage.memory(await png(color, stripes: stripes)),
          ),
        ],
        transform: ExportTransform(
          width: canvas.width.toInt(),
          height: canvas.height.toInt(),
        ),
      ),
    );
    return EditorVideo.memory(bytes);
  }

  /// The RGB colors of the frame of [video] at [at], at [points] given as
  /// shares of its size.
  Future<List<List<int>>> colorsAt(
    Uint8List video,
    Duration at,
    List<Offset> points,
  ) async {
    final frames = await pve.getThumbnails(
      ThumbnailConfigs(
        video: EditorVideo.memory(video),
        outputFormat: ThumbnailFormat.png,
        timestamps: [at],
        outputSize: canvas,
        boxFit: ThumbnailBoxFit.cover,
      ),
    );
    expect(frames, isNotEmpty, reason: 'No frame extracted from the output');
    final codec = await instantiateImageCodec(frames.first);
    final image = (await codec.getNextFrame()).image;
    final data = (await image.toByteData())!;
    return [
      for (final point in points)
        [
          for (var c = 0; c < 3; c++)
            data.getUint8(
              ((point.dy * image.height).toInt() * image.width +
                          (point.dx * image.width).toInt()) *
                      4 +
                  c,
            ),
        ],
    ];
  }

  Matcher isOutgoing() =>
      predicate<List<int>>((c) => c[0] > c[2] + 60, 'the outgoing orange');
  Matcher isIncoming() =>
      predicate<List<int>>((c) => c[2] > c[0] + 40, 'the incoming teal');

  late EditorVideo outgoing;
  late EditorVideo incoming;

  /// Two seconds of [first], the [outgoing] clip unless given, and of the
  /// [incoming] one with [transition] between them.
  Future<Uint8List> render(ClipTransition transition, {EditorVideo? first}) =>
      pve.renderVideo(
        VideoRenderData(
          videoSegments: [
            VideoSegment(video: first ?? outgoing, transition: transition),
            VideoSegment(video: incoming),
          ],
        ),
      );

  setUpAll(() async {
    outgoing = await still(orange);
    incoming = await still(teal);
  });

  // The transition lasts a second, from 1 s to 2 s of a 3 s video.
  const second = Duration(seconds: 1);

  // The middle of both halves of two slats.
  const across = [
    Offset(0.125, 0.5),
    Offset(0.375, 0.5),
    Offset(0.625, 0.5),
    Offset(0.875, 0.5),
  ];

  group('a custom transition', () {
    testWidgets('is drawn with its params', (_) async {
      final out = await render(
        const ClipTransition.custom(
          id: 'example.blinds',
          params: {'count': 2},
          duration: second,
          direction: ClipTransitionDirection.right,
        ),
      );

      final meta = await pve.getMetadata(EditorVideo.memory(out));
      expect(meta.duration.inMilliseconds, closeTo(3000, 150));

      final colors = await colorsAt(out, ms * 1500, across);
      expect(colors[0], isIncoming());
      expect(colors[1], isOutgoing());
      expect(colors[2], isIncoming());
      expect(colors[3], isOutgoing());
    });

    testWidgets('sees both clips upright and its direction', (_) async {
      final out = await render(
        const ClipTransition.custom(
          id: 'example.blinds',
          params: {'count': 1},
          duration: second,
          direction: ClipTransitionDirection.down,
        ),
      );

      final colors = await colorsAt(out, ms * 1500, const [
        Offset(0.5, 0.25),
        Offset(0.5, 0.75),
      ]);
      expect(colors[0], isIncoming());
      expect(colors[1], isOutgoing());
    });

    testWidgets('gets its progress after the curve', (_) async {
      final out = await render(
        const ClipTransition.custom(
          id: 'example.blinds',
          params: {'count': 1},
          duration: second,
          curve: AnimationCurve.easeIn,
          direction: ClipTransitionDirection.right,
        ),
      );

      // Half way through, easing in has opened less than two fifths.
      final colors = await colorsAt(out, ms * 1500, const [
        Offset(0.1, 0.5),
        Offset(0.45, 0.5),
      ]);
      expect(colors[0], isIncoming());
      expect(colors[1], isOutgoing());
    });

    testWidgets('leaves the colors it does not touch alone', (_) async {
      final out = await render(
        const ClipTransition.custom(
          id: 'example.blinds',
          params: {'count': 1},
          duration: second,
          direction: ClipTransitionDirection.right,
        ),
      );

      const left = Offset(0.1, 0.5);
      const right = Offset(0.9, 0.5);
      final before = await colorsAt(out, ms * 500, const [left, right]);
      final during = await colorsAt(out, ms * 1500, const [left, right]);
      final after = await colorsAt(out, ms * 2500, const [left, right]);
      for (var c = 0; c < 3; c++) {
        expect(during[1][c], closeTo(before[1][c], 6), reason: 'outgoing $c');
        expect(during[0][c], closeTo(after[0][c], 6), reason: 'incoming $c');
      }
    });

    testWidgets('keeps the fine color detail it does not touch', (_) async {
      final out = await render(
        const ClipTransition.custom(
          id: 'example.blinds',
          params: {'count': 1},
          duration: second,
          direction: ClipTransitionDirection.right,
        ),
        first: await still(orange, stripes: teal),
      );

      // How much further red is above blue in an orange stripe than in the teal
      // one beside it, on the side that still shows the outgoing clip.
      Future<double> contrast(Duration at) async {
        final colors = await colorsAt(out, at, [
          for (var x = 480; x < 560; x += 2)
            Offset((x + 0.5) / canvas.width, 0.5),
        ]);
        var sum = 0;
        for (var i = 0; i < colors.length; i += 2) {
          sum += colors[i][0] - colors[i][2];
          sum -= colors[i + 1][0] - colors[i + 1][2];
        }
        return sum * 2 / colors.length;
      }

      final before = await contrast(ms * 500);
      expect(before, greaterThan(100), reason: 'the stripes blurred already');
      expect(await contrast(ms * 1500), closeTo(before, before * 0.15));
    });

    testWidgets('closes a loop from the last clip into the first', (_) async {
      final out = await pve.renderVideo(
        VideoRenderData(
          videoSegments: [
            VideoSegment(video: incoming),
            VideoSegment(
              video: outgoing,
              transition: const ClipTransition.custom(
                id: 'example.blinds',
                params: {'count': 1},
                duration: second,
                direction: ClipTransitionDirection.right,
              ),
            ),
          ],
        ),
      );

      // The first clip's head moved into the blend: 1 s + 1 s + 1 s.
      final colors = await colorsAt(out, ms * 2500, const [
        Offset(0.25, 0.5),
        Offset(0.75, 0.5),
      ]);
      expect(colors[0], isIncoming());
      expect(colors[1], isOutgoing());
    });
  });

  group('a custom transition on Android', skip: !Platform.isAndroid, () {
    testWidgets('may leave blending on', (_) async {
      Future<List<int>> halfway(ClipTransition transition) async {
        final out = await render(transition);
        return (await colorsAt(out, ms * 1500, const [
          Offset(0.5, 0.5),
        ])).single;
      }

      // Adding up both clips, each faded by the progress, is a dissolve.
      final additive = await halfway(
        const ClipTransition.custom(id: 'example.additive', duration: second),
      );
      final dissolve = await halfway(
        const ClipTransition(
          type: ClipTransitionType.dissolve,
          duration: second,
        ),
      );
      for (var c = 0; c < 3; c++) {
        expect(additive[c], closeTo(dissolve[c], 15), reason: 'channel $c');
      }
    });

    testWidgets('that fails with an Error leaves a hard cut', (_) async {
      final out = await render(
        const ClipTransition.custom(id: 'example.unfinished', duration: second),
      );

      final meta = await pve.getMetadata(EditorVideo.memory(out));
      expect(meta.duration.inMilliseconds, closeTo(4000, 150));
    });
  });

  testWidgets('an id nothing is registered under fails the render', (_) async {
    await expectLater(
      render(const ClipTransition.custom(id: 'example.missing')),
      throwsA(
        predicate<Object>(
          (error) => '$error'.contains('example.missing'),
          'names the id',
        ),
      ),
    );
  });
}
