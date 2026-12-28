import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pro_video_editor/pro_video_editor.dart';
import 'package:pro_video_editor_example/core/constants/example_constants.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final pve = ProVideoEditor.instance;
  final testVideo = EditorVideo.asset(kVideoEditorExampleH264Path);

  final isAndroid = !kIsWeb && Platform.isAndroid;
  final isIOS = !kIsWeb && Platform.isIOS;
  final isMacOS = !kIsWeb && Platform.isMacOS;
  final supportsCancel = !kIsWeb && (isAndroid || isIOS || isMacOS);

  ThumbnailConfigs thumbTask(String id) => ThumbnailConfigs(
    id: id,
    video: testVideo,
    outputFormat: ThumbnailFormat.jpeg,
    timestamps: List.generate(6, (i) => Duration(seconds: i * 2)),
    outputSize: const Size(64, 64),
    boxFit: ThumbnailBoxFit.cover,
  );

  VideoRenderData renderTask(String id, Duration start, Duration end) =>
      VideoRenderData(
        id: id,
        videoSegments: [
          VideoSegment(video: testVideo, startTime: start, endTime: end),
        ],
        outputFormat: VideoOutputFormat.mp4,
      );

  /// Cancels [id], tolerating the job having finished on its own first — which
  /// it legitimately does at the long end of every sweep below.
  Future<void> cancelIgnoringNotFound(String id) async {
    try {
      await pve.cancel(id);
    } on PlatformException catch (e) {
      if (e.code != 'TASK_NOT_FOUND') rethrow;
    }
  }

  /// Awaits [future], and asserts that a failure is a cancellation rather than
  /// a crash-adjacent platform error. Succeeding is allowed: at the long end of
  /// a sweep the job is simply already done.
  ///
  /// Attach it before cancelling: a cancelled job answers before the cancel
  /// does, so a handler attached afterwards finds the future already failed
  /// and the cancellation surfaces as an unhandled error instead.
  ///
  /// Completes with whether it was cancelled.
  Future<bool> expectCancelledOrDone(
    Future<Object?> future,
    String what,
  ) async {
    final error = await future.then<Object?>(
      (_) => null,
      onError: (Object e) => e,
    );
    if (error != null) {
      expect(
        error,
        isA<RenderCanceledException>(),
        reason: '$what must fail as a cancellation, not as $error',
      );
    }
    return error != null;
  }

  testWidgets('concurrent tasks keep progress streams isolated', (
    tester,
  ) async {
    final taskA = thumbTask('concurrent-a');
    final taskB = thumbTask('concurrent-b');

    final aEvents = <ProgressModel>[];
    final bEvents = <ProgressModel>[];
    final seenIds = <String>{};

    final subA = taskA.progressStream.listen(aEvents.add);
    final subB = taskB.progressStream.listen(bEvents.add);
    final subAll = pve.progressStream.listen((e) => seenIds.add(e.id));

    await Future.wait([pve.getThumbnails(taskA), pve.getThumbnails(taskB)]);

    await Future<void>.delayed(const Duration(milliseconds: 100));
    await subA.cancel();
    await subB.cancel();
    await subAll.cancel();

    expect(aEvents, isNotEmpty, reason: 'task A produced no progress');
    expect(bEvents, isNotEmpty, reason: 'task B produced no progress');
    expect(
      aEvents.every((e) => e.id == taskA.id),
      isTrue,
      reason: 'task A stream leaked events from another task',
    );
    expect(
      bEvents.every((e) => e.id == taskB.id),
      isTrue,
      reason: 'task B stream leaked events from another task',
    );
    expect(seenIds, containsAll(<String>{taskA.id, taskB.id}));
  }, skip: kIsWeb);

  testWidgets('two concurrent in-memory renders both succeed', (tester) async {
    // Both renders start in the same instant; the native temp output filename
    // must be unique per task so they don't collide.
    final results = await Future.wait([
      pve.renderVideo(
        renderTask('render-a', Duration.zero, const Duration(seconds: 2)),
      ),
      pve.renderVideo(
        renderTask(
          'render-b',
          const Duration(seconds: 2),
          const Duration(seconds: 4),
        ),
      ),
    ]);

    for (final bytes in results) {
      expect(bytes.lengthInBytes, greaterThan(10000));
    }
  }, skip: kIsWeb);

  testWidgets('cancelling one render leaves the other running', (tester) async {
    final modelA = renderTask(
      'cancel-a',
      Duration.zero,
      const Duration(seconds: 8),
    );
    final modelB = renderTask(
      'cancel-b',
      Duration.zero,
      const Duration(seconds: 2),
    );

    final futureA = pve.renderVideo(modelA);

    /// Attached before the await below so the cancellation cannot surface as an
    /// unhandled error while task B is still being awaited.
    final settledA = expectCancelledOrDone(futureA, 'the cancelled render');
    final futureB = pve.renderVideo(modelB);

    await Future<void>.delayed(const Duration(milliseconds: 150));

    await cancelIgnoringNotFound(modelA.id);

    /// Task B must finish untouched by task A's cancellation.
    final bytesB = await futureB;
    expect(bytesB.lengthInBytes, greaterThan(10000));

    await settledA;
  }, skip: !supportsCancel);

  /// Cancel timings swept across the native setup phase — session created,
  /// export not started yet. That window is milliseconds wide and its position
  /// depends on the machine, so a single delay would only sometimes land in it.
  const cancelDelays = <int>[0, 10, 25, 50, 90, 150, 240, 400];

  // A trim prevents the bitrate-cap passthrough fast path. These renders must
  // use the reader/writer exporter on Darwin, unlike renderTask's preset path.
  VideoRenderData cappedRenderTask(
    String id, {
    Duration end = const Duration(seconds: 4),
  }) => renderTask(
    id,
    const Duration(seconds: 1),
    end,
  ).copyWith(bitrate: 1000000);

  testWidgets(
    'a bitrate-capped render can be cancelled while encoding',
    (tester) async {
      final model = cappedRenderTask('capped-cancel-progress');
      final encoding = model.progressStream
          .firstWhere((event) => event.progress > 0 && event.progress < 1)
          .timeout(const Duration(seconds: 30));
      final settled = expectCancelledOrDone(
        pve.renderVideo(model),
        'a bitrate-capped render cancelled after encoding starts',
      );

      await encoding;
      await cancelIgnoringNotFound(
        model.id,
      ).timeout(const Duration(seconds: 5));
      await settled;

      final bytes = await pve.renderVideo(cappedRenderTask('capped-survivor'));
      final metadata = await pve.getMetadata(EditorVideo.memory(bytes));
      expect(metadata.duration.inMilliseconds, closeTo(3000, 250));
    },
    skip: !supportsCancel,
  );

  testWidgets(
    'a bitrate-capped render restarted at the same path keeps its output',
    (tester) async {
      final directory = await getTemporaryDirectory();
      final outputs = await directory.createTemp('capped-cancel-restart-');
      addTearDown(() async {
        if (await outputs.exists()) await outputs.delete(recursive: true);
      });

      for (final ms in cancelDelays) {
        final model = cappedRenderTask('capped-restart-$ms');
        final path = '${outputs.path}/render-$ms.mp4';
        final settled = expectCancelledOrDone(
          pve.renderVideoToFile(path, model),
          'a bitrate-capped file render cancelled after ${ms}ms',
        );
        await Future<void>.delayed(Duration(milliseconds: ms));
        await cancelIgnoringNotFound(
          model.id,
        ).timeout(const Duration(seconds: 5));

        // Reuse both identity and destination before the predecessor unwinds.
        // A different duration also catches accidentally returning its output.
        final retried = pve.renderVideoToFile(
          path,
          cappedRenderTask(model.id, end: const Duration(seconds: 3)),
        );
        await settled;
        expect(await retried.timeout(const Duration(seconds: 90)), path);
        expect(await File(path).length(), greaterThan(10000));
        final metadata = await pve.getMetadata(EditorVideo.file(path));
        expect(metadata.duration.inMilliseconds, closeTo(2000, 250));
      }
    },
    skip: !supportsCancel,
  );

  /// A cancel answers before the cancelled export has let go of its encoder,
  /// and with a stuck codec it never does (#302). The next export to the same
  /// path must still come out whole, also under an id of its own, which does
  /// not wait for the cancelled job to report.
  testWidgets(
    'a render to the path of a cancelled one keeps its output',
    (tester) async {
      final directory = await getTemporaryDirectory();
      final outputs = await directory.createTemp('cancel-same-path-');
      addTearDown(() async {
        if (await outputs.exists()) await outputs.delete(recursive: true);
      });

      for (final ms in cancelDelays) {
        final model = renderTask(
          'same-path-cancelled-$ms',
          Duration.zero,
          const Duration(seconds: 8),
        ).copyWith(blur: 2);
        final path = '${outputs.path}/render-$ms.mp4';
        final settled = expectCancelledOrDone(
          pve.renderVideoToFile(path, model),
          'a file render cancelled after ${ms}ms',
        );
        await Future<void>.delayed(Duration(milliseconds: ms));
        await cancelIgnoringNotFound(
          model.id,
        ).timeout(const Duration(seconds: 5));

        // A different duration catches the cancelled render's file, too.
        final next = pve.renderVideoToFile(
          path,
          renderTask(
            'same-path-next-$ms',
            Duration.zero,
            const Duration(seconds: 2),
          ),
        );
        await settled;
        expect(await next.timeout(const Duration(seconds: 90)), path);
        final metadata = await pve.getMetadata(EditorVideo.file(path));
        expect(metadata.duration.inMilliseconds, closeTo(2000, 250));
      }
    },
    skip: !supportsCancel,
  );

  /// The same for the other exports (#302). The next one is again shorter, so
  /// that the cancelled one's file would show, and has to come out as it does
  /// with nothing cancelled before it.
  group(
    'an export to the path of a cancelled one keeps its output:',
    () {
      Future<void> check({
        required int outputs,
        required String extension,
        required Future<void> Function(String id, List<String> paths) cancelled,
        required Future<void> Function(String id, List<String> paths) next,
      }) async {
        final directory = await getTemporaryDirectory();
        final folder = await directory.createTemp('cancel-same-path-');
        addTearDown(() async {
          if (await folder.exists()) await folder.delete(recursive: true);
        });
        List<String> pathsOf(String name) => [
          for (var i = 0; i < outputs; i++)
            '${folder.path}/$name-$i.$extension',
        ];
        Future<int> durationOf(String path) async {
          final metadata = await pve.getMetadata(EditorVideo.file(path));
          return metadata.duration.inMilliseconds;
        }

        final undisturbed = pathsOf('undisturbed');
        await next('undisturbed-${folder.hashCode}', undisturbed);
        Future<void> expectUndisturbed(List<String> paths, String after) async {
          for (final (i, path) in paths.indexed) {
            expect(
              await durationOf(path),
              closeTo(await durationOf(undisturbed[i]), 50),
              reason: 'output $i after $after',
            );
          }
        }

        for (final ms in cancelDelays) {
          final paths = pathsOf('export-$ms');
          final id = 'cancelled-${folder.hashCode}-$ms';
          final settled = expectCancelledOrDone(
            cancelled(id, paths),
            'an export cancelled after ${ms}ms',
          );
          await Future<void>.delayed(Duration(milliseconds: ms));
          await cancelIgnoringNotFound(id).timeout(const Duration(seconds: 5));

          // Under an id of its own, which does not wait for the cancelled job.
          final started = next('next-${folder.hashCode}-$ms', paths);
          await settled;
          await started.timeout(const Duration(seconds: 90));
          await expectUndisturbed(paths, 'a cancel at ${ms}ms');
        }

        // Under the cancelled job's id, which waits for it: until it has let go
        // of its codecs, and not until it is given up on after 10 seconds.
        for (final ms in cancelDelays) {
          final paths = pathsOf('restart-$ms');
          final id = 'restarted-${folder.hashCode}-$ms';
          final settled = expectCancelledOrDone(
            cancelled(id, paths),
            'an export cancelled after ${ms}ms',
          );
          await Future<void>.delayed(Duration(milliseconds: ms));
          await cancelIgnoringNotFound(id).timeout(const Duration(seconds: 5));

          final started = next(id, paths);
          await settled;
          await started.timeout(const Duration(seconds: 10));
          await expectUndisturbed(paths, 'a restart at ${ms}ms');
        }

        // With nothing after it, a cancelled export leaves no file behind. Of a
        // split that is the second half: the first stays once it is complete.
        final cancelledPaths = <int, String>{};
        for (final ms in cancelDelays) {
          final paths = pathsOf('alone-$ms');
          final id = 'alone-${folder.hashCode}-$ms';
          final settled = expectCancelledOrDone(
            cancelled(id, paths),
            'an export cancelled after ${ms}ms',
          );
          await Future<void>.delayed(Duration(milliseconds: ms));
          await cancelIgnoringNotFound(id).timeout(const Duration(seconds: 5));
          if (await settled) cancelledPaths[ms] = paths.last;
        }
        // Long enough for an export that opens its file only after the cancel.
        await Future<void>.delayed(const Duration(milliseconds: 500));
        for (final MapEntry(key: ms, value: path) in cancelledPaths.entries) {
          expect(
            await File(path).exists(),
            isFalse,
            reason: 'a cancel at ${ms}ms left a partial file',
          );
        }
      }

      testWidgets('split', (tester) async {
        SplitVideoModel split(
          String id,
          List<String> paths,
          Duration position, {
          int? bitrate,
        }) => SplitVideoModel(
          id: id,
          video: testVideo,
          splitPosition: position,
          startOutputPath: paths[0],
          endOutputPath: paths[1],
          bitrate: bitrate,
        );

        await check(
          outputs: 2,
          extension: 'mp4',
          cancelled: (id, paths) => pve.splitVideo(
            split(id, paths, const Duration(seconds: 8), bitrate: 2000000),
          ),
          next: (id, paths) =>
              pve.splitVideo(split(id, paths, const Duration(seconds: 2))),
        );
      });

      testWidgets('stop motion', (tester) async {
        final frame = await pve.getThumbnails(thumbTask('stop-motion-frame'));
        StopMotionRenderData stopMotion(String id, int frames) =>
            StopMotionRenderData(
              id: id,
              frames: List.generate(
                frames,
                (i) => StopMotionFrame(
                  image: EditorLayerImage.memory(frame[i % frame.length]),
                  duration: const Duration(milliseconds: 500),
                ),
              ),
              resolution: const Size(320, 240),
            );

        await check(
          outputs: 1,
          extension: 'mp4',
          cancelled: (id, paths) =>
              pve.renderStopMotionToFile(paths[0], stopMotion(id, 24)),
          next: (id, paths) =>
              pve.renderStopMotionToFile(paths[0], stopMotion(id, 4)),
        );
      });

      for (final (name, format, speed) in [
        // Copies the samples through a MediaMuxer, without a Transformer.
        ('audio extraction', AudioFormat.m4a, 1.0),
        ('audio extraction at 2x', AudioFormat.m4a, 2.0),
        ('audio extraction to WAV', AudioFormat.wav, 1.0),
      ]) {
        testWidgets(name, (tester) async {
          Future<void> extract(String id, String path, Duration end) =>
              pve.extractAudioToFile(
                path,
                AudioExtractConfigs(
                  id: id,
                  video: testVideo,
                  format: format,
                  startTime: Duration.zero,
                  endTime: end,
                  speed: speed,
                ),
              );

          await check(
            outputs: 1,
            extension: format.name,
            cancelled: (id, paths) =>
                extract(id, paths[0], const Duration(seconds: 28)),
            next: (id, paths) =>
                extract(id, paths[0], const Duration(seconds: 4)),
          );
        });
      }

      for (final format in [AudioFormat.m4a, AudioFormat.wav]) {
        testWidgets('audio merge to ${format.name}', (tester) async {
          Future<void> merge(String id, String path, int seconds) =>
              pve.mergeAudioToFile(
                path,
                AudioMergeConfigs(
                  id: id,
                  format: format,
                  segments: List.generate(
                    2,
                    (_) => AudioMergeSegment(
                      video: testVideo,
                      startTime: Duration.zero,
                      endTime: Duration(seconds: seconds),
                    ),
                  ),
                ),
              );

          await check(
            outputs: 1,
            extension: format.name,
            cancelled: (id, paths) => merge(id, paths[0], 28),
            next: (id, paths) => merge(id, paths[0], 2),
          );
        });
      }
    },
    // Checked on Android only, which is where the cancel blocked.
    skip: !isAndroid,
  );

  testWidgets(
    'cancelling a bitrate-capped render leaves the other running',
    (tester) async {
      final model = cappedRenderTask('capped-cancel-isolated');
      final settled = expectCancelledOrDone(
        pve.renderVideo(model),
        'the first concurrent bitrate-capped render',
      );
      final survivor = pve.renderVideo(cappedRenderTask('capped-concurrent'));
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await cancelIgnoringNotFound(
        model.id,
      ).timeout(const Duration(seconds: 5));

      final bytes = await survivor.timeout(const Duration(seconds: 90));
      await settled;
      final metadata = await pve.getMetadata(EditorVideo.memory(bytes));
      expect(metadata.duration.inMilliseconds, closeTo(3000, 250));
    },
    skip: !supportsCancel,
  );

  /// The same sweep for the split, compressed. Both halves are stream-copied
  /// (no bitrate, so `AVAssetExportPresetPassthrough`) and finish in
  /// milliseconds, so the delays above would land after the whole job is
  /// already done and cancel nothing at all. These stay inside the setup window
  /// of the first half and of the second one that follows it.
  const splitCancelDelays = <int>[0, 1, 2, 4, 8, 15, 30, 60];

  /// The window between "export session created" and "export started" used to
  /// be lethal: a cancel landing in it force-cancelled a session that had never
  /// run, and the export started anyway a moment later. `export(to:as:)`
  /// assigns `outputURL` before it starts, which AVFoundation answers on an
  /// already-cancelled session with an Objective-C exception — uncatchable from
  /// Swift, so the whole app went down with it (issue #189).
  ///
  /// The failure mode is therefore not an assertion but a dead app: without the
  /// fix this test loses the device connection partway through the sweep.
  testWidgets(
    'a render cancelled during export setup never kills the app',
    (tester) async {
      for (final ms in cancelDelays) {
        final model = renderTask(
          'cancel-window-$ms',
          Duration.zero,
          const Duration(seconds: 3),
        );

        final future = pve.renderVideo(model);
        final settled = expectCancelledOrDone(
          future,
          'a render cancelled after ${ms}ms',
        );
        await Future<void>.delayed(Duration(milliseconds: ms));
        await cancelIgnoringNotFound(model.id);

        await settled;
      }

      /// Still alive and still working — a native crash anywhere in the sweep
      /// above would have taken the test host with it long before this line.
      final bytes = await pve.renderVideo(
        renderTask(
          'cancel-window-survivor',
          Duration.zero,
          const Duration(seconds: 2),
        ),
      );
      expect(bytes.lengthInBytes, greaterThan(10000));
    },
    skip: !supportsCancel,
  );

  /// A cancel takes the output file away first, so an export about to write its
  /// first sample fails by itself. Media3 then ignores the cancel and reports
  /// the failure a moment later, to the thread the export was started on. With
  /// that thread already gone, the report itself failed and took the app with
  /// it. The window is short, hence the fine steps.
  testWidgets(
    'an export cancelled at its first sample never kills the app',
    (tester) async {
      final image = (await pve.getThumbnails(thumbTask('first-sample'))).first;

      for (var ms = 0; ms < 160; ms++) {
        final model = StopMotionRenderData(
          id: 'first-sample-$ms',
          frames: List.filled(
            24,
            StopMotionFrame(
              image: EditorLayerImage.memory(image),
              duration: const Duration(milliseconds: 500),
            ),
          ),
          resolution: const Size(320, 240),
        );
        final settled = expectCancelledOrDone(
          pve.renderStopMotion(model),
          'an export cancelled after ${ms}ms',
        );
        await Future<void>.delayed(Duration(milliseconds: ms));
        await cancelIgnoringNotFound(model.id);
        await settled;
      }
    },
    // Checked on Android only, which is where Media3 runs the exports.
    skip: !isAndroid,
  );

  /// A retry restarts the same id the moment its cancel has answered. The
  /// cancelled pipeline may still be unwinding then, so the restart is taken
  /// at once but begins only once that pipeline has reported its end — which
  /// every pipeline must do on a cancel, or the retry waits for good. Media3's
  /// `Transformer.cancel()` reports nothing on its own; the render pipeline
  /// has to say so itself.
  testWidgets(
    'a render restarted under a cancelled id runs to completion',
    (tester) async {
      for (final ms in cancelDelays) {
        final model = renderTask(
          'cancel-restart-$ms',
          Duration.zero,
          const Duration(seconds: 3),
        );

        final cancelled = expectCancelledOrDone(
          pve.renderVideo(model),
          'a render cancelled after ${ms}ms',
        );
        await Future<void>.delayed(Duration(milliseconds: ms));
        await cancelIgnoringNotFound(model.id);

        final retried = pve.renderVideo(model);
        await cancelled;
        final bytes = await retried.timeout(
          const Duration(seconds: 90),
          onTimeout: () => fail(
            'the render restarted under ${model.id} after ${ms}ms never '
            'answered: its cancelled predecessor never reported its end',
          ),
        );
        expect(bytes.lengthInBytes, greaterThan(10000));
      }
    },
    skip: !supportsCancel,
  );

  /// The same window on the split pipeline, which additionally runs two export
  /// sessions through a single job handle — the second half is created while
  /// the job may already be cancelled.
  testWidgets(
    'a split cancelled during export setup never kills the app',
    (tester) async {
      final directory = await getTemporaryDirectory();
      final outputs = <String>[];

      /// Registered before the sweep runs: a failed expectation inside it is
      /// exactly what a regression looks like, and would otherwise leak every
      /// half written up to that point.
      addTearDown(() async {
        for (final path in outputs) {
          final file = File(path);
          if (await file.exists()) await file.delete();
        }
      });

      for (final ms in splitCancelDelays) {
        final stamp = DateTime.now().microsecondsSinceEpoch;
        final startPath = '${directory.path}/cancel_${stamp}_start.mp4';
        final endPath = '${directory.path}/cancel_${stamp}_end.mp4';
        outputs.addAll([startPath, endPath]);

        final model = SplitVideoModel(
          id: 'split-cancel-window-$ms',
          video: testVideo,
          splitPosition: const Duration(seconds: 4),
          startOutputPath: startPath,
          endOutputPath: endPath,
        );

        final future = pve.splitVideo(model);
        final settled = expectCancelledOrDone(
          future,
          'a split cancelled after ${ms}ms',
        );
        await Future<void>.delayed(Duration(milliseconds: ms));
        await cancelIgnoringNotFound(model.id);

        await settled;
      }
    },
    skip: !supportsCancel,
  );

  /// An overlap transition is baked into a short blended clip *before* the main
  /// composition is built, so a render carrying one unwinds from a stage the
  /// sweeps above never reach — one where the output file has not been resolved
  /// yet. Cancelling there used to trap on the unresolved path while cleaning
  /// up, which is the same dead app by a different route.
  ///
  /// The delays run long because each blend is a full export of its own: the
  /// pre-render stage is where this render spends its first seconds.
  testWidgets(
    'a render cancelled during the transition pre-render never kills the app',
    (tester) async {
      for (final ms in <int>[50, 150, 300, 600, 1000]) {
        final model = VideoRenderData(
          id: 'transition-cancel-$ms',
          videoSegments: [
            VideoSegment(
              video: testVideo,
              startTime: Duration.zero,
              endTime: const Duration(seconds: 3),
              transition: const ClipTransition(
                type: ClipTransitionType.dissolve,
                duration: Duration(milliseconds: 800),
              ),
            ),
            VideoSegment(
              video: testVideo,
              startTime: const Duration(seconds: 3),
              endTime: const Duration(seconds: 6),
            ),
          ],
          outputFormat: VideoOutputFormat.mp4,
        );

        final future = pve.renderVideo(model);
        final settled = expectCancelledOrDone(
          future,
          'a transition render cancelled after ${ms}ms',
        );
        await Future<void>.delayed(Duration(milliseconds: ms));
        await cancelIgnoringNotFound(model.id);

        await settled;
      }

      /// Still alive: a trap in the cleanup path above would have taken the
      /// test host down long before this line.
      final bytes = await pve.renderVideo(
        renderTask(
          'transition-cancel-survivor',
          Duration.zero,
          const Duration(seconds: 2),
        ),
      );
      expect(bytes.lengthInBytes, greaterThan(10000));
    },
    skip: !supportsCancel,
  );
}
