import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter/foundation.dart'
    show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart' show MethodCall, MethodChannel;
import 'package:flutter_test/flutter_test.dart';
import 'package:pro_video_editor/core/models/audio/audio_equalizer_model.dart';
import 'package:pro_video_editor/core/models/audio/audio_track_model.dart';
import 'package:pro_video_editor/core/models/image/editor_layer_image_model.dart';
import 'package:pro_video_editor/core/models/image/image_layer_frame_model.dart';
import 'package:pro_video_editor/core/models/image/image_layer_model.dart';
import 'package:pro_video_editor/core/models/image/keyframe_clock_point_model.dart';
import 'package:pro_video_editor/core/models/image/layer_blend_mode_model.dart';
import 'package:pro_video_editor/core/models/image/layer_shape_mask_model.dart';
import 'package:pro_video_editor/core/models/image/timeline_keyframe_model.dart';
import 'package:pro_video_editor/core/models/video/chroma_key_model.dart';
import 'package:pro_video_editor/core/models/video/custom_video_effect_model.dart';
import 'package:pro_video_editor/core/models/video/editor_video_model.dart';
import 'package:pro_video_editor/core/models/video/video_composition_model.dart';
import 'package:pro_video_editor/core/models/video/video_effect_frame_model.dart';
import 'package:pro_video_editor/core/models/video/video_effect_model.dart';
import 'package:pro_video_editor/core/models/video/video_effect_strength_curve_model.dart';
import 'package:pro_video_editor/core/models/video/video_layer_model.dart';
import 'package:pro_video_editor/core/models/video/video_quality_config.dart';
import 'package:pro_video_editor/core/models/video/video_quality_preset.dart';
import 'package:pro_video_editor/core/models/video/video_render_data_model.dart';
import 'package:pro_video_editor/core/models/video/video_segment_model.dart';
import 'package:pro_video_editor/core/models/video/video_speed_ramp_model.dart';
import 'package:pro_video_editor/core/utils/video_effect_frames.dart';

