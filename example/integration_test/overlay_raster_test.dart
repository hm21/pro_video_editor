import 'dart:io' show zlib;
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:ui' show Offset, Size, instantiateImageCodec;

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:pro_video_editor/pro_video_editor.dart';
import 'package:pro_video_editor_example/core/constants/example_constants.dart';

/// Pixel-level verification that an overlay still lands where it was laid out
/// when the export downscales the composition.
///
/// An overlay is laid out in the *composition's* pixel space — the source
/// clip's own resolution — while a custom output resolution is applied after
/// it. Overlays are therefore rastered no larger than that downscale leaves
/// visible, and the shortfall is handed back to Media3 as an overlay scale.
/// That hands the whole placement to `StaticOverlaySettings.setScale`, which
/// these tests exercise on a device: the arithmetic is unit-tested, but whether
/// Media3 scales an overlay about its own centre, and honours a different
/// factor per axis, only a real render can answer.
///
/// The cap only engages when all three hold, so every test here sets them:
///   * the render goes through `videoSegments` (not a `composition`),
///   * `qualityConfig` is a custom resolution *smaller* than the source,
///   * no `transform.scaleX/scaleY` — those suppress the output resolution
///     entirely (see `VideoRenderData.toAsyncMap`).
///
/// Source is `demo.mp4` at 1280x720, so an output of 640x360 caps to exactly
/// half and 320x180 to a quarter. Both keep the source aspect, so the export
/// letterboxes nothing and output pixels map linearly onto composition pixels.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final pve = ProVideoEditor.instance;
  final h264Video = EditorVideo.asset(kVideoEditorExampleH264Path);

  /// Renders [layers] over the first two seconds of the source, downscaled to
  /// [output], and decodes the frames at each of [at] at exactly [output]
  /// pixels so a decoded pixel is an output pixel.
  Future<List<_Frame>> renderAndDecodeAt(
    List<ImageLayer> layers, {
    required Size output,
    required List<Duration> at,
    ExportTransform? transform,
    bool withCropping = false,
  }) async {
    final bytes = await pve.renderVideo(
      VideoRenderData(
        videoSegments: [
          VideoSegment(video: h264Video, endTime: const Duration(seconds: 2)),
        ],
        outputFormat: VideoOutputFormat.mp4,
        qualityConfig: VideoQualityConfig.custom(
          bitrate: 8000000,
          resolution: output,
        ),
        transform: transform,
        imageBytesWithCropping: withCropping,
        imageLayers: layers,
      ),
    );

    final rendered = EditorVideo.memory(bytes);
    final meta = await pve.getMetadata(rendered);
    expect(
      meta.resolution,
      output,
      reason: 'the export did not land on the requested output resolution',
    );

    final frames = await pve.getThumbnails(
      ThumbnailConfigs(
        video: rendered,
        outputFormat: ThumbnailFormat.png,
        timestamps: at,
        outputSize: output,
        boxFit: ThumbnailBoxFit.cover,
      ),
    );
    expect(
      frames,
      hasLength(at.length),
      reason: 'not every frame was extracted from the export',
    );

    return [
      for (final png in frames)
        await instantiateImageCodec(
          png,
        ).then((codec) => codec.getNextFrame()).then((frame) async {
          final data = await frame.image.toByteData();
          return _Frame(data!, frame.image.width, frame.image.height);
        }),
    ];
  }

  /// [renderAndDecodeAt] decoding the frame at one second.
  Future<_Frame> renderAndDecode(
    List<ImageLayer> layers, {
    required Size output,
    ExportTransform? transform,
    bool withCropping = false,
  }) async {
    final frames = await renderAndDecodeAt(
      layers,
      output: output,
      transform: transform,
      withCropping: withCropping,
      at: const [Duration(seconds: 1)],
    );
    return frames.single;
  }

  group('Overlay raster cap', () {
    testWidgets('a stretched overlay still covers the whole frame', (_) async {
      // The layer from the crash report: no offset, no size, so it is laid out
      // across the entire composition and rastered at the capped frame size.
      // Four quadrants rather than one colour, so the frame also reports
      // whether the overlay was scaled about its centre — a scale about any
      // other point slides the pattern and the corners read wrong.
      final overlay = ImageLayer(
        image: EditorLayerImage.memory(await _quadrantImage()),
      );

      final frame = await renderAndDecode([
        overlay,
      ], output: const Size(640, 360));

      expect(_classify(frame.at(0.25, 0.25)), _Hue.red, reason: 'top left');
      expect(_classify(frame.at(0.75, 0.25)), _Hue.green, reason: 'top right');
      expect(_classify(frame.at(0.25, 0.75)), _Hue.blue, reason: 'bottom left');
      expect(
        _classify(frame.at(0.75, 0.75)),
        _Hue.yellow,
        reason: 'bottom right',
      );

      // Right up to the edges: a scale that fell through would leave the
      // overlay at a quarter of the frame and show video in the corners.
      expect(_classify(frame.at(0.01, 0.02)), _Hue.red, reason: 'top-left px');
      expect(
        _classify(frame.at(0.99, 0.98)),
        _Hue.yellow,
        reason: 'bottom-right px',
      );
    });

    testWidgets('a positioned overlay keeps its box', (_) async {
      // 200x100 at (100, 50) in the composition; halved by the export, so the
      // box is x 50..150, y 25..75 of a 640x360 frame. The cap rasters it at
      // 100x50 and hands Media3 2x back on both axes — a scale applied about
      // anything but the overlay centre moves this box.
      final overlay = ImageLayer(
        image: EditorLayerImage.memory(await _solidImage(200, 100)),
        offset: const Offset(100, 50),
        size: const Size(200, 100),
      );

      final frame = await renderAndDecode([
        overlay,
      ], output: const Size(640, 360));
      final box = _boundsOf(frame);

      expect(box, isNotNull, reason: 'the overlay is not in the frame at all');
      _expectBox(box!, left: 50, top: 25, right: 150, bottom: 75);
    });

    testWidgets('a thin overlay is not squashed by the cap', (_) async {
      // The cap rounds each axis to a whole pixel on its own, so the two axes
      // do not land on the same fraction of what they asked for: 7x600 halves
      // to 4x300, which needs 1.75x back across and 2x down. Undoing both with
      // the width's factor renders this 262 output pixels tall instead of 300.
      final overlay = ImageLayer(
        image: EditorLayerImage.memory(await _solidImage(7, 600)),
        offset: const Offset(100, 60),
        size: const Size(7, 600),
      );

      final frame = await renderAndDecode([
        overlay,
      ], output: const Size(640, 360));
      final box = _boundsOf(frame);

      expect(box, isNotNull, reason: 'the overlay is not in the frame at all');
      // Centre stays at composition (103.5, 360) → output (51.75, 180), and the
      // 600-tall layer covers 300 output rows around it. A shared factor would
      // cover 262 of them, so the top and bottom edges land 19 pixels off.
      _expectBox(box!, left: 50, top: 30, right: 53, bottom: 330);
    });

    testWidgets('a rotated overlay stays centred on its anchor', (_) async {
      // A square rotated 45° grows its bounding box by sqrt(2), symmetrically
      // about the centre the layer was anchored at. The corners of that box
      // fall outside the diamond, so they must show video.
      final overlay = ImageLayer(
        image: EditorLayerImage.memory(await _solidImage(200, 200)),
        offset: const Offset(540, 260),
        size: const Size(200, 200),
        rotation: math.pi / 4,
      );

      final frame = await renderAndDecode([
        overlay,
      ], output: const Size(640, 360));
      final box = _boundsOf(frame);

      expect(box, isNotNull, reason: 'the overlay is not in the frame at all');
      // Composition centre (640, 360) → output (320, 180); 200 * sqrt(2) / 2
      // ≈ 141 output pixels across, so 71 either side of that centre.
      _expectBox(
        box!,
        left: 249,
        top: 109,
        right: 391,
        bottom: 251,
        tolerance: 10,
      );
      expect(
        _isSolid(frame.at(0.5, 0.5)),
        isTrue,
        reason: 'the centre of a rotated square is still the square',
      );
      expect(
        _isSolid(frame.at(250 / 640, 110 / 360)),
        isFalse,
        reason: 'the corner of the bounding box is outside the diamond',
      );
    });

    testWidgets('a cropped-along overlay keeps its full resolution', (_) async {
      // withCropping lays the overlay out before the crop, but only the crop
      // rectangle is scaled into the output — 160x90 out of 1280x720, into a
      // 160x90 export, so nothing is downscaled at all and the cap must be 1.
      // Read off the full composition instead it caps to an eighth.
      //
      // Placement survives either way: a smaller raster comes with a larger
      // compensating scale, so the box lands where it should and only its
      // resolution differs. What cannot survive an eighth is 4-pixel stripes,
      // so this asserts the detail rather than the geometry the other tests
      // already cover. The reduction is deliberately far past the pattern's
      // own pitch: a factor that lands on it can round-trip a stripe exactly.
      final overlay = ImageLayer(
        image: EditorLayerImage.memory(await _stripedImage(120, 60)),
        offset: const Offset(580, 330),
        size: const Size(120, 60),
      );

      final frame = await renderAndDecode(
        [overlay],
        output: const Size(160, 90),
        withCropping: true,
        transform: const ExportTransform(
          width: 160,
          height: 90,
          x: 560,
          y: 315,
        ),
      );

      // The overlay covers x 20..140, y 15..75 of the crop; sample inside.
      expect(
        _rowContrast(frame, 45, 30, 130),
        greaterThan(120),
        reason:
            'the stripes were averaged away by a raster cap that should '
            'not have applied here',
      );
    });

    testWidgets('a stretched overlay cropped along keeps its full resolution', (
      _,
    ) async {
      // The same crop, under a layer laid out over the whole composition —
      // the shape of every drawing stroke. The raster budget is measured
      // against the composition the layer covers, not the 160x90 the crop
      // keeps of it; four crop rectangles would hold a 1280x720 stroke to a
      // quarter on each axis. Two-pixel stripes so that quarter lands a whole
      // period on one raster pixel and averages it to grey, where a four-pixel
      // stripe can round-trip a bilinear quarter exactly.
      final overlay = ImageLayer(
        image: EditorLayerImage.memory(
          await _stripedImage(1280, 720, stripe: 2),
        ),
      );

      final frame = await renderAndDecode(
        [overlay],
        output: const Size(160, 90),
        withCropping: true,
        transform: const ExportTransform(
          width: 160,
          height: 90,
          x: 560,
          y: 315,
        ),
      );

      expect(
        _rowContrast(frame, 45, 10, 150),
        greaterThan(120),
        reason:
            'the stripes were averaged away by a raster budget measured '
            'against the crop instead of the composition',
      );
    });

    testWidgets('an overlay far larger than the frame keeps its centre', (
      _,
    ) async {
      // The shape behind the fatal OOMs: a sticker pinched far past the
      // canvas, laid out at 5x the composition on each axis — 25x its area —
      // so only the middle fifth is ever in the frame. The raster budget holds
      // it to four frames' worth of pixels and hands the rest back as an
      // overlay scale of its own; that scale, like the ratio cap's, has to be
      // applied about the overlay centre or the quadrants slide out of frame.
      final overlay = ImageLayer(
        image: EditorLayerImage.memory(await _quadrantImage()),
        offset: const Offset(-2560, -1440),
        size: const Size(6400, 3600),
      );

      final frame = await renderAndDecode([
        overlay,
      ], output: const Size(640, 360));

      // The overlay's centre is the composition centre, so the frame sits on
      // the meeting point of the four quadrants.
      expect(_classify(frame.at(0.25, 0.25)), _Hue.red, reason: 'top left');
      expect(_classify(frame.at(0.75, 0.25)), _Hue.green, reason: 'top right');
      expect(_classify(frame.at(0.25, 0.75)), _Hue.blue, reason: 'bottom left');
      expect(
        _classify(frame.at(0.75, 0.75)),
        _Hue.yellow,
        reason: 'bottom right',
      );
      // Every frame pixel is inside the overlay; video showing anywhere means
      // the compensating scale fell short.
      expect(_classify(frame.at(0.01, 0.02)), _Hue.red, reason: 'top-left px');
      expect(
        _classify(frame.at(0.99, 0.98)),
        _Hue.yellow,
        reason: 'bottom-right px',
      );
    });

    testWidgets('many layers render at a downscaled output', (_) async {
      // The shape of the reported crash: one layer per drawing stroke, every
      // one of them full-frame. Reproducing the OutOfMemoryError itself needs a
      // 4K source — the bundled assets top out at 720p, where the per-layer
      // buffers are far too small to reach the growth limit. What this does
      // cover is that the capped path survives the layer count and still
      // composites, which is where a per-layer arithmetic slip would show.
      final image = EditorLayerImage.memory(await _quadrantImage());
      final layers = List.generate(40, (_) => ImageLayer(image: image));

      final frame = await renderAndDecode(layers, output: const Size(640, 360));

      expect(_classify(frame.at(0.25, 0.25)), _Hue.red);
      expect(_classify(frame.at(0.75, 0.75)), _Hue.yellow);
    });
  });

  /// Static layers in a row that share a time range are drawn into one image,
  /// so memory stays flat however many stickers a video carries. Each of them
  /// has to land exactly where it does when it is drawn on its own: these
  /// repeat the single-layer cases above next to a transparent layer, which
  /// puts them on that path.
  group('Static layers drawn as one image', () {
    late EditorLayerImage transparent;

    setUpAll(() async {
      transparent = EditorLayerImage.memory(await _encode(4, 4, (_) {}));
    });

    testWidgets('a positioned layer keeps its box', (_) async {
      final frame = await renderAndDecode([
        ImageLayer(image: transparent),
        ImageLayer(
          image: EditorLayerImage.memory(await _solidImage(200, 100)),
          offset: const Offset(100, 50),
          size: const Size(200, 100),
        ),
      ], output: const Size(640, 360));
      final box = _boundsOf(frame);

      expect(box, isNotNull, reason: 'the layer is not in the frame at all');
      _expectBox(box!, left: 50, top: 25, right: 150, bottom: 75);
    });

    testWidgets('a turned layer stays centred on its anchor', (_) async {
      final frame = await renderAndDecode([
        ImageLayer(
          image: EditorLayerImage.memory(await _solidImage(200, 200)),
          offset: const Offset(540, 260),
          size: const Size(200, 200),
          rotation: math.pi / 4,
        ),
        ImageLayer(image: transparent),
      ], output: const Size(640, 360));
      final box = _boundsOf(frame);

      expect(box, isNotNull, reason: 'the layer is not in the frame at all');
      _expectBox(
        box!,
        left: 249,
        top: 109,
        right: 391,
        bottom: 251,
        tolerance: 10,
      );
      expect(
        _isSolid(frame.at(250 / 640, 110 / 360)),
        isFalse,
        reason: 'the corner of the bounding box is outside the diamond',
      );
    });

    testWidgets('a later layer is drawn over an earlier one', (_) async {
      final quadrants = EditorLayerImage.memory(await _quadrantImage());
      final box = ImageLayer(
        image: EditorLayerImage.memory(await _solidImage(200, 100)),
        offset: const Offset(100, 50),
        size: const Size(200, 100),
      );

      final over = await renderAndDecode([
        ImageLayer(image: quadrants),
        box,
      ], output: const Size(640, 360));
      final under = await renderAndDecode([
        box,
        ImageLayer(image: quadrants),
      ], output: const Size(640, 360));

      expect(_isSolid(over.at(100 / 640, 50 / 360)), isTrue);
      expect(_classify(over.at(0.75, 0.75)), _Hue.yellow);
      expect(_isSolid(under.at(100 / 640, 50 / 360)), isFalse);
      expect(_classify(under.at(100 / 640, 50 / 360)), _Hue.red);
    });

    testWidgets('layers show only over their time range', (_) async {
      final quadrants = EditorLayerImage.memory(await _quadrantImage());
      List<ImageLayer> shownFrom(Duration start, Duration end) => [
        ImageLayer(image: transparent, startTime: start, endTime: end),
        ImageLayer(image: quadrants, startTime: start, endTime: end),
      ];

      final shown = await renderAndDecode(
        shownFrom(
          const Duration(milliseconds: 500),
          const Duration(seconds: 2),
        ),
        output: const Size(640, 360),
      );
      final hidden = await renderAndDecode(
        shownFrom(
          const Duration(milliseconds: 1500),
          const Duration(seconds: 2),
        ),
        output: const Size(640, 360),
      );

      expect(_classify(shown.at(0.25, 0.25)), _Hue.red);
      expect(_classify(shown.at(0.25, 0.75)), _Hue.blue);
      // Checked where the footage carries none of the quadrant colours.
      expect(_classify(hidden.at(0.25, 0.25)), _Hue.other);
      expect(_classify(hidden.at(0.25, 0.75)), _Hue.other);
    });

    testWidgets('a wide-gamut image keeps its colours', (_) async {
      // A teal tagged as Display P3, as a photo from a phone gallery is.
      // Converted into sRGB its red channel drops from 60 to 0. Drawn as one
      // image with other layers, it has to keep the colours it has on its own.
      final layer = ImageLayer(
        image: EditorLayerImage.memory(_displayP3Png(200, 100, 60, 200, 200)),
        offset: const Offset(100, 50),
        size: const Size(200, 100),
      );

      final alone = await renderAndDecode([
        layer,
      ], output: const Size(640, 360));
      final drawnTogether = await renderAndDecode([
        ImageLayer(image: transparent),
        layer,
      ], output: const Size(640, 360));

      final expected = alone.at(100 / 640, 50 / 360);
      final actual = drawnTogether.at(100 / 640, 50 / 360);
      for (var channel = 0; channel < 3; channel++) {
        expect(
          actual[channel],
          closeTo(expected[channel], 8),
          reason: 'drawn together $actual, drawn alone $expected',
        );
      }
    });
  });

  /// Static layers in a row over different time ranges are drawn by one
  /// overlay, slice by slice: each slice is drawn as it comes on screen, on
  /// top of the one before when it only adds layers. Every check samples one
  /// frame per slice, well inside it.
  group('Static layers over different time ranges', () {
    const output = Size(640, 360);
    const ms = Duration(milliseconds: 1);
    late List<_Frame> footage;
    late EditorLayerImage red, green, blue;

    // Where each box lands in the 640x360 output; the boxes are laid out in
    // the 1280x720 composition.
    const onlyA = Offset(150 / 640, 150 / 360);
    const aUnderB = Offset(225 / 640, 160 / 360);
    const onlyB = Offset(300 / 640, 210 / 360);
    const bUnderC = Offset(325 / 640, 200 / 360);
    const onlyC = Offset(420 / 640, 230 / 360);
    const farC = Offset(475 / 640, 150 / 360);

    const times = [350, 700, 1100, 1400, 1750, 300, 900, 1500];

    ImageLayer box(
      EditorLayerImage image,
      Offset offset,
      int startMs,
      int endMs,
    ) => ImageLayer(
      image: image,
      offset: offset,
      size: const Size(300, 200),
      startTime: ms * startMs,
      endTime: ms * endMs,
    );

    /// Whether [frame] shows the video at [at], as the export without any
    /// layer does.
    void expectFootage(_Frame frame, int time, Offset at, String what) {
      final got = frame.at(at.dx, at.dy);
      final want = footage[times.indexOf(time)].at(at.dx, at.dy);
      final diff =
          (got[0] - want[0]).abs() +
          (got[1] - want[1]).abs() +
          (got[2] - want[2]).abs();
      expect(
        diff,
        lessThan(60),
        reason: '$what at ${time}ms: expected the video $want, got $got',
      );
    }

    setUpAll(() async {
      red = EditorLayerImage.memory(await _colorImage(300, 200, 0xFFFF0000));
      green = EditorLayerImage.memory(await _colorImage(300, 200, 0xFF00FF00));
      blue = EditorLayerImage.memory(await _colorImage(300, 200, 0xFF0000FF));
      footage = await renderAndDecodeAt(
        const [],
        output: output,
        at: [for (final t in times) ms * t],
      );
    });

    testWidgets('each slice shows the layers of its time', (_) async {
      // A, then A under B, then B, then nothing, then C.
      final frames = await renderAndDecodeAt(
        [
          box(red, const Offset(200, 200), 200, 900),
          box(green, const Offset(400, 250), 500, 1300),
          box(blue, const Offset(800, 200), 1500, 2000),
        ],
        output: output,
        at: [for (final t in times.take(5)) ms * t],
      );

      expect(_classify(frames[0].at(onlyA.dx, onlyA.dy)), _Hue.red);
      expect(_classify(frames[0].at(aUnderB.dx, aUnderB.dy)), _Hue.red);
      expectFootage(frames[0], 350, onlyB, 'B before it starts');

      expect(_classify(frames[1].at(onlyA.dx, onlyA.dy)), _Hue.red);
      expect(_classify(frames[1].at(aUnderB.dx, aUnderB.dy)), _Hue.green);
      expect(_classify(frames[1].at(onlyB.dx, onlyB.dy)), _Hue.green);

      expectFootage(frames[2], 1100, onlyA, 'A after it ends');
      expect(_classify(frames[2].at(aUnderB.dx, aUnderB.dy)), _Hue.green);
      expect(_classify(frames[2].at(onlyB.dx, onlyB.dy)), _Hue.green);

      for (final (point, what) in [(onlyA, 'A'), (onlyB, 'B'), (farC, 'C')]) {
        expectFootage(frames[3], 1400, point, '$what in the gap');
      }

      expectFootage(frames[4], 1750, onlyA, 'A after the gap');
      expectFootage(frames[4], 1750, onlyB, 'B after the gap');
      expect(_classify(frames[4].at(farC.dx, farC.dy)), _Hue.blue);
    });

    testWidgets('layers that build up stay in order', (_) async {
      // A for the whole clip, then B over it, then C over B: each slice is
      // drawn on top of the one before.
      final frames = await renderAndDecodeAt(
        [
          box(red, const Offset(200, 200), 0, 2000),
          box(green, const Offset(400, 250), 600, 2000),
          box(blue, const Offset(600, 300), 1200, 2000),
        ],
        output: output,
        at: [for (final t in times.skip(5)) ms * t],
      );

      expect(_classify(frames[0].at(onlyA.dx, onlyA.dy)), _Hue.red);
      expect(_classify(frames[0].at(aUnderB.dx, aUnderB.dy)), _Hue.red);
      expectFootage(frames[0], 300, bUnderC, 'B before it starts');

      expect(_classify(frames[1].at(onlyA.dx, onlyA.dy)), _Hue.red);
      expect(_classify(frames[1].at(aUnderB.dx, aUnderB.dy)), _Hue.green);
      expect(_classify(frames[1].at(bUnderC.dx, bUnderC.dy)), _Hue.green);
      expectFootage(frames[1], 900, onlyC, 'C before it starts');

      expect(_classify(frames[2].at(onlyA.dx, onlyA.dy)), _Hue.red);
      expect(_classify(frames[2].at(aUnderB.dx, aUnderB.dy)), _Hue.green);
      expect(_classify(frames[2].at(bUnderC.dx, bUnderC.dy)), _Hue.blue);
      expect(_classify(frames[2].at(onlyC.dx, onlyC.dy)), _Hue.blue);
    });
  });
}

