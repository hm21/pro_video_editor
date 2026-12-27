import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/widgets.dart' show Size;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:pro_video_editor/pro_video_editor.dart';

/// 2 s at 30 fps, 320x240: every other frame is white.
const _flash = 'assets/tests/flash_30fps.mp4';

/// 1 s at 30 fps, 320x240, nearly black.
const _dark = 'assets/tests/dark_30fps.mp4';

/// 3 s at 60 fps, 1920x1080.
const _fast = 'assets/tests/test_c.mp4';

/// `VideoRenderData.maxFrameRate`: an upper limit that drops surplus frames,
/// over one clip as over several joined ones.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final pve = ProVideoEditor.instance;

  /// Renders [segments] capped at [maxFrameRate] and reads back its frames.
  Future<List<LumaFrame>> render(
    List<VideoSegment> segments, {
    int? maxFrameRate,
  }) async {
    final bytes = await pve.renderVideo(
      VideoRenderData(
        videoSegments: segments,
        maxFrameRate: maxFrameRate,
        enableAudio: false,
      ),
    );
    return pve
        .getLumaFrameStream(
          LumaFrameConfigs(
            video: EditorVideo.memory(bytes),
            outputSize: const Size(32, 32),
          ),
        )
        .toList();
  }

  /// The milliseconds from each frame to the next.
  List<double> gapsOf(List<LumaFrame> frames) => [
    for (var i = 1; i < frames.length; i++)
      (frames[i].time - frames[i - 1].time).inMicroseconds / 1000,
  ];

  group('Maximum frame rate', () {
    VideoSegment segment(String asset, {Duration? endTime}) =>
        VideoSegment(video: EditorVideo.asset(asset), endTime: endTime);

    testWidgets('keeps every frame of joined clips below the cap', (_) async {
      final frames = await render([
        segment(_flash),
        segment(_dark),
        segment(_flash),
      ], maxFrameRate: 60);

      expect(frames, hasLength(150));
      expect(gapsOf(frames), everyElement(closeTo(1000 / 30, 1.5)));
      // The pictures, clip by clip: 0 for black, 1 for white. The last four of
      // a clip are left out: the Android emulator's decoder now and then hands
      // over a neighbor of the right one there, whatever effect follows.
      final whites = [for (final frame in frames) _mean(frame) > 128 ? 1 : 0];
      final flashing = [for (var i = 0; i < 56; i++) i % 2];
      expect(whites.sublist(0, 56), flashing);
      expect(whites.sublist(60, 86), everyElement(0));
      expect(whites.sublist(90, 146), flashing);
    }, skip: kIsWeb);

    testWidgets('halves the frames of joined clips at twice the cap', (
      _,
    ) async {
      final frames = await render([
        segment(_fast, endTime: const Duration(seconds: 1)),
        segment(_fast, endTime: const Duration(seconds: 1)),
      ], maxFrameRate: 30);

      expect(frames, hasLength(60));
      expect(gapsOf(frames), everyElement(closeTo(1000 / 30, 1.5)));
    }, skip: kIsWeb);

    testWidgets('caps joined clips of other sizes and speeds', (_) async {
      final frames = await render([
        segment(_fast, endTime: const Duration(seconds: 1)),
        VideoSegment(
          video: EditorVideo.asset(_fast),
          endTime: const Duration(seconds: 1),
          playbackSpeed: 2,
        ),
        segment(_dark),
      ], maxFrameRate: 30);

      // A second of each clip, the one at twice its speed in half of one.
      expect(frames, hasLength(30 + 15 + 30));
      expect(gapsOf(frames), everyElement(closeTo(1000 / 30, 1.5)));
    }, skip: kIsWeb);

    testWidgets('keeps every frame of a single clip below the cap', (_) async {
      final frames = await render([segment(_flash)], maxFrameRate: 60);

      expect(frames, hasLength(60));
    }, skip: kIsWeb);

    testWidgets(
      'never adds a frame to clips slower than the cap',
      (_) async {
        final segments = [segment(_flash), segment(_flash)];
        final uncapped = await render(segments);
        final capped = await render(segments, maxFrameRate: 240);

        // iOS and macOS keep the time of a frame to a fraction of a
        // microsecond, Android to whole ones.
        expect(capped.length, uncapped.length);
        expect(
          [for (final frame in capped) frame.time],
          [for (final frame in uncapped) frame.time],
        );
      },
      skip:
          kIsWeb || !(Platform.isAndroid || Platform.isIOS || Platform.isMacOS),
    );
  });
}

double _mean(LumaFrame frame) =>
    frame.bytes.fold<int>(0, (sum, value) => sum + value) / frame.bytes.length;
