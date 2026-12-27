import AVFoundation
import CoreImage
import Foundation
import ImageIO

struct ImageLayer {
  /// The frames: one for a static image, several for an animated GIF or a
  /// frame sequence; see `LayerFrames`.
  let frames: LayerFrames
  /// Cumulative end time (µs) of each frame within one playthrough; the last
  /// entry is one playthrough's length, 0 for a static image.
  let frameEndsUs: [Int64]
  /// Whether an animated image repeats while the layer is visible.
  let loop: Bool
  /// How far into the animation playback begins when the layer appears (µs).
  let animationOffsetUs: Int64
  let startUs: Int64
  let endUs: Int64
  /// x position in pixels. When nil, the image is stretched to fill the video frame.
  let x: Int64?
  /// y position in pixels. When nil, the image is stretched to fill the video frame.
  let y: Int64?
  /// Target width in pixels. When nil, the image is used at its original width.
  let width: Double?
  /// Target height in pixels. When nil, the image is used at its original height.
  let height: Double?
  /// Clockwise rotation around the layer center, in radians.
  let rotation: Double
  /// Animations applied to this layer.
  let animations: [LayerAnimationConfig]
  /// Blurs or pixelates the picture beneath the layer instead of drawing it.
  var censor: LayerCensorConfig? = nil
  /// Where the animations count from, when that is not `startUs` (-1 =
  /// `startUs`).
  var animationStartUs: Int64 = -1
  /// Where the animations end, when that is not `endUs` (-1 = `endUs`).
  var animationEndUs: Int64 = -1
  /// The layer's placement over time, sorted by time; they replace `x`, `y`
  /// and `rotation`. See `keyframePlacement(_:atUs:)`.
  var keyframes: [KeyframeConfig] = []
  /// The clock `keyframes` are timed on; see `KeyframeClock`.
  var keyframeClock: KeyframeClock = .output
  /// Draws an audio visualizer into the layer's box for each frame instead of
  /// `frames`, which is then empty.
  var visualizer: AudioVisualizerRenderer? = nil
  /// Draws static layers in a row as one image instead of `frames`, which is
  /// then empty.
  var flattened: FlattenedLayers? = nil
  /// How the layer combines with the picture beneath it; see `blendLayer`.
  var blendMode: LayerBlendMode = .normal
  /// A shape the frames show through, drawn in their own box for each frame
  /// at its time on `keyframeClock`.
  var shapeMask: ShapeMaskRenderer? = nil
  /// Bends the picture beneath the layer through `frames`, a map of the glass,
  /// instead of drawing them.
  var glass: LayerGlassConfig? = nil

  /// The frame to display at composition time [currentTimeUs].
  ///
  /// Static layers always return their single frame. Animated layers map the
  /// elapsed time (relative to the layer's start) onto the frame timeline,
  /// looping or holding the last frame depending on [loop].
  func currentFrame(atUs currentTimeUs: Int64) -> CIImage {
    frames.frame(
      at: animatedFrameIndex(
        atUs: currentTimeUs, startUs: startUs, animationOffsetUs: animationOffsetUs,
        frameEndsUs: frameEndsUs, loop: loop))
  }

  /// Whether the layer shows at composition time `timeUs`; see
  /// `isWithinTimeRange`.
  func isShown(atUs timeUs: Int64) -> Bool {
    isWithinTimeRange(timeUs, startUs: startUs, endUs: endUs)
  }
}

/// Whether something shown from `startUs` to `endUs` shows at `timeUs`: from
/// `startUs` up to, but not including, `endUs` (`-1` = from the start, until
/// the end).
///
/// Clips and video effects keep to the same rule, so a frame at exactly
/// `endUs` shows what comes after the range, and of two ranges that meet there
/// only the later one shows.
func isWithinTimeRange(_ timeUs: Int64, startUs: Int64, endUs: Int64) -> Bool {
  (startUs == -1 || timeUs >= startUs) && (endUs == -1 || timeUs < endUs)
}

/// `time` in whole microseconds, rounded down, to match against time ranges in
/// whole microseconds.
///
/// Converted exactly rather than through seconds as a `Double`: a frame at
/// 4.1 s (2460/600) is 4.0999999… s as a `Double`, which truncates to the
/// microsecond before a range ending at 4.1 s and would still draw it there.
///
/// Rounded down, not to the nearest microsecond: a frame at 2/30 s
/// (66 666.67 µs) is before a range starting at 66 667 µs, and only the
/// rounded-down 66 666 says so. Media3 rounds frame times down too, so Android
/// draws that frame the same way.
func compositionTimeUs(_ time: CMTime) -> Int64 {
  CMTimeConvertScale(time, timescale: 1_000_000, method: .roundTowardNegativeInfinity).value
}

/// `time` rounded to the nearest whole microsecond, converted exactly.
///
/// The time the stabilization and keyframe-motion windows are built and looked
/// up with; layers, filters and effects use `compositionTimeUs`.
func nearestMicroseconds(_ time: CMTime) -> Int64 {
  CMTimeConvertScale(time, timescale: 1_000_000, method: .roundHalfAwayFromZero).value
}

/// Index of the animated-image frame on screen at composition time [currentTimeUs].
///
/// Playback starts [animationOffsetUs] into the animation when the layer appears
/// at [startUs] (`-1` = the start of the video), so several layers can carry one
/// animation on without restarting it. The offset counts toward [loop]: it wraps
/// around a looping animation and lands on the last frame of one that plays
/// once. Before the layer appears it shows the frame it will open on.
///
/// [frameEndsUs] is each frame's cumulative end within one playthrough,
/// ascending; its last entry is the playthrough's length.
func animatedFrameIndex(
  atUs currentTimeUs: Int64, startUs: Int64, animationOffsetUs: Int64,
  frameEndsUs: [Int64], loop: Bool
) -> Int {
  guard frameEndsUs.count > 1, let totalDurationUs = frameEndsUs.last, totalDurationUs > 0
  else { return 0 }
  let effectiveStartUs = startUs == -1 ? 0 : startUs
  let elapsedUs = max(0, currentTimeUs - effectiveStartUs)
  // Folded into one playthrough before it is added, so a huge offset cannot
  // overflow the sum (which traps); the frame it lands on is the same.
  let offsetUs = max(0, animationOffsetUs)
  var t = elapsedUs + (loop ? offsetUs % totalDurationUs : min(offsetUs, totalDurationUs))
  t = loop ? t % totalDurationUs : min(t, totalDurationUs - 1)
  for (index, end) in frameEndsUs.enumerated() where t < end {
    return index
  }
  return frameEndsUs.count - 1
}

/// Decodes an animated GIF into its frames and per-frame timeline.
///
/// Returns nil for non-animated sources (single frame / zero duration) so the
/// caller can fall back to a plain static decode.
private func decodeGifFrames(_ image: EncodedImage) -> (
  frames: [CIImage], frameEndsUs: [Int64]
)? {
  guard let source = image.imageSource else { return nil }
  let count = CGImageSourceGetCount(source)
  if count <= 1 { return nil }

  var frames: [CIImage] = []
  var frameEndsUs: [Int64] = []
  var accUs: Int64 = 0
  for index in 0..<count {
    guard let cgImage = CGImageSourceCreateImageAtIndex(source, index, nil) else { continue }
    accUs += Int64(gifFrameDelaySeconds(source, index) * 1_000_000)
    frames.append(CIImage(cgImage: cgImage))
    frameEndsUs.append(accUs)
  }
  if frames.count <= 1 || accUs <= 0 { return nil }
  return (frames, frameEndsUs)
}

/// A layer's frame sequence as frames and a timeline like a GIF's, or nil when
/// its first frame does not decode.
///
/// Each frame is decoded as it comes on screen (see `LayerFrames`), so a long
/// sequence holds its encoded bytes and one decoded frame. A later frame that
/// does not decode leaves the one before it on screen.
private func decodeFrameSequence(_ sequence: [ImageLayerFrameConfig]) -> (
  frames: LayerFrames, frameEndsUs: [Int64]
)? {
  guard let firstConfig = sequence.first,
    let first = decodeOrientedImage(firstConfig.image, cache: false)
  else { return nil }
  var frameEndsUs: [Int64] = []
  var accUs: Int64 = 0
  for frame in sequence {
    // The caller picks the durations, and an overflowing sum would trap.
    let (sum, overflow) = accUs.addingReportingOverflow(frame.durationUs)
    accUs = overflow ? .max : sum
    frameEndsUs.append(accUs)
  }
  let images = sequence.map(\.image)
  let frames = LayerFrames(count: sequence.count, first: first) { index in
    decodeOrientedImage(images[index], cache: false)
  }
  return (frames, frameEndsUs)
}