// ---------------------------------------------------------------------------
// Overlay images.
// ---------------------------------------------------------------------------

/// An opaque magenta rectangle — a hue the source footage does not carry, so
/// [_isSolid] can tell overlay from video without knowing the content.
Future<Uint8List> _solidImage(int width, int height) =>
    _colorImage(width, height, 0xFFFF00FF);

/// An opaque rectangle of one [color].
Future<Uint8List> _colorImage(int width, int height, int color) =>
    _encode(width, height, (canvas) {
      canvas.drawRect(
        ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
        ui.Paint()..color = ui.Color(color),
      );
    });

/// Four saturated quadrants: red, green, blue, yellow clockwise from top left.
/// Stretched over the frame they report coverage and placement at once.
Future<Uint8List> _quadrantImage({int size = 200}) =>
    _encode(size, size, (canvas) {
      final half = size / 2;
      void quad(double x, double y, int color) => canvas.drawRect(
        ui.Rect.fromLTWH(x, y, half, half),
        ui.Paint()..color = ui.Color(color),
      );
      quad(0, 0, 0xFFFF0000);
      quad(half, 0, 0xFF00FF00);
      quad(0, half, 0xFF0000FF);
      quad(half, half, 0xFFFFFF00);
    });

/// Opaque black with vertical white stripes [stripe] pixels wide.
///
/// A pattern rather than a colour: it survives a 1:1 export and is averaged to
/// flat grey by a raster cap, so [_rowContrast] reads off whether one hit.
Future<Uint8List> _stripedImage(int width, int height, {int stripe = 4}) =>
    _encode(width, height, (canvas) {
      final w = width.toDouble(), h = height.toDouble();
      canvas.drawRect(
        ui.Rect.fromLTWH(0, 0, w, h),
        ui.Paint()..color = const ui.Color(0xFF000000),
      );
      final white = ui.Paint()..color = const ui.Color(0xFFFFFFFF);
      for (var x = 0; x < width; x += stripe * 2) {
        canvas.drawRect(
          ui.Rect.fromLTWH(x.toDouble(), 0, stripe.toDouble(), h),
          white,
        );
      }
    });

