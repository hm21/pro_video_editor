import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pro_video_editor/pro_video_editor.dart';
import 'package:pro_video_editor_example/core/constants/example_constants.dart';

import 'utils/loudness.dart';

/// [VideoRenderData.maxLoudness] turns a render louder than it down to it and
/// leaves a quieter one as it is. The rendered audio is read back as PCM and
/// measured with a BS.1770 meter of the test's own.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final isSupported =
      !kIsWeb && (Platform.isAndroid || Platform.isIOS || Platform.isMacOS);
  const window = Duration(seconds: 6);

  late String audioPath;
  final tempFiles = <String>[];

  setUp(() async {
    final bytes = await rootBundle.load(kVideoEditorExampleAudio1Path);
    final dir = await getTemporaryDirectory();
    await dir.create(recursive: true);
    audioPath =
        '${dir.path}/loudness_${DateTime.now().microsecondsSinceEpoch}.mp3';
    await File(audioPath).writeAsBytes(bytes.buffer.asUint8List());
    tempFiles.add(audioPath);
  });

  tearDown(() async {
    for (final path in tempFiles) {
      try {
        await File(path).delete();
      } catch (_) {}
    }
    tempFiles.clear();
  });

  /// The demo clip under a stretch of the demo song boosted to three times
  /// its volume, which the export limits below -1 dBFS: a loud mix.
  VideoRenderData loudMix({double? maxLoudness}) => VideoRenderData(
    videoSegments: [
      VideoSegment(
        video: EditorVideo.asset(kVideoEditorExampleH264Path),
        endTime: window,
      ),
    ],
    audioTracks: [
      VideoAudioTrack(
        path: audioPath,
        volume: 3,
        audioStartTime: const Duration(seconds: 4),
        startTime: Duration.zero,
        endTime: window,
      ),
    ],
    maxLoudness: maxLoudness,
  );

  /// Renders [data] and returns the loudness of its audio, the length of the
  /// video and how long the render took.
  Future<({double lufs, Duration length, Duration took})> render(
    VideoRenderData data,
  ) async {
    final dir = await getTemporaryDirectory();
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final videoPath = '${dir.path}/loudness_$stamp.mp4';
    final wavPath = '${dir.path}/loudness_$stamp.wav';
    tempFiles.addAll([videoPath, wavPath]);

    final stopwatch = Stopwatch()..start();
    await ProVideoEditor.instance.renderVideoToFile(videoPath, data);
    final took = stopwatch.elapsed;

    await ProVideoEditor.instance.extractAudioToFile(
      wavPath,
      AudioExtractConfigs(
        video: EditorVideo.file(videoPath),
        format: AudioFormat.wav,
      ),
    );
    final metadata = await ProVideoEditor.instance.getMetadata(
      EditorVideo.file(videoPath),
    );
    return (
      lufs: integratedLoudness(await File(wavPath).readAsBytes()),
      length: metadata.duration,
      took: took,
    );
  }

  testWidgets('turns a mix louder than the ceiling down to it', (_) async {
    final plain = await render(loudMix());
    expect(plain.lufs, greaterThan(-16), reason: 'the mix is not loud');

    final ceiling = plain.lufs - 6;
    final capped = await render(loudMix(maxLoudness: ceiling));
    debugPrint(
      'Loudness: ${plain.lufs.toStringAsFixed(2)} LUFS in '
      '${plain.took.inMilliseconds} ms, turned down to '
      '${capped.lufs.toStringAsFixed(2)} LUFS in '
      '${capped.took.inMilliseconds} ms',
    );

    expect(capped.lufs, closeTo(ceiling, 0.5));
    expect(
      (capped.length - plain.length).inMilliseconds.abs(),
      lessThan(50),
      reason: 'turning the audio down changed the length of the video',
    );
  }, skip: !isSupported);

  testWidgets('leaves a mix under the ceiling as it is', (_) async {
    final plain = await render(loudMix());
    final capped = await render(loudMix(maxLoudness: plain.lufs + 2));
    debugPrint(
      'Loudness: ${plain.lufs.toStringAsFixed(2)} LUFS in '
      '${plain.took.inMilliseconds} ms, measured and kept in '
      '${capped.took.inMilliseconds} ms',
    );

    expect(capped.lufs, closeTo(plain.lufs, 0.2));
  }, skip: !isSupported);

  testWidgets('turns down a clip exported without changes', (_) async {
    // iOS and macOS copy an unchanged clip that is within its bitrate
    // without encoding it, so they have to notice it is too loud before
    // choosing to. The bitrate sits well above the clip's ~1.4 Mbps.
    VideoRenderData clip({double? maxLoudness}) => VideoRenderData(
      videoSegments: [
        VideoSegment(video: EditorVideo.asset(kVideoEditorExampleH264Path)),
      ],
      bitrate: 8000000,
      maxLoudness: maxLoudness,
    );

    final plain = await render(clip());
    expect(plain.lufs, greaterThan(-60), reason: 'the clip has no audio');

    final kept = await render(clip(maxLoudness: plain.lufs + 2));
    expect(kept.lufs, closeTo(plain.lufs, 0.2));

    final ceiling = plain.lufs - 6;
    final capped = await render(clip(maxLoudness: ceiling));
    debugPrint(
      'Loudness: clip at ${plain.lufs.toStringAsFixed(2)} LUFS in '
      '${plain.took.inMilliseconds} ms, kept in '
      '${kept.took.inMilliseconds} ms, turned down to '
      '${capped.lufs.toStringAsFixed(2)} LUFS in '
      '${capped.took.inMilliseconds} ms',
    );
    expect(capped.lufs, closeTo(ceiling, 0.5));
  }, skip: !isSupported);
}
