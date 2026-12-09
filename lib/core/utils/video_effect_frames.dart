import 'dart:math' as math;
import 'dart:typed_data';

import '/core/models/video/video_effect_frame_model.dart';
import '/core/models/video/video_effect_model.dart';

/// Frames per second at which an effect's look changes.
///
/// The native renderers look an effect up at this rate, so a preview that
/// shows the frame for the same bucket shows the same picture.
const int videoEffectFrameRate = 24;

/// Buckets after which an animated effect repeats (20 seconds).
const int videoEffectCycleLength = 480;

/// The number of buckets [videoEffectFrameFor] cycles through for [type]
/// with [params].
int videoEffectCycleLengthOf(
  VideoEffectType type, {
  Map<String, double> params = const {},
}) => switch (type) {
  VideoEffectType.glitch ||
  VideoEffectType.vhs ||
  VideoEffectType.tvStatic ||
  VideoEffectType.oldFilm ||
  VideoEffectType.blockGlitch ||
  VideoEffectType.filmGrain ||
  VideoEffectType.signalInterference ||
  VideoEffectType.shake => videoEffectCycleLength,
  // Two seconds by default: the channels swap sides every second.
  VideoEffectType.rgbSplit => 2 * _rgbSplitPeriodOf(params),
  VideoEffectType.pixelPulse => _pixelPulsePeriodOf(params),
  VideoEffectType.negativeFlash => videoEffectFrameRate,
  VideoEffectType.strobe => _strobePeriodOf(params),
  VideoEffectType.zoomPulse => _zoomPulsePeriodOf(params),
  VideoEffectType.wave => _wavePeriodOf(params),
  VideoEffectType.pixelate ||
  VideoEffectType.vignette ||
  VideoEffectType.crt ||
  VideoEffectType.mirror ||
  VideoEffectType.kaleidoscope ||
  VideoEffectType.splitScreen ||
  VideoEffectType.glow => 1,
};

/// The bucket of [localTime] into [type]'s cycle with [params].
///
/// [localTime] counts from the effect's start and must not be negative.
int videoEffectBucketOf(
  VideoEffectType type,
  Duration localTime, {
  Map<String, double> params = const {},
}) {
  final bucket =
      localTime.inMicroseconds *
      videoEffectFrameRate ~/
      Duration.microsecondsPerSecond;
  return bucket % videoEffectCycleLengthOf(type, params: params);
}

/// How far an effect's fades let it through [localUs] into its window, from
/// 0 (nothing) to 1 (its full strength); see `VideoEffect.fadeIn`.
///
/// [localUs] counts from the window's start, [fadeInUs] and [fadeOutUs] are
/// the fades and [windowUs] is the window's length, all in microseconds.
/// Negative fades count as none. Without a window that has a length, there is
/// no end to fade out towards, so only [fadeInUs] applies. Fades longer than
/// the window together shrink in proportion until they fit it. Each fade
/// follows a smoothstep, `x * x * (3 - 2 * x)`.
///
/// Exactly 1 without fades and between them. The native renderers run the
/// same arithmetic in the same order, so the export fades every frame as the
/// preview does.
double videoEffectFadeAt(
  int localUs, {
  int fadeInUs = 0,
  int fadeOutUs = 0,
  int? windowUs,
}) {
  var fadeIn = math.max(0, fadeInUs).toDouble();
  var fadeOut = math.max(0, fadeOutUs).toDouble();
  final window = windowUs?.toDouble();
  if (window == null || window <= 0) {
    fadeOut = 0;
  } else if (fadeIn + fadeOut > window) {
    final scale = window / (fadeIn + fadeOut);
    fadeIn *= scale;
    fadeOut *= scale;
  }
  if (fadeIn <= 0 && fadeOut <= 0) return 1;
  final t = localUs.toDouble();
  var x = 1.0;
  if (fadeIn > 0) x = math.min(x, t / fadeIn);
  if (fadeOut > 0) x = math.min(x, (window! - t) / fadeOut);
  x = math.min(math.max(x, 0.0), 1.0);
  return x * x * (3 - 2 * x);
}

/// Steps a second on which a triggered effect's hits start.
///
/// Every trigger lands on the nearest step, and the native renderers look a
/// triggered effect up at this rate, so a hit starts within half a step
/// (about 4 ms) of its trigger. Its animation still advances by buckets of
/// [videoEffectFrameRate].
const int videoEffectTriggerFrameRate = 120;

/// Trigger steps in one bucket.
const int _stepsPerBucket = videoEffectTriggerFrameRate ~/ videoEffectFrameRate;

