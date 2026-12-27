import AVFoundation
import CoreImage
import Foundation

/// The instruction `ClipTransitionRenderer` hands ``ClipTransitionCompositor``
/// for a transition drawn by ``ClipTransitionEffects`` or by the app's own
/// ``CustomClipTransitionRenderer``: which track carries which clip, how to
/// turn each upright, and the transition to draw.
///
/// Everything the compositor needs travels here rather than in shared state,
/// so concurrent renders cannot see each other's transition.
internal final class ClipTransitionInstruction: NSObject, AVVideoCompositionInstructionProtocol,
  @unchecked Sendable
{
  let timeRange: CMTimeRange
  let enablePostProcessing: Bool = false
  let containsTweening: Bool = true
  let passthroughTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid

  let outgoingTrackID: CMPersistentTrackID
  let incomingTrackID: CMPersistentTrackID
  /// Each track's preferred transform, which turns its frames upright.
  let outgoingTransform: CGAffineTransform
  let incomingTransform: CGAffineTransform
  /// The size each clip shows at, which is scaled to fit the frame and
  /// centered in it on black; nil when both fill the frame.
  let outgoingSize: CGSize?
  let incomingSize: CGSize?
  let type: String
  let direction: String
  let curve: String
  /// Draws the transition instead of ``ClipTransitionEffects``, when it is one
  /// of the app's own.
  let customRenderer: CustomClipTransitionRenderer?
  /// The composition's frame duration, so the last frame lands on progress 1
  /// as Android's last frame does.
  let frameDuration: CMTime
  /// Each side's keyframed motion, or nil when it stays where it is.
  let outgoingMotion: TransitionSideMotion?
  let incomingMotion: TransitionSideMotion?
  /// Each side's frame blending, or nil when it shows its frames as they are.
  let outgoingBlend: TransitionSideBlend?
  let incomingBlend: TransitionSideBlend?

  var requiredSourceTrackIDs: [NSValue]? {
    ([outgoingTrackID, incomingTrackID]
      + [outgoingBlend?.nextTrackID, incomingBlend?.nextTrackID].compactMap { $0 })
      .map { NSNumber(value: $0) }
  }

  init(
    timeRange: CMTimeRange,
    outgoingTrackID: CMPersistentTrackID, incomingTrackID: CMPersistentTrackID,
    outgoingTransform: CGAffineTransform, incomingTransform: CGAffineTransform,
    outgoingSize: CGSize? = nil, incomingSize: CGSize? = nil,
    type: String, direction: String, curve: String,
    customRenderer: CustomClipTransitionRenderer? = nil, frameDuration: CMTime,
    outgoingMotion: TransitionSideMotion? = nil, incomingMotion: TransitionSideMotion? = nil,
    outgoingBlend: TransitionSideBlend? = nil, incomingBlend: TransitionSideBlend? = nil
  ) {
    self.timeRange = timeRange
    self.outgoingTrackID = outgoingTrackID
    self.incomingTrackID = incomingTrackID
    self.outgoingTransform = outgoingTransform
    self.incomingTransform = incomingTransform
    self.outgoingSize = outgoingSize
    self.incomingSize = incomingSize
    self.type = type
    self.direction = direction
    self.curve = curve
    self.customRenderer = customRenderer
    self.frameDuration = frameDuration
    self.outgoingMotion = outgoingMotion
    self.incomingMotion = incomingMotion
    self.outgoingBlend = outgoingBlend
    self.incomingBlend = incomingBlend
    super.init()
  }

  /// Linear progress of the frame at `time`: 0 on the first frame, 1 on the
  /// last, which starts one frame before the end.
  func linearProgress(at time: CMTime) -> Double {
    let elapsed = CMTimeGetSeconds(CMTimeSubtract(time, timeRange.start))
    let span =
      CMTimeGetSeconds(timeRange.duration) - CMTimeGetSeconds(frameDuration)
    guard span > 0, elapsed.isFinite else { return 1 }
    return min(max(elapsed / span, 0), 1)
  }
}

/// One side's keyframed motion inside a pre-rendered blend.
///
/// The side's `sourceRange` of its file is stretched over the blend's
/// duration, so a moment of the blend maps linearly onto the source frame it
/// shows, which takes the motion of its own timestamp.
internal struct TransitionSideMotion: Sendable {
  let keyframes: [KeyframeConfig]
  let sourceStartUs: Int64
  let sourceDurationUs: Int64
  let blendDurationUs: Int64

  /// nil when there are no keyframes.
  init?(keyframes: [KeyframeConfig], sourceRange: CMTimeRange, blendDuration: CMTime) {
    guard !keyframes.isEmpty else { return nil }
    self.keyframes = keyframes
    sourceStartUs = Int64((CMTimeGetSeconds(sourceRange.start) * 1_000_000).rounded())
    sourceDurationUs = Int64((CMTimeGetSeconds(sourceRange.duration) * 1_000_000).rounded())
    blendDurationUs = Int64((CMTimeGetSeconds(blendDuration) * 1_000_000).rounded())
  }

