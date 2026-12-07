import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '/core/models/image/layer_shape_mask_model.dart';
import '/core/models/video/video_effect_frame_model.dart';
import '/core/models/video/video_effect_model.dart';
import '../utils/shape_mask_matte.dart';
import '../utils/video_effect_mask_groups.dart';

/// Shows [child] with [effects] applied, the way an export renders them.
///
/// [child] is usually the video player. For every [position] the preview
/// draws the same frame of each effect the native renderer draws at that
/// time, so what the preview shows is what the file will contain.
///
/// The preview needs Impeller: on another backend, or while the shaders are
/// still loading, [child] is shown unchanged. The effects still apply to the
/// export. Check [isSupported] to tell the user.
///
/// A glow is screened over [child] through a [BackdropFilter], blurred with
/// Flutter's own Gaussian, which stays close to the export's blur but not
/// pixel-exact. It glows from whatever is painted within the preview's
/// bounds, so a [child] that leaves some of them transparent lets what lies
/// behind it glow too; give it the video's aspect ratio.
///
/// ```dart
/// VideoEffectPreview(
///   effects: const [VideoEffect.vhs(intensity: 0.6)],
///   position: playbackPosition,
///   child: videoPlayer,
/// )
/// ```
class VideoEffectPreview extends StatefulWidget {
  /// Creates a preview of [effects] over [child].
  const VideoEffectPreview({
    super.key,
    required this.effects,
    required this.position,
    required this.child,
    this.videoDuration,
  });

  /// The effects to show, with their time ranges on the same timeline as
  /// [position].
  final List<VideoEffect> effects;

  /// The playhead. Animated effects advance as it moves.
  final ValueListenable<Duration> position;

  /// The widget the effects are applied to.
  final Widget child;

  /// Where the video ends, on the same timeline as [position].
  ///
  /// An effect without an [VideoEffect.endTime] fades out towards it, as the
  /// export fades it out towards the end of the rendered video. Without it,
  /// such an effect does not fade out in the preview. Pass the length of the
  /// timeline the export renders, after its trim and speed changes.
  final Duration? videoDuration;

  /// Whether this renderer can show the preview.
  ///
  /// `ImageFilter.shader` is Impeller-only; on Skia, and on Android's Impeller
  /// OpenGLES fallback, it is unavailable and [child] shows unchanged.
  static bool get isSupported => ui.ImageFilter.isShaderFilterSupported;

  /// Loads the preview shaders ahead of the first preview, so the first frames
  /// do not show the video without its effect. Safe to call repeatedly.
  ///
  /// Completes with `false` when the shaders cannot be used here.
  static Future<bool> precache() => _VideoEffectShader.ensureLoaded();

  @override
  State<VideoEffectPreview> createState() => _VideoEffectPreviewState();
}

class _VideoEffectPreviewState extends State<VideoEffectPreview> {
  /// Stands in for the shader filter while it is disabled, so the widget type
  /// in the tree never changes and the video player is never remounted.
  static final ui.ImageFilter _identity = ui.ImageFilter.matrix(
    Float64List.fromList([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]),
  );

  /// The longest side of a mask's matte, in pixels. A matte is a soft shape
  /// stretched over the preview, so more detail would not show.
  static const _matteResolution = 512;

  /// Keeps [VideoEffectPreview.child] mounted when a mask comes or goes and
  /// with it a layer of the preview, which moves the child deeper or higher
  /// in the tree.
  final _childKey = GlobalKey();

  /// One layer per [VideoEffectMaskGroup], the unmasked one first; see
  /// [videoEffectMaskGroupsOf].
  List<_GroupLayer> _layers = [_GroupLayer()];

  /// The size the preview was laid out at, which a mask's matte takes its
  /// proportions from; `null` before the first layout.
  Size? _size;

  @override
  void initState() {
    super.initState();
    widget.position.addListener(_update);
    _update(rebuild: false);
  }