/// Whether a render draws [effect] at all: it leaves out an effect without
/// intensity, and one whose [VideoEffect.triggers] all lie outside its time
/// range.
bool videoEffectIsDrawn(VideoEffect effect) =>
    effect.intensity > 0 &&
    (effect.triggers.isEmpty ||
        videoEffectTriggerSteps(
          effect.triggers,
          start: effect.startTime ?? Duration.zero,
          end: effect.endTime,
        ).isNotEmpty);

/// The trigger step [localTime] falls in, counting from the effect's start.
int videoEffectTriggerStepOf(Duration localTime) =>
    localTime.inMicroseconds *
    videoEffectTriggerFrameRate ~/
    Duration.microsecondsPerSecond;

/// The steps, counted from [start], on which [triggers] fire: each rounded to
/// the nearest step, in ascending order, without those before [start] or at
/// or after [end] and without duplicates.
List<int> videoEffectTriggerSteps(
  List<Duration> triggers, {
  required Duration start,
  Duration? end,
}) {
  final steps = <int>{
    for (final trigger in triggers)
      if (trigger >= start && (end == null || trigger < end))
        ((trigger - start).inMicroseconds * videoEffectTriggerFrameRate +
                Duration.microsecondsPerSecond ~/ 2) ~/
            Duration.microsecondsPerSecond,
  };
  return steps.toList()..sort();
}

/// The buckets one trigger of [type] plays; see [VideoEffect.triggers].
///
/// Effects that pulse play one pulse, effects that burst a burst through the
/// whole hit, different on every trigger, and the others a quarter second.
/// The flashing effects flash once: a strobe flashes without dimming the
/// picture afterwards, and a negative flash without its echo.
int videoEffectHitLengthOf(VideoEffectType type) => switch (type) {
  // A burst: long enough to see on every beat, short enough to stay a hit.
  VideoEffectType.glitch || VideoEffectType.blockGlitch => 4,
  // The noise burst the effect always opens with.
  VideoEffectType.signalInterference => 8,
  // One pulse: the fringe settles, the blocks sharpen, the zoom eases out.
  VideoEffectType.rgbSplit => videoEffectFrameRate,
  VideoEffectType.pixelPulse => 10,
  VideoEffectType.zoomPulse => _zoomPulsePeriod,
  // The white flash and its fade, without the dim between flashes: going
  // back from dim to the normal picture would be a flash of its own.
  VideoEffectType.strobe => 3,
  // The negative, which lasts at most five buckets, without the echo.
  VideoEffectType.negativeFlash => videoEffectFrameRate ~/ 4,
  VideoEffectType.vhs ||
  VideoEffectType.tvStatic ||
  VideoEffectType.oldFilm ||
  VideoEffectType.pixelate ||
  VideoEffectType.vignette ||
  VideoEffectType.filmGrain ||
  VideoEffectType.crt ||
  VideoEffectType.shake ||
  VideoEffectType.mirror ||
  VideoEffectType.kaleidoscope ||
  VideoEffectType.splitScreen ||
  VideoEffectType.wave ||
  VideoEffectType.glow => videoEffectFrameRate ~/ 4,
};

/// The frame of [type] at [intensity] with [params] on trigger step [step],
/// counted from the effect's start, given the steps [triggerSteps] fire on
/// (see [videoEffectTriggerSteps]).
///
/// [VideoEffectFrame.none] before the first trigger and once a hit has
/// played; see [videoEffectHitLengthOf]. [intensity] is clamped as
/// [videoEffectFrameFor] clamps it. A hit plays the effect's own animation,
/// so the params that set how fast an effect repeats on its own
/// ([VideoEffectParams.speed], [VideoEffectParams.tempo]) do not apply.
VideoEffectFrame videoEffectTriggeredFrameFor(
  VideoEffectType type,
  double intensity,
  List<int> triggerSteps,
  int step, {
  Map<String, double> params = const {},
}) {
  // The last trigger at or before [step], found by binary search.
  var low = 0;
  var high = triggerSteps.length;
  while (low < high) {
    final middle = (low + high) >> 1;
    if (triggerSteps[middle] <= step) {
      low = middle + 1;
    } else {
      high = middle;
    }
  }
  final hit = low - 1;
  if (hit < 0) return VideoEffectFrame.none;
  final bucket = (step - triggerSteps[hit]) ~/ _stepsPerBucket;
  if (bucket >= videoEffectHitLengthOf(type)) return VideoEffectFrame.none;
  return _hitFrame(type, intensity, hit, bucket, params);
}

