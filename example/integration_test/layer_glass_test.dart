import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:pro_video_editor/pro_video_editor.dart';

/// End-to-end verification that a glass layer bends the picture beneath it as
/// [LayerGlass] describes, on the platform the test runs on.
///
/// Every render is compared with the formula, worked out here on the frame of
/// the source video. Values stay tolerant of codec rounding.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final pve = ProVideoEditor.instance;

  const canvas = Size(640, 360);

  /// The box of the glass: a rounded slab with room for the blur around it.
  const box = Rect.fromLTWH(160, 68, 320, 224);
  const glass = LayerGlass(refraction: -24, bevel: 8, blur: 2, dispersion: 0.1);

  Future<Uint8List> pngOf(Image image) async => (await image.toByteData(
    format: ImageByteFormat.png,
  ))!.buffer.asUint8List();

  /// Gray waves, so every direction the glass bends in changes the picture.
  Future<Uint8List> wavesPng() async {
    final width = canvas.width.toInt();
    final height = canvas.height.toInt();
    final pixels = Uint8List(width * height * 4);
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final value = (128 + 45 * math.sin(x / 14) + 45 * math.sin(y / 11))
            .round();
        final i = (y * width + x) * 4;
        pixels[i] = pixels[i + 1] = pixels[i + 2] = value;
        pixels[i + 3] = 255;
      }
    }
    final buffer = await ImmutableBuffer.fromUint8List(pixels);
    final descriptor = ImageDescriptor.raw(
      buffer,
      width: width,
      height: height,
      pixelFormat: PixelFormat.rgba8888,
    );
    final codec = await descriptor.instantiateCodec();
    return pngOf((await codec.getNextFrame()).image);
  }

  Future<Image> mapImage() {
    final recorder = PictureRecorder();
    final slab = RRect.fromRectAndRadius(
      (Offset.zero & box.size).deflate(32),
      const Radius.circular(40),
    );
    Canvas(recorder)
      ..drawColor(const Color(0xFF000000), BlendMode.src)
      ..drawRRect(
        slab,
        Paint()
          ..color = const Color(0xFFFF0000)
          ..blendMode = BlendMode.plus,
      )
      ..drawRRect(
        slab,
        Paint()
          ..color = const Color(0xFF00FF00)
          ..blendMode = BlendMode.plus
          ..maskFilter = MaskFilter.blur(BlurStyle.normal, glass.bevel),
      );
    return recorder.endRecording().toImage(
      box.width.toInt(),
      box.height.toInt(),
    );
  }

  Future<EditorVideo> videoFromImage(Uint8List png) async {
    final bytes = await pve.renderVideo(
      VideoRenderData(
        videoSegments: [
          VideoSegment(
            // A two-second clip.
            video: EditorVideo.asset('assets/tests/test_d.mp4'),
          ),
        ],
        imageLayers: [ImageLayer(image: EditorLayerImage.memory(png))],
        transform: ExportTransform(
          width: canvas.width.toInt(),
          height: canvas.height.toInt(),
        ),
      ),
    );
    return EditorVideo.memory(bytes);
  }

  Future<_Pixels> frameOf(
    EditorVideo video, {
    Duration at = const Duration(milliseconds: 500),
    Size size = canvas,
  }) async {
    final frames = await pve.getThumbnails(
      ThumbnailConfigs(
        video: video,
        outputFormat: ThumbnailFormat.png,
        timestamps: [at],
        outputSize: size,
        boxFit: ThumbnailBoxFit.cover,
      ),
    );
    final codec = await instantiateImageCodec(frames.first);
    return _Pixels.of((await codec.getNextFrame()).image);
  }

  Future<EditorVideo> render(EditorVideo source, List<ImageLayer> layers) => pve
      .renderVideo(
        VideoRenderData(
          videoSegments: [VideoSegment(video: source)],
          imageLayers: layers,
        ),
      )
      .then(EditorVideo.memory);

  /// How far [frame] is from the formula worked out on [source], and how far
  /// [source] itself is, on average over the rounded edge of the glass.
  ({double formula, double untouched, int count}) compare(
    _Pixels frame,
    _Pixels source,
    _Pixels map, {
    double turn = 0,
    double scale = 1,
    double opacity = 1,
    bool mirrored = false,
    Size size = canvas,
  }) {
    List<double> mapAt(Offset p) {
      final d = (p - box.center).scale(mirrored ? -1 : 1, 1);
      final local =
          Offset(
                d.dx * math.cos(turn) + d.dy * math.sin(turn),
                d.dy * math.cos(turn) - d.dx * math.sin(turn),
              ) /
              scale +
          (Offset.zero & box.size).center;
      return map.at(local, outside: 0);
    }

    final optics = [
      glass.refraction,
      glass.bevel,
      glass.blur,
    ].map((length) => length * scale).toList();
    final reach = math.max(1.0, optics[1] * 0.35);
    var formula = 0.0;
    var untouched = 0.0;
    var count = 0;
    for (var y = 4.5; y < size.height - 4; y += 5) {
      for (var x = 4.5; x < size.width - 4; x += 5) {
        final p = Offset(x, y);
        final cover = mapAt(p)[0] / 255 * opacity;
        // The edge itself depends on how each platform rasters the map.
        if (cover < 0.95 * opacity) continue;
        double slope(Offset step) =>
            (mapAt(p + step)[1] - mapAt(p - step)[1]) / 255 / (2 * reach);
        final bend =
            Offset(slope(Offset(reach, 0)), slope(Offset(0, reach))) *
            optics[1] *
            2.5066 *
            optics[0];
        // The flat middle shows the picture as it is.
        if (bend.distance < 3) continue;
        for (final (channel, share) in const [(0, 0.9), (1, 1.0), (2, 1.1)]) {
          var seen = 0.2 * source.at(p + bend * share)[channel];
          for (var i = 0; i < 8; i++) {
            final around = Offset.fromDirection(i * math.pi / 4, optics[2]);
            seen += 0.1 * source.at(p + around + bend * share)[channel];
          }
          final behind = source.at(p)[channel];
          final expected = behind + (seen - behind) * cover;
          final actual = frame.at(p)[channel];
          formula += (actual - expected).abs();
          untouched += (actual - behind).abs();
          count++;
        }
      }
    }
    return (
      formula: formula / count,
      untouched: untouched / count,
      count: count,
    );
  }

  void expectGlass(({double formula, double untouched, int count}) result) {
    expect(result.count, greaterThan(150));
    // The picture did bend, and as the formula says.
    expect(result.untouched, greaterThan(9));
    expect(result.formula, lessThan(3));
  }

  group('LayerGlass', () {
    late EditorVideo video;
    late _Pixels source;
    late _Pixels map;
    late ImageLayer layer;

    setUpAll(() async {
      video = await videoFromImage(await wavesPng());
      source = await frameOf(video);
      final image = await mapImage();
      map = await _Pixels.of(image);
      layer = ImageLayer(
        image: EditorLayerImage.memory(await pngOf(image)),
        offset: box.topLeft,
        size: box.size,
        glass: glass,
      );
    });

    testWidgets('bends the picture and leaves the rest alone', (tester) async {
      final frame = await frameOf(await render(video, [layer]));

      expectGlass(compare(frame, source, map));
      final around = box.inflate(2);
      for (var y = 4.5; y < canvas.height - 4; y += 11) {
        for (var x = 4.5; x < canvas.width - 4; x += 11) {
          final p = Offset(x, y);
          if (around.contains(p)) continue;
          expect(frame.at(p)[1], closeTo(source.at(p)[1], 8), reason: '$p');
        }
      }
    });

    testWidgets('bends the right way when the layer is turned', (tester) async {
      final frame = await frameOf(
        await render(video, [layer.copyWith(rotation: 0.6)]),
      );

      expectGlass(compare(frame, source, map, turn: 0.6));
    });

    testWidgets('grows, turns and fades with its keyframes', (tester) async {
      final frame = await frameOf(
        await render(video, [
          layer.copyWith(
            keyframes: [
              TimelineKeyframe(
                time: Duration.zero,
                offset: box.topLeft,
                scale: 0.7,
                rotation: -0.4,
                opacity: 0.6,
              ),
            ],
          ),
        ]),
      );

      expectGlass(
        compare(frame, source, map, turn: -0.4, scale: 0.7, opacity: 0.6),
      );
    });

    testWidgets('shows only inside its shape mask', (tester) async {
      final frame = await frameOf(
        await render(video, [
          layer.copyWith(
            shapeMask: const LayerShapeMask(
              shape: LayerShapeMaskShape.rectangle,
              center: Offset(0.25, 0.5),
              size: Size(0.5, 1),
            ),
          ),
        ]),
      );

      // The left end bends the picture, the right one no longer does.
      expect(
        (frame.at(const Offset(196.5, 180.5))[1] -
                source.at(const Offset(196.5, 180.5))[1])
            .abs(),
        greaterThan(20),
      );
      for (var y = 100.5; y < 260; y += 10) {
        for (var x = 330.5; x < 470; x += 10) {
          final p = Offset(x, y);
          expect(frame.at(p)[1], closeTo(source.at(p)[1], 8), reason: '$p');
        }
      }
    });

    testWidgets('gets no edge where a mask cuts it', (tester) async {
      final frame = await frameOf(
        await render(video, [
          layer.copyWith(
            glass: const LayerGlass(refraction: -12, bevel: 8),
            shapeMask: const LayerShapeMask(
              shape: LayerShapeMaskShape.rectangle,
              center: Offset(0.25, 0.5),
              size: Size(0.5, 1),
            ),
          ),
        ]),
      );

      // The glass is flat around x = 320, where the mask ends.
      for (var x = 300.5; x < 340; x++) {
        final p = Offset(x, 180.5);
        expect(frame.at(p)[1], closeTo(source.at(p)[1], 8), reason: '$p');
      }
    });

    testWidgets('bends the right way when an animation mirrors it', (
      tester,
    ) async {
      final recorder = PictureRecorder();
      final corner = Path()
        ..moveTo(40, 40)
        ..lineTo(280, 40)
        ..lineTo(40, 184)
        ..close();
      Canvas(recorder)
        ..drawColor(const Color(0xFF000000), BlendMode.src)
        ..drawPath(
          corner,
          Paint()
            ..color = const Color(0xFFFF0000)
            ..blendMode = BlendMode.plus,
        )
        ..drawPath(
          corner,
          Paint()
            ..color = const Color(0xFF00FF00)
            ..blendMode = BlendMode.plus
            ..maskFilter = MaskFilter.blur(BlurStyle.normal, glass.bevel),
        );
      final image = await recorder.endRecording().toImage(320, 224);
      // Half a turn in after half a second.
      final frame = await frameOf(
        await render(video, [
          layer.copyWith(
            image: EditorLayerImage.memory(await pngOf(image)),
            animations: [
              const LayerAnimation(
                type: LayerAnimationType.flip,
                phase: AnimationPhase.loop,
                duration: Duration(seconds: 1),
                turns: 1,
              ),
            ],
          ),
        ]),
      );

      final shape = await _Pixels.of(image);
      expectGlass(compare(frame, source, shape, mirrored: true));
    });

    testWidgets('bends the picture a crop leaves', (tester) async {
      const crop = Rect.fromLTWH(80, 40, 480, 280);
      Future<_Pixels> cropped(List<ImageLayer> layers) async {
        final bytes = await pve.renderVideo(
          VideoRenderData(
            videoSegments: [VideoSegment(video: video)],
            imageLayers: layers,
            transform: ExportTransform(
              x: crop.left.toInt(),
              y: crop.top.toInt(),
              width: crop.width.toInt(),
              height: crop.height.toInt(),
            ),
          ),
        );
        return frameOf(EditorVideo.memory(bytes), size: crop.size);
      }

      final frame = await cropped([layer]);
      final plain = await cropped([]);
      expectGlass(compare(frame, plain, map, size: crop.size));
    });

    testWidgets('leaves a blurred video as bright as it is', (tester) async {
      final recorder = PictureRecorder();
      Canvas(recorder).drawColor(const Color(0xFFFFFF00), BlendMode.src);
      final pane = ImageLayer(
        image: EditorLayerImage.memory(
          await pngOf(await recorder.endRecording().toImage(64, 36)),
        ),
        glass: const LayerGlass(refraction: 0, bevel: 4),
      );
      Future<_Pixels> blurred(List<ImageLayer> layers) async {
        final bytes = await pve.renderVideo(
          VideoRenderData(
            videoSegments: [VideoSegment(video: video)],
            imageLayers: layers,
            blur: 8,
          ),
        );
        return frameOf(EditorVideo.memory(bytes));
      }

      final frame = await blurred([pane]);
      final plain = await blurred([]);
      // The blur lets the picture fade towards the edges of the frame.
      for (final x in [0.5, 4.5, 8.5, 16.5, 320.5, 631.5, 639.5]) {
        final p = Offset(x, 180.5);
        expect(frame.at(p)[1], closeTo(plain.at(p)[1], 8), reason: '$p');
      }
    });

    testWidgets('survives optics far larger than the frame', (tester) async {
      for (final optics in const [
        LayerGlass(refraction: 1e6, bevel: 8, blur: 1e5),
        LayerGlass(refraction: -24, bevel: 1e5),
      ]) {
        final frame = await frameOf(
          await render(video, [layer.copyWith(glass: optics)]),
        );

        // Around the glass the picture stays, rather than turning black.
        for (final p in const [Offset(20.5, 20.5), Offset(600.5, 300.5)]) {
          expect(
            frame.at(p)[1],
            closeTo(source.at(p)[1], 8),
            reason: '$optics at $p',
          );
        }
      }
    });

    testWidgets('plays a sequence of maps in its time range', (tester) async {
      final empty = PictureRecorder();
      Canvas(empty).drawColor(const Color(0xFF000000), BlendMode.src);
      final none = await empty.endRecording().toImage(320, 224);
      final rendered = await render(video, [
        ImageLayer.sequence(
          frames: [
            ImageLayerFrame(
              image: layer.image,
              duration: const Duration(milliseconds: 900),
            ),
            ImageLayerFrame(
              image: EditorLayerImage.memory(await pngOf(none)),
              duration: const Duration(seconds: 5),
            ),
          ],
          offset: box.topLeft,
          size: box.size,
          loop: false,
          glass: glass,
        ),
      ]);

      expectGlass(compare(await frameOf(rendered), source, map));
      final later = await frameOf(
        rendered,
        at: const Duration(milliseconds: 1400),
      );
      expect(compare(later, source, map).untouched, lessThan(3));
    });

    testWidgets('bends the layers beneath it, not the ones above', (
      tester,
    ) async {
      Future<EditorLayerImage> solid(Color color) async {
        final recorder = PictureRecorder();
        Canvas(recorder).drawColor(color, BlendMode.src);
        return EditorLayerImage.memory(
          await pngOf(await recorder.endRecording().toImage(16, 16)),
        );
      }

      // A bar that ends 12 pixels left of the glass, which starts at x = 192,
      // and one across its middle.
      final beneath = ImageLayer(
        image: await solid(const Color(0xFFFFFFFF)),
        offset: const Offset(140, 160),
        size: const Size(40, 40),
      );
      final above = ImageLayer(
        image: await solid(const Color(0xFF000000)),
        offset: const Offset(300, 160),
        size: const Size(40, 40),
      );
      final frame = await frameOf(await render(video, [beneath, layer, above]));

      // The edge shows the picture from 24 pixels further left: the bar.
      expect(frame.at(const Offset(194.5, 180.5))[1], greaterThan(225));
      expect(frame.at(const Offset(320.5, 180.5))[1], lessThan(20));
    });
  });
}