  /// The motion of the frame shown `time` into the blend.
  func motion(at time: CMTime) -> FrameMotion? {
    let elapsedUs = CMTimeGetSeconds(time) * 1_000_000
    guard elapsedUs.isFinite, blendDurationUs > 0 else { return nil }
    let share = min(max(elapsedUs / Double(blendDurationUs), 0), 1)
    let sourceUs = sourceStartUs + Int64((share * Double(sourceDurationUs)).rounded())
    return segmentMotion(keyframes, atSourceUs: sourceUs)
  }
}

/// One side's frame blending inside a pre-rendered blend: the track showing
/// the source frame after the one the side's track shows, and where each
/// moment of the blend falls between the two.
///
/// Like ``TransitionSideMotion`` it maps a moment linearly onto the side's
/// `sourceRange`, stretched over the blend. Mirrors the Android
/// `ClipTransitionRenderer`, which mixes the two nearest decoded frames.
internal struct TransitionSideBlend: Sendable {
  let nextTrackID: CMPersistentTrackID
  let sourceStartUs: Double
  let sourceDurationUs: Double
  let blendDurationUs: Double
  /// The file's frame duration and the time of its first frame.
  let frameUs: Double
  let firstFrameUs: Double

  /// nil when the side does not play slowed down enough to blend.
  init?(
    nextTrackID: CMPersistentTrackID, sourceRange: CMTimeRange, blendDuration: CMTime,
    frameDuration: CMTime, firstFrame: CMTime
  ) {
    let blendSeconds = CMTimeGetSeconds(blendDuration)
    let frameSeconds = CMTimeGetSeconds(frameDuration)
    guard blendSeconds > 0, frameSeconds > 0, frameSeconds.isFinite,
      CMTimeGetSeconds(sourceRange.duration) / blendSeconds
        < FrameBlendWindow.minimumUnblendedSpeed
    else { return nil }
    self.nextTrackID = nextTrackID
    sourceStartUs = CMTimeGetSeconds(sourceRange.start) * 1_000_000
    sourceDurationUs = CMTimeGetSeconds(sourceRange.duration) * 1_000_000
    blendDurationUs = blendSeconds * 1_000_000
    frameUs = frameSeconds * 1_000_000
    firstFrameUs = CMTimeGetSeconds(firstFrame) * 1_000_000
  }

  /// How far the moment `time` into the blend lies from the source frame the
  /// side shows then towards the next one, or nil right on a source frame.
  func weight(at time: CMTime) -> Double? {
    let elapsedUs = CMTimeGetSeconds(time) * 1_000_000
    guard elapsedUs.isFinite else { return nil }
    let share = min(max(elapsedUs / blendDurationUs, 0), 1)
    let position = (sourceStartUs + share * sourceDurationUs - firstFrameUs) / frameUs
    let weight = position - position.rounded(.down)
    if weight <= FrameBlendWindow.snap || weight >= 1 - FrameBlendWindow.snap { return nil }
    return weight
  }
}

/// Draws one frame of a ``ClipTransitionInstruction``'s transition from the
/// two source frames, with ``ClipTransitionEffects`` or the instruction's own
/// renderer.
///
/// Reads and writes BGRA through a context without color management, like
/// `VideoCompositor`, so the transition clip's colors match the clips it sits
/// between once the main render reads it back.
internal final class ClipTransitionCompositor: NSObject, AVVideoCompositing {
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

  func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {
    // Intentional no-op: each request carries its own render context.
  }

  func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
    let size = request.renderContext.size
    let instruction = request.videoCompositionInstruction as? ClipTransitionInstruction
    // A track with a gap leaves the other clip to draw from, as a layer
    // instruction draws only the clips it has, rather than failing the
    // whole blend into a hard cut.
    let blendTime = instruction.map {
      CMTimeSubtract(request.compositionTime, $0.timeRange.start)
    }
    // Each clip is mixed and moved on its own picture, as beside the blend,
    // and placed in the frame after that.
    let outgoingFrame = instruction.flatMap { instruction in
      let rect = pictureRect(of: instruction.outgoingSize, in: size)
      return source(
        request, instruction.outgoingTrackID, instruction.outgoingTransform, size: rect.size
      )
      .map {
        blended(
          $0, by: instruction.outgoingBlend, request, instruction.outgoingTransform, rect.size,
          blendTime)
      }
      .map { moved($0, by: instruction.outgoingMotion, at: blendTime) }
      .map { placed($0, in: rect, size: size) }
    }
    let incomingFrame = instruction.flatMap { instruction in
      let rect = pictureRect(of: instruction.incomingSize, in: size)
      return source(
        request, instruction.incomingTrackID, instruction.incomingTransform, size: rect.size
      )
      .map {
        blended(
          $0, by: instruction.incomingBlend, request, instruction.incomingTransform, rect.size,
          blendTime)
      }
      .map { moved($0, by: instruction.incomingMotion, at: blendTime) }
      .map { placed($0, in: rect, size: size) }
    }
    guard let instruction,
      let outgoing = outgoingFrame ?? incomingFrame,
      let incoming = incomingFrame ?? outgoingFrame,
      let target = request.renderContext.newPixelBuffer()
    else {
      request.finish(
        with: NSError(
          domain: "ClipTransitionCompositor", code: 0,
          userInfo: [
            NSLocalizedDescriptionKey: "A transition frame is missing its sources or an output buffer"
          ]))
      return
    }