/// The frame of [type] at [intensity] for [bucket] into hit number [hit].
VideoEffectFrame _hitFrame(
  VideoEffectType type,
  double intensity,
  int hit,
  int bucket,
  Map<String, double> params,
) {
  // A hit plays the effect's own animation, whatever pace it repeats at on
  // its own.
  params = {
    for (final MapEntry(:key, :value) in params.entries)
      if (key != VideoEffectParams.speed && key != VideoEffectParams.tempo)
        key: value,
  };
  // The bursts below bypass [videoEffectFrameFor], which clamps on its own.
  if (!(intensity > 0)) return VideoEffectFrame.none;
  intensity = math.min(intensity, 1.0);
  // Seeds that differ from hit to hit, so no two glitches look the same.
  final seed = (hit + 1) * videoEffectCycleLength + bucket;
  return switch (type) {
    // Played continuously, a glitch mostly stays calm between short bursts,
    // so its opening alone would show for a single bucket: a hit bursts
    // throughout.
    VideoEffectType.glitch => _glitchBurst(intensity, seed, params),
    VideoEffectType.blockGlitch => _blockGlitchBurst(
      intensity,
      seed,
      params,
      window: seed - bucket,
    ),
    // The fringe swaps sides on every other hit, as it does every other
    // second when the effect plays continuously.
    VideoEffectType.rgbSplit => videoEffectFrameFor(
      type,
      intensity,
      bucket + (hit.isOdd ? videoEffectFrameRate : 0),
      params: params,
    ),
    _ => videoEffectFrameFor(type, intensity, bucket, params: params),
  };
}

/// The frame of [type] at [intensity] with [params] for [bucket].
///
/// Deterministic: the same arguments always give the same frame, on every
/// platform, which is what keeps a preview and an export in step. A param an
/// effect does not read, or one it reads that is missing, leaves its look as
/// it is by default; see [VideoEffectParams].
///
/// [intensity] is clamped to 0..1, and NaN counts as 0: `VideoEffect` only
/// asserts its range, so release builds can pass anything, and an infinite
/// size would crash the Apple renderer.
VideoEffectFrame videoEffectFrameFor(
  VideoEffectType type,
  double intensity,
  int bucket, {
  Map<String, double> params = const {},
}) {
  if (!(intensity > 0)) return VideoEffectFrame.none;
  intensity = math.min(intensity, 1.0);
  return switch (type) {
    VideoEffectType.glitch => _glitch(intensity, bucket, params),
    VideoEffectType.rgbSplit => _rgbSplit(intensity, bucket, params),
    VideoEffectType.vhs => _vhs(intensity, bucket, params),
    VideoEffectType.tvStatic => _tvStatic(intensity, bucket, params),
    VideoEffectType.oldFilm => _oldFilm(intensity, bucket, params),
    VideoEffectType.pixelate => VideoEffectFrame(
      pixelSize: 0.05 * intensity * _param(params, VideoEffectParams.size),
    ),
    VideoEffectType.pixelPulse => _pixelPulse(intensity, bucket, params),
    VideoEffectType.strobe => _strobe(intensity, bucket, params),
    VideoEffectType.negativeFlash => _negativeFlash(intensity, bucket, params),
    // More intensity darkens more and starts closer to the center. Past 1 the
    // corners are already black and the black spreads inward: at full strength
    // everything beyond about 88% of the way to the corners. The size scales
    // the clear middle.
    VideoEffectType.vignette => VideoEffectFrame(
      vignette: 1.3 * intensity,
      vignetteRadius:
          (0.4 - 0.3 * intensity) * _param(params, VideoEffectParams.size),
    ),
    VideoEffectType.blockGlitch => _blockGlitch(intensity, bucket, params),
    VideoEffectType.filmGrain => _filmGrain(intensity, bucket, params),
    VideoEffectType.signalInterference => _signalInterference(
      intensity,
      bucket,
      params,
    ),
    VideoEffectType.crt => _crt(intensity, params),
    VideoEffectType.shake => _shake(intensity, bucket, params),
    VideoEffectType.zoomPulse => _zoomPulse(intensity, bucket, params),
    // The mirrored and repeated effects keep their symmetry at every
    // intensity: full intensity shows as much of the picture as fits, less
    // zooms in on its center, up to twice at the lowest. The mirror reflects
    // its top half downwards instead when the params ask for it.
    VideoEffectType.mirror =>
      _param(params, VideoEffectParams.vertical, fallback: 0) >= 0.5
          ? VideoEffectFrame(mirrorY: 0.5, zoom: 1 - intensity)
          : VideoEffectFrame(mirrorX: 0.5, zoom: 1 - intensity),
    VideoEffectType.kaleidoscope => VideoEffectFrame(
      mirrorX: 0.5,
      mirrorY: 0.5,
      zoom: 1 - intensity,
    ),
    VideoEffectType.splitScreen => VideoEffectFrame(
      tiles: 2,
      zoom: 1 - intensity,
    ),
    VideoEffectType.wave => _wave(intensity, bucket, params),
    // Only the brightest parts glow, from about two thirds of full brightness
    // on; more intensity glows stronger and from a little lower, as does a
    // higher threshold param. The halo spreads over about a tenth of the
    // frame height, times the radius param.
    VideoEffectType.glow => VideoEffectFrame(
      glow: 2 * intensity,
      glowThreshold:
          (0.78 -
                  0.14 * intensity -
                  0.3 *
                      (_param(
                            params,
                            VideoEffectParams.threshold,
                            fallback: 0.5,
                            min: 0,
                            max: 1,
                          ) -
                          0.5))
              .clamp(0.0, 1.0),
      glowRadius: 0.035 * _param(params, VideoEffectParams.radius),
    ),
  };
}

