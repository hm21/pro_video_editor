import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:pro_video_editor/pro_video_editor.dart';

/// Segments of one track whose aspect ratios differ: each is scaled to fit
/// the frame, centered in it, with black around it.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final pve = ProVideoEditor.instance;
  final isAndroid = defaultTargetPlatform == TargetPlatform.android;

  /// The portrait frame of every render here, and the square that is as wide.
  const portrait = ui.Size(360, 640);
  const square = ui.Size(240, 240);

  const red = ui.Color(0xFFFF0000);
  const green = ui.Color(0xFF00FF00);
  const blue = ui.Color(0xFF0000FF);

  /// Keeps green as it is and turns black and red into blue.
  const blackToBlue = ColorFilter(
    matrix: [
      0, 0, 0, 0, 0, //
      0, 1, 0, 0, 0, //
      0, -1, 0, 0, 255, //
      0, 0, 0, 1, 0, //
    ],
  );

  /// A one second clip of [size], in one flat [color] over [frames] frames.
  Future<VideoSegment> clip(
    ui.Size size,
    ui.Color color, {
    int frames = 1,
    ClipTransition? transition,
    List<SegmentKeyframe> keyframes = const [],
    ChromaKey? chromaKey,
  }) async {
    final image = EditorLayerImage.memory(await _flatImage(size, color));
    final bytes = await pve.renderStopMotion(
      StopMotionRenderData(
        frames: [
          for (var i = 0; i < frames; i++)
            StopMotionFrame(
              image: image,
              duration: const Duration(seconds: 1) ~/ frames,
            ),
        ],
        resolution: size,
      ),
    );
    return VideoSegment(
      video: EditorVideo.memory(bytes),
      transition: transition,
      keyframes: keyframes,
      chromaKey: chromaKey,
    );
  }

  /// The colors down the center column and along the center row of [video]
  /// at [at], as runs of one color with the share of the frame they take.
  Future<({List<_Run> column, List<_Run> row})> runsOf(
    EditorVideo video, {
    required Duration at,
    ui.Size size = portrait,
  }) async {
    // The whole video rather than the moment itself: a still can be one frame
    // held for its whole second, so none has to start near [at].
    final frames = await pve
        .getColorFrameStream(ColorFrameConfigs(video: video, outputSize: size))
        .toList();
    final frame = frames.lastWhere((frame) => frame.time <= at);
    ui.Color pixel(int x, int y) {
      final i = (y * frame.width + x) * ColorFrame.bytesPerPixel;
      return ui.Color.fromARGB(
        255,
        frame.bytes[i],
        frame.bytes[i + 1],
        frame.bytes[i + 2],
      );
    }

    return (
      column: _runs([
        for (var y = 0; y < frame.height; y++) pixel(frame.width ~/ 2, y),
      ]),
      row: _runs([
        for (var x = 0; x < frame.width; x++) pixel(x, frame.height ~/ 2),
      ]),
    );
  }

  /// The square 360 pixels wide in the middle of the 640 high frame.
  void expectCenteredSquare(({List<_Run> column, List<_Run> row}) runs) {
    expect(
      [for (final run in runs.column) run.color],
      ['black', 'green', 'black'],
      reason: '${runs.column}',
    );
    expect(runs.column[0].share, closeTo(140 / 640, 0.02));
    expect(runs.column[1].share, closeTo(360 / 640, 0.02));
    expect(runs.column[2].share, closeTo(140 / 640, 0.02));
    expect([for (final run in runs.row) run.color], ['green']);
  }

  void expectFull(({List<_Run> column, List<_Run> row}) runs, String color) {
    expect([for (final run in runs.column) run.color], [color]);
    expect([for (final run in runs.row) run.color], [color]);
  }

  group('Segments of another aspect ratio', () {
    // With a bitrate, iOS and macOS write the video through another exporter.
    for (final bitrate in [null, 2000000]) {
      testWidgets('are centered on black after a segment that fills the frame '
          '(bitrate: $bitrate)', (_) async {
        final bytes = await pve.renderVideo(
          VideoRenderData(
            videoSegments: [
              await clip(portrait, red),
              await clip(square, green),
              await clip(portrait, red),
            ],
            bitrate: bitrate,
          ),
        );
        final video = EditorVideo.memory(bytes);

        expect((await pve.getMetadata(video)).resolution, portrait);
        expectFull(
          await runsOf(video, at: const Duration(milliseconds: 500)),
          'red',
        );
        expectCenteredSquare(
          await runsOf(video, at: const Duration(milliseconds: 1500)),
        );
        expectFull(
          await runsOf(video, at: const Duration(milliseconds: 2500)),
          'red',
        );
      }, skip: kIsWeb);
    }

    testWidgets('keep an image layer on their picture', (_) async {
      // Laid out in the frame's pixels from the picture's own top-left
      // corner, on every platform: a blue bar over the top third of it.
      final bytes = await pve.renderVideo(
        VideoRenderData(
          videoSegments: [await clip(portrait, red), await clip(square, green)],
          imageLayers: [
            ImageLayer(
              image: EditorLayerImage.memory(
                await _flatImage(const ui.Size(360, 120), blue),
              ),
              offset: ui.Offset.zero,
              size: const ui.Size(360, 120),
              startTime: Duration.zero,
            ),
          ],
        ),
      );
      final video = EditorVideo.memory(bytes);

      final first = await runsOf(video, at: const Duration(milliseconds: 500));
      expect([for (final run in first.column) run.color], ['blue', 'red']);
      expect(first.column[0].share, closeTo(120 / 640, 0.02));

      final second = await runsOf(
        video,
        at: const Duration(milliseconds: 1500),
      );
      expect(
        [for (final run in second.column) run.color],
        ['black', 'blue', 'green', 'black'],
        reason: '${second.column}',
      );
      expect(second.column[0].share, closeTo(140 / 640, 0.02));
      expect(second.column[1].share, closeTo(120 / 640, 0.02));
      expect(second.column[2].share, closeTo(240 / 640, 0.02));
    }, skip: kIsWeb);

    testWidgets('are centered with a blur over the video', (_) async {
      final bytes = await pve.renderVideo(
        VideoRenderData(
          videoSegments: [await clip(portrait, red), await clip(square, green)],
          blur: 4,
        ),
      );
      final runs = await runsOf(
        EditorVideo.memory(bytes),
        at: const Duration(milliseconds: 1500),
      );

      // The blur softens the edges of the square but not where they are.
      final names = [for (final run in runs.column) run.color];
      expect(names.first, 'black', reason: '${runs.column}');
      expect(names.last, 'black', reason: '${runs.column}');
      expect(names, contains('green'), reason: '${runs.column}');
      expect(names, isNot(contains('red')), reason: '${runs.column}');
      expect(runs.column.first.share, closeTo(140 / 640, 0.03));
      expect(runs.column.last.share, closeTo(140 / 640, 0.03));
    }, skip: kIsWeb);

    // Both draw past the edges of the picture they are given.
    testWidgets('keep the black around them under a color filter', (_) async {
      final bytes = await pve.renderVideo(
        VideoRenderData(
          videoSegments: [await clip(portrait, red), await clip(square, green)],
          colorFilters: const [blackToBlue],
        ),
      );
      final video = EditorVideo.memory(bytes);

      expectFull(
        await runsOf(video, at: const Duration(milliseconds: 500)),
        'blue',
      );
      expectCenteredSquare(
        await runsOf(video, at: const Duration(milliseconds: 1500)),
      );
    }, skip: kIsWeb);

    testWidgets('keep the black around them with a chroma key', (_) async {
      final bytes = await pve.renderVideo(
        VideoRenderData(
          videoSegments: [
            await clip(portrait, red),
            // Nothing of it is blue: a key only smears an edge it keeps.
            await clip(
              square,
              green,
              chromaKey: const ChromaKey(color: blue, backgroundColor: red),
            ),
          ],
        ),
      );

      expectCenteredSquare(
        await runsOf(
          EditorVideo.memory(bytes),
          at: const Duration(milliseconds: 1500),
        ),
      );
    }, skip: kIsWeb);

    testWidgets('are centered in a turned video', (_) async {
      final bytes = await pve.renderVideo(
        VideoRenderData(
          videoSegments: [await clip(portrait, red), await clip(square, green)],
          transform: const ExportTransform(rotateTurns: 1),
        ),
      );
      final video = EditorVideo.memory(bytes);
      final size = (await pve.getMetadata(video)).resolution;
      expect(size, portrait.flipped);

      final runs = await runsOf(
        video,
        at: const Duration(milliseconds: 1500),
        size: size,
      );
      expect([for (final run in runs.column) run.color], ['green']);
      expect(
        [for (final run in runs.row) run.color],
        ['black', 'green', 'black'],
        reason: '${runs.row}',
      );
      expect(runs.row.first.share, closeTo(140 / 640, 0.02));
      expect(runs.row.last.share, closeTo(140 / 640, 0.02));
    }, skip: kIsWeb);

    // Android measures a crop in each segment's own pixels.
    testWidgets('are cropped where they sit in the frame', (_) async {
      Future<({List<_Run> column, List<_Run> row})> cropped(int y) async {
        final bytes = await pve.renderVideo(
          VideoRenderData(
            videoSegments: [
              await clip(portrait, red),
              await clip(square, green),
            ],
            transform: ExportTransform(x: 0, y: y, width: 360, height: 320),
          ),
        );
        return runsOf(
          EditorVideo.memory(bytes),
          at: const Duration(milliseconds: 1500),
        );
      }

      // The middle of the frame, which the square covers.
      expectFull(await cropped(160), 'green');

      // Its top half, where the square starts 140 pixels down.
      final top = await cropped(0);
      expect([for (final run in top.column) run.color], ['black', 'green']);
      expect(top.column[0].share, closeTo(140 / 320, 0.03));
    }, skip: kIsWeb || isAndroid);
  });

  // Android cuts between clips of different sizes instead.
  group('A transition between segments of different sizes', () {
    // The transition cuts into the clips, so they need frames to cut between.
    const frames = 30;

    testWidgets('zooms by keyframes within the picture of one', (_) async {
      final bytes = await pve.renderVideo(
        VideoRenderData(
          videoSegments: [
            await clip(
              portrait,
              red,
              frames: frames,
              transition: const ClipTransition(
                type: ClipTransitionType.dissolve,
                duration: Duration(milliseconds: 400),
              ),
            ),
            await clip(
              square,
              green,
              frames: frames,
              keyframes: const [SegmentKeyframe(time: Duration.zero, scale: 2)],
            ),
          ],
        ),
      );
      final video = EditorVideo.memory(bytes);

      for (final ms in [985, 1300]) {
        expectCenteredSquare(
          await runsOf(video, at: Duration(milliseconds: ms)),
        );
      }
    }, skip: kIsWeb || isAndroid);

    for (final type in [
      ClipTransitionType.dissolve,
      ClipTransitionType.push,
      ClipTransitionType.zoomIn,
    ]) {
      /// [first] into [second], and what the render shows as the transition
      /// starts, 600 ms in, just before it ends, at a second, and after it.
      Future<
        ({
          ({List<_Run> column, List<_Run> row}) start,
          ({List<_Run> column, List<_Run> row}) end,
          ({List<_Run> column, List<_Run> row}) after,
        })
      >
      render((ui.Size, ui.Color) first, (ui.Size, ui.Color) second) async {
        final bytes = await pve.renderVideo(
          VideoRenderData(
            videoSegments: [
              await clip(
                first.$1,
                first.$2,
                frames: frames,
                transition: ClipTransition(
                  type: type,
                  duration: const Duration(milliseconds: 400),
                ),
              ),
              await clip(second.$1, second.$2, frames: frames),
            ],
          ),
        );
        final video = EditorVideo.memory(bytes);
        final metadata = await pve.getMetadata(video);
        expect(metadata.resolution, portrait);
        expect(metadata.duration.inMilliseconds, closeTo(1600, 50));
        return (
          start: await runsOf(video, at: const Duration(milliseconds: 610)),
          end: await runsOf(video, at: const Duration(milliseconds: 985)),
          after: await runsOf(video, at: const Duration(milliseconds: 1050)),
        );
      }

      testWidgets('ends on a centered one (${type.name})', (_) async {
        final shown = await render((portrait, red), (square, green));

        expectFull(shown.start, 'red');
        expectCenteredSquare(shown.end);
        expectCenteredSquare(shown.after);
      }, skip: kIsWeb || isAndroid);

      testWidgets('starts on a centered one (${type.name})', (_) async {
        final shown = await render((square, green), (portrait, red));

        expectCenteredSquare(shown.start);
        expectFull(shown.end, 'red');
        expectFull(shown.after, 'red');
      }, skip: kIsWeb || isAndroid);

      testWidgets(
        'scales a smaller one of the same shape (${type.name})',
        (_) async {
          final shown = await render(
            (portrait, red),
            (const ui.Size(180, 320), green),
          );

          expectFull(shown.start, 'red');
          expectFull(shown.end, 'green');
          expectFull(shown.after, 'green');
        },
        skip: kIsWeb || isAndroid,
      );
    }
  });
}