/// Reads the on-screen delay (seconds) of GIF frame [index], clamping very
/// small/zero values to 0.1s as browsers do.
private func gifFrameDelaySeconds(_ source: CGImageSource, _ index: Int) -> Double {
  let fallback = 0.1
  guard
    let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
    let gif = props[kCGImagePropertyGIFDictionary] as? [CFString: Any]
  else { return fallback }
  let unclamped = gif[kCGImagePropertyGIFUnclampedDelayTime] as? Double
  let clamped = gif[kCGImagePropertyGIFDelayTime] as? Double
  let delay = unclamped ?? clamped ?? fallback
  return delay < 0.011 ? fallback : delay
}

/// Rotates [overlay] clockwise by [radians] around its own center.
///
/// CoreImage uses a y-up coordinate space where a positive `rotationAngle`
/// turns counter-clockwise, so the sign is flipped to match the clockwise
/// (Flutter `Transform.rotate`) convention used by `ImageLayer.rotation`.
/// Rotating around the center keeps the layer's placement fixed while the
/// bounding box grows symmetrically.
private func rotateOverlayAroundCenter(_ overlay: CIImage, radians: Double) -> CIImage {
  if radians == 0 { return overlay }
  let cx = overlay.extent.midX
  let cy = overlay.extent.midY
  let transform = CGAffineTransform(translationX: cx, y: cy)
    .rotated(by: CGFloat(-radians))
    .translatedBy(x: -cx, y: -cy)
  return overlay.transformed(by: transform)
}