/// Every frame of [type]'s cycle with [params], flattened for the native
/// renderers.
List<double> bakeVideoEffectFrames(
  VideoEffectType type,
  double intensity, {
  Map<String, double> params = const {},
}) {
  final length = videoEffectCycleLengthOf(type, params: params);
  return [
    for (var bucket = 0; bucket < length; bucket++)
      ...videoEffectFrameFor(type, intensity, bucket, params: params).toList(),
  ];
}

/// The number of trigger steps from a triggered effect's start until its
/// last hit has played, or 0 when [triggerSteps] is empty.
///
/// The native renderers repeat a table once it runs out, so a triggered
/// effect's table covers every step up to here and its window ends here.
int videoEffectTriggeredLengthOf(VideoEffectType type, List<int> triggerSteps) {
  if (triggerSteps.isEmpty) return 0;
  return triggerSteps.last + videoEffectHitLengthOf(type) * _stepsPerBucket;
}

/// Every trigger step of a triggered effect, from its start until its last
/// hit has played, flattened for the native renderers.
///
/// The same frames as [videoEffectTriggeredFrameFor] gives step by step, but
/// each worked out once per bucket and written straight into the table: a
/// song's worth of beats runs to tens of thousands of steps.
Float64List bakeTriggeredVideoEffectFrames(
  VideoEffectType type,
  double intensity,
  List<int> triggerSteps, {
  Map<String, double> params = const {},
}) {
  const stride = VideoEffectFrame.stride;
  final length = videoEffectTriggeredLengthOf(type, triggerSteps);
  // Zeroed, which is what [VideoEffectFrame.none] flattens to.
  final table = Float64List(length * stride);
  final hitLength = videoEffectHitLengthOf(type);
  for (var hit = 0; hit < triggerSteps.length; hit++) {
    final first = triggerSteps[hit];
    final end = math.min(
      first + hitLength * _stepsPerBucket,
      hit + 1 < triggerSteps.length ? triggerSteps[hit + 1] : length,
    );
    for (var step = first; step < end; step += _stepsPerBucket) {
      final values = _hitFrame(
        type,
        intensity,
        hit,
        (step - first) ~/ _stepsPerBucket,
        params,
      ).toList();
      final bucketEnd = math.min(step + _stepsPerBucket, end);
      for (var s = step; s < bucketEnd; s++) {
        table.setAll(s * stride, values);
      }
    }
  }
  return table;
}

/// Calm stretches with a slight color fringe, broken by bursts in which the
/// channels jump apart and one to three slices of the picture slip sideways.
///
/// The timeline is split into windows of four buckets (a sixth of a second).
/// A window bursts with a chance that grows with [intensity], for its first
/// one to three buckets. The first window always bursts, so the effect opens
/// on a glitch.
VideoEffectFrame _glitch(
  double intensity,
  int bucket,
  Map<String, double> params,
) {
  final window = bucket ~/ 4;
  final chance =
      (0.25 + 0.35 * intensity) *
      _param(params, VideoEffectParams.frequency, max: 2.5, min: 0);
  final burstsHere = window == 0 || _random(1, window) < chance;
  final burstLength = 1 + (_random(2, window) * 3).floor();
  if (!burstsHere || bucket - window * 4 >= burstLength) {
    return VideoEffectFrame(
      rgbShift: 0.0025 * intensity * _param(params, VideoEffectParams.distance),
    );
  }
  return _glitchBurst(intensity, bucket, params);
}

/// One bucket of a glitch burst: the channels jump apart and one to three
/// slices of the picture slip sideways, all picked anew for every [bucket],
/// as far as [VideoEffectParams.distance] scales them.
VideoEffectFrame _glitchBurst(
  double intensity,
  int bucket,
  Map<String, double> params,
) {
  intensity *= _param(params, VideoEffectParams.distance);
  final sign = _random(3, bucket) < 0.5 ? 1.0 : -1.0;
  final bands = <VideoEffectBand>[];
  final count = 1 + (_random(5, bucket) * 3).floor();
  for (var k = 0; k < count; k++) {
    final top = _random(6, bucket, k) * 0.95;
    final height = 0.015 + 0.12 * math.pow(_random(7, bucket, k), 2);
    final bottom = math.min(1.0, top + height);
    final direction = _random(8, bucket, k) < 0.5 ? 1.0 : -1.0;
    final shift = direction * (0.02 + 0.10 * _random(9, bucket, k)) * intensity;
    final overlaps = bands.any((b) => bottom > b.top && top < b.bottom);
    if (!overlaps) {
      bands.add(VideoEffectBand(top: top, bottom: bottom, shift: shift));
    }
  }
  return VideoEffectFrame(
    rgbShift: sign * (0.006 + 0.018 * _random(4, bucket)) * intensity,
    bands: bands,
  );
}