  @override
  void didUpdateWidget(VideoEffectPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.position != widget.position) {
      oldWidget.position.removeListener(_update);
      widget.position.addListener(_update);
    }
    if (oldWidget.position != widget.position ||
        oldWidget.videoDuration != widget.videoDuration ||
        !listEquals(oldWidget.effects, widget.effects)) {
      _update(rebuild: false);
    }
  }

  @override
  void dispose() {
    widget.position.removeListener(_update);
    for (final layer in _layers) {
      layer.release();
    }
    super.dispose();
  }

  /// Whether this state already waits for the shader, so a playing video
  /// does not queue one wait per position update. Stays set after a failed
  /// load, which is not retried.
  bool _awaitingProgram = false;

  /// Resolves the frame and the mask of every group at the current position
  /// and swaps the shaders of those that changed. [rebuild] is false where a
  /// build follows anyway.
  void _update({bool rebuild = true}) {
    final position = widget.position.value;
    final groups = videoEffectMaskGroupsOf(widget.effects);
    final frames = [
      for (final group in groups)
        VideoEffect.resolve(
          group.effects,
          position,
          videoDuration: widget.videoDuration,
        ),
    ];

    var changed = false;
    if (groups.length != _layers.length) {
      final kept = math.min(groups.length, _layers.length);
      for (final layer in _layers.skip(kept)) {
        layer.release();
      }
      _layers = [
        ..._layers.take(kept),
        for (var i = kept; i < groups.length; i++) _GroupLayer(),
      ];
      changed = true;
    }

    if (frames.any((frame) => !frame.isIdentity)) {
      final program = _VideoEffectShader.programOrNull;
      final glowProgram = _VideoEffectShader.glowProgramOrNull;
      final matteProgram = _VideoEffectShader.matteProgramOrNull;
      if (program == null || glowProgram == null || matteProgram == null) {
        if (changed && rebuild) _markNeedsBuild();
        if (_awaitingProgram) return;
        _awaitingProgram = true;
        _VideoEffectShader.ensureLoaded().then((loaded) {
          if (!loaded || !mounted) return;
          _awaitingProgram = false;
          _update();
        });
        return;
      }
      for (var i = 0; i < groups.length; i++) {
        final mask = groups[i].mask;
        changed |= _layers[i].update(
          frames[i],
          mask == null
              ? null
              : layerShapeMaskAt(mask, position - groups[i].origin),
          matteSize: _matteSize,
          program: program,
          glowProgram: glowProgram,
          matteProgram: matteProgram,
        );
      }
    } else {
      for (final layer in _layers) {
        changed |= layer.clear();
      }
    }
    if (changed && rebuild) _markNeedsBuild();
  }

  /// The size of a mask's matte for the preview's current size, or `null`
  /// before the preview was laid out.
  Size? get _matteSize {
    final size = _size;
    if (size == null || size.isEmpty) return null;
    final scale = _matteResolution / size.longestSide;
    return Size(
      math.max(1, (size.width * scale).round()).toDouble(),
      math.max(1, (size.height * scale).round()).toDouble(),
    );
  }

  void _onLaidOut(Size size) {
    if (!mounted || size == _size) return;
    _size = size;
    _update();
  }

  /// Rebuilds, or schedules the rebuild when the position changed while the
  /// tree is being built, as a player driven by another widget's build can.
  void _markNeedsBuild() {
    if (!mounted) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
    } else {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    Widget layered = KeyedSubtree(key: _childKey, child: widget.child);
    for (final (index, layer) in _layers.indexed) {
      layered = _GroupView(
        key: ValueKey(index),
        filter: layer.filter,
        glowShader: layer.glowShader,
        glowMatteShader: layer.glowMatteShader,
        isolation: layer.isolation,
        glowRadius: layer.frame.glowRadius,
        child: layered,
      );
    }
    return _SizeReporter(onLaidOut: _onLaidOut, child: layered);
  }
}

