import Foundation

/// A horizontal slice of the frame that is shifted sideways.
///
/// Mirrors the Dart `VideoEffectBand`. `top` and `bottom` are fractions of the
/// frame height from the top edge, `shift` a fraction of its width; positive
/// moves the content right.
public struct VideoEffectBand: Sendable, Equatable {
  let top: Double
  let bottom: Double
  let shift: Double
}

/// The pixel operations of one frame of a video effect.
///
/// Mirrors the Dart `VideoEffectFrame`, which defines what every field means.
/// Dart decides what an effect looks like at each point in time and sends the
/// result as a table of these; this side only applies them. The per-pixel
/// definition is Kotlin's `VideoEffectMath`, and `applyVideoEffect(to:_:)`
/// implements it with Core Image.
public struct VideoEffectFrame: Sendable, Equatable {
  var pixelSize: Double = 0
  var rgbShift: Double = 0
  var scanlines: Double = 0
  var scanlinePeriod: Double = 0
  var noise: Double = 0
  var noiseCellSize: Double = 0
  var noiseOffsetX: Int = 0
  var noiseOffsetY: Int = 0
  var bands: [VideoEffectBand] = []
  var sepia: Double = 0
  var brightness: Double = 0
  var invert: Double = 0
  var flash: Double = 0
  var vignette: Double = 0
  var vignetteRadius: Double = 0
  var zoom: Double = 0
  var offsetX: Double = 0
  var offsetY: Double = 0
  var mirrorX: Double = 0
  var mirrorY: Double = 0
  var tiles: Int = 0
  var waveAmplitude: Double = 0
  var wavePeriod: Double = 0
  var wavePhase: Double = 0
  var glow: Double = 0
  var glowThreshold: Double = 0
  var glowRadius: Double = 0

  /// The most bands a frame carries.
  static let maxBands = 4

  /// The most times `tiles` repeats the picture across and down.
  static let maxTiles = 2

  /// The straight segments each wave is drawn with.
  static let waveSegments = 16

  /// The shortest wave period drawn, as a fraction of the frame height.
  static let minWavePeriod = 0.1

  /// Where the tone values start in a frame of the table, after the bands.
  private static let toneOffset = 9 + maxBands * 3

  /// Where the geometry values start in a frame of the table, after the tones.
  private static let geometryOffset = toneOffset + 6

  /// Where the glow values start in a frame of the table, after the geometry.
  private static let glowOffset = geometryOffset + 9

  /// Values per frame in the table Dart sends.
  static let stride = glowOffset + 3

  /// A frame that leaves the picture unchanged.
  static let none = VideoEffectFrame()

  /// Whether the frame leaves the picture unchanged.
  var isIdentity: Bool {
    pixelSize <= 0 && rgbShift == 0 && scanlines <= 0 && noise <= 0
      && bands.allSatisfy { $0.shift == 0 || $0.bottom <= $0.top }
      && sepia <= 0 && brightness == 0 && invert <= 0 && flash <= 0 && vignette <= 0
      && !hasTransform && tiles < 2 && !hasWave && glow <= 0
  }

  /// Whether the second geometry stage zooms, moves or mirrors the picture.
  var hasTransform: Bool {
    zoom > 0 || offsetX != 0 || offsetY != 0 || mirrorX > 0 || mirrorY > 0
  }

  /// Whether the first geometry stage bends the rows.
  var hasWave: Bool { waveAmplitude != 0 && wavePeriod > 0 }

  /// How far the wave bends the rows, or 0 while it is off.
  private var waveStrength: Double { hasWave ? abs(waveAmplitude) : 0 }