/// Scanlines, grain that changes every bucket, a slight color fringe, and a
/// tracking band that rolls up the picture for 2.5 s of every 7.5 s.
VideoEffectFrame _vhs(
  double intensity,
  int bucket,
  Map<String, double> params,
) {
  final phase = bucket % 180;
  final bands = <VideoEffectBand>[];
  if (phase < 60) {
    final top = 1.05 - phase / 60 * 1.2;
    final bottom = top + 0.04 + 0.02 * intensity;
    final shift =
        (0.006 + 0.012 * intensity) * (0.8 + 0.4 * _random(3, bucket));
    final clippedTop = math.max(0.0, top);
    final clippedBottom = math.min(1.0, bottom);
    if (clippedBottom > clippedTop) {
      bands.add(
        VideoEffectBand(top: clippedTop, bottom: clippedBottom, shift: shift),
      );
    }
  }
  const tile = VideoEffectFrame.noiseTileSize;
  return VideoEffectFrame(
    rgbShift: 0.006 * intensity,
    scanlines: 0.30 * intensity * _param(params, VideoEffectParams.scanlines),
    scanlinePeriod: 1 / 270,
    noise: 0.22 * intensity * _param(params, VideoEffectParams.noise),
    noiseCellSize: 1 / 540,
    noiseOffsetX: (_random(1, bucket) * tile).floor(),
    noiseOffsetY: (_random(2, bucket) * tile).floor(),
    bands: bands,
  );
}

/// A color fringe that punches out at the start of every second and settles
/// back to a quarter of its size, with red and blue swapping sides each second.
VideoEffectFrame _rgbSplit(
  double intensity,
  int bucket,
  Map<String, double> params,
) {
  final period = _rgbSplitPeriodOf(params);
  final phase = bucket % period;
  final punch = math.exp(-5 * phase / period);
  final side = (bucket ~/ period).isEven ? 1.0 : -1.0;
  final distance = _param(params, VideoEffectParams.distance);
  return VideoEffectFrame(
    rgbShift: side * 0.02 * intensity * distance * (0.25 + 0.75 * punch),
  );
}

/// Buckets between two RGB split punches: a second, or that divided by
/// [VideoEffectParams.speed], at least a sixth of a second.
int _rgbSplitPeriodOf(Map<String, double> params) =>
    _periodOf(videoEffectFrameRate, params, VideoEffectParams.speed, min: 4);

/// A badly tuned television: heavy grain that flickers every bucket, fine
/// scanlines, a slight fringe, and now and then one or two slices of the
/// picture jumping sideways.
VideoEffectFrame _tvStatic(
  double intensity,
  int bucket,
  Map<String, double> params,
) {
  final bands = <VideoEffectBand>[];
  if (_random(10, bucket) < 0.12) {
    final count = 1 + (_random(11, bucket) * 2).floor();
    for (var k = 0; k < count; k++) {
      final top = _random(12, bucket, k) * 0.9;
      final bottom = math.min(1.0, top + 0.04 + 0.2 * _random(13, bucket, k));
      final direction = _random(14, bucket, k) < 0.5 ? 1.0 : -1.0;
      final shift =
          direction * (0.02 + 0.06 * _random(15, bucket, k)) * intensity;
      final overlaps = bands.any((b) => bottom > b.top && top < b.bottom);
      if (!overlaps) {
        bands.add(VideoEffectBand(top: top, bottom: bottom, shift: shift));
      }
    }
  }
  const tile = VideoEffectFrame.noiseTileSize;
  return VideoEffectFrame(
    rgbShift: 0.004 * intensity,
    scanlines: 0.2 * intensity,
    scanlinePeriod: 1 / 300,
    noise: math.min(
      1,
      (0.45 + 0.2 * _random(16, bucket)) *
          intensity *
          _param(params, VideoEffectParams.noise),
    ),
    noiseCellSize: _param(params, VideoEffectParams.grainSize, max: 4) / 400,
    noiseOffsetX: (_random(17, bucket) * tile).floor(),
    noiseOffsetY: (_random(18, bucket) * tile).floor(),
    bands: bands,
  );
}