/// A [width] x [height] PNG of one opaque colour whose `cHRM` chunk tags it
/// with the Display P3 primaries, so a decoder that manages colour reads its
/// values as P3 rather than sRGB.
Uint8List _displayP3Png(int width, int height, int r, int g, int b) {
  final rows = BytesBuilder();
  for (var y = 0; y < height; y++) {
    rows.addByte(0); // No filter.
    for (var x = 0; x < width; x++) {
      rows
        ..addByte(r)
        ..addByte(g)
        ..addByte(b);
    }
  }
  // White point, red, green and blue, as x and y times 100 000.
  const primaries = [31270, 32900, 68000, 32000, 26500, 69000, 15000, 6000];
  final chromaticities = ByteData(primaries.length * 4);
  for (var i = 0; i < primaries.length; i++) {
    chromaticities.setUint32(i * 4, primaries[i]);
  }
  final header = ByteData(13)
    ..setUint32(0, width)
    ..setUint32(4, height)
    ..setUint8(8, 8) // Bits per channel.
    ..setUint8(9, 2); // RGB.
  final png = BytesBuilder()
    ..add(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    ..add(_pngChunk('IHDR', header.buffer.asUint8List()))
    ..add(_pngChunk('cHRM', chromaticities.buffer.asUint8List()))
    ..add(_pngChunk('IDAT', zlib.encode(rows.takeBytes())))
    ..add(_pngChunk('IEND', const []));
  return png.takeBytes();
}

/// One PNG chunk: the length of [data], [type], [data] and the CRC-32 of
/// [type] and [data].
List<int> _pngChunk(String type, List<int> data) {
  final body = [...type.codeUnits, ...data];
  var crc = 0xFFFFFFFF;
  for (final byte in body) {
    crc ^= byte;
    for (var bit = 0; bit < 8; bit++) {
      crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB88320 : crc >> 1;
    }
  }
  final length = ByteData(4)..setUint32(0, data.length);
  final checksum = ByteData(4)..setUint32(0, crc ^ 0xFFFFFFFF);
  return [
    ...length.buffer.asUint8List(),
    ...body,
    ...checksum.buffer.asUint8List(),
  ];
}

Future<Uint8List> _encode(
  int width,
  int height,
  void Function(ui.Canvas) draw,
) async {
  final recorder = ui.PictureRecorder();
  draw(ui.Canvas(recorder));
  final image = await recorder.endRecording().toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}

// ---------------------------------------------------------------------------
// Frame + pixel helpers.
// ---------------------------------------------------------------------------

/// A decoded RGBA frame with pixel sampling helpers.
class _Frame {
  _Frame(this.data, this.width, this.height);

  final ByteData data;
  final int width;
  final int height;

  /// RGBA at the absolute pixel ([x], [y]).
  List<int> pixel(int x, int y) {
    final i = (y * width + x) * 4;
    return [
      data.getUint8(i),
      data.getUint8(i + 1),
      data.getUint8(i + 2),
      data.getUint8(i + 3),
    ];
  }

  /// RGBA at the relative position ([fx], [fy]) in `0..1`.
  List<int> at(double fx, double fy) => pixel(
    (fx * (width - 1)).round().clamp(0, width - 1),
    (fy * (height - 1)).round().clamp(0, height - 1),
  );
}

/// Whether a pixel is the magenta [_solidImage] draws.
///
/// Wide enough to survive the round-trip through subsampled YUV, which bleeds a
/// hue across an edge without moving it, but tight enough that only a saturated
/// magenta passes — the footage carries pinkish pixels of its own.
bool _isSolid(List<int> c) => c[0] > 170 && c[2] > 170 && c[1] < 95;

/// Rec.601 luminance of a pixel.
double _luma(List<int> c) => 0.299 * c[0] + 0.587 * c[1] + 0.114 * c[2];

/// Largest luminance swing along row [y] between [left] and [right].
///
/// Full contrast means the stripes came through; a flat row means they were
/// resampled below their own pitch and averaged out.
int _rowContrast(_Frame f, int y, int left, int right) {
  var lo = 255.0, hi = 0.0;
  for (var x = left; x <= right; x++) {
    final l = _luma(f.pixel(x, y));
    if (l < lo) lo = l;
    if (l > hi) hi = l;
  }
  return (hi - lo).round();
}

enum _Hue { red, green, blue, yellow, other }

/// Which quadrant colour a pixel carries, or [_Hue.other] for video.
_Hue _classify(List<int> c) {
  final r = c[0], g = c[1], b = c[2];
  if (r > 120 && g < 100 && b < 100) return _Hue.red;
  if (g > 110 && r < 120 && b < 120) return _Hue.green;
  if (b > 120 && r < 100 && g < 110) return _Hue.blue;
  if (r > 120 && g > 110 && b < 100) return _Hue.yellow;
  return _Hue.other;
}

/// Bounding box of the overlay in [frame], or null if it holds none.
///
/// A box rather than sample points: it reports where the overlay is *and* how
/// large, so a mispositioned overlay and a mis-scaled one fail differently.
///
/// A pixel counts only when its four neighbours match as well. The footage
/// carries scattered single pixels that pass [_isSolid] on their own, and
/// against a raw mask one of them at the frame edge decides the whole box.
/// Eroding keeps the solid block the overlay is; the box is grown back by the
/// one pixel the erosion costs it.
_Box? _boundsOf(_Frame frame) {
  bool core(int x, int y) =>
      x > 0 &&
      y > 0 &&
      x < frame.width - 1 &&
      y < frame.height - 1 &&
      _isSolid(frame.pixel(x, y)) &&
      _isSolid(frame.pixel(x - 1, y)) &&
      _isSolid(frame.pixel(x + 1, y)) &&
      _isSolid(frame.pixel(x, y - 1)) &&
      _isSolid(frame.pixel(x, y + 1));

  var left = frame.width, top = frame.height, right = -1, bottom = -1;
  for (var y = 0; y < frame.height; y++) {
    for (var x = 0; x < frame.width; x++) {
      if (!core(x, y)) continue;
      if (x < left) left = x;
      if (x > right) right = x;
      if (y < top) top = y;
      if (y > bottom) bottom = y;
    }
  }
  return right < 0 ? null : _Box(left - 1, top - 1, right + 1, bottom + 1);
}

class _Box {
  _Box(this.left, this.top, this.right, this.bottom);

  final int left, top, right, bottom;

  @override
  String toString() =>
      'l=$left t=$top r=$right b=$bottom '
      '(${right - left + 1}x${bottom - top + 1})';
}

void _expectBox(
  _Box box, {
  required int left,
  required int top,
  required int right,
  required int bottom,
  int tolerance = 6,
}) {
  expect(box.left, closeTo(left, tolerance), reason: 'left edge — box is $box');
  expect(box.top, closeTo(top, tolerance), reason: 'top edge — box is $box');
  expect(
    box.right,
    closeTo(right, tolerance),
    reason: 'right edge — box is $box',
  );
  expect(
    box.bottom,
    closeTo(bottom, tolerance),
    reason: 'bottom edge — box is $box',
  );
}
