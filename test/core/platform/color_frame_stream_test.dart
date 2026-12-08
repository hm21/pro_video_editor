import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pro_video_editor/core/platform/native_method_channel.dart';
import 'package:pro_video_editor/pro_video_editor.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const methodChannel = MethodChannel('pro_video_editor');
  const streamChannel = EventChannel('pro_video_editor_thumbnail_stream');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  group('getColorFrameStream', () {
    late MethodChannelProVideoEditor platform;
    late List<MethodCall> calls;
    late Completer<MockStreamHandlerEventSink> sinkReady;

    setUp(() {
      platform = MethodChannelProVideoEditor();
      calls = [];
      sinkReady = Completer<MockStreamHandlerEventSink>();
      messenger
        ..setMockMethodCallHandler(methodChannel, (call) async {
          calls.add(call);
          return null;
        })
        ..setMockStreamHandler(
          streamChannel,
          MockStreamHandler.inline(
            onListen: (_, sink) => sinkReady.complete(sink),
          ),
        );
    });

    tearDown(() {
      messenger
        ..setMockMethodCallHandler(methodChannel, null)
        ..setMockStreamHandler(streamChannel, null);
    });

    Future<MockStreamHandlerEventSink> awaitStart() async {
      final sink = await sinkReady.future;
      await pumpEventQueue();
      return sink;
    }

    test('starts the frame stream in RGB with the range', () async {
      final done = platform
          .getColorFrameStream(
            ColorFrameConfigs(
              id: 'color-1',
              video: EditorVideo.file('/tmp/clip.mp4'),
              outputSize: const Size(128, 256),
              startTime: const Duration(milliseconds: 500),
              endTime: const Duration(seconds: 6),
              maxParallelDecoders: 1,
            ),
          )
          .drain<void>();
      final sink = await awaitStart();

      final args =
          calls.singleWhere((c) => c.method == 'startFrameStream').arguments
              as Map;
      expect(args['id'], 'color-1');
      expect(args['inputPath'], '/tmp/clip.mp4');
      expect(args['format'], 'rgb');
      expect(args['outputWidth'], 128);
      expect(args['outputHeight'], 256);
      expect(args['startUs'], 500000);
      expect(args['endUs'], 6000000);
      expect(args['maxParallelDecoders'], 1);

      sink.success({'id': 'color-1', 'done': true});
      await done;
    });

    test('leaves a luma stream without a format', () {
      final args = LumaFrameConfigs(
        video: EditorVideo.file('/tmp/clip.mp4'),
        outputSize: const Size(320, 320),
      ).toMap();
      expect(args.containsKey('format'), isFalse);
    });

    test('delivers its frames with three bytes a pixel', () async {
      final frames = <ColorFrame>[];
      final done = Completer<void>();
      platform
          .getColorFrameStream(
            ColorFrameConfigs(
              id: 'color-2',
              video: EditorVideo.file('/tmp/clip.mp4'),
              outputSize: const Size(4, 4),
            ),
          )
          .listen(frames.add, onDone: done.complete);
      final sink = await awaitStart();

      sink
        ..success({
          'id': 'color-2',
          'ptsUs': 66733,
          'width': 2,
          'height': 1,
          'bytes': Uint8List.fromList([255, 0, 0, 0, 0, 255]),
          'progress': 0.25,
        })
        ..success({'id': 'color-2', 'done': true});
      await done.future;

      expect(frames, hasLength(1));
      expect(frames.single.time, const Duration(microseconds: 66733));
      expect(frames.single.width, 2);
      expect(frames.single.height, 1);
      expect(frames.single.bytes, [255, 0, 0, 0, 0, 255]);
      expect(frames.single.progress, 0.25);
    });

    test('rejects a frame too short for its size', () async {
      final errors = <Object>[];
      final done = Completer<void>();
      platform
          .getColorFrameStream(
            ColorFrameConfigs(
              id: 'color-3',
              video: EditorVideo.file('/tmp/clip.mp4'),
              outputSize: const Size(4, 4),
            ),
          )
          .listen((_) {}, onError: errors.add, onDone: done.complete);
      final sink = await awaitStart();

      sink
        ..success({
          'id': 'color-3',
          'ptsUs': 0,
          'width': 2,
          'height': 1,
          // Luma-sized: one byte a pixel.
          'bytes': Uint8List.fromList([1, 2]),
          'progress': 0.5,
        })
        ..success({'id': 'color-3', 'done': true});
      await done.future;

      expect(errors.single, isA<ArgumentError>());
    });

    test('reports a native failure and closes', () async {
      final errors = <Object>[];
      final done = Completer<void>();
      platform
          .getColorFrameStream(
            ColorFrameConfigs(
              id: 'color-4',
              video: EditorVideo.file('/tmp/clip.mp4'),
              outputSize: const Size(4, 4),
            ),
          )
          .listen((_) {}, onError: errors.add, onDone: done.complete);
      final sink = await awaitStart();

      sink.success({'id': 'color-4', 'error': 'no video track'});
      await done.future;

      expect(
        errors.single,
        isA<PlatformException>()
            .having((e) => e.code, 'code', 'FRAME_STREAM_ERROR')
            .having((e) => e.message, 'message', 'no video track'),
      );
    });
  });
}
