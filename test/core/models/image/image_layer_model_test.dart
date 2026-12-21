import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:pro_video_editor/core/models/image/editor_layer_image_model.dart';
import 'package:pro_video_editor/core/models/image/image_layer_frame_model.dart';
import 'package:pro_video_editor/core/models/image/image_layer_model.dart';
import 'package:pro_video_editor/core/models/image/keyframe_clock_point_model.dart';
import 'package:pro_video_editor/core/models/image/layer_audio_visualizer_model.dart';
import 'package:pro_video_editor/core/models/image/layer_blend_mode_model.dart';
import 'package:pro_video_editor/core/models/image/layer_censor_model.dart';
import 'package:pro_video_editor/core/models/image/layer_glass_model.dart';
import 'package:pro_video_editor/core/models/image/timeline_keyframe_model.dart';
import 'package:pro_video_editor/core/models/video/editor_video_model.dart';
import 'package:pro_video_editor/core/models/video/video_render_data_model.dart';
import 'package:pro_video_editor/core/models/video/video_segment_model.dart';

void main() {
  group('ImageLayer', () {
    final image = EditorLayerImage.memory(Uint8List.fromList([1, 2, 3]));

    group('keyframes', () {
      const keyframes = [
        TimelineKeyframe(time: Duration(seconds: 2), offset: Offset(10, 20)),
        TimelineKeyframe(
          time: Duration.zero,
          offset: Offset(30, 40),
          scale: 2,
          opacity: 0.5,
        ),
      ];

      test('round-trip through toMap and fromMap', () {
        final layer = ImageLayer(
          image: image,
          offset: const Offset(1, 2),
          keyframes: keyframes,
        );

        expect(ImageLayer.fromMap(layer.toMap()).keyframes, keyframes);
      });

      test('take part in equality and copyWith', () {
        final layer = ImageLayer(image: image, offset: Offset.zero);
        final moved = layer.copyWith(keyframes: keyframes);

        expect(moved, isNot(layer));
        expect(moved.keyframes, keyframes);
      });

      test('keep their clock through toMap and fromMap', () {
        const clock = [
          KeyframeClockPoint(
            output: Duration(seconds: 1),
            keyframe: Duration(seconds: 1),
          ),
          KeyframeClockPoint(
            output: Duration(milliseconds: 1500),
            keyframe: Duration(seconds: 2),
          ),
        ];
        final layer = ImageLayer(
          image: image,
          offset: Offset.zero,
          keyframes: keyframes,
          keyframeClock: clock,
        );

        expect(ImageLayer.fromMap(layer.toMap()).keyframeClock, clock);
        expect(layer, isNot(layer.copyWith(keyframeClock: const [])));
      });

      test('need a positioned layer', () {
        expect(
          () => ImageLayer(image: image, keyframes: keyframes),
          throwsAssertionError,
        );
      });
    });

    group('toMap', () {
      test('serializes all fields correctly', () {
        final layer = ImageLayer(
          image: image,
          startTime: const Duration(seconds: 5),
          endTime: const Duration(seconds: 10),
          offset: const Offset(100, 200),
          size: const Size(300, 150),
          rotation: 1.5,
          loop: false,
        );
        final map = layer.toMap();

        expect(map['image'], isA<Map<String, dynamic>>());
        expect(map['startTime'], 5000000);
        expect(map['endTime'], 10000000);
        expect(map['offset'], {'dx': 100.0, 'dy': 200.0});
        expect(map['size'], {'width': 300.0, 'height': 150.0});
        expect(map['rotation'], 1.5);
        expect(map['loop'], false);
      });

      test('serializes animationOffset in microseconds', () {
        final layer = ImageLayer(
          image: image,
          animationOffset: const Duration(milliseconds: 400),
        );

        expect(layer.toMap()['animationOffset'], 400000);
      });

      test('serializes null fields as null', () {
        final layer = ImageLayer(image: image);
        final map = layer.toMap();

        expect(map['startTime'], isNull);
        expect(map['endTime'], isNull);
        expect(map['offset'], isNull);
        expect(map['size'], isNull);
        expect(map['rotation'], 0.0);
        expect(map['loop'], true);
        expect(map['animationOffset'], 0);
      });
    });

    group('fromMap', () {
      test('deserializes all fields correctly', () {
        final layer = ImageLayer(
          image: image,
          startTime: const Duration(seconds: 5),
          endTime: const Duration(seconds: 10),
          offset: const Offset(100, 200),
          size: const Size(300, 150),
          rotation: 1.5,
          loop: false,
        );
        final map = layer.toMap();
        final restored = ImageLayer.fromMap(map);

        expect(restored.startTime, const Duration(seconds: 5));
        expect(restored.endTime, const Duration(seconds: 10));
        expect(restored.offset, const Offset(100, 200));
        expect(restored.size, const Size(300, 150));
        expect(restored.rotation, 1.5);
        expect(restored.loop, false);
      });

      test('handles null optional fields', () {
        final layer = ImageLayer(image: image);
        final map = layer.toMap();
        final restored = ImageLayer.fromMap(map);

        expect(restored.startTime, isNull);
        expect(restored.endTime, isNull);
        expect(restored.offset, isNull);
        expect(restored.size, isNull);
        expect(restored.rotation, 0.0);
        expect(restored.loop, true);
      });

      test('restores animationOffset', () {
        final layer = ImageLayer(
          image: image,
          animationOffset: const Duration(milliseconds: 1250),
        );
        final restored = ImageLayer.fromMap(layer.toMap());

        expect(restored.animationOffset, const Duration(milliseconds: 1250));
      });

      test('restores the animation range', () {
        final layer = ImageLayer(
          image: image,
          startTime: const Duration(seconds: 2),
          endTime: const Duration(seconds: 3),
          animationStartTime: const Duration(seconds: 1),
          animationEndTime: const Duration(seconds: 5),
        );
        final restored = ImageLayer.fromMap(layer.toMap());

        expect(restored.animationStartTime, const Duration(seconds: 1));
        expect(restored.animationEndTime, const Duration(seconds: 5));
      });

      test('leaves the animation range unset when absent from map', () {
        final restored = ImageLayer.fromMap({'image': image.toMap()});

        expect(restored.animationStartTime, isNull);
        expect(restored.animationEndTime, isNull);
      });

      test('defaults animationOffset to zero when absent from map', () {
        final restored = ImageLayer.fromMap({'image': image.toMap()});

        expect(restored.animationOffset, Duration.zero);
      });

      test('defaults loop to true when absent from map', () {
        final restored = ImageLayer.fromMap({'image': image.toMap()});

        expect(restored.loop, true);
      });

      test('defaults rotation to 0 when absent from map', () {
        final map = {'image': image.toMap()};
        final restored = ImageLayer.fromMap(map);

        expect(restored.rotation, 0.0);
      });

      test('parses numeric string for rotation safely', () {
        final map = {'image': image.toMap(), 'rotation': '0.75'};
        final restored = ImageLayer.fromMap(map);

        expect(restored.rotation, 0.75);
      });

      test('parses numeric strings safely for offset', () {
        final map = {
          'image': image.toMap(),
          'startTime': '3000000',
          'endTime': null,
          'offset': {'dx': '50.5', 'dy': '75.0'},
          'size': {'width': '200.0', 'height': '100.0'},
        };
        final restored = ImageLayer.fromMap(map);

        expect(restored.startTime, const Duration(seconds: 3));
        expect(restored.offset, const Offset(50.5, 75.0));
        expect(restored.size, const Size(200.0, 100.0));
      });
    });

    group('glass', () {
      const glass = LayerGlass(refraction: -12, bevel: 4);

      test('is null by default', () {
        final layer = ImageLayer(image: image);

        expect(layer.glass, isNull);
        expect(ImageLayer.fromMap(layer.toMap()).glass, isNull);
      });

      test('survives toMap / fromMap and copyWith', () {
        final layer = ImageLayer(image: image, glass: glass);

        expect(ImageLayer.fromMap(layer.toMap()).glass, glass);
        expect(layer.copyWith(loop: false).glass, glass);
        expect(ImageLayer(image: image).copyWith(glass: glass), layer);
        expect(layer, isNot(ImageLayer(image: image)));
      });

      test('plays a sequence of maps', () {
        final layer = ImageLayer.sequence(
          frames: [
            ImageLayerFrame(image: image, duration: const Duration(seconds: 1)),
          ],
          glass: glass,
        );

        expect(layer.glass, glass);
        expect(layer.frames, hasLength(1));
      });

      test('is not combined with a censor or a blend mode', () {
        expect(
          () => ImageLayer(
            image: image,
            glass: glass,
            censor: const LayerCensor.blur(),
          ),
          throwsAssertionError,
        );
        expect(
          () => ImageLayer(
            image: image,
            glass: glass,
            blendMode: LayerBlendMode.screen,
          ),
          throwsAssertionError,
        );
        expect(
          () => ImageLayer(
            image: image,
            glass: glass,
            audioVisualizer: LayerAudioVisualizer(
              style: AudioVisualizerStyle.bars,
              bandCount: 8,
              levels: Float32List(8),
            ),
          ),
          throwsAssertionError,
        );
      });

      test('reaches the platform with a render', () async {
        Future<Object?> sent(ImageLayer layer) async {
          final map = await VideoRenderData(
            videoSegments: [VideoSegment(video: EditorVideo.file('clip.mp4'))],
            imageLayers: [layer],
          ).toAsyncMap();
          return (map['imageLayers'] as List<Map<String, dynamic>>)
              .single['glass'];
        }

        expect(await sent(ImageLayer(image: image, glass: glass)), {
          'refraction': -12.0,
          'bevel': 4.0,
          'blur': 0.0,
          'dispersion': 0.0,
        });
        expect(await sent(ImageLayer(image: image)), isNull);
      });
    });

    group('censor', () {
      test('is drawn as an image by default', () {
        final layer = ImageLayer(image: image);

        expect(layer.censor, isNull);
        expect(layer.toMap()['censor'], isNull);
        expect(ImageLayer.fromMap(layer.toMap()).censor, isNull);
      });

      test('roundtrips through toMap / fromMap', () {
        final layer = ImageLayer(
          image: image,
          censor: const LayerCensor.pixelate(blockSize: 24),
        );

        expect(layer.toMap()['censor'], {'type': 'pixelate', 'strength': 24.0});
        expect(
          ImageLayer.fromMap(layer.toMap()).censor,
          const LayerCensor.pixelate(blockSize: 24),
        );
      });

      test('is kept by copyWith and tells layers apart', () {
        final layer = ImageLayer(
          image: image,
          censor: const LayerCensor.blur(sigma: 9),
        );

        expect(layer.copyWith(loop: false).censor, layer.censor);
        expect(layer == ImageLayer(image: image), isFalse);
      });
    });

    group('blendMode', () {
      test('draws the layer over the picture by default', () {
        final layer = ImageLayer(image: image);

        expect(layer.blendMode, LayerBlendMode.normal);
        expect(layer.toMap()['blendMode'], 'normal');
      });

      test('roundtrips through toMap / fromMap', () {
        final layer = ImageLayer(
          image: image,
          blendMode: LayerBlendMode.screen,
        );

        expect(layer.toMap()['blendMode'], 'screen');
        expect(
          ImageLayer.fromMap(layer.toMap()).blendMode,
          LayerBlendMode.screen,
        );
      });

      test('reads a map from before blend modes as normal', () {
        final map = ImageLayer(image: image).toMap()..remove('blendMode');

        expect(ImageLayer.fromMap(map).blendMode, LayerBlendMode.normal);
      });

      test('is kept by copyWith and tells layers apart', () {
        final layer = ImageLayer(
          image: image,
          blendMode: LayerBlendMode.multiply,
        );

        expect(layer.copyWith(loop: false).blendMode, LayerBlendMode.multiply);
        expect(layer == ImageLayer(image: image), isFalse);
        expect(
          layer.hashCode,
          ImageLayer(image: image, blendMode: LayerBlendMode.multiply).hashCode,
        );
      });

      test('is carried by an audio visualizer layer', () {
        final layer = ImageLayer.audioVisualizer(
          visualizer: LayerAudioVisualizer(
            style: AudioVisualizerStyle.wave,
            bandCount: 1,
            levels: Float32List.fromList([0.5]),
          ),
          blendMode: LayerBlendMode.add,
        );

        expect(layer.blendMode, LayerBlendMode.add);
      });

      test('is not combined with a censor', () {
        expect(
          () => ImageLayer(
            image: image,
            censor: const LayerCensor.blur(),
            blendMode: LayerBlendMode.screen,
          ),
          throwsAssertionError,
        );
      });
    });

    group('audioVisualizer', () {
      final visualizer = LayerAudioVisualizer(
        style: AudioVisualizerStyle.wave,
        bandCount: 2,
        levels: Float32List.fromList([0.5, 1]),
      );

      test('draws the image by default', () {
        final layer = ImageLayer(image: image);

        expect(layer.audioVisualizer, isNull);
        expect(layer.toMap()['audioVisualizer'], isNull);
        expect(ImageLayer.fromMap(layer.toMap()).audioVisualizer, isNull);
      });

      test('roundtrips through toMap / fromMap', () {
        final layer = ImageLayer.audioVisualizer(
          visualizer: visualizer,
          offset: const Offset(10, 20),
          size: const Size(300, 100),
        );

        final read = ImageLayer.fromMap(layer.toMap());
        expect(read.audioVisualizer, visualizer);
        expect(read.offset, layer.offset);
        expect(read.size, layer.size);
      });

      test('the named constructor carries the layer\'s placement', () {
        final layer = ImageLayer.audioVisualizer(
          visualizer: visualizer,
          offset: const Offset(10, 20),
          size: const Size(300, 100),
          rotation: 0.5,
          startTime: const Duration(seconds: 1),
          endTime: const Duration(seconds: 2),
        );

        expect(layer.audioVisualizer, visualizer);
        expect(layer.offset, const Offset(10, 20));
        expect(layer.size, const Size(300, 100));
        expect(layer.rotation, 0.5);
        expect(layer.startTime, const Duration(seconds: 1));
        expect(layer.endTime, const Duration(seconds: 2));
      });

      test('is kept by copyWith and tells layers apart', () {
        final layer = ImageLayer.audioVisualizer(visualizer: visualizer);

        expect(layer.copyWith(loop: false).audioVisualizer, visualizer);
        expect(layer == ImageLayer(image: layer.image), isFalse);
      });
    });

    group('frames', () {
      final frames = [
        ImageLayerFrame(
          image: EditorLayerImage.memory(Uint8List.fromList([4])),
          duration: const Duration(milliseconds: 40),
        ),
        ImageLayerFrame(
          image: EditorLayerImage.memory(Uint8List.fromList([5])),
          duration: const Duration(milliseconds: 60),
        ),
      ];

      test('draws the image by default', () {
        final layer = ImageLayer(image: image);

        expect(layer.frames, isEmpty);
        expect(ImageLayer.fromMap(layer.toMap()).frames, isEmpty);
      });

      test('the named constructor shows them from the first frame on', () {
        final layer = ImageLayer.sequence(
          frames: frames,
          offset: const Offset(10, 20),
          size: const Size(300, 100),
          startTime: const Duration(seconds: 1),
          loop: false,
        );

        expect(layer.frames, frames);
        expect(layer.image, frames.first.image);
        expect(layer.offset, const Offset(10, 20));
        expect(layer.size, const Size(300, 100));
        expect(layer.startTime, const Duration(seconds: 1));
        expect(layer.loop, isFalse);
      });

      test('roundtrip through toMap / fromMap', () {
        final read = ImageLayer.fromMap(
          ImageLayer.sequence(frames: frames).toMap(),
        );

        expect(read.frames.map((f) => f.duration), [
          const Duration(milliseconds: 40),
          const Duration(milliseconds: 60),
        ]);
        expect(read.frames.map((f) => f.image.byteArray), [
          [4],
          [5],
        ]);
      });

      test('are kept by copyWith and tell layers apart', () {
        final layer = ImageLayer.sequence(frames: frames);

        expect(layer.copyWith(loop: false).frames, frames);
        expect(layer == ImageLayer(image: layer.image), isFalse);
      });
    });

    group('toJson / fromJson', () {
      test('roundtrip preserves data', () {
        final layer = ImageLayer(
          image: image,
          startTime: const Duration(seconds: 1),
          endTime: const Duration(seconds: 5),
        );
        final json = layer.toJson();
        final restored = ImageLayer.fromJson(json);

        expect(restored.startTime, layer.startTime);
        expect(restored.endTime, layer.endTime);
      });
    });

    group('copyWith', () {
      test('creates copy with updated fields', () {
        final layer = ImageLayer(
          image: image,
          startTime: const Duration(seconds: 1),
        );
        final copy = layer.copyWith(
          startTime: const Duration(seconds: 2),
          offset: const Offset(10, 20),
          size: const Size(640, 480),
          rotation: 0.5,
          loop: false,
        );

        expect(copy.startTime, const Duration(seconds: 2));
        expect(copy.offset, const Offset(10, 20));
        expect(copy.size, const Size(640, 480));
        expect(copy.rotation, 0.5);
        expect(copy.loop, false);
        expect(copy.endTime, isNull);
      });

      test('keeps original rotation/loop when not overridden', () {
        final layer = ImageLayer(image: image, rotation: 1.2, loop: false);
        final copy = layer.copyWith(offset: const Offset(5, 5));

        expect(copy.rotation, 1.2);
        expect(copy.loop, false);
      });

      test('overrides and keeps animationOffset', () {
        final layer = ImageLayer(
          image: image,
          animationOffset: const Duration(seconds: 1),
        );

        final overridden = layer.copyWith(
          animationOffset: const Duration(seconds: 2),
        );
        final kept = layer.copyWith(loop: false);

        expect(overridden.animationOffset, const Duration(seconds: 2));
        expect(kept.animationOffset, const Duration(seconds: 1));
      });
    });

    group('equality', () {
      test('tells layers apart by animationOffset', () {
        final a = ImageLayer(image: image);
        final b = ImageLayer(
          image: image,
          animationOffset: const Duration(milliseconds: 1),
        );

        expect(a == b, isFalse);
        expect(a, ImageLayer(image: image));
      });
    });

    test('rejects a negative animationOffset', () {
      expect(
        () => ImageLayer(
          image: image,
          animationOffset: const Duration(milliseconds: -1),
        ),
        throwsA(isA<AssertionError>()),
      );
    });

    test('toString contains class name', () {
      final layer = ImageLayer(image: image);
      expect(layer.toString(), contains('ImageLayer'));
    });
  });
}
