import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:ui' show Offset, Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:pro_video_editor/pro_video_editor.dart';

/// 2 s of flat dark gray whose frames sit as a camera's do on Android: 0 to
/// 12 ms after the steps of a 30 fps grid, with no frame in steps 10, 11 and
/// 30.
const _jittered = 'assets/tests/jittered_30fps.mp4';

/// `VideoRenderData.constantFrameRate`: every exported frame sits on the grid
/// of the frame rate, whatever the source's own frame times.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final pve = ProVideoEditor.instance;
  final source = EditorVideo.asset(_jittered);

  /// When step [index] of a 30 fps grid starts, cut down to the microsecond.
  Duration stepStart(int index) =>
      Duration(microseconds: index * Duration.microsecondsPerSecond ~/ 30);

  /// The step of a 30 fps grid [time] falls in.
  int stepAt(Duration time) =>
      ((time.inMicroseconds + 1) * 30 - 1) ~/ Duration.microsecondsPerSecond;

  /// Renders [source] at a constant 30 fps as [layout] lays it out, and reads
  /// back the frames.
  Future<List<LumaFrame>> render(
    _Layout layout, {
    List<ImageLayer> imageLayers = const [],
  }) async {
    final layered = layout == _Layout.composition;
    final bytes = await pve.renderVideo(
      VideoRenderData(
        outputFormat: VideoOutputFormat.mp4,
        videoSegments: switch (layout) {
          _Layout.oneClip => [VideoSegment(video: source)],
          // Cut right after the two frames the source lacks: the first
          // clip's last frame holds up to the cut.
          _Layout.twoClips => [
            VideoSegment(
              video: source,
              endTime: const Duration(milliseconds: 400),
            ),
            VideoSegment(video: source),
          ],
          _Layout.composition => null,
        },
        composition: layered
            ? VideoComposition(
                canvasSize: const Size(320, 180),
                layers: [
                  VideoLayer(clips: [VideoSegment(video: source)]),
                  VideoLayer(
                    clips: [VideoSegment(video: source)],
                    transform: const SegmentTransform(
                      offset: Offset.zero,
                      size: Size(80, 45),
                    ),
                  ),
                ],
              )
            : null,
        imageLayers: imageLayers,
        constantFrameRate: 30,
      ),
    );
    expect(bytes.lengthInBytes, greaterThan(1000));
    return pve
        .getLumaFrameStream(
          LumaFrameConfigs(
            video: EditorVideo.memory(bytes),
            outputSize: const Size(32, 18),
          ),
        )
        .toList();
  }

  for (final layout in _Layout.values) {
    group('Constant frame rate, ${layout.label}', () {
      testWidgets('puts one frame on every step of the grid', (_) async {
        final frames = await render(layout);

        // Whether the last step gets a frame depends on where the platform
        // ends the video: the source's last frame runs past 2 s.
        expect(
          frames.length,
          inInclusiveRange(layout.steps - 1, layout.steps + 1),
        );
        expect(
          [for (final frame in frames) stepAt(frame.time)],
          [for (var i = 0; i < frames.length; i++) i],
        );
      });

      testWidgets('shows a layer timed to one step on that step alone', (
        _,
      ) async {
        // A white layer on every other step: the frames light up in turn,
        // also over the steps the source has no frame of its own in.
        final white = EditorLayerImage.memory(await _whiteImage());
        final frames = await render(
          layout,
          imageLayers: [
            for (var i = 0; i <= layout.steps; i += 2)
              ImageLayer(
                image: white,
                startTime: stepStart(i),
                endTime: stepStart(i + 1),
              ),
          ],
        );

        expect(
          frames.length,
          inInclusiveRange(layout.steps - 1, layout.steps + 1),
        );
        expect(
          [for (final frame in frames) _mean(frame) > 128],
          [for (var i = 0; i < frames.length; i++) i.isEven],
        );
      });
    });
  }
}

/// How the source is laid out in a render.
enum _Layout {
  oneClip('one clip', 60),
  twoClips('two clips', 72),
  composition('a composition of two layers', 60);

  const _Layout(this.label, this.steps);

  final String label;

  /// The steps of the 30 fps grid the render covers in whole.
  final int steps;
}

double _mean(LumaFrame frame) =>
    frame.bytes.fold<int>(0, (sum, value) => sum + value) / frame.bytes.length;

/// A small opaque white PNG, stretched over the frame as a layer.
Future<Uint8List> _whiteImage() async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(
    const ui.Rect.fromLTWH(0, 0, 16, 9),
    ui.Paint()..color = const ui.Color(0xFFFFFFFF),
  );
  final image = await recorder.endRecording().toImage(16, 9);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}