  /// Combines two frames of overlapping effects, exactly as the Dart
  /// `VideoEffectFrame.merge` does.
  func merged(with other: VideoEffectFrame) -> VideoEffectFrame {
    if other.isIdentity { return self }
    if isIdentity { return other }
    let strongerScanlines = other.scanlines > scanlines ? other : self
    let strongerNoise = other.noise > noise ? other : self
    let strongerVignette = other.vignette > vignette ? other : self
    let strongerWave = other.waveStrength > waveStrength ? other : self
    let strongerGlow = other.glow > glow ? other : self
    return VideoEffectFrame(
      pixelSize: max(pixelSize, other.pixelSize),
      rgbShift: rgbShift + other.rgbShift,
      scanlines: strongerScanlines.scanlines,
      scanlinePeriod: strongerScanlines.scanlinePeriod,
      noise: strongerNoise.noise,
      noiseCellSize: strongerNoise.noiseCellSize,
      noiseOffsetX: strongerNoise.noiseOffsetX,
      noiseOffsetY: strongerNoise.noiseOffsetY,
      bands: Array((bands + other.bands).prefix(Self.maxBands)),
      sepia: max(sepia, other.sepia),
      brightness: brightness + other.brightness,
      invert: max(invert, other.invert),
      flash: max(flash, other.flash),
      vignette: strongerVignette.vignette,
      vignetteRadius: strongerVignette.vignetteRadius,
      zoom: zoom + other.zoom,
      offsetX: offsetX + other.offsetX,
      offsetY: offsetY + other.offsetY,
      mirrorX: max(mirrorX, other.mirrorX),
      mirrorY: max(mirrorY, other.mirrorY),
      tiles: max(tiles, other.tiles),
      waveAmplitude: strongerWave.waveAmplitude,
      wavePeriod: strongerWave.wavePeriod,
      wavePhase: strongerWave.wavePhase,
      glow: strongerGlow.glow,
      glowThreshold: strongerGlow.glowThreshold,
      glowRadius: strongerGlow.glowRadius)
  }

  /// This frame at `strength` of its strength, from 0, which leaves the
  /// picture unchanged, to 1, this frame as it is; how an effect fades in and
  /// out.
  ///
  /// Exactly as the Dart `VideoEffectFrame.faded`: every amount is scaled,
  /// what only shapes an operation stays, and so do the `tiles`. This frame
  /// itself from 1 up, `none` at 0, below and for NaN.
  func faded(_ strength: Double) -> VideoEffectFrame {
    if strength >= 1 { return self }
    if !(strength > 0) { return .none }
    return VideoEffectFrame(
      pixelSize: pixelSize * strength,
      rgbShift: rgbShift * strength,
      scanlines: scanlines * strength,
      scanlinePeriod: scanlinePeriod,
      noise: noise * strength,
      noiseCellSize: noiseCellSize,
      noiseOffsetX: noiseOffsetX,
      noiseOffsetY: noiseOffsetY,
      bands: bands.map {
        VideoEffectBand(top: $0.top, bottom: $0.bottom, shift: $0.shift * strength)
      },
      sepia: sepia * strength,
      brightness: brightness * strength,
      invert: invert * strength,
      flash: flash * strength,
      vignette: vignette * strength,
      vignetteRadius: vignetteRadius,
      zoom: zoom * strength,
      offsetX: offsetX * strength,
      offsetY: offsetY * strength,
      mirrorX: mirrorX * strength,
      mirrorY: mirrorY * strength,
      tiles: tiles,
      waveAmplitude: waveAmplitude * strength,
      wavePeriod: wavePeriod,
      wavePhase: wavePhase,
      glow: glow * strength,
      glowThreshold: glowThreshold,
      glowRadius: glowRadius)
  }