/// At the start of every second the picture breaks into large blocks that
/// shrink until it is sharp again, ten buckets (about 0.4 s) later.
VideoEffectFrame _pixelPulse(
  double intensity,
  int bucket,
  Map<String, double> params,
) {
  const resolveBuckets = 10;
  final phase = bucket % _pixelPulsePeriodOf(params);
  if (phase >= resolveBuckets) return VideoEffectFrame.none;
  final remaining = 1 - phase / resolveBuckets;
  return VideoEffectFrame(pixelSize: 0.09 * intensity * remaining * remaining);
}

/// Buckets between two pixel pulses: a second, or that divided by
/// [VideoEffectParams.tempo], at least half a second, which leaves the picture
/// sharp between pulses.
int _pixelPulsePeriodOf(Map<String, double> params) =>
    _periodOf(videoEffectFrameRate, params, VideoEffectParams.tempo, min: 12);

/// Sepia tones, fine grain that changes every bucket, an exposure that
/// flickers by up to 4% either way, or 5% as [VideoEffectParams.flicker]
/// scales it, and darkened corners.
///
/// The flicker stays below the 10% change that WCAG 2.3.1 counts as a flash,
/// whatever the param says.
VideoEffectFrame _oldFilm(
  double intensity,
  int bucket,
  Map<String, double> params,
) {
  const tile = VideoEffectFrame.noiseTileSize;
  final flicker = _param(params, VideoEffectParams.flicker, min: 0, max: 1.25);
  return VideoEffectFrame(
    noise: 0.16 * intensity,
    noiseCellSize: 1 / 480,
    noiseOffsetX: (_random(20, bucket) * tile).floor(),
    noiseOffsetY: (_random(21, bucket) * tile).floor(),
    sepia: math.min(
      1,
      0.85 * intensity * _param(params, VideoEffectParams.sepia, min: 0),
    ),
    brightness: (_random(22, bucket) - 0.5) * 0.08 * intensity * flicker,
    vignette:
        0.6 * intensity * _param(params, VideoEffectParams.vignette, min: 0),
    vignetteRadius: 0.3,
  );
}

/// Buckets between two strobe flashes: two flashes a second, or that times
/// [VideoEffectParams.tempo]. At its fastest, eight a second, every flash
/// fades straight into the next without the dim in between.
int _strobePeriodOf(Map<String, double> params) => _periodOf(
  videoEffectFrameRate ~/ 2,
  params,
  VideoEffectParams.tempo,
  min: 3,
);

/// A white flash at the start of every half second, or every period
/// [VideoEffectParams.tempo] sets, that fades out over the next two buckets,
/// with the picture dimmed for the rest of the period so the flashes stand
/// out, like a strobe light in a dark room.
///
/// [intensity] sets both how bright the flash gets, fully white from 0.75
/// on, and how far the picture is dimmed between flashes, down to half.
VideoEffectFrame _strobe(
  double intensity,
  int bucket,
  Map<String, double> params,
) {
  final peak = math.min(1.0, 0.25 + intensity);
  return switch (bucket % _strobePeriodOf(params)) {
    0 => VideoEffectFrame(flash: peak),
    1 => VideoEffectFrame(flash: 0.55 * peak),
    2 => VideoEffectFrame(flash: 0.2 * peak),
    _ => VideoEffectFrame(brightness: -0.5 * intensity),
  };
}

/// The negative for the first one to four buckets of every second, longer
/// with more [intensity], or up to five as [VideoEffectParams.length] scales
/// it. From half intensity on, a one-bucket echo follows a quarter second
/// later.
VideoEffectFrame _negativeFlash(
  double intensity,
  int bucket,
  Map<String, double> params,
) {
  final phase = bucket % videoEffectFrameRate;
  // Rounded before it is scaled, so it lasts exactly as long as before
  // without the param, and ends before the echo, so the echo stays a flash
  // of its own.
  final length =
      ((1 + (3 * intensity).round()) * _param(params, VideoEffectParams.length))
          .round()
          .clamp(1, videoEffectFrameRate ~/ 4 - 1);
  final echo = intensity >= 0.5 && phase == videoEffectFrameRate ~/ 4;
  if (phase < length || echo) return const VideoEffectFrame(invert: 1);
  return VideoEffectFrame.none;
}

/// An untouched picture broken by bursts in which it falls apart into coarse
/// blocks, one to three thick slices slip sideways and the color channels
/// jump apart.
///
/// The timeline is split into windows of six buckets (a quarter second). A
/// window bursts with a chance that grows with [intensity], for its first two
/// to four buckets. The first window always bursts, so the effect opens on a
/// burst. The block size holds for a whole burst; the slices and the channel
/// split change every bucket.
VideoEffectFrame _blockGlitch(
  double intensity,
  int bucket,
  Map<String, double> params,
) {
  final window = bucket ~/ 6;
  final chance =
      (0.2 + 0.3 * intensity) *
      _param(params, VideoEffectParams.frequency, max: 2.5, min: 0);
  final burstsHere = window == 0 || _random(30, window) < chance;
  final burstLength = 2 + (_random(31, window) * 3).floor();
  if (!burstsHere || bucket - window * 6 >= burstLength) {
    return VideoEffectFrame.none;
  }
  return _blockGlitchBurst(intensity, bucket, params, window: window);
}