/// The shaders that draw one [VideoEffectMaskGroup], and the matte of its
/// mask.
class _GroupLayer {
  /// The opaque image an effect over the whole frame takes as its matte, so
  /// it shows everywhere.
  static final ui.Image _opaque = () {
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawPaint(Paint()..color = const Color(0xFFFFFFFF));
    final picture = recorder.endRecording();
    try {
      return picture.toImageSync(1, 1);
    } finally {
      picture.dispose();
    }
  }();

  VideoEffectFrame frame = VideoEffectFrame.none;

  /// The mask as it shows, without keyframes, or `null` for none.
  LayerShapeMask? mask;

  Size? matteSize;
  ui.Image? matte;
  ui.FragmentShader? shader;
  ui.ImageFilter? filter;

  /// The glow's bright pass, while the frame glows.
  ui.FragmentShader? glowShader;

  /// Limits the glow to the mask, while a masked frame glows.
  ui.FragmentShader? glowMatteShader;

  /// Draws the group's picture as it is, into a layer of its own, while a
  /// masked frame glows; see [_GroupView.isolation].
  ui.FragmentShader? isolationShader;
  ui.ImageFilter? isolation;

  bool get _hasShader => shader != null || glowShader != null;

  /// Shows [frame] through [mask], at its state at the playhead, drawn at
  /// [matteSize]; returns whether anything the preview shows changed.
  ///
  /// A masked frame shows nothing until the preview has a size to draw the
  /// mask at.
  bool update(
    VideoEffectFrame frame,
    LayerShapeMask? mask, {
    required Size? matteSize,
    required ui.FragmentProgram program,
    required ui.FragmentProgram glowProgram,
    required ui.FragmentProgram matteProgram,
  }) {
    final matteChanged =
        mask != this.mask ||
        (mask != null && matteSize != this.matteSize) ||
        (mask != null && matte == null);
    if (frame == this.frame &&
        !matteChanged &&
        _hasShader == !frame.isIdentity) {
      return false;
    }
    if (frame.isIdentity || (mask != null && matteSize == null)) {
      final had = _hasShader;
      this.frame = frame;
      this.mask = mask;
      // The matte of another mask must not show once this one does.
      if (matteChanged) _replaceMatte(null, null);
      _replaceShader(null);
      _replaceGlowShader(null);
      _replaceGlowMatteShader(null);
      _replaceIsolation(null);
      return had;
    }

    final previous = this.frame;
    this.frame = frame;
    this.mask = mask;
    if (mask == null) {
      _replaceMatte(null, null);
    } else if (matteChanged) {
      _replaceMatte(
        renderShapeMaskMatte(
          mask,
          Duration.zero,
          width: matteSize!.width.toInt(),
          height: matteSize.height.toInt(),
        ),
        matteSize,
      );
    }
    final matteImage = matte ?? _opaque;

    // A frame that only glows skips the effect shader, which would leave the
    // picture as it is.
    _replaceShader(
      _withoutGlow(frame).isIdentity
          ? null
          : _VideoEffectShader.build(program, frame, matteImage),
    );
    if (frame.glow <= 0) {
      _replaceGlowShader(null);
      _replaceGlowMatteShader(null);
      _replaceIsolation(null);
      return true;
    }
    if (glowShader == null ||
        frame.glow != previous.glow ||
        frame.glowThreshold != previous.glowThreshold) {
      _replaceGlowShader(_VideoEffectShader.buildGlow(glowProgram, frame));
    }
    if (mask == null) {
      _replaceGlowMatteShader(null);
      _replaceIsolation(null);
      return true;
    }
    if (glowMatteShader == null || matteChanged) {
      _replaceGlowMatteShader(
        _VideoEffectShader.buildMatte(matteProgram, matteImage),
      );
    }
    // The matte shader with an opaque matte leaves the picture as it is.
    if (isolationShader == null) {
      _replaceIsolation(_VideoEffectShader.buildMatte(matteProgram, _opaque));
    }
    return true;
  }