  /// Reads the frame that starts at `offset` of a Dart-built table.
  static func from(_ values: [Double], offset: Int) -> VideoEffectFrame {
    let bandCount = min(max(Int(values[offset + 8]), 0), maxBands)
    return VideoEffectFrame(
      pixelSize: values[offset],
      rgbShift: values[offset + 1],
      scanlines: values[offset + 2],
      scanlinePeriod: values[offset + 3],
      noise: values[offset + 4],
      noiseCellSize: values[offset + 5],
      noiseOffsetX: Int(values[offset + 6]),
      noiseOffsetY: Int(values[offset + 7]),
      bands: (0..<bandCount).map { i in
        VideoEffectBand(
          top: values[offset + 9 + i * 3],
          bottom: values[offset + 10 + i * 3],
          shift: values[offset + 11 + i * 3])
      },
      sepia: values[offset + toneOffset],
      brightness: values[offset + toneOffset + 1],
      invert: values[offset + toneOffset + 2],
      flash: values[offset + toneOffset + 3],
      vignette: values[offset + toneOffset + 4],
      vignetteRadius: values[offset + toneOffset + 5],
      zoom: values[offset + geometryOffset],
      offsetX: values[offset + geometryOffset + 1],
      offsetY: values[offset + geometryOffset + 2],
      mirrorX: values[offset + geometryOffset + 3],
      mirrorY: values[offset + geometryOffset + 4],
      tiles: Int(values[offset + geometryOffset + 5].rounded()),
      waveAmplitude: values[offset + geometryOffset + 6],
      wavePeriod: values[offset + geometryOffset + 7],
      wavePhase: values[offset + geometryOffset + 8],
      glow: values[offset + glowOffset],
      glowThreshold: values[offset + glowOffset + 1],
      glowRadius: values[offset + glowOffset + 2])
  }
}

/// One video effect: a looping table of `VideoEffectFrame`s, played back at
/// `frameRate` from `startUs` until `endUs` (exclusive), faded in over
/// `fadeInUs` and out over `fadeOutUs`, and scaled by `strengthCurve`.
///
/// Mirrors the Dart `VideoEffect`, whose `frameAt` picks the same frame for the
/// same time, so a preview and this render agree.
///
/// The fades span the effect's own window, from `startUs` to `fadeEndUs`.
/// Where that is nil the window runs to the end of the video, `videoEndUs`,
/// once `withVideoEnd(_:)` has told it; without it the effect does not fade
/// out. A triggered effect's `endUs` is where its table ends, which can come
/// before its window does, so the two ends are kept apart.
///
/// The `strengthCurve`, the Dart `VideoEffect.strengthCurve`, gives the share
/// of the effect's strength at each time on the composition timeline, the
/// same piecewise straight line as a `VolumeCurve`; nil keeps it at full
/// strength.
///
/// With a `shapeMask` the effect only changes the picture inside the shape,
/// or outside it when inverted; see `maskGroups(_:)`.
public struct VideoEffectConfig: Sendable {
  let startUs: Int64?
  let endUs: Int64?
  let frameRate: Int
  let frames: [VideoEffectFrame]
  var fadeInUs: Int64 = 0
  var fadeOutUs: Int64 = 0
  var fadeEndUs: Int64?
  var videoEndUs: Int64?
  var strengthCurve: VolumeCurve?
  var shapeMask: ShapeMaskConfig?

  /// A copy whose window runs to `videoEndUs` where it has no end of its own.
  func withVideoEnd(_ videoEndUs: Int64) -> VideoEffectConfig {
    var copy = self
    copy.videoEndUs = videoEndUs
    return copy
  }

  /// The frame at `timeUs` on the composition timeline, or nil when inactive.
  func frame(atUs timeUs: Int64) -> VideoEffectFrame? {
    guard !frames.isEmpty else { return nil }
    if let startUs = startUs, timeUs < startUs { return nil }
    if let endUs = endUs, timeUs >= endUs { return nil }
    let localUs = max(0, timeUs - (startUs ?? 0))
    let bucket = localUs * Int64(frameRate) / 1_000_000
    let frame = frames[Int(bucket % Int64(frames.count))]
    if fadeInUs <= 0 && fadeOutUs <= 0 && strengthCurve == nil { return frame }
    let windowEndUs = fadeEndUs ?? videoEndUs
    let fade = Self.fade(
      atLocalUs: localUs, fadeInUs: fadeInUs, fadeOutUs: fadeOutUs,
      windowUs: windowEndUs.map { $0 - (startUs ?? 0) })
    // As the Dart `frameAt`: the fades times the curve at this time.
    return frame.faded(fade * (strengthCurve?.volume(atUs: Double(timeUs)) ?? 1))
  }

  /// The combined frame of every effect active at `timeUs`.
  static func resolve(_ effects: [VideoEffectConfig], atUs timeUs: Int64) -> VideoEffectFrame {
    var frame = VideoEffectFrame.none
    for effect in effects {
      guard let next = effect.frame(atUs: timeUs) else { continue }
      frame = frame.merged(with: next)
    }
    return frame
  }