/// One bucket of a block glitch burst: blocks of a size [window] picks, and
/// slices and a channel split picked anew for every [bucket].
VideoEffectFrame _blockGlitchBurst(
  double intensity,
  int bucket,
  Map<String, double> params, {
  required int window,
}) {
  final sign = _random(33, bucket) < 0.5 ? 1.0 : -1.0;
  final bands = <VideoEffectBand>[];
  final count = 1 + (_random(34, bucket) * 3).floor();
  for (var k = 0; k < count; k++) {
    final top = _random(35, bucket, k) * 0.9;
    final bottom = math.min(1.0, top + 0.06 + 0.18 * _random(36, bucket, k));
    final direction = _random(37, bucket, k) < 0.5 ? 1.0 : -1.0;
    final shift =
        direction * (0.04 + 0.12 * _random(38, bucket, k)) * intensity;
    final overlaps = bands.any((b) => bottom > b.top && top < b.bottom);
    if (!overlaps) {
      bands.add(VideoEffectBand(top: top, bottom: bottom, shift: shift));
    }
  }
  return VideoEffectFrame(
    pixelSize:
        (0.015 + 0.03 * _random(32, window)) *
        intensity *
        _param(params, VideoEffectParams.blockSize),
    rgbShift: sign * (0.008 + 0.02 * _random(39, bucket)) * intensity,
    bands: bands,
  );
}

/// Fine grain of a constant strength that changes every bucket, like the
/// grain of a film print, and nothing else.
VideoEffectFrame _filmGrain(
  double intensity,
  int bucket,
  Map<String, double> params,
) {
  const tile = VideoEffectFrame.noiseTileSize;
  return VideoEffectFrame(
    noise: 0.14 * intensity,
    noiseCellSize: _param(params, VideoEffectParams.grainSize, max: 4) / 900,
    noiseOffsetX: (_random(40, bucket) * tile).floor(),
    noiseOffsetY: (_random(41, bucket) * tile).floor(),
  );
}

/// Two or three thin slices that land somewhere else every bucket and shift
/// sideways, and now and then a burst of noise with a slight color fringe.
///
/// Each slice stays in its own half or third of the frame, so they never
/// overlap. There are never more than three, so the slice of an effect that
/// runs at the same time, such as the tracking band of [VideoEffectType.vhs],
/// still fits within [VideoEffectFrame.maxBands].
///
/// Noise bursts follow windows of eight buckets (a third of a second): a
/// window bursts with a chance that grows with [intensity], for its first one
/// to three buckets. The first window always bursts.
VideoEffectFrame _signalInterference(
  double intensity,
  int bucket,
  Map<String, double> params,
) {
  final bands = <VideoEffectBand>[];
  final count = 2 + (_random(50, bucket) * 2).floor();
  for (var k = 0; k < count; k++) {
    final height = 0.004 + 0.016 * _random(52, bucket, k);
    final top = (k + (1 - count * height) * _random(51, bucket, k)) / count;
    final direction = _random(53, bucket, k) < 0.5 ? 1.0 : -1.0;
    final shift =
        direction * (0.015 + 0.05 * _random(54, bucket, k)) * intensity;
    bands.add(VideoEffectBand(top: top, bottom: top + height, shift: shift));
  }

  final window = bucket ~/ 8;
  final chance =
      (0.15 + 0.25 * intensity) *
      _param(params, VideoEffectParams.frequency, max: 2.5, min: 0);
  final burstsHere = window == 0 || _random(55, window) < chance;
  final burstLength = 1 + (_random(56, window) * 3).floor();
  if (!burstsHere || bucket - window * 8 >= burstLength) {
    return VideoEffectFrame(bands: bands);
  }
  const tile = VideoEffectFrame.noiseTileSize;
  return VideoEffectFrame(
    rgbShift: 0.005 * intensity,
    noise: (0.3 + 0.2 * _random(57, bucket)) * intensity,
    noiseCellSize: 1 / 480,
    noiseOffsetX: (_random(58, bucket) * tile).floor(),
    noiseOffsetY: (_random(59, bucket) * tile).floor(),
    bands: bands,
  );
}