  /// Shows nothing; returns whether it showed anything.
  bool clear() {
    final had = _hasShader;
    frame = VideoEffectFrame.none;
    mask = null;
    _replaceShader(null);
    _replaceGlowShader(null);
    _replaceGlowMatteShader(null);
    _replaceIsolation(null);
    _replaceMatte(null, null);
    return had;
  }

  /// Releases everything, once the frame that used it has been built.
  void release() {
    clear();
  }

  /// [frame] without its glow, the last three values of its table.
  static VideoEffectFrame _withoutGlow(VideoEffectFrame frame) {
    if (frame.glow <= 0) return frame;
    final values = frame.toList()
      ..fillRange(VideoEffectFrame.stride - 3, VideoEffectFrame.stride, 0);
    return VideoEffectFrame.fromList(values);
  }

  /// A filter that compares equal is not applied again, so every new frame
  /// gets a new shader rather than new uniforms on the old one. The old shader
  /// is released once the frame that stopped using it has been built.
  void _replaceShader(ui.FragmentShader? next) {
    final previous = shader;
    shader = next;
    filter = next == null ? null : ui.ImageFilter.shader(next);
    if (previous != null) {
      SchedulerBinding.instance.addPostFrameCallback((_) => previous.dispose());
    }
  }

  /// Like [_replaceShader], for the glow's bright pass.
  void _replaceGlowShader(ui.FragmentShader? next) {
    final previous = glowShader;
    glowShader = next;
    if (previous != null) {
      SchedulerBinding.instance.addPostFrameCallback((_) => previous.dispose());
    }
  }

  /// Like [_replaceShader], for the shader that limits the glow to the mask.
  void _replaceGlowMatteShader(ui.FragmentShader? next) {
    final previous = glowMatteShader;
    glowMatteShader = next;
    if (previous != null) {
      SchedulerBinding.instance.addPostFrameCallback((_) => previous.dispose());
    }
  }

  /// Like [_replaceShader], for the shader that isolates a masked glow.
  void _replaceIsolation(ui.FragmentShader? next) {
    final previous = isolationShader;
    isolationShader = next;
    isolation = next == null ? null : ui.ImageFilter.shader(next);
    if (previous != null) {
      SchedulerBinding.instance.addPostFrameCallback((_) => previous.dispose());
    }
  }

  /// Like [_replaceShader], for the matte the shaders read.
  void _replaceMatte(ui.Image? next, Size? size) {
    final previous = matte;
    matte = next;
    matteSize = size;
    if (previous != null) {
      SchedulerBinding.instance.addPostFrameCallback((_) => previous.dispose());
    }
  }
}

/// One group's picture over [child]: its effects through [filter], and its
/// glow screened over them.
class _GroupView extends StatelessWidget {
  const _GroupView({
    super.key,
    required this.filter,
    required this.glowShader,
    required this.glowMatteShader,
    required this.isolation,
    required this.glowRadius,
    required this.child,
  });

  final ui.ImageFilter? filter;
  final ui.FragmentShader? glowShader;
  final ui.FragmentShader? glowMatteShader;

  /// A filter that leaves the picture as it is, while a masked frame glows.
  ///
  /// A backdrop filter's shader sees the coordinates of the layer it reads
  /// from, which is whatever the preview is drawn into: the screen, a
  /// [RepaintBoundary]'s image, a larger layer. Drawn through this filter,
  /// the group gets a layer of its own, the size of the preview, so the
  /// glow's matte is stretched over the preview and nothing else.
  final ui.ImageFilter? isolation;