void main() {
  test('HDR to SDR tone-mapping is off by default and survives the render '
      'channel and saved edits', () async {
    final segments = [VideoSegment(video: EditorVideo.file('test.mp4'))];
    final kept = VideoRenderData(id: 'hdr', videoSegments: segments);
    expect(kept.toneMapHdrToSdr, isFalse);
    expect((await kept.toAsyncMap())['toneMapHdrToSdr'], isFalse);
    final saved = kept.toMap()..remove('toneMapHdrToSdr');
    expect(VideoRenderData.fromMap(saved).toneMapHdrToSdr, isFalse);

    final data = VideoRenderData(
      id: 'hdr',
      videoSegments: segments,
      toneMapHdrToSdr: true,
    );
    expect((await data.toAsyncMap())['toneMapHdrToSdr'], isTrue);
    final restored = VideoRenderData.fromMap(data.toMap());
    expect(restored.toneMapHdrToSdr, isTrue);
    expect(restored.copyWith().toneMapHdrToSdr, isTrue);
    expect(restored.copyWith(toneMapHdrToSdr: false), isNot(restored));
    expect(restored.toString(), contains('toneMapHdrToSdr: true'));
    expect(
      VideoRenderData.withQualityPreset(
        videoSegments: segments,
        qualityPreset: VideoQualityPreset.p720,
        toneMapHdrToSdr: true,
      ).toneMapHdrToSdr,
      isTrue,
    );
  });

  test(
    'source frame timing survives the render channel and saved edits',
    () async {
      final data = VideoRenderData(
        id: 'source-clock',
        videoSegments: [VideoSegment(video: EditorVideo.file('test.mp4'))],
        preserveSourceFrameTiming: true,
      );
      expect((await data.toAsyncMap())['preserveSourceFrameTiming'], isTrue);
      final restored = VideoRenderData.fromMap(data.toMap());
      expect(restored.preserveSourceFrameTiming, isTrue);
      expect(restored.copyWith().preserveSourceFrameTiming, isTrue);
      expect(
        restored.copyWith(preserveSourceFrameTiming: false),
        isNot(restored),
      );
      expect(
        VideoRenderData.withQualityPreset(
          videoSegments: data.videoSegments,
          qualityPreset: VideoQualityPreset.p720,
          preserveSourceFrameTiming: true,
        ).preserveSourceFrameTiming,
        isTrue,
      );
    },
  );

  group('VideoRenderData effect shape masks', () {
    const mask = LayerShapeMask(
      shape: LayerShapeMaskShape.diamond,
      center: Offset(0.4, 0.5),
      invert: true,
    );

    Future<List<Map<String, dynamic>>> sentEffects(
      List<VideoEffect> effects,
    ) async {
      final data = VideoRenderData(
        videoSegments: [VideoSegment(video: EditorVideo.file('test.mp4'))],
        effects: effects,
      );
      return ((await data.toAsyncMap())['effects'] as List)
          .cast<Map<String, dynamic>>();
    }

    test('sends each effect\'s mask, triggered or not', () async {
      final sent = await sentEffects(const [
        VideoEffect.vhs(shapeMask: mask),
        VideoEffect.zoomPulse(
          triggers: [Duration(milliseconds: 500)],
          shapeMask: mask,
        ),
      ]);
      expect(sent, hasLength(2));
      expect(sent[0]['shapeMask'], mask.toMap());
      expect(sent[1]['shapeMask'], mask.toMap());
    });

    test('sends an effect without a mask as before masks existed', () async {
      final sent = await sentEffects(const [
        VideoEffect.vhs(),
        VideoEffect.zoomPulse(triggers: [Duration(milliseconds: 500)]),
      ]);
      expect(sent, hasLength(2));
      expect(sent.any((effect) => effect.containsKey('shapeMask')), isFalse);
    });
  });

  group('VideoRenderData maxFrameRate', () {
    VideoRenderData buildData({int? maxFrameRate}) {
      return VideoRenderData(
        id: 'test',
        videoSegments: [VideoSegment(video: EditorVideo.file('test.mp4'))],
        maxFrameRate: maxFrameRate,
      );
    }

    test('defaults to null', () {
      expect(buildData().maxFrameRate, isNull);
    });

    test('asserts a positive value', () {
      expect(() => buildData(maxFrameRate: 0), throwsA(isA<AssertionError>()));
      expect(() => buildData(maxFrameRate: -5), throwsA(isA<AssertionError>()));
    });

    test('toMap serializes the value', () {
      expect(buildData(maxFrameRate: 30).toMap()['maxFrameRate'], 30);
      expect(buildData().toMap()['maxFrameRate'], isNull);
    });

    test('toMap / fromMap roundtrip preserves the value', () {
      final restored = VideoRenderData.fromMap(
        buildData(maxFrameRate: 24).toMap(),
      );
      expect(restored.maxFrameRate, 24);

      final restoredNull = VideoRenderData.fromMap(buildData().toMap());
      expect(restoredNull.maxFrameRate, isNull);
    });

    test('fromMap parses numeric strings safely', () {
      final map = buildData().toMap()..['maxFrameRate'] = '60';
      expect(VideoRenderData.fromMap(map).maxFrameRate, 60);
    });

    test('copyWith overrides and otherwise keeps the value', () {
      final overridden = buildData(maxFrameRate: 30).copyWith(maxFrameRate: 60);
      expect(overridden.maxFrameRate, 60);
      expect(buildData(maxFrameRate: 30).copyWith().maxFrameRate, 30);
    });

    test('withQualityPreset forwards the value', () {
      final data = VideoRenderData.withQualityPreset(
        videoSegments: [VideoSegment(video: EditorVideo.file('test.mp4'))],
        qualityPreset: VideoQualityPreset.p720,
        maxFrameRate: 30,
      );
      expect(data.maxFrameRate, 30);
    });
  });

  group('VideoRenderData constantFrameRate', () {
    VideoRenderData buildData({
      int? constantFrameRate,
      int? maxFrameRate,
      bool preserveSourceFrameTiming = false,
    }) {
      return VideoRenderData(
        id: 'test',
        videoSegments: [VideoSegment(video: EditorVideo.file('test.mp4'))],
        constantFrameRate: constantFrameRate,
        maxFrameRate: maxFrameRate,
        preserveSourceFrameTiming: preserveSourceFrameTiming,
      );
    }

    test('defaults to null', () {
      expect(buildData().constantFrameRate, isNull);
    });

    test('asserts a positive value', () {
      expect(
        () => buildData(constantFrameRate: 0),
        throwsA(isA<AssertionError>()),
      );
    });

    test('cannot be combined with maxFrameRate', () {
      expect(
        () => buildData(constantFrameRate: 30, maxFrameRate: 30),
        throwsA(isA<AssertionError>()),
      );
    });

    test('cannot be combined with preserveSourceFrameTiming', () {
      expect(
        () => buildData(constantFrameRate: 30, preserveSourceFrameTiming: true),
        throwsA(isA<AssertionError>()),
      );
    });

    test('toMap / fromMap roundtrip preserves the value', () {
      final data = buildData(constantFrameRate: 30);
      expect(data.toMap()['constantFrameRate'], 30);
      expect(VideoRenderData.fromMap(data.toMap()).constantFrameRate, 30);
      expect(
        VideoRenderData.fromMap(buildData().toMap()).constantFrameRate,
        isNull,
      );
    });

    test('copyWith overrides and otherwise keeps the value', () {
      final data = buildData(constantFrameRate: 30);
      expect(data.copyWith(constantFrameRate: 24).constantFrameRate, 24);
      expect(data.copyWith().constantFrameRate, 30);
    });

    test('withQualityPreset forwards the value', () {
      final data = VideoRenderData.withQualityPreset(
        videoSegments: [VideoSegment(video: EditorVideo.file('test.mp4'))],
        qualityPreset: VideoQualityPreset.p720,
        constantFrameRate: 30,
      );
      expect(data.constantFrameRate, 30);
    });

    test('equality takes the value into account', () {
      expect(
        buildData(constantFrameRate: 30),
        buildData(constantFrameRate: 30),
      );
      expect(
        buildData(constantFrameRate: 30),
        isNot(buildData(constantFrameRate: 24)),
      );
    });
  });

  group('VideoRenderData maxLoudness', () {
    VideoRenderData buildData({double? maxLoudness, bool enableAudio = true}) {
      return VideoRenderData(
        id: 'test',
        videoSegments: [VideoSegment(video: EditorVideo.file('test.mp4'))],
        maxLoudness: maxLoudness,
        enableAudio: enableAudio,
      );
    }

    test('defaults to null so exports keep their level', () async {
      expect(buildData().maxLoudness, isNull);
      expect((await buildData().toAsyncMap())['maxLoudness'], isNull);
    });

    test('asserts a level between -70 and 0 LUFS', () {
      for (final level in [-70.5, 0.5, double.nan]) {
        expect(
          () => buildData(maxLoudness: level),
          throwsA(isA<AssertionError>()),
          reason: '$level',
        );
      }
      expect(buildData(maxLoudness: -70).maxLoudness, -70);
      expect(buildData(maxLoudness: 0).maxLoudness, 0);
    });

    test('toAsyncMap sends the value over the platform channel', () async {
      expect(
        (await buildData(maxLoudness: -14).toAsyncMap())['maxLoudness'],
        -14,
      );
    });

    test('toMap / fromMap roundtrip preserves the value', () {
      final data = buildData(maxLoudness: -14.5);
      expect(data.toMap()['maxLoudness'], -14.5);
      expect(VideoRenderData.fromMap(data.toMap()).maxLoudness, -14.5);
      expect(VideoRenderData.fromMap(buildData().toMap()).maxLoudness, isNull);
    });

    test('fromMap reads a whole number of LUFS', () {
      final map = buildData().toMap()..['maxLoudness'] = -14;
      expect(VideoRenderData.fromMap(map).maxLoudness, -14.0);
    });

    test('copyWith overrides and otherwise keeps the value', () {
      final data = buildData(maxLoudness: -14);
      expect(data.copyWith(maxLoudness: -16).maxLoudness, -16);
      expect(data.copyWith().maxLoudness, -14);
    });

    test('withQualityPreset forwards the value', () {
      final data = VideoRenderData.withQualityPreset(
        videoSegments: [VideoSegment(video: EditorVideo.file('test.mp4'))],
        qualityPreset: VideoQualityPreset.p720,
        maxLoudness: -14,
      );
      expect(data.maxLoudness, -14);
    });

    test('equality takes the value into account', () {
      expect(buildData(maxLoudness: -14), buildData(maxLoudness: -14));
      expect(buildData(maxLoudness: -14), isNot(buildData(maxLoudness: -16)));
    });
  });

  group('VideoRenderData qualityConfig output resolution', () {
    VideoRenderData buildData(VideoQualityConfig qualityConfig) {
      return VideoRenderData(
        id: 'test',
        videoSegments: [VideoSegment(video: EditorVideo.file('test.mp4'))],
        qualityConfig: qualityConfig,
      );
    }

    test(
      'custom resolution maps to an exact output canvas (no scale)',
      () async {
        final map = await buildData(
          VideoQualityConfig.custom(
            bitrate: 8000000,
            resolution: const Size(1080, 1920),
          ),
        ).toAsyncMap();

        // Exact output canvas → letterboxed natively, not a uniform scale.
        expect(map['outputWidth'], 1080);
        expect(map['outputHeight'], 1920);
        expect(map['scaleX'], isNull);
        expect(map['scaleY'], isNull);
      },
    );

    test('falls back to the quality config bitrate when none is set', () async {
      final map = await buildData(
        VideoQualityConfig.custom(
          bitrate: 8000000,
          resolution: const Size(1080, 1920),
        ),
      ).toAsyncMap();

      expect(map['bitrate'], 8000000);
    });
  });

  group('VideoRenderData trimToCommonTrackEnd', () {
    VideoRenderData buildData({bool? trimToCommonTrackEnd}) {
      return VideoRenderData(
        id: 'test',
        videoSegments: [VideoSegment(video: EditorVideo.file('test.mp4'))],
        trimToCommonTrackEnd: trimToCommonTrackEnd ?? false,
      );
    }

    test('defaults to off so exports keep their full length', () {
      expect(buildData().trimToCommonTrackEnd, isFalse);
    });

    test('toMap serializes the value', () {
      expect(
        buildData(trimToCommonTrackEnd: true).toMap()['trimToCommonTrackEnd'],
        isTrue,
      );
      expect(buildData().toMap()['trimToCommonTrackEnd'], isFalse);
    });

    test('toAsyncMap sends the value over the platform channel', () async {
      // toMap() is the Dart-side JSON form; toAsyncMap() is what actually
      // reaches RenderConfig.fromArgs, so the native key is asserted here.
      expect(
        (await buildData(
          trimToCommonTrackEnd: true,
        ).toAsyncMap())['trimToCommonTrackEnd'],
        isTrue,
      );
      expect((await buildData().toAsyncMap())['trimToCommonTrackEnd'], isFalse);
    });

    test('toMap / fromMap roundtrip preserves the value', () {
      final restored = VideoRenderData.fromMap(
        buildData(trimToCommonTrackEnd: true).toMap(),
      );
      expect(restored.trimToCommonTrackEnd, isTrue);
    });

    test('fromMap defaults to off for payloads without the key', () {
      final map = buildData(trimToCommonTrackEnd: true).toMap()
        ..remove('trimToCommonTrackEnd');

      expect(VideoRenderData.fromMap(map).trimToCommonTrackEnd, isFalse);
    });

    test('copyWith overrides the value', () {
      expect(
        buildData().copyWith(trimToCommonTrackEnd: true).trimToCommonTrackEnd,
        isTrue,
      );
      expect(
        buildData(trimToCommonTrackEnd: true).copyWith().trimToCommonTrackEnd,
        isTrue,
      );
    });
  });

  group('VideoRenderData audioTracks', () {
    test('sends each audio speed to the native renderer', () async {
      final data = VideoRenderData(
        videoSegments: [VideoSegment(video: EditorVideo.file('/video.mp4'))],
        audioTracks: const [
          VideoAudioTrack(path: '/audio.wav', playbackSpeed: 0.5),
          VideoAudioTrack(path: '/normal.wav'),
        ],
      );
      final tracks = (await data.toAsyncMap())['audioTracks'] as List;
      expect(tracks[0]['playbackSpeed'], 0.5);
      expect(tracks[1]['playbackSpeed'], 1.0);
    });

    test('sends a speed ramp as the steps the renderer plays', () async {
      const ramp = VideoSpeedRamp([
        VideoSpeedRampPoint(position: 0, speed: 2),
        VideoSpeedRampPoint(position: 0.5, speed: 2),
        VideoSpeedRampPoint(position: 0.5001, speed: 0.5),
        VideoSpeedRampPoint(position: 1, speed: 0.5),
      ]);
      final data = VideoRenderData(
        videoSegments: [VideoSegment(video: EditorVideo.file('/video.mp4'))],
        audioTracks: const [
          VideoAudioTrack(path: '/audio.wav', speedRamp: ramp),
          VideoAudioTrack(path: '/normal.wav'),
        ],
      );
      final tracks = (await data.toAsyncMap())['audioTracks'] as List;
      expect(tracks[0]['speedRamp'], ramp.toChannelSteps());
      expect(tracks[0]['playbackSpeed'], 1.0);
      expect(tracks[1]['speedRamp'], isNull);
    });

    test(
      'toAsyncMap sends each track\'s fade over the platform channel',
      () async {
        final data = VideoRenderData(
          id: 'test',
          videoSegments: [VideoSegment(video: EditorVideo.file('test.mp4'))],
          audioTracks: const [
            VideoAudioTrack(
              path: '/audio/faded.m4a',
              fadeInDuration: Duration(milliseconds: 250),
              fadeOutDuration: Duration(seconds: 2),
            ),
            VideoAudioTrack(path: '/audio/plain.m4a'),
          ],
        );

        final tracks = (await data.toAsyncMap())['audioTracks'] as List;

        expect(tracks[0]['fadeInUs'], 250000);
        expect(tracks[0]['fadeOutUs'], 2000000);
        expect(tracks[1]['fadeInUs'], 0);
        expect(tracks[1]['fadeOutUs'], 0);
      },
    );

    test(
      'toAsyncMap sends each track\'s equalizer over the platform channel',
      () async {
        const equalizer = AudioEqualizer(
          bands: [
            AudioEqualizerBand(
              type: AudioEqualizerBandType.lowShelf,
              frequency: 200,
              gain: 6,
            ),
          ],
        );
        final data = VideoRenderData(
          id: 'test',
          videoSegments: [VideoSegment(video: EditorVideo.file('test.mp4'))],
          audioTracks: const [
            VideoAudioTrack(path: '/audio/eq.m4a', equalizer: equalizer),
            VideoAudioTrack(path: '/audio/plain.m4a'),
          ],
        );

        final tracks = (await data.toAsyncMap())['audioTracks'] as List;

        expect(tracks[0]['equalizer'], equalizer.toMap());
        expect(tracks[1]['equalizer'], isNull);
      },
    );

    group('from the photo library', () {
      const url = 'ph:///ED7AC36B-A150-4C38-BB8C-B6D696F4F2ED/L0/001';
      const resolvedPath = '/var/mobile/Media/DCIM/100APPLE/IMG_0042.MOV';
      late List<MethodCall> calls;

      VideoRenderData buildData() => VideoRenderData(
        videoSegments: [VideoSegment(video: EditorVideo.file('/video.mp4'))],
        audioTracks: const [
          VideoAudioTrack(path: url),
          VideoAudioTrack(path: '/audio/plain.m4a'),
        ],
      );

      setUp(() {
        TestWidgetsFlutterBinding.ensureInitialized();
        calls = [];
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(const MethodChannel('pro_video_editor'), (
              call,
            ) async {
              calls.add(call);
              return resolvedPath;
            });
      });

      tearDown(() {
        debugDefaultTargetPlatformOverride = null;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(
              const MethodChannel('pro_video_editor'),
              null,
            );
      });

      for (final platform in [TargetPlatform.iOS, TargetPlatform.macOS]) {
        test(
          'sends the file a track resolves to on ${platform.name}',
          () async {
            debugDefaultTargetPlatformOverride = platform;

            final tracks =
                (await buildData().toAsyncMap())['audioTracks'] as List;

            expect(tracks[0]['path'], resolvedPath);
            expect(tracks[1]['path'], '/audio/plain.m4a');
            expect(calls.single.method, 'resolvePhotoLibraryVideo');
            expect(calls.single.arguments, {'inputPath': url});
          },
        );
      }

      test('throws a clear error on other platforms', () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;

        await expectLater(buildData().toAsyncMap(), throwsUnsupportedError);
        expect(calls, isEmpty);
      });
    });
  });

  group('VideoRenderData chromaKey', () {
    const key = ChromaKey(backgroundColor: Color(0xFFFF0000));

    VideoRenderData buildData({ChromaKey? chromaKey}) {
      return VideoRenderData(
        id: 'test',
        videoSegments: [VideoSegment(video: EditorVideo.file('test.mp4'))],
        chromaKey: chromaKey,
      );
    }

    test('defaults to null', () {
      expect(buildData().chromaKey, isNull);
    });

    test('rejects a transparent key on the single-track path', () {
      // videoSegments has nothing underneath and the codec carries no alpha,
      // so a background-less key would silently flatten to black.
      expect(
        () => buildData(chromaKey: const ChromaKey()),
        throwsA(isA<AssertionError>()),
      );
    });

    test('rejects a transparent key set on a single segment', () {
      // Keys resolve segment → global, so a transparent per-segment key is
      // flattened to black exactly like a transparent global one. The guard
      // used to look only at the global key and let this through silently.
      expect(
        () => VideoRenderData(
          id: 'test',
          videoSegments: [
            VideoSegment(video: EditorVideo.file('a.mp4')),
            VideoSegment(
              video: EditorVideo.file('b.mp4'),
              chromaKey: const ChromaKey(),
            ),
          ],
        ),
        throwsA(isA<AssertionError>()),
      );
    });

    test('allows a backed key on a segment', () {
      expect(
        VideoRenderData(
          id: 'test',
          videoSegments: [
            VideoSegment(
              video: EditorVideo.file('a.mp4'),
              chromaKey: const ChromaKey(backgroundColor: Color(0xFF000000)),
            ),
          ],
        ).videoSegments!.first.chromaKey,
        isNotNull,
      );
    });

    test('allows a transparent segment key inside a composition', () {
      expect(
        VideoRenderData(
          id: 'test',
          composition: VideoComposition(
            layers: [
              VideoLayer(
                clips: [
                  VideoSegment(
                    video: EditorVideo.file('test.mp4'),
                    chromaKey: const ChromaKey(),
                  ),
                ],
              ),
            ],
          ),
        ).composition,
        isNotNull,
      );
    });

    test('allows a transparent key inside a composition', () {
      expect(
        VideoRenderData(
          id: 'test',
          composition: VideoComposition(
            layers: [
              VideoLayer(
                clips: [VideoSegment(video: EditorVideo.file('test.mp4'))],
              ),
            ],
          ),
          chromaKey: const ChromaKey(),
        ).chromaKey,
        const ChromaKey(),
      );
    });

    test('toAsyncMap sends the key over the platform channel', () async {
      // toMap() is the Dart-side JSON form; toAsyncMap() is what actually
      // reaches the native RenderConfig, so the wire keys are asserted here.
      final map = (await buildData(chromaKey: key).toAsyncMap())['chromaKey'];

      expect(map, isA<Map<String, dynamic>>());
      expect((map as Map)['keyColor'], 0xFF00B140);
      expect(map['bgColor'], 0xFFFF0000);
    });

    test('toAsyncMap omits the key when unset', () async {
      expect((await buildData().toAsyncMap())['chromaKey'], isNull);
    });

    test('toMap / fromMap roundtrip preserves the key', () {
      final restored = VideoRenderData.fromMap(
        buildData(chromaKey: key).toMap(),
      );

      expect(restored.chromaKey, key);
      expect(VideoRenderData.fromMap(buildData().toMap()).chromaKey, isNull);
    });

    test('copyWith overrides and otherwise keeps the key', () {
      const other = ChromaKey(backgroundColor: Color(0xFF0000FF));

      expect(
        buildData(chromaKey: key).copyWith(chromaKey: other).chromaKey,
        other,
      );
      expect(buildData(chromaKey: key).copyWith().chromaKey, key);
    });

    test('withQualityPreset forwards the key', () {
      final data = VideoRenderData.withQualityPreset(
        videoSegments: [VideoSegment(video: EditorVideo.file('test.mp4'))],
        qualityPreset: VideoQualityPreset.p720,
        chromaKey: key,
      );

      expect(data.chromaKey, key);
    });
  });

  group('VideoRenderData imageLayers', () {
    late Directory tempDir;

    setUp(() {
      tempDir = Directory.systemTemp.createTempSync('image_layer_test');
    });

    tearDown(() {
      if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
    });

    Future<List<Map<String, dynamic>>> layerMaps(
      List<ImageLayer> layers,
    ) async {
      final map = await VideoRenderData(
        id: 'test',
        videoSegments: [VideoSegment(video: EditorVideo.file('test.mp4'))],
        imageLayers: layers,
      ).toAsyncMap();
      return (map['imageLayers'] as List).cast<Map<String, dynamic>>();
    }

    test('sends each layer\'s blend mode over the platform channel', () async {
      final image = EditorLayerImage.memory(Uint8List.fromList([1, 2, 3]));

      final maps = await layerMaps([
        ImageLayer(image: image),
        ImageLayer(image: image, blendMode: LayerBlendMode.softLight),
      ]);

      expect(maps.map((m) => m['blendMode']), ['normal', 'softLight']);
    });

    test('sends a file-backed layer as a path, not bytes', () async {
      final file = File('${tempDir.path}/overlay.png')
        ..writeAsBytesSync([1, 2, 3, 4]);

      final maps = await layerMaps([
        ImageLayer(image: EditorLayerImage.file(file.path)),
      ]);

      expect(maps.single['imagePath'], file.path);
      expect(maps.single.containsKey('imageData'), isFalse);
    });

    test('still sends an in-memory layer as bytes', () async {
      final bytes = Uint8List.fromList([7, 7, 7]);

      final maps = await layerMaps([
        ImageLayer(image: EditorLayerImage.memory(bytes)),
      ]);

      expect(maps.single['imageData'], bytes);
      expect(maps.single.containsKey('imagePath'), isFalse);
    });

    test('sends a frame sequence with each frame\'s duration', () async {
      final file = File('${tempDir.path}/frame.png')
        ..writeAsBytesSync([1, 2, 3, 4]);
      final bytes = Uint8List.fromList([7, 7, 7]);

      final maps = await layerMaps([
        ImageLayer.sequence(
          frames: [
            ImageLayerFrame(
              image: EditorLayerImage.memory(bytes),
              duration: const Duration(milliseconds: 40),
            ),
            ImageLayerFrame(
              image: EditorLayerImage.file(file.path),
              duration: const Duration(milliseconds: 60),
            ),
          ],
        ),
        ImageLayer(image: EditorLayerImage.memory(bytes)),
      ]);

      final frames = (maps[0]['frames'] as List).cast<Map<String, dynamic>>();
      expect(frames.map((f) => f['durationUs']), [40000, 60000]);
      expect(frames[0]['imageData'], bytes);
      // A file-backed frame travels as a path, like a layer image does.
      expect(frames[1]['imagePath'], file.path);
      expect(frames[1].containsKey('imageData'), isFalse);
      expect(maps[1]['frames'], isEmpty);
    });

    test('sends animationOffset in microseconds', () async {
      final maps = await layerMaps([
        ImageLayer(
          image: EditorLayerImage.memory(Uint8List.fromList([1])),
          animationOffset: const Duration(milliseconds: 400),
        ),
        ImageLayer(image: EditorLayerImage.memory(Uint8List.fromList([1]))),
      ]);

      expect(maps[0]['animationOffsetUs'], 400000);
      expect(maps[1]['animationOffsetUs'], 0);
    });

    test('sends the animation range in microseconds', () async {
      final maps = await layerMaps([
        ImageLayer(
          image: EditorLayerImage.memory(Uint8List.fromList([1])),
          startTime: const Duration(milliseconds: 500),
          endTime: const Duration(milliseconds: 700),
          animationStartTime: Duration.zero,
          animationEndTime: const Duration(seconds: 2),
        ),
        ImageLayer(image: EditorLayerImage.memory(Uint8List.fromList([1]))),
      ]);

      expect(maps[0]['animationStartUs'], 0);
      expect(maps[0]['animationEndUs'], 2000000);
      expect(maps[1]['animationStartUs'], isNull);
      expect(maps[1]['animationEndUs'], isNull);
    });

    test('sends the keyframes sorted by time', () async {
      final maps = await layerMaps([
        ImageLayer(
          image: EditorLayerImage.memory(Uint8List.fromList([1])),
          offset: Offset.zero,
          keyframes: const [
            TimelineKeyframe(
              time: Duration(seconds: 2),
              offset: Offset(10, 20),
              scale: 2,
            ),
            TimelineKeyframe(time: Duration.zero, offset: Offset(30, 40)),
          ],
        ),
        ImageLayer(image: EditorLayerImage.memory(Uint8List.fromList([1]))),
      ]);

      final keyframes = (maps[0]['keyframes'] as List)
          .cast<Map<String, dynamic>>();
      expect(keyframes.map((k) => k['timeUs']), [0, 2000000]);
      expect(keyframes.last['x'], 10);
      expect(keyframes.last['scale'], 2);
      expect(maps[1]['keyframes'], isEmpty);
    });

    test('sends the keyframe clock', () async {
      final maps = await layerMaps([
        ImageLayer(
          image: EditorLayerImage.memory(Uint8List.fromList([1])),
          offset: Offset.zero,
          keyframes: const [
            TimelineKeyframe(time: Duration.zero, offset: Offset.zero),
          ],
          keyframeClock: const [
            KeyframeClockPoint(
              output: Duration(seconds: 1),
              keyframe: Duration(seconds: 2),
            ),
          ],
        ),
        ImageLayer(image: EditorLayerImage.memory(Uint8List.fromList([1]))),
      ]);

      expect(maps[0]['keyframeClock'], [
        {'outputUs': 1000000, 'keyframeUs': 2000000},
      ]);
      expect(maps[1]['keyframeClock'], isEmpty);
    });

    test('throws naming the path when a layer image is gone', () async {
      final missing = '${tempDir.path}/gone.png';

      await expectLater(
        layerMaps([ImageLayer(image: EditorLayerImage.file(missing))]),
        throwsA(
          isA<FileSystemException>().having((e) => e.path, 'path', missing),
        ),
      );
    });
  });

  group('VideoRenderData customEffects', () {
    test('defaults to none', () async {
      final data = VideoRenderData(
        id: 'test',
        videoSegments: [VideoSegment(video: EditorVideo.file('test.mp4'))],
      );
      expect(data.customEffects, isEmpty);
      expect((await data.toAsyncMap())['customEffects'], isEmpty);
    });

    test('toAsyncMap sends each custom effect in order', () async {
      final data = VideoRenderData(
        id: 'test',
        videoSegments: [VideoSegment(video: EditorVideo.file('test.mp4'))],
        customEffects: const [
          CustomVideoEffect(id: 'a', params: {'x': 1}),
          CustomVideoEffect(id: 'b', startTime: Duration(milliseconds: 500)),
        ],
      );
      final maps = (await data.toAsyncMap())['customEffects'] as List;
      expect(maps, [
        {
          'id': 'a',
          'params': {'x': 1},
          'startUs': null,
          'endUs': null,
        },
        {
          'id': 'b',
          'params': <String, Object?>{},
          'startUs': 500000,
          'endUs': null,
        },
      ]);
    });

    test('survives toMap and fromMap', () {
      final data = VideoRenderData(
        id: 'test',
        videoSegments: [VideoSegment(video: EditorVideo.file('test.mp4'))],
        customEffects: const [
          CustomVideoEffect(id: 'a', params: {'x': 1}),
        ],
      );
      expect(
        VideoRenderData.fromMap(data.toMap()).customEffects,
        data.customEffects,
      );
    });
  });

  group('VideoRenderData effects', () {
    VideoRenderData buildData(List<VideoEffect> effects) {
      return VideoRenderData(
        id: 'test',
        videoSegments: [VideoSegment(video: EditorVideo.file('test.mp4'))],
        effects: effects,
      );
    }

    test('defaults to none', () async {
      final data = VideoRenderData(
        id: 'test',
        videoSegments: [VideoSegment(video: EditorVideo.file('test.mp4'))],
      );
      expect(data.effects, isEmpty);
      expect((await data.toAsyncMap())['effects'], isEmpty);
    });

    test('toAsyncMap sends each effect as a table of frames', () async {
      final map = await buildData(const [
        VideoEffect.glitch(
          intensity: 0.8,
          startTime: Duration(seconds: 1),
          endTime: Duration(seconds: 2),
        ),
        VideoEffect.pixelate(),
      ]).toAsyncMap();
      final effects = map['effects'] as List<Map<String, dynamic>>;
      expect(effects, hasLength(2));

      final glitch = effects.first;
      expect(glitch['startUs'], 1000000);
      expect(glitch['endUs'], 2000000);
      expect(glitch['frameRate'], 24);
      expect(glitch['stride'], VideoEffectFrame.stride);
      final frames = glitch['frames'] as Float64List;
      // 20 seconds at 24 frames per second.
      expect(frames, hasLength(480 * VideoEffectFrame.stride));
      // The table holds exactly what the preview shows at the same time.
      const effect = VideoEffect.glitch(intensity: 0.8);
      const bucket = 5;
      expect(
        VideoEffectFrame.fromList(frames, bucket * VideoEffectFrame.stride),
        effect.frameAt(const Duration(microseconds: bucket * 41667)),
      );

      // A still effect needs one frame, a one-second pulse 24.
      expect(
        (await buildData(const [
          VideoEffect.pixelPulse(),
        ]).toAsyncMap())['effects'][0]['frames'],
        hasLength(24 * VideoEffectFrame.stride),
      );
      expect(
        effects.last['frames'] as Float64List,
        hasLength(VideoEffectFrame.stride),
      );
    });

    test('toAsyncMap sends an effect with its params, cycling as long as they '
        'make it', () async {
      const wave = VideoEffect.wave(
        params: {VideoEffectParams.speed: 2, VideoEffectParams.wavelength: 2},
      );
      const glitch = VideoEffect.glitch(
        params: {VideoEffectParams.distance: 2},
        triggers: [Duration(milliseconds: 500)],
      );
      final map = await buildData(const [wave, glitch]).toAsyncMap();
      final sent = map['effects'] as List<Map<String, dynamic>>;

      // A wave twice as fast rolls up once a second.
      final waveFrames = sent.first['frames'] as Float64List;
      expect(waveFrames, hasLength(24 * VideoEffectFrame.stride));
      for (final bucket in [0, 7, 23]) {
        expect(
          VideoEffectFrame.fromList(
            waveFrames,
            bucket * VideoEffectFrame.stride,
          ),
          wave.frameAt(Duration(microseconds: bucket * 41667)),
          reason: 'bucket $bucket',
        );
      }
      final hit = VideoEffectFrame.fromList(
        sent.last['frames'] as Float64List,
        60 * VideoEffectFrame.stride,
      );
      expect(hit, glitch.frameAt(const Duration(milliseconds: 500)));
      expect(
        hit.rgbShift,
        closeTo(
          2 *
              const VideoEffect.glitch(
                triggers: [Duration(milliseconds: 500)],
              ).frameAt(const Duration(milliseconds: 500)).rgbShift,
          1e-12,
        ),
      );
    });

    test('toAsyncMap sends a triggered effect at the trigger rate, until its '
        'last hit has played', () async {
      const effect = VideoEffect.zoomPulse(
        startTime: Duration(seconds: 1),
        triggers: [Duration(milliseconds: 1250), Duration(seconds: 2)],
      );
      final map = await buildData(const [effect]).toAsyncMap();
      final sent = (map['effects'] as List<Map<String, dynamic>>).single;

      expect(sent['startUs'], 1000000);
      expect(sent['frameRate'], videoEffectTriggerFrameRate);
      // The last trigger is 120 steps in, and one zoom punch is half a second.
      expect(sent['endUs'], 2500000);
      final frames = sent['frames'] as Float64List;
      expect(frames, hasLength(180 * VideoEffectFrame.stride));
      // The table holds exactly what the preview shows at the same time.
      for (final step in [0, 30, 35, 119, 120, 179]) {
        expect(
          VideoEffectFrame.fromList(frames, step * VideoEffectFrame.stride),
          effect.frameAt(
            // The first microsecond of the step.
            Duration(microseconds: 1000000 + (step * 1000000 + 119) ~/ 120),
          ),
          reason: 'step $step',
        );
      }
    });

    test('toAsyncMap ends a triggered effect at its own end when that comes '
        'first, and leaves it out when no trigger fires', () async {
      final map = await buildData(const [
        VideoEffect.zoomPulse(
          endTime: Duration(milliseconds: 1300),
          triggers: [Duration(seconds: 1)],
        ),
        VideoEffect.strobe(
          startTime: Duration(seconds: 1),
          triggers: [Duration(milliseconds: 500)],
        ),
      ]).toAsyncMap();
      final sent = map['effects'] as List<Map<String, dynamic>>;

      expect(sent, hasLength(1));
      expect(sent.single['endUs'], 1300000);
    });

    test('toAsyncMap rounds a triggered effect\'s end up to the microsecond '
        'after its last step', () async {
      // One step in, plus a strobe flash of 15 steps: the table ends 16/120 s
      // = 133333.3 µs in, and the microsecond 133333 still falls in its last
      // step.
      final map = await buildData(const [
        VideoEffect.strobe(triggers: [Duration(microseconds: 8333)]),
      ]).toAsyncMap();
      final sent = (map['effects'] as List<Map<String, dynamic>>).single;

      expect(sent['endUs'], 133334);
      expect(
        (sent['frames'] as Float64List).length,
        16 * VideoEffectFrame.stride,
      );
    });

    test('toAsyncMap sends an effect\'s fades and its own end, and nothing '
        'for an effect without fades', () async {
      final map = await buildData(const [
        VideoEffect.vhs(
          startTime: Duration(seconds: 1),
          endTime: Duration(seconds: 4),
          fadeIn: Duration(milliseconds: 500),
          fadeOut: Duration(seconds: 1),
        ),
        VideoEffect.zoomPulse(
          fadeOut: Duration(seconds: 2),
          triggers: [Duration(seconds: 1)],
        ),
        VideoEffect.pixelate(),
      ]).toAsyncMap();
      final sent = map['effects'] as List<Map<String, dynamic>>;

      expect(sent[0]['fadeInUs'], 500000);
      expect(sent[0]['fadeOutUs'], 1000000);
      expect(sent[0]['fadeEndUs'], 4000000);
      // The table, at full strength, stays as it is without fades.
      expect(
        sent[0]['frames'],
        (await buildData(const [
          VideoEffect.vhs(
            startTime: Duration(seconds: 1),
            endTime: Duration(seconds: 4),
          ),
        ]).toAsyncMap())['effects'][0]['frames'],
      );

      // A triggered effect's table ends after its hit, while its window runs
      // on to the end of the video.
      expect(sent[1]['endUs'], 1500000);
      expect(sent[1]['fadeInUs'], 0);
      expect(sent[1]['fadeOutUs'], 2000000);
      expect(sent[1].containsKey('fadeEndUs'), isTrue);
      expect(sent[1]['fadeEndUs'], isNull);

      expect(
        sent[2].keys,
        unorderedEquals(['startUs', 'endUs', 'frameRate', 'stride', 'frames']),
      );
    });

    test('toAsyncMap sends a strength curve as one list, and nothing for an '
        'effect without one or with one at full strength', () async {
      final map = await buildData([
        VideoEffect.glow(
          strengthCurve: VideoEffectStrengthCurve(const [
            VideoEffectStrengthPoint(time: Duration.zero, strength: 0.2),
            VideoEffectStrengthPoint(time: Duration(seconds: 1), strength: 1),
          ]),
        ),
        VideoEffect.zoomPulse(
          triggers: const [Duration(seconds: 1)],
          strengthCurve: VideoEffectStrengthCurve(const [
            VideoEffectStrengthPoint(time: Duration.zero, strength: 0.5),
          ]),
        ),
        VideoEffect.vhs(
          strengthCurve: VideoEffectStrengthCurve(const [
            VideoEffectStrengthPoint(time: Duration.zero, strength: 1),
          ]),
        ),
        const VideoEffect.pixelate(),
      ]).toAsyncMap();
      final sent = map['effects'] as List<Map<String, dynamic>>;

      expect(sent[0]['strengthCurve'], [0, 0.2, 1000000, 1]);
      expect(sent[1]['strengthCurve'], [0, 0.5]);
      expect(sent[2].containsKey('strengthCurve'), isFalse);
      expect(sent[3].containsKey('strengthCurve'), isFalse);
    });

    test('toAsyncMap leaves out effects at zero intensity', () async {
      final map = await buildData(const [
        VideoEffect.vhs(intensity: 0),
      ]).toAsyncMap();
      expect(map['effects'], isEmpty);
    });

    test('toMap and fromMap round-trip the effects', () {
      final data = buildData(const [
        VideoEffect.vhs(intensity: 0.3, startTime: Duration(seconds: 1)),
      ]);
      expect(VideoRenderData.fromMap(data.toMap()).effects, data.effects);
    });

    test('fromMap reads a map written before effects existed', () {
      final legacy = buildData(const []).toMap()..remove('effects');
      expect(VideoRenderData.fromMap(legacy).effects, isEmpty);
    });

    test('copyWith replaces the effects', () {
      final data = buildData(const [VideoEffect.vhs()]);
      expect(
        data.copyWith(effects: const [VideoEffect.pixelate()]).effects,
        const [VideoEffect.pixelate()],
      );
      expect(data.copyWith().effects, data.effects);
    });
  });
}