/// Strong, coarse scanlines with a slight color fringe and slightly darkened
/// corners. The picture is brightened a little, so the dark scanlines do not
/// darken it as a whole as much.
VideoEffectFrame _crt(double intensity, Map<String, double> params) =>
    VideoEffectFrame(
      rgbShift: 0.003 * intensity,
      scanlines: 0.55 * intensity,
      scanlinePeriod: 1 / (200 * _param(params, VideoEffectParams.density)),
      brightness: 0.12 * intensity,
      vignette: 0.35 * intensity,
      vignetteRadius: 0.45,
    );

/// The picture jumps to a new spot every bucket, in a random direction, by up
/// to 2% of the frame at full [intensity]. It is zoomed in by a little more
/// than twice that, so its edges never come into view.
VideoEffectFrame _shake(
  double intensity,
  int bucket,
  Map<String, double> params,
) {
  final reach = 0.02 * intensity * _param(params, VideoEffectParams.distance);
  // Slower shakes hold each spot for several buckets.
  final spot =
      (bucket * _param(params, VideoEffectParams.speed, min: 0.25, max: 1))
          .floor();
  return VideoEffectFrame(
    zoom: 2.2 * reach,
    offsetX: (2 * _random(60, spot) - 1) * reach,
    offsetY: (2 * _random(61, spot) - 1) * reach,
  );
}

/// Buckets between two zoom punches: a beat at 120 beats a minute.
const int _zoomPulsePeriod = videoEffectFrameRate ~/ 2;

/// Buckets between two zoom punches with [params]: [_zoomPulsePeriod], or
/// that divided by [VideoEffectParams.tempo], at least a quarter second.
int _zoomPulsePeriodOf(Map<String, double> params) =>
    _periodOf(_zoomPulsePeriod, params, VideoEffectParams.tempo, min: 6);

/// The picture punches in by up to 25% at the start of every half second and
/// eases back out until the next punch.
VideoEffectFrame _zoomPulse(
  double intensity,
  int bucket,
  Map<String, double> params,
) {
  final period = _zoomPulsePeriodOf(params);
  final remaining = 1 - (bucket % period) / period;
  return VideoEffectFrame(zoom: 0.25 * intensity * remaining * remaining);
}

/// Buckets the wave takes to roll up one wave length: two seconds, or that
/// divided by [VideoEffectParams.speed], at least a third of a second.
int _wavePeriodOf(Map<String, double> params) => _periodOf(
  2 * videoEffectFrameRate,
  params,
  VideoEffectParams.speed,
  min: 8,
);

/// Rows bend sideways by up to 2.5% of the frame width along a wave half the
/// frame tall, which rolls up the picture by one wave every two seconds. The
/// picture is zoomed in by a little more than twice the bend, so the edges the
/// rows move away from never come into view.
VideoEffectFrame _wave(
  double intensity,
  int bucket,
  Map<String, double> params,
) {
  final amplitude = 0.025 * intensity;
  return VideoEffectFrame(
    zoom: 2.2 * amplitude,
    waveAmplitude: amplitude,
    wavePeriod: 0.5 * _param(params, VideoEffectParams.wavelength, min: 0.25),
    wavePhase: bucket / _wavePeriodOf(params),
  );
}

/// The param [key] of [params], clamped to [min]..[max], or [fallback] when
/// it is missing, NaN or infinite.
///
/// Infinite values count as missing because `VideoEffect.toMap` leaves them
/// out, as JSON cannot hold them, so a saved effect looks as it did.
double _param(
  Map<String, double> params,
  String key, {
  double fallback = 1,
  double min = 0.3,
  double max = 3,
}) {
  final value = params[key];
  if (value == null || !value.isFinite) return fallback;
  return value.clamp(min, max);
}

/// [buckets] divided by the param [key] of [params], a speed or a tempo
/// between 0.25 and 4, rounded and at least [min].
int _periodOf(
  int buckets,
  Map<String, double> params,
  String key, {
  required int min,
}) {
  final pace = _param(params, key, min: 0.25, max: 4);
  return math.max(min, (buckets / pace).round());
}

/// A uniform value in `[0, 1)` for the given keys.
double _random(int a, int b, [int c = 0]) {
  var h = 0x9e3779b9;
  h = _hash(h ^ a);
  h = _hash(h ^ b);
  h = _hash(h ^ c);
  return h / 4294967296.0;
}

/// Chris Wellons' lowbias32 integer hash.
int _hash(int value) {
  var x = value & 0xffffffff;
  x ^= x >> 16;
  x = _multiply32(x, 0x7feb352d);
  x ^= x >> 15;
  x = _multiply32(x, 0x846ca68b);
  x ^= x >> 16;
  return x;
}

/// `a * b` modulo 2^32, exact on the web too, where a full 64-bit product
/// would lose its low bits to double precision.
int _multiply32(int a, int b) {
  final low = (a & 0xffff) * b;
  final high = (((a >> 16) & 0xffff) * b) & 0xffff;
  return (low + (high << 16)) & 0xffffffff;
}