/// The pixels of an image, read between them.
class _Pixels {
  const _Pixels(this._data, this._width, this._height);

  static Future<_Pixels> of(Image image) async =>
      _Pixels((await image.toByteData())!, image.width, image.height);

  final ByteData _data;
  final int _width;
  final int _height;

  /// The red, green and blue at [point], or [outside] beyond the image when it
  /// is given; the closest pixel otherwise.
  List<double> at(Offset point, {double? outside}) {
    final x = point.dx - 0.5;
    final y = point.dy - 0.5;
    final left = x.floor();
    final top = y.floor();
    double texel(int column, int row, int channel) {
      if (outside != null &&
          (column < 0 || row < 0 || column >= _width || row >= _height)) {
        return outside;
      }
      final i =
          (row.clamp(0, _height - 1) * _width + column.clamp(0, _width - 1)) *
          4;
      return _data.getUint8(i + channel).toDouble();
    }

    return [
      for (var channel = 0; channel < 3; channel++)
        lerpDouble(
          lerpDouble(
            texel(left, top, channel),
            texel(left + 1, top, channel),
            x - left,
          ),
          lerpDouble(
            texel(left, top + 1, channel),
            texel(left + 1, top + 1, channel),
            x - left,
          ),
          y - top,
        )!,
    ];
  }
}
