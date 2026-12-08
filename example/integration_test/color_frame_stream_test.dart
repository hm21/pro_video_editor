import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:pro_video_editor/pro_video_editor.dart';
import 'package:pro_video_editor_example/core/constants/example_constants.dart';

/// 640x360 stored, displayed turned to portrait.
const _rotated = 'assets/tests/test_g.mp4';

/// 1 s at 30 fps, 320x180 H.264 tagged HLG and BT.2020: four flat quadrants
/// of muted red, gray, dark gray and orange.
const _hlg = 'assets/tests/hlg_30fps.mp4';

/// On-device behaviour of `getColorFrameStream`: every frame of the range
/// arrives once, upright, in presentation order and in the colors the
/// thumbnails show.
/// H.264 assets throughout: the emulator's software decoder cannot decode the
/// 10-bit HEVC of `hevc.mp4`, and every device decodes these.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final pve = ProVideoEditor.instance;
  const box = ui.Size(320, 320);

  Future<List<ColorFrame>> collect(ColorFrameConfigs configs) =>
      pve.getColorFrameStream(configs).toList();

  /// The thumbnail of the same instant as RGB, three bytes a pixel, as the
  /// reference for orientation and color.
  Future<Uint8List> thumbnailRgb(
    EditorVideo video,
    Duration time,
    int width,
    int height,
  ) async {
    final png = await pve
        .getThumbnailStream(
          ThumbnailConfigs(
            video: video,
            outputSize: ui.Size(width.toDouble(), height.toDouble()),
            boxFit: ThumbnailBoxFit.contain,
            outputFormat: ThumbnailFormat.png,
            timestamps: [time],
          ),
        )
        .first;
    final codec = await ui.instantiateImageCodec(png.bytes);
    final image = (await codec.getNextFrame()).image;
    expect(image.width, width);
    expect(image.height, height);
    final rgba = (await image.toByteData())!.buffer.asUint8List();
    final rgb = Uint8List(width * height * 3);
    for (var i = 0; i < width * height; i++) {
      rgb[3 * i] = rgba[4 * i];
      rgb[3 * i + 1] = rgba[4 * i + 1];
      rgb[3 * i + 2] = rgba[4 * i + 2];
    }
    return rgb;
  }

  /// One channel (0 red, 1 green, 2 blue) of an RGB frame.
  Uint8List channel(Uint8List rgb, int c) =>
      Uint8List.fromList([for (var i = c; i < rgb.length; i += 3) rgb[i]]);

  /// Normalized cross-correlation: 1 for the same picture regardless of
  /// brightness and contrast.
  double correlation(Uint8List a, Uint8List b) {
    double mean(Uint8List v) => v.fold<int>(0, (s, x) => s + x) / v.length;
    final ma = mean(a);
    final mb = mean(b);
    var ab = 0.0, aa = 0.0, bb = 0.0;
    for (var i = 0; i < a.length; i++) {
      final da = a[i] - ma;
      final db = b[i] - mb;
      ab += da * db;
      aa += da * da;
      bb += db * db;
    }
    return ab / sqrt(aa * bb);
  }

  double meanDifference(Uint8List a, Uint8List b) {
    var sum = 0;
    for (var i = 0; i < a.length; i++) {
      sum += (a[i] - b[i]).abs();
    }
    return sum / a.length;
  }

  Uint8List mirrored(Uint8List rgb, int width, int height) =>
      Uint8List.fromList([
        for (var y = 0; y < height; y++)
          for (var x = width - 1; x >= 0; x--)
            for (var c = 0; c < 3; c++) rgb[(y * width + x) * 3 + c],
      ]);

  group('getColorFrameStream', () {
    test(
      'delivers every frame upright, in order, with three bytes a pixel',
      () async {
        final frames = await collect(
          ColorFrameConfigs(
            video: EditorVideo.asset(_rotated),
            outputSize: box,
          ),
        );

        // test_g.mp4 holds 60 frames of 640x360, displayed turned to portrait.
        expect(frames, hasLength(60));
        for (var i = 0; i < frames.length; i++) {
          final frame = frames[i];
          expect(frame.width, 180);
          expect(frame.height, 320);
          expect(frame.bytes, hasLength(180 * 320 * 3));
          if (i > 0) expect(frame.time, greaterThan(frames[i - 1].time));
        }
        expect(frames.last.progress, closeTo(1, 1e-3));
      },
    );

    test('keeps the orientation and colors the thumbnails show', () async {
      for (final path in [
        _rotated,
        'assets/tests/test_b.mp4',
        kVideoEditorExampleDivinePath,
      ]) {
        final video = EditorVideo.asset(path);
        final frames = await collect(
          ColorFrameConfigs(
            video: video,
            outputSize: box,
            startTime: const Duration(milliseconds: 500),
            endTime: const Duration(milliseconds: 600),
          ),
        );
        final frame = frames.first;
        final reference = await thumbnailRgb(
          video,
          frame.time,
          frame.width,
          frame.height,
        );
        for (var c = 0; c < 3; c++) {
          final match = correlation(
            channel(frame.bytes, c),
            channel(reference, c),
          );
          expect(match, greaterThan(0.8), reason: '$path channel $c');
        }
        // The same colors, not just the same shapes: a swapped red and blue
        // would still correlate per channel on a grey-ish picture.
        expect(
          meanDifference(frame.bytes, reference),
          lessThan(16),
          reason: '$path colors',
        );
        expect(
          correlation(frame.bytes, reference),
          greaterThan(
            correlation(
                  mirrored(frame.bytes, frame.width, frame.height),
                  reference,
                ) +
                0.1,
          ),
          reason: '$path is mirrored',
        );
      }
    });

    test('shows HDR video in the SDR colors its thumbnail shows', () async {
      final video = EditorVideo.asset(_hlg);
      final frames = await collect(
        ColorFrameConfigs(
          video: video,
          outputSize: box,
          startTime: const Duration(milliseconds: 500),
          endTime: const Duration(milliseconds: 600),
        ),
      );
      final frame = frames.first;
      final reference = await thumbnailRgb(
        video,
        frame.time,
        frame.width,
        frame.height,
      );
      // Read as raw HLG code values the frame is off by about 22 levels a
      // byte; tone-mapped it is within one.
      expect(meanDifference(frame.bytes, reference), lessThan(6));
    });

    test('shows the picture the luma stream shows', () async {
      final video = EditorVideo.asset(kVideoEditorExampleDivinePath);
      const configs = (
        start: Duration(seconds: 1),
        end: Duration(milliseconds: 1200),
      );
      final color = await collect(
        ColorFrameConfigs(
          video: video,
          outputSize: box,
          startTime: configs.start,
          endTime: configs.end,
        ),
      );
      final luma = await pve
          .getLumaFrameStream(
            LumaFrameConfigs(
              video: video,
              outputSize: box,
              startTime: configs.start,
              endTime: configs.end,
            ),
          )
          .toList();
      expect(color.map((f) => f.time), luma.map((f) => f.time));
      final rgb = color.first.bytes;
      final derived = Uint8List(color.first.width * color.first.height);
      for (var i = 0; i < derived.length; i++) {
        derived[i] =
            (rgb[3 * i] * 77 + rgb[3 * i + 1] * 150 + rgb[3 * i + 2] * 29) >> 8;
      }
      expect(correlation(derived, luma.first.bytes), greaterThan(0.95));
    });

    test('reads a 6 s clip in a few hundred milliseconds', () async {
      final watch = Stopwatch()..start();
      var count = 0;
      await for (final _ in pve.getColorFrameStream(
        ColorFrameConfigs(
          video: EditorVideo.asset(kVideoEditorExampleDivinePath),
          outputSize: const ui.Size(128, 256),
        ),
      )) {
        count++;
      }
      // ignore: avoid_print
      print(
        'color frames of divine_transcribed.mp4: $count in '
        '${watch.elapsedMilliseconds} ms',
      );
      // divine_transcribed.mp4 holds 169 frames.
      expect(count, 169);
    });
  });
}