  /// `effects` grouped into the pictures they are drawn as, as the Dart
  /// `videoEffectMaskGroupsOf` groups them: the effects without a mask first,
  /// always, even when there are none, then one group per mask and start, in
  /// the order the first effect of each appears. A group's effects combine as
  /// `resolve(_:atUs:)` combines them, and its mask's keyframes are timed from
  /// its start.
  static func maskGroups(_ effects: [VideoEffectConfig]) -> [VideoEffectMaskGroup] {
    var groups = [VideoEffectMaskGroup(mask: nil, originUs: 0, effects: [])]
    for effect in effects {
      guard let mask = effect.shapeMask else {
        groups[0].effects.append(effect)
        continue
      }
      let originUs = effect.startUs ?? 0
      if let index = groups.firstIndex(where: { $0.mask == mask && $0.originUs == originUs }) {
        groups[index].effects.append(effect)
      } else {
        groups.append(VideoEffectMaskGroup(mask: mask, originUs: originUs, effects: [effect]))
      }
    }
    return groups
  }

  /// How far an effect's fades let it through `localUs` into its window, from
  /// 0 (nothing) to 1 (its full strength).
  ///
  /// The same arithmetic, in the same order, as the Dart `videoEffectFadeAt`,
  /// so the export fades every frame exactly as the preview does: negative
  /// fades count as none, without a `windowUs` that has a length only
  /// `fadeInUs` applies, fades longer than the window together shrink in
  /// proportion until they fit it, and each fade follows a smoothstep. Exactly
  /// 1 without fades and between them.
  static func fade(
    atLocalUs localUs: Int64, fadeInUs: Int64, fadeOutUs: Int64, windowUs: Int64?
  ) -> Double {
    var fadeIn = Double(max(0, fadeInUs))
    var fadeOut = Double(max(0, fadeOutUs))
    let window = windowUs.map { Double($0) }
    if let window = window, window > 0 {
      if fadeIn + fadeOut > window {
        let scale = window / (fadeIn + fadeOut)
        fadeIn *= scale
        fadeOut *= scale
      }
    } else {
      fadeOut = 0
    }
    if fadeIn <= 0 && fadeOut <= 0 { return 1 }
    let t = Double(localUs)
    var x = 1.0
    if fadeIn > 0 { x = min(x, t / fadeIn) }
    if fadeOut > 0, let window = window { x = min(x, (window - t) / fadeOut) }
    x = min(max(x, 0), 1)
    return x * x * (3 - 2 * x)
  }

  /// Builds an effect from the values of a Dart-built table, or nil when the
  /// table does not have the expected layout.
  static func from(
    values: [Double], stride: Int, frameRate: Int, startUs: Int64?, endUs: Int64?,
    fadeInUs: Int64 = 0, fadeOutUs: Int64 = 0, fadeEndUs: Int64? = nil,
    strengthCurve: VolumeCurve? = nil,
    shapeMask: ShapeMaskConfig? = nil
  ) -> VideoEffectConfig? {
    guard stride == VideoEffectFrame.stride else { return nil }
    let count = values.count / stride
    guard count > 0 else { return nil }
    return VideoEffectConfig(
      startUs: startUs,
      endUs: endUs,
      frameRate: max(1, frameRate),
      frames: (0..<count).map { VideoEffectFrame.from(values, offset: $0 * stride) },
      fadeInUs: fadeInUs,
      fadeOutUs: fadeOutUs,
      fadeEndUs: fadeEndUs,
      strengthCurve: strengthCurve,
      shapeMask: shapeMask)
  }
}

/// Video effects drawn as one picture: all without a mask, or all limited to
/// `mask`, whose keyframes are timed from `originUs`; see
/// `VideoEffectConfig.maskGroups(_:)`.
struct VideoEffectMaskGroup: Sendable {
  let mask: ShapeMaskConfig?
  let originUs: Int64
  var effects: [VideoEffectConfig]
}