  final double glowRadius;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final filter = this.filter;
    final glowShader = this.glowShader;
    // The clip bounds the area the glow's backdrop filter reads and draws, so
    // it is only there while the frame glows. Every layer stays in the tree
    // while it is off, so the player is never remounted.
    return ImageFiltered(
      imageFilter: isolation ?? _VideoEffectPreviewState._identity,
      enabled: isolation != null,
      child: ClipRect(
        clipBehavior: glowShader == null ? Clip.none : Clip.hardEdge,
        child: Stack(
          alignment: Alignment.topLeft,
          fit: StackFit.passthrough,
          children: [
            ImageFiltered(
              imageFilter: filter ?? _VideoEffectPreviewState._identity,
              enabled: filter != null,
              child: child,
            ),
            Positioned.fill(
              child: LayoutBuilder(
                builder: (context, constraints) => BackdropFilter(
                  filterConfig: glowShader == null
                      ? ImageFilterConfig(_VideoEffectPreviewState._identity)
                      : _glowFilter(
                          glowShader,
                          glowMatteShader,
                          glowRadius * constraints.maxHeight,
                        ),
                  enabled: glowShader != null,
                  blendMode: BlendMode.screen,
                  child: const SizedBox.expand(),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The halo: the bright pass blurred by [sigma] logical pixels, and limited
  /// to the mask by [matteShader] when the group has one. The blur is bounded
  /// to the preview, as the export's blur is to the frame. It leaves out what
  /// lies beyond the edge where the export repeats the edge pixels, so a thin
  /// bright line right at the edge glows less than in the file.
  static ImageFilterConfig _glowFilter(
    ui.FragmentShader shader,
    ui.FragmentShader? matteShader,
    double sigma,
  ) {
    final brightPass = ImageFilterConfig(ui.ImageFilter.shader(shader));
    final halo = sigma < 0.5
        ? brightPass
        : ImageFilterConfig.compose(
            outer: ImageFilterConfig.blur(
              sigmaX: sigma,
              sigmaY: sigma,
              tileMode: ui.TileMode.clamp,
              bounded: true,
            ),
            inner: brightPass,
          );
    if (matteShader == null) return halo;
    return ImageFilterConfig.compose(
      outer: ImageFilterConfig(ui.ImageFilter.shader(matteShader)),
      inner: halo,
    );
  }
}

/// Tells [onLaidOut] the size its child was laid out at, after the frame,
/// whenever it changes.
class _SizeReporter extends SingleChildRenderObjectWidget {
  const _SizeReporter({required this.onLaidOut, super.child});

  final ValueChanged<Size> onLaidOut;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderSizeReporter(onLaidOut);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderSizeReporter renderObject,
  ) {
    renderObject.onLaidOut = onLaidOut;
  }
}

class _RenderSizeReporter extends RenderProxyBox {
  _RenderSizeReporter(this.onLaidOut);

  ValueChanged<Size> onLaidOut;
  Size? _reported;

  @override
  void performLayout() {
    super.performLayout();
    final laidOut = size;
    if (laidOut == _reported) return;
    _reported = laidOut;
    SchedulerBinding.instance.addPostFrameCallback((_) => onLaidOut(laidOut));
  }
}

/// The compiled preview shaders, `shaders/video_effect.frag`, the glow's
/// `shaders/video_effect_glow.frag` and `shaders/video_effect_matte.frag`,
/// which limits a masked glow to its shape, loaded once per process.
abstract final class _VideoEffectShader {
  static const _assetKey =
      'packages/pro_video_editor/shaders/video_effect.frag';
  static const _glowAssetKey =
      'packages/pro_video_editor/shaders/video_effect_glow.frag';
  static const _matteAssetKey =
      'packages/pro_video_editor/shaders/video_effect_matte.frag';

  static ui.FragmentProgram? _program;
  static ui.FragmentProgram? _glowProgram;
  static ui.FragmentProgram? _matteProgram;
  static Future<bool>? _loading;

  /// Set once a load failed; the assets do not change within a process, so
  /// it is not retried.
  static bool _failed = false;

  static ui.FragmentProgram? get programOrNull => _program;

  static ui.FragmentProgram? get glowProgramOrNull => _glowProgram;

  static ui.FragmentProgram? get matteProgramOrNull => _matteProgram;

  static Future<bool> ensureLoaded() {
    if (_program != null && _glowProgram != null && _matteProgram != null) {
      return SynchronousFuture(true);
    }
    if (_failed || !VideoEffectPreview.isSupported) {
      return SynchronousFuture(false);
    }
    return _loading ??= _load();
  }

  static Future<bool> _load() async {
    try {
      final programs = await Future.wait([
        ui.FragmentProgram.fromAsset(_assetKey),
        ui.FragmentProgram.fromAsset(_glowAssetKey),
        ui.FragmentProgram.fromAsset(_matteAssetKey),
      ]);
      _program = programs[0];
      _glowProgram = programs[1];
      _matteProgram = programs[2];
      return true;
    } catch (error, stackTrace) {
      _failed = true;
      FlutterError.reportError(
        FlutterErrorDetails(
          exception: error,
          stack: stackTrace,
          library: 'pro_video_editor',
          context: ErrorDescription(
            'while loading the video effect preview shaders; the preview '
            'shows the video without its effects',
          ),
        ),
      );
      return false;
    } finally {
      _loading = null;
    }
  }

  /// Limits a halo to [matte]'s shape.
  static ui.FragmentShader buildMatte(
    ui.FragmentProgram program,
    ui.Image matte,
  ) {
    // Uniforms 0 and 1 are the bound texture's size and sampler 0 the halo,
    // which the engine sets.
    return program.fragmentShader()
      ..setImageSampler(1, matte, filterQuality: ui.FilterQuality.low);
  }

  /// The glow's bright pass for [frame].
  static ui.FragmentShader buildGlow(
    ui.FragmentProgram program,
    VideoEffectFrame frame,
  ) {
    // Uniforms 0 and 1 are the bound texture's size, which the engine sets.
    return program.fragmentShader()
      ..setFloat(2, frame.glow)
      ..setFloat(3, frame.glowThreshold);
  }

  /// The effect shader for [frame], shown where [matte] is opaque.
  static ui.FragmentShader build(
    ui.FragmentProgram program,
    VideoEffectFrame frame,
    ui.Image matte,
  ) {
    // Sampler 0 is the filter input, which the engine sets; the matte is
    // stretched over it, so it is sampled smoothly.
    final shader = program.fragmentShader()
      ..setImageSampler(1, matte, filterQuality: ui.FilterQuality.low);
    // Uniforms 0 and 1 are the bound texture's size, which the engine sets.
    final values = <double>[
      frame.pixelSize,
      frame.rgbShift,
      frame.scanlines,
      frame.scanlinePeriod,
      frame.noise,
      frame.noiseCellSize,
      frame.noiseOffsetX.toDouble(),
      frame.noiseOffsetY.toDouble(),
      math.min(frame.bands.length, VideoEffectFrame.maxBands).toDouble(),
    ];
    for (var i = 0; i < VideoEffectFrame.maxBands; i++) {
      final band = i < frame.bands.length ? frame.bands[i] : null;
      values.addAll([band?.top ?? 0, band?.bottom ?? 0, band?.shift ?? 0]);
    }
    values.addAll([
      frame.sepia,
      frame.brightness,
      frame.invert,
      frame.flash,
      frame.vignette,
      frame.vignetteRadius,
      frame.zoom,
      frame.offsetX,
      frame.offsetY,
      frame.mirrorX,
      frame.mirrorY,
      frame.tiles.toDouble(),
      frame.waveAmplitude,
      frame.wavePeriod,
      frame.wavePhase,
    ]);
    for (var i = 0; i < values.length; i++) {
      shader.setFloat(2 + i, values[i]);
    }
    return shader;
  }
}
