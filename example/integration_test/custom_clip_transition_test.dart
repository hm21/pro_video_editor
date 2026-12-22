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

  Future<Uint8List> solidPng(Color color) async {
    final recorder = PictureRecorder();
    Canvas(recorder).drawRect(Offset.zero & canvas, Paint()..color = color);
    final image = await recorder.endRecording().toImage(
      canvas.width.toInt(),
      canvas.height.toInt(),
    );
    final data = await image.toByteData(format: ImageByteFormat.png);
    return data!.buffer.asUint8List();
  }

  /// A two-second clip of a single color.
  Future<EditorVideo> solidVideo(Color color) async {
    final bytes = await pve.renderVideo(
      VideoRenderData(
        videoSegments: [
          VideoSegment(video: EditorVideo.asset('assets/tests/test_d.mp4')),
        ],
        imageLayers: [
          ImageLayer(image: EditorLayerImage.memory(await solidPng(color))),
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

  /// Two seconds of each clip with [transition] between them.
  Future<Uint8List> render(ClipTransition transition) => pve.renderVideo(
    VideoRenderData(
      videoSegments: [
        VideoSegment(video: outgoing, transition: transition),
        VideoSegment(video: incoming),
      ],
    ),
  );

  setUpAll(() async {
    outgoing = await solidVideo(orange);
    incoming = await solidVideo(teal);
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