    let linear = instruction.linearProgress(at: request.compositionTime)
    let durationUs = Int64(
      (CMTimeGetSeconds(instruction.timeRange.duration) * 1_000_000).rounded())

    let progress = applyEasing(linear, curve: instruction.curve)
    let image: CIImage
    if let renderer = instruction.customRenderer {
      let bounds = CGRect(origin: .zero, size: size)
      let elapsed = blendTime.map { CMTimeGetSeconds($0) * 1_000_000 } ?? 0
      image = renderer.render(
        CustomClipTransitionFrame(
          outgoing: outgoing, incoming: incoming, size: size,
          progress: progress, linearProgress: linear,
          timeUs: elapsed.isFinite ? Int64(elapsed.rounded()) : 0, durationUs: durationUs,
          direction: CustomClipTransitionDirection(rawValue: instruction.direction) ?? .left)
      )
      .cropped(to: bounds)
      .composited(over: CIImage(color: .black).cropped(to: bounds))
    } else {
      image = ClipTransitionEffects.compose(
        type: instruction.type, direction: instruction.direction,
        outgoing: outgoing, incoming: incoming, size: size,
        progress: progress, linearProgress: linear, durationUs: durationUs)
    }
    context.render(image, to: target)
    request.finish(withComposedVideoFrame: target)
  }

  /// `frame`, upright, mixed with the side's next source frame as `blend`
  /// has it at `time` into the blend; `frame` itself without a blend, right
  /// on a source frame, or where the side has no next frame.
  private func blended(
    _ frame: CIImage, by blend: TransitionSideBlend?,
    _ request: AVAsynchronousVideoCompositionRequest, _ transform: CGAffineTransform,
    _ size: CGSize, _ time: CMTime?
  ) -> CIImage {
    guard let blend, let time, let weight = blend.weight(at: time),
      let next = source(request, blend.nextTrackID, transform, size: size)
    else { return frame }
    return blendFrames(frame, next, weight: weight)
  }

  /// `frame`, upright, moved by `motion` as it applies at `time` into the
  /// blend.
  private func moved(_ frame: CIImage, by motion: TransitionSideMotion?, at time: CMTime?)
    -> CIImage
  {
    guard let motion, let time, let placement = motion.motion(at: time),
      !placement.isIdentity
    else { return frame }
    return applyFrameMotion(placement, to: frame)
  }

  /// Where a clip that shows at `clipSize` lies in a frame of `size`: all of
  /// it without a size of its own, or when fitting it leaves less than a pixel
  /// open, which is only its size's rounding.
  private func pictureRect(of clipSize: CGSize?, in size: CGSize) -> CGRect {
    let frame = CGRect(origin: .zero, size: size)
    guard let clipSize, clipSize.width > 0, clipSize.height > 0 else { return frame }
    let rect = aspectFitRect(of: clipSize, in: size)
    let fills = size.width - rect.width < 1 && size.height - rect.height < 1
    return fills ? frame : rect
  }

  /// `picture` in `rect` of a frame of `size`, on black; as it is when it
  /// fills the frame.
  private func placed(_ picture: CIImage, in rect: CGRect, size: CGSize) -> CIImage {
    let frame = CGRect(origin: .zero, size: size)
    guard rect != frame else { return picture }
    return picture.transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY))
      .composited(over: CIImage(color: .black).cropped(to: frame))
      .cropped(to: frame)
  }

  /// The frame of track `trackID` at the request's time, upright, or nil when
  /// the track has none there.
  private func source(
    _ request: AVAsynchronousVideoCompositionRequest, _ trackID: CMPersistentTrackID,
    _ transform: CGAffineTransform, size: CGSize
  ) -> CIImage? {
    request.sourceFrame(byTrackID: trackID).map {
      upright(CIImage(cvPixelBuffer: $0), transform, size: size)
    }
  }

  /// `image` turned upright by its track's `transform` and, should its size
  /// still differ from the frame's, stretched to fill it.
  private func upright(_ image: CIImage, _ transform: CGAffineTransform, size: CGSize) -> CIImage {
    var result = transform.isIdentity ? image : applyingAVFoundationTransform(transform, to: image)
    let extent = result.extent
    if extent.origin != .zero || extent.size != size, extent.width > 0, extent.height > 0 {
      result = result.transformed(
        by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY)
          .concatenating(
            CGAffineTransform(
              scaleX: size.width / extent.width, y: size.height / extent.height)))
    }
    return result.cropped(to: CGRect(origin: .zero, size: size))
  }
}