/// A stretch of pixels of one color, and the share of the line it takes.
typedef _Run = ({String color, double share});

/// The runs of one color in [pixels], without the one or two pixels an edge
/// is blurred over by the scaling and the video codec.
List<_Run> _runs(List<ui.Color> pixels) {
  final runs = <(String, int)>[];
  for (final color in pixels) {
    final name = _name(color);
    if (runs.isNotEmpty && runs.last.$1 == name) {
      runs.last = (name, runs.last.$2 + 1);
    } else {
      runs.add((name, 1));
    }
  }
  final merged = <(String, int)>[];
  for (final run in runs.where((run) => run.$2 > 3)) {
    if (merged.isNotEmpty && merged.last.$1 == run.$1) {
      merged.last = (run.$1, merged.last.$2 + run.$2);
    } else {
      merged.add(run);
    }
  }
  return [
    for (final (color, length) in merged)
      (color: color, share: length / pixels.length),
  ];
}

String _name(ui.Color color) {
  final channels = [color.r, color.g, color.b];
  final lit = [for (final c in channels) c > 0.5];
  if (channels.every((c) => c < 0.2)) return 'black';
  if (lit[0] && !lit[1] && !lit[2]) return 'red';
  if (!lit[0] && lit[1] && !lit[2]) return 'green';
  if (!lit[0] && !lit[1] && lit[2]) return 'blue';
  return 'mixed';
}

Future<Uint8List> _flatImage(ui.Size size, ui.Color color) async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(
    recorder,
  ).drawRect(ui.Offset.zero & size, ui.Paint()..color = color);
  final image = await recorder.endRecording().toImage(
    size.width.round(),
    size.height.round(),
  );
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}