/// `image` transformed by `transform`, an AVFoundation transform such as a
/// track's `preferredTransform`, with its extent moved back to the origin.
///
/// AVFoundation transforms assume a top-left origin (y down), CIImage a
/// bottom-left one (y up). Applied to a CIImage as is, a rotation turns the
/// other way: the 90° of a portrait phone recording becomes -90°, and the
/// frame comes out upside down. So the image is flipped into y-down space
/// for the transform and flipped back afterwards.
///
/// Internal rather than private so RunnerTests can pin every orientation.
func applyingAVFoundationTransform(
  _ transform: CGAffineTransform, to image: CIImage
) -> CIImage {
  let flipY = CGAffineTransform(scaleX: 1, y: -1)
    .translatedBy(x: 0, y: -image.extent.height)
  var out = image.transformed(by: flipY.concatenating(transform))

  let flipBack = CGAffineTransform(scaleX: 1, y: -1)
    .translatedBy(x: 0, y: -out.extent.height)
  out = out.transformed(by: flipBack)

  let extent = out.extent
  if extent.origin.x != 0 || extent.origin.y != 0 {
    out = out.transformed(
      by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
  }
  return out
}

class VideoCompositor: NSObject, AVVideoCompositing {
  var blurSigma: Double = 0.0
  var overlayImageLayers: [ImageLayer] = []
  /// Set when a censor layer's mask did not decode. Every frame then fails:
  /// exporting without the layer would show what it was meant to hide.
  var hasUnreadableCensorMask = false
  var imageBytesWithCropping: Bool = false

  var rotateRadians: Double = 0
  var rotateTurns: Int = 0
  var flipX: Bool = false
  var flipY: Bool = false
  var cropX: CGFloat = 0
  var cropY: CGFloat = 0
  var scaleX: CGFloat = 1
  var scaleY: CGFloat = 1
  var cropWidth: CGFloat?
  var cropHeight: CGFloat?

  // Properties for handling orientation variations
  var originalNaturalSize: CGSize = .zero

  /// Fallback source track ID for older OS versions
  var sourceTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid

  /// The frame each clip is scaled to fit; see
  /// `VideoCompositorConfig.clipFrameSize`.
  var clipFrameSize: CGSize? = nil

  /// Exact output canvas size; the composed frame is letterboxed into it.
  var outputResolution: CGSize? = nil

  /// Color filter configs for per-frame LUT computation
  private var colorFilterConfigs: [ColorFilterConfig] = []

  /// Video effects (glitch, VHS, pixelate, …) with their time ranges, one
  /// pass per picture they are drawn as, the effects without a mask first;
  /// see `VideoEffectConfig.maskGroups(_:)`.
  private var videoEffectPasses: [VideoEffectPass] = []

  /// Effects the app registered itself, with the tracks of their earlier frames.
  private var customEffects: [CustomVideoEffectStage] = []

  /// Dip-to-color windows for fadeToBlack / fadeToWhite clip transitions
  private var fadeWindows: [FadeWindow] = []

  /// Per-clip chroma-key windows (single-track path).
  private var chromaKeyWindows: [ChromaKeyWindow] = []
  private var stabilizationWindows: [StabilizationWindow] = []
  private var motionWindows: [MotionWindow] = []
  private var frameBlendWindows: [FrameBlendWindow] = []
  private var motionTimeScale: Double = 1

  /// Decoded chroma-key background images, keyed by config, so a background is
  /// decoded once per render rather than once per frame.
  private var chromaBackgroundCache: [String: CIImage] = [:]

  /// Cache for computed color-filter LUTs keyed by the active filter indices
  private let lutCacheQueue = DispatchQueue(label: "lut.cache.queue")
  private var lutCache: [String: (data: Data, size: Int)] = [:]
  /// Insertion order of `lutCache`, so the oldest entry can be evicted.
  private var lutCacheOrder: [String] = []
  private let defaultLutSize = 33
  /// A 33³ cube is 574 KB; a long timeline with many distinct filter
  /// combinations would otherwise accumulate one per combination.
  private let lutCacheLimit = 8

  /// No-argument by AVFoundation's contract; the configuration arrives with
  /// the first request, see ``configureIfNeeded(from:)``.
  required override init() {
    super.init()
  }

  /// Guards ``isConfigured`` and the fields ``apply(_:)`` writes, in case the
  /// first requests of a session arrive on more than one thread.
  private let configurationLock = NSLock()
  private var isConfigured = false

  /// Applies the configuration carried by [instruction] the first time one is
  /// seen; later calls are no-ops.
  ///
  /// AVFoundation instantiates `customVideoCompositorClass` itself through a
  /// no-argument `init()`, so a render cannot hand its configuration over
  /// directly. Reading it off the instruction — rather than off a type-level
  /// slot filled in during setup — is what keeps concurrent renders apart:
  /// every session instantiates the same class, and the only per-render value
  /// that reaches an instance is the instruction of the request it is serving.
  ///
  /// Applying on the first request is not too late: the members AVFoundation
  /// touches before that (`sourcePixelBufferAttributes`,
  /// `requiredPixelBufferAttributesForRenderContext`, `renderContextChanged`)
  /// read no configuration.
  ///
  /// An instruction without a configuration leaves the compositor unconfigured
  /// rather than latching it, so a later instruction that carries one still
  /// takes effect.
  func configureIfNeeded(from instruction: AVVideoCompositionInstructionProtocol) {
    configurationLock.lock()
    defer { configurationLock.unlock() }
    guard !isConfigured,
      let config = (instruction as? CustomVideoCompositionInstruction)?.compositorConfig
    else { return }
    apply(config)
    isConfigured = true
  }

  var videoRotationDegrees: Double = 0.0
  var shouldApplyOrientationCorrection: Bool = false

  func apply(_ config: VideoCompositorConfig) {
    self.blurSigma = config.blurSigma
    self.rotateRadians = config.rotateRadians
    self.rotateTurns = config.rotateTurns
    self.flipX = config.flipX
    self.flipY = config.flipY
    self.cropX = config.cropX
    self.cropY = config.cropY
    self.cropWidth = config.cropWidth
    self.cropHeight = config.cropHeight
    self.scaleX = config.scaleX
    self.scaleY = config.scaleY
    self.imageBytesWithCropping = config.imageBytesWithCropping

    // Apply rotation metadata properties
    self.videoRotationDegrees = config.videoRotationDegrees
    self.shouldApplyOrientationCorrection = config.shouldApplyOrientationCorrection
    self.originalNaturalSize = config.originalNaturalSize
    self.sourceTrackID = config.sourceTrackID
    self.clipFrameSize = config.clipFrameSize
    self.outputResolution = config.outputResolution

    self.setOverlayImageLayers(from: config.imageLayerConfigs)
    self.colorFilterConfigs = config.colorFilterConfigs
    self.videoEffectPasses = VideoEffectConfig.maskGroups(config.videoEffects)
      .filter { !$0.effects.isEmpty }
      .map(VideoEffectPass.init)
    self.customEffects = config.customEffects
    self.fadeWindows = config.fadeWindows
    self.chromaKeyWindows = config.chromaKeyWindows
    self.stabilizationWindows = config.stabilizationWindows
    self.motionWindows = config.motionWindows
    self.frameBlendWindows = config.frameBlendWindows
    self.motionTimeScale = config.motionTimeScale
  }

  /// The source frame of a frame-blended clip mixed with the one after it, as
  /// far towards it as the moment of `request` lies between the two; the
  /// frame as it is everywhere else.
  private func applyFrameBlendStage(
    to image: CIImage, request: AVAsynchronousVideoCompositionRequest
  ) -> CIImage {
    guard !frameBlendWindows.isEmpty,
      let instruction = request.videoCompositionInstruction as? CustomVideoCompositionInstruction,
      instruction.frameBlendTrackID != kCMPersistentTrackID_Invalid
    else { return image }
    let tUs = Int64(
      (Double(nearestMicroseconds(request.compositionTime)) * motionTimeScale).rounded())
    guard
      let window = frameBlendWindows.first(where: { tUs >= $0.startUs && tUs < $0.endUs }),
      let weight = window.weight(atCompositionUs: tUs),
      let next = request.sourceFrame(byTrackID: instruction.frameBlendTrackID)
    else { return image }
    return blendFrames(image, CIImage(cvPixelBuffer: next), weight: weight)
  }

  /// Steadies the upright source frame shown at composition time `tUs` with
  /// its clip's stabilization, if any.
  private func applyStabilizationStage(to image: CIImage, atUs tUs: Int64) -> CIImage {
    guard !stabilizationWindows.isEmpty,
      let window = stabilizationWindows.first(where: { tUs >= $0.startUs && tUs < $0.endUs })
    else { return image }
    return applyStabilization(window.transform(atCompositionUs: tUs), to: image)
  }

  /// Steadies the upright source frame shown at composition time `tUs`, then
  /// moves it by its clip's keyframes, if any.
  private func applySourceFrameStages(to image: CIImage, atUs tUs: Int64) -> CIImage {
    let steadied = applyStabilizationStage(to: image, atUs: tUs)
    guard !motionWindows.isEmpty else { return steadied }
    let compositionUs = Int64((Double(tUs) * motionTimeScale).rounded())
    guard
      let window = motionWindows.first(where: {
        compositionUs >= $0.startUs && compositionUs < $0.endUs
      }),
      let motion = window.motion(atCompositionUs: compositionUs), !motion.isIdentity
    else { return steadied }
    return applyFrameMotion(motion, to: steadied)
  }

  /// The chroma key active at the given composition time, if any.
  ///
  /// Windows are per clip and never overlap, so the first match wins.
  private func activeChromaKey(at compositionTime: CMTime) -> ChromaKeyConfig? {
    guard !chromaKeyWindows.isEmpty else { return nil }
    let tUs = compositionTimeUs(compositionTime)
    for window in chromaKeyWindows
    where window.endUs > window.startUs && tUs >= window.startUs && tUs < window.endUs {
      return window.config
    }
    // The very last frame of the timeline can land exactly on the final
    // window's end, so clamp to it rather than emitting one unkeyed frame.
    //
    // Only ever by a frame, and only for the window that actually ends the
    // timeline. Windows are emitted per *keyed* clip, so the array is sparse:
    // an unconditional clamp applied the last keyed clip's key to every clip
    // after it, keying clips that carry no key at all.
    if let last = chromaKeyWindows.last, tUs >= last.endUs,
      tUs - last.endUs <= Self.chromaKeyEndClampToleranceUs
    {
      return last.config
    }
    return nil
  }

  /// How far past a window's end still counts as its final frame.
  ///
  /// One frame at 24 fps, the slowest rate worth accommodating; anything beyond
  /// that is a different clip, not a rounding edge.
  private static let chromaKeyEndClampToleranceUs: Int64 = 41_667

  /// Applies a dip-to-color (fade-to-black / fade-to-white) at the given
  /// composition time, if any fade window is active. The video is mixed toward
  /// the dip color by `dipAmount` (0 = full video, 1 = full color).
  private func applyFadeDip(to image: CIImage, at compositionTime: CMTime) -> CIImage {
    guard !fadeWindows.isEmpty else { return image }
    let tUs = compositionTimeUs(compositionTime)

    var dipAmount = 0.0
    var toWhite = false
    for w in fadeWindows where w.endUs > w.startUs && tUs >= w.startUs && tUs < w.endUs {
      let raw = Double(tUs - w.startUs) / Double(w.endUs - w.startUs)
      let eased = applyEasing(max(0, min(1, raw)), curve: w.curve)
      let amt = w.fadeIn ? (1.0 - eased) : eased
      if amt > dipAmount {
        dipAmount = amt
        toWhite = w.toWhite
      }
    }

    guard dipAmount > 0 else { return image }
    let s = CGFloat(1.0 - dipAmount)
    let b = toWhite ? CGFloat(dipAmount) : 0
    return image.applyingFilter(
      "CIColorMatrix",
      parameters: [
        "inputRVector": CIVector(x: s, y: 0, z: 0, w: 0),
        "inputGVector": CIVector(x: 0, y: s, z: 0, w: 0),
        "inputBVector": CIVector(x: 0, y: 0, z: s, w: 0),
        "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
        "inputBiasVector": CIVector(x: b, y: b, z: b, w: 0),
      ])
  }

  func setOverlayImageLayers(from layers: [ImageLayerConfig]) {
    overlayImageLayers = []
    hasUnreadableCensorMask = false
    var index = 0
    while index < layers.count {
      let run = staticLayerRunLength(layers, from: index)
      if run > 1 {
        let first = layers[index]
        overlayImageLayers.append(
          ImageLayer(
            frames: [],
            frameEndsUs: [0],
            loop: false,
            animationOffsetUs: 0,
            startUs: first.startUs,
            endUs: first.endUs,
            x: nil,
            y: nil,
            width: nil,
            height: nil,
            rotation: 0,
            animations: [],
            flattened: FlattenedLayers(layers: Array(layers[index..<index + run]))
          ))
        index += run
      } else {
        appendImageLayer(layers[index])
        index += 1
      }
    }
  }

  /// Adds what `layer` is drawn as to `overlayImageLayers`, unless it cannot be
  /// drawn.
  private func appendImageLayer(_ layer: ImageLayerConfig) {
    if let visualizer = layer.audioVisualizer {
      // A positioned visualizer has no box to fill without a size; Android
      // skips it as well.
      let isStretched = layer.x == nil && layer.y == nil
      if !isStretched && (layer.width == nil || layer.height == nil) { return }
      // Drawn for each frame; the layer's image is never read. A layer that
      // keyframes grow is drawn at its largest size, so it stays sharp.
      let growth = max(1, layer.keyframes.map(\.scale).max() ?? 1)
      overlayImageLayers.append(
        ImageLayer(
          frames: [],
          frameEndsUs: [0],
          loop: false,
          animationOffsetUs: 0,
          startUs: layer.startUs,
          endUs: layer.endUs,
          x: layer.x,
          y: layer.y,
          width: layer.width,
          height: layer.height,
          rotation: layer.rotation,
          animations: layer.animations,
          animationStartUs: layer.animationStartUs,
          animationEndUs: layer.animationEndUs,
          keyframes: layer.keyframes,
          keyframeClock: layer.keyframeClock,
          visualizer: AudioVisualizerRenderer(
            config: visualizer, rasterScale: CGFloat(growth)),
          blendMode: layer.blendMode
        ))
      return
    }
    let frames: LayerFrames
    let frameEndsUs: [Int64]

    if !layer.frames.isEmpty, layer.censor == nil {
      // A frame sequence plays like the frames of a GIF, from this one layer.
      // A censor layer keeps to its one mask image, whose failure to decode
      // fails the render rather than skipping the layer.
      guard let sequence = decodeFrameSequence(layer.frames) else { return }
      frames = sequence.frames
      frameEndsUs = sequence.frameEndsUs
    } else if let gif = decodeGifFrames(layer.image) {
      // Animated GIF: keep every frame and its timeline.
      frames = LayerFrames(decoded: gif.frames)
      frameEndsUs = gif.frameEndsUs
    } else {
      // Static image: decode the single frame, honoring its EXIF orientation
      // so a gallery photo is laid in upright rather than sideways.
      guard let image = decodeOrientedImage(layer.image) else {
        if layer.censor != nil { hasUnreadableCensorMask = true }
        return
      }
      frames = [image]
      frameEndsUs = [0]
    }

    overlayImageLayers.append(imageLayer(layer, frames: frames, frameEndsUs: frameEndsUs))
  }

  /// `layer` drawn from `frames`, shown over `frameEndsUs`.
  private func imageLayer(
    _ layer: ImageLayerConfig, frames: LayerFrames, frameEndsUs: [Int64]
  ) -> ImageLayer {
    ImageLayer(
      frames: frames,
      frameEndsUs: frameEndsUs,
      loop: layer.loop,
      animationOffsetUs: layer.animationOffsetUs,
      startUs: layer.startUs,
      endUs: layer.endUs,
      x: layer.x,
      y: layer.y,
      width: layer.width,
      height: layer.height,
      rotation: layer.rotation,
      animations: layer.animations,
      censor: layer.censor,
      animationStartUs: layer.animationStartUs,
      animationEndUs: layer.animationEndUs,
      keyframes: layer.keyframes,
      keyframeClock: layer.keyframeClock,
      blendMode: layer.blendMode,
      // A censor area has no image to shape.
      shapeMask: layer.censor == nil ? layer.shapeMask.map(ShapeMaskRenderer.init) : nil,
      glass: layer.censor == nil ? layer.glass : nil
    )
  }

  /// How many layers of a `FlattenedLayers` are drawn before their image is
  /// rendered, so that no more than these are decoded at once.
  private static let flattenBatchSize = 16

  /// The layers of `run` drawn into `imageRect`, each where `drawImageLayer`
  /// draws it on its own and over the ones before it, or `nil` when none of
  /// them decoded.
  func flattenedImage(_ run: FlattenedLayers, in imageRect: CGRect) -> CIImage? {
    run.image(in: imageRect) {
      // A context of its own, so nothing it caches outlives the drawing.
      let context = CIContext(options: [
        .workingColorSpace: NSNull(),
        .cacheIntermediates: false,
      ])
      guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
      var canvas = CIImage(color: .clear).cropped(to: imageRect)
      var drawn = false
      for start in stride(from: 0, to: run.layers.count, by: Self.flattenBatchSize) {
        let batch = run.layers[start..<min(start + Self.flattenBatchSize, run.layers.count)]
        autoreleasepool {
          var image = canvas
          for config in batch {
            guard let decoded = decodeOrientedImage(config.image, cache: false) else { continue }
            let layer = imageLayer(config, frames: [decoded], frameEndsUs: [0])
            image = drawImageLayer(layer, over: image, imageRect: imageRect, currentTimeUs: 0)
            drawn = true
          }
          // Rendered before the next batch is decoded, which lets go of the
          // decoded images of this one.
          guard
            let rendered = context.createCGImage(
              image, from: imageRect, format: .RGBA8, colorSpace: colorSpace)
          else { return }
          canvas = CIImage(cgImage: rendered).transformed(
            by: CGAffineTransform(translationX: imageRect.minX, y: imageRect.minY))
        }
      }
      return drawn ? canvas : nil
    }
  }

  /// Draws the overlay layers shown at [currentTimeUs] over [outputImage], in
  /// order, laid out in [imageRect]. A layer shows from its start up to, but
  /// not including, its end; see `ImageLayer.isShown(atUs:)`.
  func drawOverlayLayers(
    over outputImage: CIImage, imageRect: CGRect, atUs currentTimeUs: Int64
  ) -> CIImage {
    var image = outputImage
    for layer in overlayImageLayers where layer.isShown(atUs: currentTimeUs) {
      image = drawImageLayer(layer, over: image, imageRect: imageRect, currentTimeUs: currentTimeUs)
    }
    return image
  }

  /// Draws [layer] at [currentTimeUs] over [outputImage], laid out in
  /// [imageRect]; a censor layer instead hides the part of [outputImage] it
  /// covers, and a glass layer bends it.
  ///
  /// Internal rather than private so RunnerTests can compare static layers
  /// drawn as one image with the same layers drawn one by one.
  func drawImageLayer(
    _ layer: ImageLayer, over outputImage: CIImage, imageRect: CGRect, currentTimeUs: Int64
  ) -> CIImage {
    if let flattened = layer.flattened {
      guard let image = flattenedImage(flattened, in: imageRect) else { return outputImage }
      return image.composited(over: outputImage)
    }
    var img: CIImage
    if let visualizer = layer.visualizer {
      // The visualizer fills the layer's box, or the frame for a stretched
      // layer whatever its size, as on Android: drawn in its size and
      // stretched over the frame, a ring would come out as an ellipse.
      let box =
        layer.x == nil && layer.y == nil
        ? imageRect.size : CGSize(width: layer.width ?? 0, height: layer.height ?? 0)
      img = visualizer.image(atUs: currentTimeUs, box: box)
      // A box of no size draws nothing.
      if img.extent.isEmpty || img.extent.isInfinite { return outputImage }
    } else {
      img = layer.currentFrame(atUs: currentTimeUs)
    }

    if let w = layer.width, let h = layer.height {
      let sx = CGFloat(w) / img.extent.width
      let sy = CGFloat(h) / img.extent.height
      img = img.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
    }

    // A keyframed layer is placed and turned by its keyframes instead of its
    // own x, y and rotation; computeAnimation applies the turn and the scale.
    let keyframe = keyframePlacement(
      layer.keyframes, atUs: layer.keyframeClock.keyframeTimeUs(currentTimeUs))

    // A stretched layer is stretched over the frame before its shape mask, so
    // the shape keeps its own proportions there, as on Android.
    let stretched = keyframe == nil && layer.x == nil && layer.y == nil
    if stretched {
      img = img.transformed(
        by: CGAffineTransform(
          scaleX: imageRect.width / img.extent.width,
          y: imageRect.height / img.extent.height))
    }

    // The shape mask in the layer's own upright box, before the layer is
    // placed, turned and animated, so it moves with the layer as well.
    if let shapeMask = layer.shapeMask {
      let matte = shapeMask.matte(
        atKeyframeUs: layer.keyframeClock.keyframeTimeUs(currentTimeUs), size: img.extent.size)
      img =
        layer.glass == nil ? applyLayerMatte(matte, to: img) : applyGlassMatte(matte, to: img)
    }

    let overlay: CIImage
    if let keyframe {
      let cgY = imageRect.height - CGFloat(keyframe.y) - img.extent.height
      overlay = img.transformed(
        by: CGAffineTransform(translationX: CGFloat(keyframe.x), y: cgY))
    } else if stretched {
      overlay = img
    } else {
      let posX = CGFloat(layer.x ?? 0)
      let posY = CGFloat(layer.y ?? 0)
      let cgY = imageRect.height - posY - img.extent.height
      overlay = img.transformed(
        by: CGAffineTransform(translationX: posX, y: cgY))
    }

    let rotated =
      keyframe == nil ? rotateOverlayAroundCenter(overlay, radians: layer.rotation) : overlay
    let (opacity, animTransform, untilted) = computeAnimation(
      layer: layer,
      currentTimeUs: currentTimeUs,
      overlayExtent: rotated.extent,
      frameExtent: imageRect,
      keyframe: keyframe
    )
    if let glass = layer.glass {
      let scale = abs(animTransform.a * animTransform.d - animTransform.b * animTransform.c)
      return applyLayerGlass(
        glass, to: outputImage,
        map: placedOverlay(rotated, opacity: opacity, transform: animTransform),
        frame: imageRect, scale: Double(scale.squareRoot()))
    }
    guard let censor = layer.censor else {
      return blendLayer(
        placedOverlay(rotated, opacity: opacity, transform: animTransform),
        over: outputImage, mode: layer.blendMode)
    }
    let mask = placedOverlay(rotated, opacity: opacity, transform: animTransform)
    // A wiggle, a spin or a keyframe turn tilts the hidden area, but its
    // pixelate blocks stay put where the upright area starts them, as on
    // Android, instead of following the corner of the box around it.
    return applyLayerCensor(
      censor, to: outputImage, mask: mask, frame: imageRect,
      blockArea: rotated.extent.applying(untilted))
  }

  /// Computes the color-filter cube active at the given composition time.
  ///
  /// Results are cached so each unique combination is built only once.
  ///
  /// Internal rather than private so RunnerTests can pin when a filter
  /// applies.
  func getLUTForActiveFilters(at compositionTime: CMTime) -> (data: Data, size: Int)? {
    guard !colorFilterConfigs.isEmpty else { return nil }

    let currentTimeUs = compositionTimeUs(compositionTime)

    var activeIndices: [Int] = []
    for (index, filter) in colorFilterConfigs.enumerated()
    where filter.isActive(atUs: currentTimeUs) {
      activeIndices.append(index)
    }

    guard !activeIndices.isEmpty else { return nil }
    let cacheKey = "cf:" + activeIndices.map { String($0) }.joined(separator: ",")

    // Check cache
    var cached: (data: Data, size: Int)?
    lutCacheQueue.sync {
      cached = lutCache[cacheKey]
    }
    if let cached = cached {
      return cached
    }

    let activeMatrices = activeIndices.map { colorFilterConfigs[$0].matrix }
    let combined = combineColorMatrices(activeMatrices)
    guard combined.count == 20 else { return nil }
    guard let data = generateLUTData(from: combined, size: defaultLutSize) else {
      return nil
    }

    let result = (data: data, size: defaultLutSize)
    lutCacheQueue.sync {
      if lutCache[cacheKey] == nil {
        lutCache[cacheKey] = result
        lutCacheOrder.append(cacheKey)
        while lutCacheOrder.count > lutCacheLimit {
          lutCache.removeValue(forKey: lutCacheOrder.removeFirst())
        }
      }
    }
    return result
  }

  /// Applies the active color cube at the given composition time.
  private func applyColorFilter(to image: CIImage, at compositionTime: CMTime) -> CIImage {
    guard let lut = getLUTForActiveFilters(at: compositionTime),
      let lutFilter = CIFilter(name: "CIColorCube")
    else {
      return image
    }
    lutFilter.setValue(lut.size, forKey: "inputCubeDimension")
    lutFilter.setValue(lut.data, forKey: "inputCubeData")
    lutFilter.setValue(image, forKey: kCIInputImageKey)
    return lutFilter.outputImage ?? image
  }

  /// Applies the custom effects active at the request's time, in order, to
  /// the oriented frame.
  ///
  /// Each effect's earlier frames come from the delayed copies of the video
  /// track (see `applyCustomVideoEffectHistory`) and go through the same
  /// chroma key and orientation as the frame itself, then are resampled to
  /// the effect's history scale. A copy without a frame at this time, at the
  /// start of a clip, hands the effect `nil`.
  private func applyCustomEffectStage(
    to image: CIImage, request: AVAsynchronousVideoCompositionRequest,
    orientation: CGAffineTransform?
  ) -> CIImage {
    guard !customEffects.isEmpty else { return image }
    let tUs = compositionTimeUs(request.compositionTime)
    let extent = image.extent
    var output = image
    for stage in customEffects where stage.config.isActive(atUs: tUs) {
      let history: [CIImage?] = zip(stage.historyTrackIDs, stage.historyOffsetsUs).map {
        trackID, offsetUs in
        guard trackID != kCMPersistentTrackID_Invalid,
          let buffer = request.sourceFrame(byTrackID: trackID)
        else { return nil }
        var frame = applyChromaKeyStage(
          to: CIImage(cvPixelBuffer: buffer), at: request.compositionTime)
        if let orientation {
          frame = applyingAVFoundationTransform(orientation, to: frame)
        }
        // The earlier frame steadied and moved as it was when it was on
        // screen.
        frame = applySourceFrameStages(
          to: frame,
          atUs: nearestMicroseconds(request.compositionTime)
            - offsetUs)
        return resampled(frame, scale: stage.historyScale).cropped(to: extent)
      }
      let frame = CustomVideoEffectFrame(
        image: output,
        timeUs: tUs,
        effectTimeUs: tUs - (stage.config.startUs ?? 0),
        history: history)
      let rendered = stage.renderer.render(frame).cropped(to: extent)
      if let shapeMask = stage.shapeMask {
        // The mask belongs to the exported frame, which this upright frame
        // only becomes once it is turned, so the matte is drawn turned and
        // turned back onto it.
        let matte = turnedBackMatte(
          shapeMask, atKeyframeUs: tUs - (stage.config.startUs ?? 0), over: extent,
          turn: turnOfUprightFrame)
        output = ShapeMaskMatte.blend(rendered, over: output, matte: matte)
      } else {
        output = rendered
      }
    }
    return output
  }

  /// The flip and rotation the upright frame, as the custom effects see it,
  /// takes on its way to the exported frame: on the `imageBytesWithCropping`
  /// path the flip and then the rotation, on the other the rotation and then
  /// the flip.
  private var turnOfUprightFrame: CGAffineTransform {
    let flip = CGAffineTransform(scaleX: flipX ? -1 : 1, y: flipY ? -1 : 1)
    return imageBytesWithCropping
      ? flip.concatenating(quarterTurns) : quarterTurns.concatenating(flip)
  }

  /// `renderer`'s mask, drawn over `extent` as it shows once turned by
  /// `turn`, and turned back onto `extent`.
  private func turnedBackMatte(
    _ renderer: ShapeMaskRenderer, atKeyframeUs keyframeTimeUs: Int64, over extent: CGRect,
    turn: CGAffineTransform
  ) -> CIImage {
    let turned = extent.applying(turn)
    return renderer.matte(atKeyframeUs: keyframeTimeUs, size: turned.size)
      .transformed(
        by: CGAffineTransform(translationX: turned.minX, y: turned.minY)
          .concatenating(turn.inverted()))
  }

  /// `image` brought down to `scale` of its size and back up, the detail an
  /// earlier frame kept at that scale has on Android.
  private func resampled(_ image: CIImage, scale: CGFloat) -> CIImage {
    guard scale < 1 else { return image }
    let extent = image.extent
    let small = image.applyingFilter(
      "CILanczosScaleTransform",
      parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1])
    let size = small.extent
    guard size.width > 0, size.height > 0 else { return image }
    return small.samplingLinear().transformed(
      by: CGAffineTransform(scaleX: extent.width / size.width, y: extent.height / size.height))
  }

  /// Applies the video effects active at the given composition time.
  ///
  /// `orientation` is a flip and rotation still to come after this stage. An
  /// effect's slices, scanlines and sizes belong to the exported frame, as on
  /// Android and in the preview, so the stage runs on the frame turned that
  /// way, and the frame is turned back afterwards.
  ///
  /// Each pass draws one picture of effects; a masked one is laid over the
  /// picture before it through its mask, drawn over the turned frame. On the
  /// path without `imageBytesWithCropping` this stage follows the crop and
  /// the scale, which `uncropped` describes: the mask is drawn over the frame
  /// before them, as on Android, and cropped and scaled along with it, while
  /// the effects' own sizes follow the cropped frame.
  private func applyVideoEffectStage(
    to image: CIImage, at compositionTime: CMTime, orientation: CGAffineTransform = .identity,
    uncropped: UncroppedFrame? = nil
  ) -> CIImage {
    guard !videoEffectPasses.isEmpty else { return image }
    let tUs = compositionTimeUs(compositionTime)
    var output = orientation.isIdentity ? image : image.transformed(by: orientation)
    for pass in videoEffectPasses {
      let frame = VideoEffectConfig.resolve(pass.effects, atUs: tUs)
      guard let shapeMask = pass.shapeMask else {
        output = applyVideoEffect(to: output, frame)
        continue
      }
      guard !frame.isIdentity else { continue }
      let keyframeTimeUs = tUs - pass.originUs
      let matte: CIImage
      if let uncropped {
        matte = turnedBackMatte(
          shapeMask, atKeyframeUs: keyframeTimeUs, over: uncropped.extent,
          turn: turnOfUprightFrame
        ).transformed(by: uncropped.toOutput)
      } else {
        let extent = output.extent
        matte = shapeMask.matte(atKeyframeUs: keyframeTimeUs, size: extent.size)
          .transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
      }
      output = ShapeMaskMatte.blend(applyVideoEffect(to: output, frame), over: output, matte: matte)
    }
    return orientation.isIdentity ? output : output.transformed(by: orientation.inverted())
  }

  /// The flip and then the rotation the `imageBytesWithCropping` path applies
  /// after the video effects, as an exact matrix: quarter turns built from
  /// `rotationAngle` carry rounding errors that would resample the frame.
  private var flipThenRotation: CGAffineTransform {
    CGAffineTransform(scaleX: flipX ? -1 : 1, y: flipY ? -1 : 1).concatenating(quarterTurns)
  }

  /// The render's rotation, as an exact matrix.
  private var quarterTurns: CGAffineTransform {
    let (cos, sin): (CGFloat, CGFloat) = [(1, 0), (0, 1), (-1, 0), (0, -1)][
      (rotateTurns % 4 + 4) % 4]
    return CGAffineTransform(a: cos, b: sin, c: -sin, d: cos, tx: 0, ty: 0)
  }

  /// Removes the chroma key from a source frame and fills the keyed area.
  ///
  /// Runs on the **raw source frame**, before crop, rotation, flip and scale.
  /// Three reasons:
  ///
  /// 1. It is a single insertion point that covers both branches of the
  ///    `imageBytesWithCropping` split, where the color filter is duplicated.
  ///    Applying it inside `applyColorFilter` instead would place it before the
  ///    crop in one branch and after it in the other, so a background *image*
  ///    would be cropped along with the video in one case and not the other.
  /// 2. It matches the Android ordering exactly: there the chroma shader is
  ///    first in the per-clip chain and `SingleColorLut` grades whatever it
  ///    produced — so a color filter grades the substituted background too.
  ///    Folding the filter into the key's kernel instead would grade only the
  ///    video and leave the background at its raw color.
  /// 3. It keys unresampled pixels, which keeps the soft edge crisp.
  ///
  /// Chaining the color filter's own `CIColorCube` afterwards is safe precisely
  /// because the background has already been composited: the frame is opaque
  /// again, so the second cube resetting alpha from its own data changes
  /// nothing. Without a background it would un-key the frame — which is why the
  /// single-track path substitutes opaque black for a transparent key, and why
  /// the layered path keys inside `composeLayered` instead.
  private func applyChromaKeyStage(to image: CIImage, at compositionTime: CMTime)
    -> CIImage
  {
    guard let chroma = activeChromaKey(at: compositionTime) else { return image }
    return compositeChromaBackground(applyChromaKeyKernel(to: image, chroma), chroma)
  }

  /// Fills the keyed-out area with the key's background.
  ///
  /// A nil background leaves the image transparent, which only carries meaning
  /// on the layered path — the single-track path substitutes opaque black long
  /// before this, in `CompositionBuilder.computeChromaKeyWindows`.
  private func compositeChromaBackground(_ image: CIImage, _ config: ChromaKeyConfig)
    -> CIImage
  {
    let extent = image.extent
    guard extent.width > 0, extent.height > 0 else { return image }

    if let background = chromaBackgroundImage(for: config) {
      return image.composited(over: scaleToFill(background, extent))
    }

    // A background image that will not decode must not quietly leave the keyed
    // area transparent: on the layered path that shows the layer below instead
    // of the requested backdrop, and Android would disagree. Fill with opaque
    // black, matching `ChromaKeyEffect`'s fallback for the same case.
    if config.backgroundImage != nil {
      return image.composited(over: CIImage(color: .black).cropped(to: extent))
    }

    guard config.backgroundColor != -1 else { return image }
    let argb = config.backgroundColor
    // Alpha is deliberately ignored: the fill replaces the removed screen
    // rather than tinting it, and Android's shader has no alpha uniform for it.
    // `ChromaKey.toAsyncMap` asserts the color is opaque, so this only bites in
    // release. For a see-through result the key is left backgroundless and the
    // backdrop goes on a lower layer.
    let color = CIColor(
      red: CGFloat((argb >> 16) & 0xFF) / 255.0,
      green: CGFloat((argb >> 8) & 0xFF) / 255.0,
      blue: CGFloat(argb & 0xFF) / 255.0,
      alpha: 1.0)
    return image.composited(over: CIImage(color: color).cropped(to: extent))
  }

  /// Stretches [image] to exactly cover [extent].
  ///
  /// Matches `ImageLayer`'s "no offset means stretch to the frame" semantics and
  /// the Android shader, which samples the background with the frame's own
  /// texture coordinates.
  private func scaleToFill(_ image: CIImage, _ extent: CGRect) -> CIImage {
    let source = image.extent
    guard source.width > 0, source.height > 0 else { return image }
    let scaled = image.transformed(
      by: CGAffineTransform(
        scaleX: extent.width / source.width, y: extent.height / source.height))
    return scaled.transformed(
      by: CGAffineTransform(
        translationX: extent.minX - scaled.extent.minX,
        y: extent.minY - scaled.extent.minY))
  }

  /// The decoded background image for [config], decoded once and cached.
  private func chromaBackgroundImage(for config: ChromaKeyConfig) -> CIImage? {
    guard let image = config.backgroundImage else { return nil }
    if let cached = chromaBackgroundCache[config.cacheKey] { return cached }

    // Oriented on decode: a portrait background photo is stored as landscape
    // pixels plus an EXIF tag, and would otherwise be keyed in rotated 90°.
    guard let ciImage = decodeOrientedImage(image) else { return nil }
    chromaBackgroundCache[config.cacheKey] = ciImage
    return ciImage
  }

  private let context = CIContext(options: [
    .workingColorSpace: NSNull(),
    .outputColorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
  ])

  var sourcePixelBufferAttributes: [String: any Sendable]? = [
    kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
  ]

  var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = [
    kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
  ]

  private var renderContext: AVVideoCompositionRenderContext?

  func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {
    renderContext = newRenderContext
  }

  /// Composites all layers of a layered instruction onto the composition canvas.
  ///
  /// Layers are drawn bottom-to-top over the instruction's background color.
  /// Each layer's source frame is keyed, oriented, masked, scaled into its
  /// destination rect per its fit mode, clipped to that rect, turned by the
  /// placement's rotation, and blended with its opacity.
  private func composeLayered(
    request: AVAsynchronousVideoCompositionRequest,
    instruction: CustomVideoCompositionInstruction
  ) -> CIImage? {
    let renderSize = request.renderContext.size
    let canvasHeight = renderSize.height

    let bg = instruction.backgroundColor ?? CGColor(red: 0, green: 0, blue: 0, alpha: 1)
    var canvas = CIImage(color: CIColor(cgColor: bg))
      .cropped(to: CGRect(origin: .zero, size: renderSize))
    let currentTimeUs = compositionTimeUs(request.compositionTime)

    for placement in instruction.layerPlacements {
      // Where the layer's keyframes put it on this frame, if it has any.
      let (targetRect, rotation, opacity) = placement.resolved(
        atUs: currentTimeUs, renderSize: renderSize)

      guard let buffer = request.sourceFrame(byTrackID: placement.trackID) else { continue }
      var img = CIImage(cvPixelBuffer: buffer)

      // 0. Remove this layer's chroma key on its raw source frame, before any
      //    orientation or scaling. A key without a background stays transparent
      //    here — unlike the single-track path, there really is something
      //    underneath, and step 5's composite lets it show through.
      if let key = placement.chromaKey {
        img = applyChromaKeyKernel(to: img, key)
        img = compositeChromaBackground(img, key)
      }

      // 1. Orient using the source preferred transform (rotation + mirror
      //    metadata), then normalize the extent back to the origin.
      let preferred = placement.preferredTransform
      if !preferred.isIdentity {
        img = applyingAVFoundationTransform(preferred, to: img)
      }

      // 1b. Shape the upright frame with the layer's mask, after its chroma
      //     key and before it is scaled into place, so the shape moves, scales
      //     and turns with the clip. Upright rather than raw, as on Android,
      //     where Media3 hands the effects a frame already turned by its
      //     rotation metadata.
      if let matte = placement.matte {
        img = applyLayerMatte(matte.image, to: img)
      }
      // The shape mask in the same place, drawn for this frame.
      if let shapeMask = placement.shapeMask {
        let matte = shapeMask.matte(
          atKeyframeUs: placement.keyframeClock.keyframeTimeUs(currentTimeUs),
          size: img.extent.size)
        img = applyLayerMatte(matte, to: img)
      }

      let srcSize = img.extent.size
      guard srcSize.width > 0, srcSize.height > 0 else { continue }

      // 2. Destination rect in canvas pixels (top-left origin); nil = full canvas.
      let topLeftRect = targetRect ?? CGRect(origin: .zero, size: renderSize)
      // Convert to CoreImage's bottom-left origin.
      let ciRect = CGRect(
        x: topLeftRect.minX,
        y: canvasHeight - topLeftRect.minY - topLeftRect.height,
        width: topLeftRect.width,
        height: topLeftRect.height)

      // 3. Scale per fit mode.
      let sxFill = ciRect.width / srcSize.width
      let syFill = ciRect.height / srcSize.height
      let sx: CGFloat
      let sy: CGFloat
      switch placement.fit {
      case "contain":
        let s = min(sxFill, syFill)
        sx = s
        sy = s
      case "cover":
        let s = max(sxFill, syFill)
        sx = s
        sy = s
      default:  // "fill"
        sx = sxFill
        sy = syFill
      }

      let scaledW = srcSize.width * sx
      let scaledH = srcSize.height * sy
      let tx = ciRect.minX + (ciRect.width - scaledW) / 2
      let ty = ciRect.minY + (ciRect.height - scaledH) / 2

      img = img.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
      img = img.transformed(
        by: CGAffineTransform(
          translationX: tx - img.extent.origin.x, y: ty - img.extent.origin.y))

      // 4. Clip to the destination rect so "cover" overflow doesn't bleed.
      img = img.cropped(to: ciRect)

      // 4b. Turn the clipped box around its own centre. Step 3 centres the
      //     scaled frame inside ciRect, so whichever rectangle the crop
      //     leaves behind is concentric with the box — ciRect itself for
      //     `cover` and `fill`, and for `contain` the smaller frame, since
      //     `cropped(to:)` returns the intersection rather than the rect it
      //     is given. Either way the helper's centre is the box centre.
      //     Turning *after* the crop is what keeps `cover` overflow cut at
      //     the box edge instead of swinging back into view.
      img = rotateOverlayAroundCenter(img, radians: rotation)

      // 5. Apply opacity and blend onto the canvas composed below.
      canvas = blendLayer(
        placedOverlay(img, opacity: Double(opacity), transform: .identity),
        over: canvas, mode: placement.blendMode)
    }

    return canvas.cropped(to: CGRect(origin: .zero, size: renderSize))
  }

  /// Emits an opaque black frame as a last resort for a layered window that
  /// produced no image (e.g. a gap with no active layers).
  private func finishWithBackground(_ request: AVAsynchronousVideoCompositionRequest) {
    if let buffer = request.renderContext.newPixelBuffer() {
      CVPixelBufferLockBaseAddress(buffer, [])
      if let addr = CVPixelBufferGetBaseAddress(buffer) {
        memset(addr, 0, CVPixelBufferGetDataSize(buffer))
      }
      CVPixelBufferUnlockBaseAddress(buffer, [])
      request.finish(withComposedVideoFrame: buffer)
    } else {
      request.finish(with: NSError(domain: "VideoCompositor", code: -3, userInfo: nil))
    }
  }

  func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
    configureIfNeeded(from: request.videoCompositionInstruction)

    if hasUnreadableCensorMask {
      request.finish(
        with: NSError(
          domain: "VideoCompositor", code: -4,
          userInfo: [
            NSLocalizedDescriptionKey:
              "A censor layer's mask image did not decode, so the area it hides cannot be hidden"
          ]))
      return
    }

    var outputImage: CIImage
    // Whether the picture is that of a clip of another aspect ratio, which
    // still has to be centered in the frame. Until then it lies at the origin,
    // so everything drawn on it is laid out on the clip, as on Android.
    var fillsPartOfFrame = false

    if let layeredInstruction = request.videoCompositionInstruction
      as? CustomVideoCompositionInstruction, layeredInstruction.isLayered
    {
      // Layered (multi-track) compositing path.
      guard let composed = composeLayered(request: request, instruction: layeredInstruction)
      else {
        finishWithBackground(request)
        return
      }
      outputImage = composed
    } else {
      // Single-track path: take one source frame and place it in the frame.
      // Try to get source buffer from the first available track
      var sourceBuffer: CVPixelBuffer?

      // With delayed copies of the video track required as well, the first
      // source track is not necessarily the video itself; ask for it by id.
      if let custom = request.videoCompositionInstruction as? CustomVideoCompositionInstruction,
        custom.requiresExtraTracks
      {
        sourceBuffer = request.sourceFrame(byTrackID: custom.primaryTrackID)
      }

      if sourceBuffer == nil, !request.sourceTrackIDs.isEmpty {
        sourceBuffer = request.sourceFrame(byTrackID: request.sourceTrackIDs[0].int32Value)
      }

      // Fallback 1: Try to get track ID from layer instruction if sourceTrackIDs is empty
      // This can happen on older iOS versions (iPhone 7, iOS 15)
      if sourceBuffer == nil,
        let instruction = request.videoCompositionInstruction as? CustomVideoCompositionInstruction,
        let layerInstruction = instruction.layerInstructions.first
      {
        let trackID = layerInstruction.trackID
        if trackID != kCMPersistentTrackID_Invalid {
          sourceBuffer = request.sourceFrame(byTrackID: trackID)
        }
      }

      // Fallback 2: Use the pre-configured sourceTrackID from VideoCompositorConfig
      // This is set during composition building and guarantees we have the correct track ID
      if sourceBuffer == nil && sourceTrackID != kCMPersistentTrackID_Invalid {
        sourceBuffer = request.sourceFrame(byTrackID: sourceTrackID)
      }

      guard let sourceBuffer = sourceBuffer else {
        // Last-resort fallback: output a black frame rather than aborting the entire render.
        // This can happen for certain MP4 files where the container duration slightly exceeds
        // the video track's actual decoded frames, causing AVFoundation to call the compositor
        // for a time slot where no pixel buffer is available.
        if let ctx = renderContext, let blackBuffer = ctx.newPixelBuffer() {
          CVPixelBufferLockBaseAddress(blackBuffer, [])
          if let addr = CVPixelBufferGetBaseAddress(blackBuffer) {
            memset(addr, 0, CVPixelBufferGetDataSize(blackBuffer))
          }
          CVPixelBufferUnlockBaseAddress(blackBuffer, [])
          request.finish(withComposedVideoFrame: blackBuffer)
        } else {
          request.finish(
            with: NSError(
              domain: "VideoCompositor", code: 0,
              userInfo: [
                NSLocalizedDescriptionKey:
                  "No source tracks available for compositing (sourceTrackIDs: \(request.sourceTrackIDs.count), configTrackID: \(sourceTrackID))"
              ]))
        }
        return
      }

      outputImage = CIImage(cvPixelBuffer: sourceBuffer)

      // A slowed-down frame-blended clip mixes in its next source frame
      // first, so every stage after it, the chroma key included, sees the
      // mixed frame as a frame of its own, as on Android.
      outputImage = applyFrameBlendStage(to: outputImage, request: request)

      // Remove the chroma key on the raw decoded frame and fill the keyed area
      // with its background — before the layer-instruction transform below,
      // which on a mixed-resolution timeline is a real bilinear resample. Keying
      // interpolated pixels widens the matte edge by an invented pixel and runs
      // the ramp over colors the decoder never produced. Android keys first for
      // the same reason (`applyChromaKey` is added ahead of
      // `VideoCompositionTransformation` in the effect chain).
      outputImage = applyChromaKeyStage(to: outputImage, at: request.compositionTime)

      // Apply layer instruction transform first (video scaling/centering/rotation)
      // This ensures all videos are properly sized and oriented before applying user effects.
      // The layerInstruction contains the preferredTransform which already handles video rotation
      // from portrait to landscape or vice versa, so no additional orientation correction is needed.

      // Extract layer instruction from CustomVideoCompositionInstruction
      var layerInstruction: AVVideoCompositionLayerInstruction?
      if let customInstruction = request.videoCompositionInstruction
        as? CustomVideoCompositionInstruction,
        let firstLayerInstruction = customInstruction.layerInstructions.first
      {
        layerInstruction = firstLayerInstruction
      }

      var orientation: CGAffineTransform?
      if let layerInstruction = layerInstruction {
        var startTransform = CGAffineTransform.identity
        var endTransform = CGAffineTransform.identity
        var timeRange = CMTimeRange.zero

        // Get the transform at the current composition time
        let hasTransform = layerInstruction.getTransformRamp(
          for: request.compositionTime,
          start: &startTransform,
          end: &endTransform,
          timeRange: &timeRange
        )

        if hasTransform && !startTransform.isIdentity {
          outputImage = applyingAVFoundationTransform(startTransform, to: outputImage)
          orientation = startTransform
        }
      }
      fillsPartOfFrame = isSmallerThanFrame(outputImage)

      // On the upright frame, whose size the stabilization's and the
      // keyframes' shifts are fractions of.
      outputImage = applySourceFrameStages(
        to: outputImage,
        atUs: nearestMicroseconds(request.compositionTime))

      outputImage = applyCustomEffectStage(
        to: outputImage, request: request, orientation: orientation)
    }

    var center = CGPoint(x: outputImage.extent.midX, y: outputImage.extent.midY)

    // Apply user-defined effects (crop, rotation, flip, scale)
    var transform = CGAffineTransform.identity

    // Apply LUT, blur, and flip BEFORE overlay when imageBytesWithCropping is enabled
    // This ensures these effects only affect the video, not the overlay
    if imageBytesWithCropping {
      // Video effects right before the color filter, as on Android and in the
      // Flutter preview, so a filter colors the distorted picture. The flip
      // and rotation only follow after the overlay on this path.
      outputImage = applyVideoEffectStage(
        to: outputImage, at: request.compositionTime, orientation: flipThenRotation)

      // Apply color filter (timed LUT) to video only
      outputImage = applyColorFilter(to: outputImage, at: request.compositionTime)

      // Apply blur to video only
      outputImage = applyBlur(to: outputImage, keepingExtent: fillsPartOfFrame)

      // Apply flip to video only (before adding overlay)
      if flipX || flipY {
        let flipScaleX: CGFloat = flipX ? -1 : 1
        let flipScaleY: CGFloat = flipY ? -1 : 1

        let flipTransform = CGAffineTransform(translationX: center.x, y: center.y)
          .scaledBy(x: flipScaleX, y: flipScaleY)
          .translatedBy(x: -center.x, y: -center.y)

        outputImage = outputImage.transformed(by: flipTransform)

        // Normalize position after flip
        let flippedExtent = outputImage.extent
        if flippedExtent.origin.x != 0 || flippedExtent.origin.y != 0 {
          let translation = CGAffineTransform(
            translationX: -flippedExtent.origin.x,
            y: -flippedExtent.origin.y
          )
          outputImage = outputImage.transformed(by: translation)
        }
        center = CGPoint(x: outputImage.extent.midX, y: outputImage.extent.midY)
      }
    }

    // Apply overlay BEFORE crop if imageBytesWithCropping is enabled
    if imageBytesWithCropping {
      let imageRect = outputImage.extent

      // Apply time-based overlay layers
      let currentTimeUs = compositionTimeUs(request.compositionTime)
      outputImage = drawOverlayLayers(over: outputImage, imageRect: imageRect, atUs: currentTimeUs)

      // Clip overlay content that animated beyond the frame back to the frame
      // extent so a subsequent crop and the final render operate on the exact
      // video frame, not an extent inflated by an off-frame overlay.
      outputImage = outputImage.cropped(to: imageRect)
    }

    // The crop is measured in the frame, so a picture that fills only part of
    // it is placed first. Without a crop it keeps its own size for now.
    if fillsPartOfFrame, let clipFrameSize, cropsFrame(of: clipFrameSize) {
      outputImage = letterbox(outputImage, into: clipFrameSize)
      fillsPartOfFrame = false
    }

    // The upright frame before the crop, which the masks of the video effects
    // are measured on once it is turned, and what has moved it since: on the
    // path without `imageBytesWithCropping` the effects follow the crop.
    var uncropped = UncroppedFrame(extent: outputImage.extent, toOutput: .identity)

    // Cropping
    if !fillsPartOfFrame, cropX != 0 || cropY != 0 || cropWidth != nil || cropHeight != nil {
      let inputExtent = outputImage.extent
      let videoWidth = inputExtent.width
      let videoHeight = inputExtent.height

      let x = cropX
      var y = cropY
      let width = cropWidth ?? (videoWidth - x)
      let height = cropHeight ?? (videoHeight - y)

      y = videoHeight - height - y

      let cropRect = CGRect(x: x, y: y, width: width, height: height)

      outputImage = outputImage.cropped(to: cropRect)
      let toCrop = CGAffineTransform(translationX: -cropRect.origin.x, y: -cropRect.origin.y)
      outputImage = outputImage.transformed(by: toCrop)
      uncropped.toOutput = uncropped.toOutput.concatenating(toCrop)
      center = CGPoint(x: outputImage.extent.midX, y: outputImage.extent.midY)
    }

    // Rotation
    if rotateRadians != 0 {
      // Rotate the image
      let rotation = CGAffineTransform(rotationAngle: rotateRadians)
      let rotatedImage = outputImage.transformed(by: rotation)

      // Get the new bounding box after rotation
      let rotatedExtent = rotatedImage.extent

      // Translate to (0, 0)
      let translation = CGAffineTransform(
        translationX: -rotatedExtent.origin.x, y: -rotatedExtent.origin.y)
      outputImage = rotatedImage.transformed(by: translation)
      uncropped.toOutput = uncropped.toOutput.concatenating(rotation).concatenating(translation)
      center = CGPoint(x: outputImage.extent.midX, y: outputImage.extent.midY)
    }

    // Flipping (only if NOT imageBytesWithCropping - otherwise already applied before overlay)
    if !imageBytesWithCropping && (flipX || flipY) {
      let scaleX: CGFloat = flipX ? -1 : 1
      let scaleY: CGFloat = flipY ? -1 : 1

      let flipTransform = CGAffineTransform(translationX: center.x, y: center.y)
        .scaledBy(x: scaleX, y: scaleY)
        .translatedBy(x: -center.x, y: -center.y)

      transform = transform.concatenating(flipTransform)
    }

    // Apply Scale
    if scaleX != 1 || scaleY != 1 {
      transform = transform.scaledBy(x: scaleX, y: scaleY)
    }

    outputImage = outputImage.transformed(by: transform)
    uncropped.toOutput = uncropped.toOutput.concatenating(transform)

    // Apply color filter (only if NOT imageBytesWithCropping - otherwise already applied before overlay)
    if !imageBytesWithCropping {
      outputImage = applyVideoEffectStage(
        to: outputImage, at: request.compositionTime, uncropped: uncropped)
      outputImage = applyColorFilter(to: outputImage, at: request.compositionTime)

      // Apply blur
      outputImage = applyBlur(to: outputImage, keepingExtent: fillsPartOfFrame)
    }

    // Apply overlay image layers (only if not already applied before crop)
    if !imageBytesWithCropping {
      let imageRect = outputImage.extent

      let currentTimeUs = compositionTimeUs(request.compositionTime)
      outputImage = drawOverlayLayers(over: outputImage, imageRect: imageRect, atUs: currentTimeUs)

      // Clip any overlay content that animated beyond the frame (e.g. a layer
      // sliding in from an edge) back to the video frame, so the composed
      // extent stays exactly the frame size. Otherwise the inflated extent
      // shifts and shrinks the frame in `letterbox` when a custom output
      // resolution is set — briefly showing a black bar at the frame edge.
      outputImage = outputImage.cropped(to: imageRect)
    }

    // Letterbox into the exact output canvas when a custom resolution was
    // requested: scale to fit (preserving aspect ratio), center, pad with black.
    // A clip that fills only part of the frame is placed in it the same way.
    // The output buffer is a reused one, so a part left undrawn would show an
    // earlier frame.
    if let target = outputResolution ?? (fillsPartOfFrame ? request.renderContext.size : nil) {
      outputImage = letterbox(outputImage, into: target)
    }

    // Apply dip-to-color (fade-to-black / fade-to-white) clip transitions last,
    // so the entire composed frame (including overlays and the letterbox bars)
    // dips uniformly. Before the letterbox, a fade-to-white would leave the bars
    // black around a white clip.
    outputImage = applyFadeDip(to: outputImage, at: request.compositionTime)

    guard let outputBuffer = request.renderContext.newPixelBuffer() else {
      request.finish(with: NSError(domain: "VideoCompositor", code: -2, userInfo: nil))
      return
    }

    context.render(outputImage, to: outputBuffer)
    request.finish(withComposedVideoFrame: outputBuffer)
  }

  /// Whether [image], a clip scaled to fit the frame, leaves a row or a column
  /// of the frame's pixels uncovered. A clip of the frame's aspect ratio only
  /// ever misses it by a fraction of a pixel, from rounding.
  private func isSmallerThanFrame(_ image: CIImage) -> Bool {
    guard let clipFrameSize else { return false }
    return clipFrameSize.width - image.extent.width >= 1
      || clipFrameSize.height - image.extent.height >= 1
  }

  /// Whether the render's crop takes less than a whole frame of [size].
  private func cropsFrame(of size: CGSize) -> Bool {
    cropX != 0 || cropY != 0 || (cropWidth ?? size.width) != size.width
      || (cropHeight ?? size.height) != size.height
  }

  /// [image] blurred by the render's blur, which spreads it past its edges;
  /// with [keepingExtent] it is cut back to them, so it can still be placed by
  /// its size.
  private func applyBlur(to image: CIImage, keepingExtent: Bool) -> CIImage {
    guard blurSigma > 0 else { return image }
    let blurred = image.applyingGaussianBlur(sigma: blurSigma)
    return keepingExtent ? blurred.cropped(to: image.extent) : blurred
  }

  /// Scales [image] to fit inside [target] (preserving aspect ratio), centers
  /// it, and composites it over an opaque black canvas of exactly [target] size.
  private func letterbox(_ image: CIImage, into target: CGSize) -> CIImage {
    let src = image.extent
    guard src.width > 0, src.height > 0, target.width > 0, target.height > 0
    else { return image }

    let rect = aspectFitRect(of: src.size, in: target)
    let scale = min(target.width / src.width, target.height / src.height)
    // Scale around the origin, then translate the scaled content's origin to the
    // centered position within the target canvas.
    let translateX = rect.minX - src.origin.x * scale
    let translateY = rect.minY - src.origin.y * scale
    let transform = CGAffineTransform(scaleX: scale, y: scale)
      .concatenating(CGAffineTransform(translationX: translateX, y: translateY))

    let canvas = CGRect(origin: .zero, size: target)
    let black = CIImage(color: .black).cropped(to: canvas)
    // A mask ends the picture at its edges. Core Image also draws a keyed or
    // color filtered one outside its extent, even when cropped to it, which
    // smeared its edge rows or the filtered black over the bars.
    let mask = CIImage(color: .white).cropped(to: rect)
    return image.transformed(by: transform)
      .composited(over: black)
      .applyingFilter(
        "CIBlendWithMask",
        parameters: [kCIInputBackgroundImageKey: black, kCIInputMaskImageKey: mask]
      )
      .cropped(to: canvas)
  }
}

/// Where a picture of `size` lies in a frame of `target`, scaled to fit it
/// (preserving its aspect ratio) and centered.
func aspectFitRect(of size: CGSize, in target: CGSize) -> CGRect {
  let scale = min(target.width / size.width, target.height / size.height)
  let fitted = CGSize(width: size.width * scale, height: size.height * scale)
  return CGRect(
    x: (target.width - fitted.width) / 2, y: (target.height - fitted.height) / 2,
    width: fitted.width, height: fitted.height)
}

/// The upright frame before the crop, `extent`, and `toOutput`, the crop,
/// rotation, flip and scale that have placed it in the frame since.
private struct UncroppedFrame {
  let extent: CGRect
  var toOutput: CGAffineTransform
}

/// One picture of the video effects as the compositor draws it: a group of
/// `VideoEffectConfig.maskGroups(_:)`, with the renderer of its mask.
private struct VideoEffectPass: Sendable {
  let effects: [VideoEffectConfig]
  let originUs: Int64
  let shapeMask: ShapeMaskRenderer?

  init(_ group: VideoEffectMaskGroup) {
    effects = group.effects
    originUs = group.originUs
    shapeMask = group.mask.map(ShapeMaskRenderer.init)
  }
}
