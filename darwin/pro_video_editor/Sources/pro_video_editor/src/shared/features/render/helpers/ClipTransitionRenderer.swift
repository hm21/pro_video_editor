import AVFoundation
import CoreGraphics
import Foundation

/// Pre-renders an **overlap** clip transition into a single short clip that
/// the main render pipeline consumes as an ordinary forward clip.
///
/// It builds a tiny two-track `AVMutableComposition` (outgoing tail on track A,
/// incoming head on track B, fully overlapping for the transition duration) and
/// drives the transition with native `AVMutableVideoCompositionLayerInstruction`
/// ramps:
/// - **dissolve** → opacity ramp on the top layer,
/// - **slide** → transform ramp on the incoming layer,
/// - **push** → transform ramps on both layers,
/// - **wipe** → crop-rectangle ramp on the incoming layer,
/// - every type ``ClipTransitionEffects`` handles → ``ClipTransitionCompositor``,
///   which draws each frame from both source frames with Core Image,
/// - **custom** → the same compositor, with the app's own renderer (see
///   ``CustomClipTransitions``).
///
/// Two clips that show at different sizes are each scaled to fit the video's
/// frame and centered in it on black, where the main render puts the clips
/// beside the blend. A layer instruction would show the other clip around the
/// smaller one instead of black, so the compositor draws every type then.
///
/// The ramps are applied piecewise so the requested easing [curve] is honored.
/// Audio is cross-faded along the same curve via an `AVMutableAudioMix`. The
/// result is exported with `AVAssetExportSession`.
///
/// Mirrors the Android `ClipTransitionRenderer` pre-render strategy and keeps
/// the main composition pipeline single-track. Returns `nil` on failure so the
/// caller can fall back to a hard cut — except for a stalled encode
/// (``SetupStageExport/isStall(_:)``), which is thrown: it says the encoder is
/// starved or wedged, not that the blend cannot be rendered, and a hard cut
/// cached in its place would outlive the stall.
internal enum ClipTransitionRenderer {

  /// Lower bound on the piecewise steps used to approximate an easing curve in
  /// the linear AVFoundation ramps.
  private static let minEasingSteps = 30

  /// Upper bound on easing steps, to cap the instruction count on long/high-fps
  /// transitions.
  private static let maxEasingSteps = 240

  /// Piecewise easing-step count for a transition of `durationUs` sampled at
  /// `fps`: roughly one linear segment per output frame, clamped to
  /// `[minEasingSteps, maxEasingSteps]`. With one segment per frame the linear
  /// ramps track the easing curve closely, so `slide`/`push` no longer show
  /// velocity kinks between the old fixed 30 segments.
  private static func easingStepCount(durationUs: Int64, fps: Int) -> Int {
    let frames = Int((Double(durationUs) / 1_000_000.0 * Double(fps)).rounded())
    return min(maxEasingSteps, max(minEasingSteps, frames))
  }

  struct RenderResult {
    let outputURL: URL
    let durationUs: Int64
  }

  /// One clip's own audio settings, applied to its side of the crossfade the
  /// way its own audio is, so the blend sounds like the clips around it.
  struct SideAudio {
    var volume: Float?
    var equalizer: AudioEqualizer?

    init(volume: Float? = nil, equalizer: AudioEqualizer? = nil) {
      self.volume = volume
      self.equalizer = equalizer
    }
  }

  /// - Parameter frameSize: The frame of the video the blend is for. Used when
  ///   the two clips show at different sizes; otherwise the blend has theirs.
  static func render(
    outgoingPath: String,
    outTailStartUs: Int64,
    outTailEndUs: Int64,
    incomingPath: String,
    inHeadStartUs: Int64,
    inHeadEndUs: Int64,
    outputDurationUs: Int64,
    type: String,
    direction: String,
    curve: String,
    custom: CustomClipTransitionConfig? = nil,
    includeAudio: Bool,
    outputFormat: String,
    outgoingFrameRate: Float? = nil,
    incomingFrameRate: Float? = nil,
    outgoingAudio: SideAudio = SideAudio(),
    incomingAudio: SideAudio = SideAudio(),
    outgoingKeyframes: [KeyframeConfig] = [],
    incomingKeyframes: [KeyframeConfig] = [],
    outgoingFrameBlending: Bool = false,
    incomingFrameBlending: Bool = false,
    frameSize: CGSize? = nil
  ) async throws -> RenderResult? {
    // Only a *successful* blend reaches the caller, so only a successful blend
    // can be cleaned up by it. An export that fails, stalls or is cancelled
    // mid-write has to remove its own partial file here, or it stays in the
    // temporary directory for good.
    var partialOutput: URL?
    // The stretched sound of a side at another speed, read by the export and
    // nothing after it: kept alive until the export is done and removed on
    // every way out.
    var audioMix: AudioMix?
    defer {
      withExtendedLifetime(audioMix?.stretchedAssets) {}
      for file in audioMix?.stretchedFiles ?? [] {
        try? FileManager.default.removeItem(at: file)
      }
    }
    do {
      let customRenderer = try custom?.makeRenderer()
      let outAsset = AVURLAsset(url: URL(fileURLWithPath: outgoingPath))
      let inAsset = AVURLAsset(url: URL(fileURLWithPath: incomingPath))

      let outVideo = try await MediaInfoExtractor.loadVideoTrack(from: outAsset)
      let inVideo = try await MediaInfoExtractor.loadVideoTrack(from: inAsset)

      // Source spans consumed from each side (already speed-scaled by the
      // caller) and the shared OUTPUT (post-speed) duration of the blend.
      let outTailDurUs = outTailEndUs - outTailStartUs
      let inHeadDurUs = inHeadEndUs - inHeadStartUs
      let dUs = outputDurationUs
      guard dUs > 0, outTailDurUs > 0, inHeadDurUs > 0 else { return nil }
      let d = CMTime(value: dUs, timescale: 1_000_000)
      let outTailDur = CMTime(value: outTailDurUs, timescale: 1_000_000)
      let inHeadDur = CMTime(value: inHeadDurUs, timescale: 1_000_000)

      let composition = AVMutableComposition()
      guard
        let trackA = composition.addMutableTrack(
          withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
        let trackB = composition.addMutableTrack(
          withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
      else { return nil }

      // Each side starts on the picture its trim names, as the clips beside
      // the blend do (`PictureStartSnapping`): the blend samples its sides on
      // a fixed clock, and one starting a fraction of a microsecond before a
      // picture showed the picture before it on every frame. Each side keeps
      // its length, so a blend at the clips' own speed is not rescaled.
      let outStart = await PictureStartSnapping.snapped(
        CMTime(value: outTailStartUs, timescale: 1_000_000), on: outVideo)
      let inStart = await PictureStartSnapping.snapped(
        CMTime(value: inHeadStartUs, timescale: 1_000_000), on: inVideo)
      // Only the part of each span its video track holds. A container can
      // outlast its video (demo_world.mp4 by ~0.5 s), and `insertTimeRange`
      // silently stops at the track's end: the blend then had no outgoing
      // frames for its last part, so the compositor failed the export (a hard
      // cut) and the ramps drew nothing for the outgoing clip. Spreading what
      // the track holds over the blend matches Android, which spreads the
      // frames it decodes. The planning already starts the incoming head at
      // the clip's first frame, past any short delay before it, so the head
      // keeps its timing; a head that still began in such a delay would be
      // cut to the first frame here and stretched like a short tail.
      let outVideoRange = CMTimeRangeGetIntersection(
        CMTimeRange(start: outStart, duration: outTailDur),
        otherRange: await TrackEndTrimmer.mediaTimeRange(of: outVideo))
      let inVideoRange = CMTimeRangeGetIntersection(
        CMTimeRange(start: inStart, duration: inHeadDur),
        otherRange: await TrackEndTrimmer.mediaTimeRange(of: inVideo))
      guard outVideoRange.duration > .zero, inVideoRange.duration > .zero else { return nil }
      try trackA.insertTimeRange(outVideoRange, of: outVideo, at: .zero)
      try trackB.insertTimeRange(inVideoRange, of: inVideo, at: .zero)

      // Apply each side's playback speed by scaling its inserted span to the
      // shared output duration, so the footage inside the blend plays at the
      // requested speed (the ramps below all run over the output duration `d`).
      if outVideoRange.duration != d {
        trackA.scaleTimeRange(
          CMTimeRange(start: .zero, duration: outVideoRange.duration), toDuration: d)
      }
      if inVideoRange.duration != d {
        trackB.scaleTimeRange(
          CMTimeRange(start: .zero, duration: inVideoRange.duration), toDuration: d)
      }

      let naturalA = try await loadNaturalSize(outVideo)
      let naturalB = try await loadNaturalSize(inVideo)
      let transformA = uprightTransform(
        try await loadPreferredTransform(outVideo), naturalSize: naturalA)
      let transformB = uprightTransform(
        try await loadPreferredTransform(inVideo), naturalSize: naturalB)

      let sizeA = displaySize(naturalA, transformA)
      let sizeB = displaySize(naturalB, transformB)
      let sizesDiffer = abs(sizeA.width - sizeB.width) >= 1 || abs(sizeA.height - sizeB.height) >= 1
      let renderSize = sizesDiffer ? frameSize ?? sizeA : sizeA

      // Author the transition at the same cadence the main composition uses
      // (max(30, source fps); see LayeredCompositionBuilder). Deriving it from
      // only the outgoing clip's fps left the pre-rendered transition below the
      // composition's frame rate (e.g. 25 vs 30 fps), so it was re-timed on
      // insertion and stuttered at the two seams.
      // A side cut down by the HDR pre-transcode passes the cadence measured
      // from its frames: that shorter file's `nominalFrameRate` misreads it
      // (see `VideoClip.frameRateOverride`).
      let outFps: Float
      if let outgoingFrameRate {
        outFps = outgoingFrameRate
      } else {
        outFps = try await loadFrameRate(outVideo)
      }
      let inFps: Float
      if let incomingFrameRate {
        inFps = incomingFrameRate
      } else {
        inFps = try await loadFrameRate(inVideo)
      }
      let targetFps = max(30, Int(max(outFps, inFps).rounded()))

      // A slowed-down side that blends its frames gets a track of its next
      // source frames, as the clips beside the blend do (`applyFrameBlendTrack`).
      let outgoingBlend =
        outgoingFrameBlending
        ? try await sideBlend(
          composition: composition, track: outVideo, range: outVideoRange,
          blendDuration: d, fps: outFps) : nil
      let incomingBlend =
        incomingFrameBlending
        ? try await sideBlend(
          composition: composition, track: inVideo, range: inVideoRange,
          blendDuration: d, fps: inFps) : nil
      let steps = easingStepCount(durationUs: dUs, fps: targetFps)

      // Optional cross-faded audio.
      if includeAudio {
        audioMix = try await buildAudioMix(
          composition: composition,
          outAsset: outAsset, outStart: outStart, outDuration: outTailDur,
          inAsset: inAsset, inStart: inStart, inDuration: inHeadDur,
          duration: d, curve: curve, steps: steps,
          outgoingAudio: outgoingAudio, incomingAudio: incomingAudio)
      }

      let videoComposition = AVMutableVideoComposition()
      videoComposition.renderSize = renderSize
      videoComposition.frameDuration = CMTime(value: 1, timescale: CMTimeScale(targetFps))

      // A side with keyframes is moved on each frame before the blend, with
      // black where its picture no longer reaches, which layer instructions
      // cannot do: the compositor then draws every type.
      let outgoingMotion = TransitionSideMotion(
        keyframes: outgoingKeyframes, sourceRange: outVideoRange, blendDuration: d)
      let incomingMotion = TransitionSideMotion(
        keyframes: incomingKeyframes, sourceRange: inVideoRange, blendDuration: d)
      if ClipTransitionEffects.handles(type) || customRenderer != nil || outgoingMotion != nil
        || incomingMotion != nil || outgoingBlend != nil || incomingBlend != nil || sizesDiffer
      {
        // Zooms, turns, blurs and flashes need both frames at once, which
        // layer instructions cannot give; a compositor draws each frame.
        videoComposition.customVideoCompositorClass = ClipTransitionCompositor.self
        videoComposition.instructions = [
          ClipTransitionInstruction(
            timeRange: CMTimeRange(start: .zero, duration: d),
            outgoingTrackID: trackA.trackID, incomingTrackID: trackB.trackID,
            outgoingTransform: transformA, incomingTransform: transformB,
            outgoingSize: sizesDiffer ? sizeA : nil, incomingSize: sizesDiffer ? sizeB : nil,
            type: type, direction: direction, curve: curve,
            customRenderer: customRenderer, frameDuration: videoComposition.frameDuration,
            outgoingMotion: outgoingMotion, incomingMotion: incomingMotion,
            outgoingBlend: outgoingBlend, incomingBlend: incomingBlend)
        ]
      } else {
        // Build the layer instructions with eased ramps.
        let layerA = AVMutableVideoCompositionLayerInstruction(assetTrack: trackA)
        let layerB = AVMutableVideoCompositionLayerInstruction(assetTrack: trackB)
        layerA.setTransform(transformA, at: .zero)
        layerB.setTransform(transformB, at: .zero)

        applyRamps(
          type: type, direction: direction, curve: curve,
          layerA: layerA, layerB: layerB,
          transformA: transformA, transformB: transformB,
          renderSize: renderSize, sizeB: sizeB, duration: d, steps: steps)

        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: d)
        // First layer instruction is composited on top.
        instruction.layerInstructions = orderedLayers(
          type: type, layerA: layerA, layerB: layerB)
        videoComposition.instructions = [instruction]
      }

      // Export.
      let outputURL = temporaryURL(for: outputFormat)
      partialOutput = outputURL
      guard
        let export = AVAssetExportSession(
          asset: composition, presetName: AVAssetExportPresetHighestQuality)
      else { return nil }
      export.outputURL = outputURL
      export.outputFileType = (outputFormat.lowercased() == "mov") ? .mov : .mp4
      export.videoComposition = videoComposition
      if let audioMix {
        export.audioMix = audioMix.mix
      }
      export.shouldOptimizeForNetworkUse = false

      try await runExport(
        export,
        diagnostics: TransitionExportDiagnostics(
          type: type, direction: direction, durationUs: dUs))
      // Handed to the caller from here on, which tracks it for cleanup.
      partialOutput = nil

      PluginLog.print(
        "🎞️ Transition pre-render done (\(type)/\(direction)): "
          + "\(outputURL.lastPathComponent), \(dUs / 1000)ms")
      return RenderResult(outputURL: outputURL, durationUs: dUs)
    } catch {
      PluginLog.print("⚠️ Transition pre-render failed (\(type)): \(error)")
      if let partialOutput {
        try? FileManager.default.removeItem(at: partialOutput)
      }
      if SetupStageExport.isStall(error) { throw error }
      return nil
    }
  }

  /// The size a track of `naturalSize` shows at, turned upright by `transform`.
  static func displaySize(_ naturalSize: CGSize, _ transform: CGAffineTransform) -> CGSize {
    let size = naturalSize.applying(transform)
    return CGSize(width: abs(size.width), height: abs(size.height))
  }

  /// `transform` with the picture it turns moved back to the frame's origin.
  ///
  /// Some muxers, Android's among them, write a rotation without the
  /// translation that belongs to it. A layer instruction takes the transform
  /// as it is, so the turned picture lay beside the frame and its side of the
  /// blend stayed black. A transform that already ends at the origin, such as
  /// an iPhone recording's, is unchanged.
  static func uprightTransform(_ transform: CGAffineTransform, naturalSize: CGSize)
    -> CGAffineTransform
  {
    let picture = CGRect(origin: .zero, size: naturalSize).applying(transform)
    return transform.concatenating(
      CGAffineTransform(translationX: -picture.minX, y: -picture.minY))
  }

  /// The frame blending of the side playing `range` of `track` over the
  /// blend's `blendDuration`, with a new track in `composition` showing its
  /// next source frames; nil when the side is not slowed down enough to blend
  /// or shows only one frame.
  private static func sideBlend(
    composition: AVMutableComposition, track: AVAssetTrack, range: CMTimeRange,
    blendDuration: CMTime, fps: Float
  ) async throws -> TransitionSideBlend? {
    guard fps > 0 else { return nil }
    let frame = CMTime(seconds: 1 / Double(fps), preferredTimescale: 1_000_000)
    let media = await TrackEndTrimmer.mediaTimeRange(of: track)
    let probe = TransitionSideBlend(
      nextTrackID: kCMPersistentTrackID_Invalid, sourceRange: range,
      blendDuration: blendDuration, frameDuration: frame, firstFrame: media.start)
    guard probe != nil else { return nil }

    // A frame ahead of the side, up to where the side's last frame ends: the
    // frame after it, which the clip's end or the file's cut off, is left
    // out, as on Android, which never decodes it.
    let nextStart = range.start + frame
    let lastFrameEnd = CMTime(
      value: Int64(
        frameBoundaryUs(
          atOrAfter: range.end.seconds * 1_000_000,
          firstFrameUs: media.start.seconds * 1_000_000,
          frameUs: frame.seconds * 1_000_000
        ).rounded(.down)),
      timescale: 1_000_000)
    guard lastFrameEnd > nextStart else { return nil }
    let shifted = CMTimeRangeGetIntersection(
      CMTimeRange(start: nextStart, end: lastFrameEnd), otherRange: media)
    guard shifted.duration > .zero,
      let next = composition.addMutableTrack(
        withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid)
    else { return nil }
    try next.insertTimeRange(shifted, of: track, at: .zero)
    // Scaled as the side is, so it runs a frame ahead of it throughout; cut
    // short at the side's last frame, which is then held.
    let ratio = CMTimeGetSeconds(blendDuration) / CMTimeGetSeconds(range.duration)
    next.scaleTimeRange(
      CMTimeRange(start: .zero, duration: shifted.duration),
      toDuration: CMTimeMultiplyByFloat64(shifted.duration, multiplier: ratio))
    return TransitionSideBlend(
      nextTrackID: next.trackID, sourceRange: range, blendDuration: blendDuration,
      frameDuration: frame, firstFrame: media.start)
  }

  // MARK: - Ramps

  private static func orderedLayers(
    type: String,
    layerA: AVMutableVideoCompositionLayerInstruction,
    layerB: AVMutableVideoCompositionLayerInstruction
  ) -> [AVMutableVideoCompositionLayerInstruction] {
    switch type {
    case "dissolve":
      // Outgoing (A) on top, fading out to reveal incoming (B) behind.
      return [layerA, layerB]
    default:
      // Incoming (B) on top (slides/wipes/pushes in over A).
      return [layerB, layerA]
    }
  }

  private static func applyRamps(
    type: String, direction: String, curve: String,
    layerA: AVMutableVideoCompositionLayerInstruction,
    layerB: AVMutableVideoCompositionLayerInstruction,
    transformA: CGAffineTransform, transformB: CGAffineTransform,
    renderSize: CGSize, sizeB: CGSize, duration d: CMTime, steps: Int
  ) {
    for k in 0..<steps {
      let f0 = Double(k) / Double(steps)
      let f1 = Double(k + 1) / Double(steps)
      let p0 = applyEasing(f0, curve: curve)
      let p1 = applyEasing(f1, curve: curve)
      let subRange = CMTimeRange(
        start: CMTimeMultiplyByFloat64(d, multiplier: f0),
        duration: CMTimeMultiplyByFloat64(d, multiplier: f1 - f0))

      switch type {
      case "dissolve":
        layerA.setOpacityRamp(
          fromStartOpacity: Float(1.0 - p0),
          toEndOpacity: Float(1.0 - p1),
          timeRange: subRange)
      case "slide":
        layerB.setTransformRamp(
          fromStart: incomingTransform(transformB, direction, renderSize, p0),
          toEnd: incomingTransform(transformB, direction, renderSize, p1),
          timeRange: subRange)
      case "push":
        layerB.setTransformRamp(
          fromStart: incomingTransform(transformB, direction, renderSize, p0),
          toEnd: incomingTransform(transformB, direction, renderSize, p1),
          timeRange: subRange)
        layerA.setTransformRamp(
          fromStart: outgoingTransform(transformA, direction, renderSize, p0),
          toEnd: outgoingTransform(transformA, direction, renderSize, p1),
          timeRange: subRange)
      case "wipe":
        layerB.setCropRectangleRamp(
          fromStartCropRectangle: wipeCrop(transformB, sizeB, direction, p0),
          toEndCropRectangle: wipeCrop(transformB, sizeB, direction, p1),
          timeRange: subRange)
      default:
        break
      }
    }
  }

  /// Translation (in render space) applied to the incoming clip at progress [p].
  private static func incomingTransform(
    _ base: CGAffineTransform, _ direction: String, _ size: CGSize, _ p: Double
  ) -> CGAffineTransform {
    let inv = CGFloat(1.0 - p)
    var tx: CGFloat = 0
    var ty: CGFloat = 0
    switch direction {
    case "left": tx = size.width * inv  // enters from the right
    case "right": tx = -size.width * inv  // enters from the left
    case "up": ty = size.height * inv  // enters from the bottom
    case "down": ty = -size.height * inv  // enters from the top
    default: tx = size.width * inv
    }
    return base.concatenating(CGAffineTransform(translationX: tx, y: ty))
  }

  /// Translation (in render space) applied to the outgoing clip at progress [p].
  private static func outgoingTransform(
    _ base: CGAffineTransform, _ direction: String, _ size: CGSize, _ p: Double
  ) -> CGAffineTransform {
    let prog = CGFloat(p)
    var tx: CGFloat = 0
    var ty: CGFloat = 0
    switch direction {
    case "left": tx = -size.width * prog  // exits to the left
    case "right": tx = size.width * prog  // exits to the right
    case "up": ty = -size.height * prog  // exits to the top
    case "down": ty = size.height * prog  // exits to the bottom
    default: tx = -size.width * prog
    }
    return base.concatenating(CGAffineTransform(translationX: tx, y: ty))
  }

  /// Crop rectangle revealing the incoming clip at progress [p].
  ///
  /// AVFoundation crops the stored picture, before [transform] turns it. The
  /// part to reveal is cut from the clip as it shows, at [size], and turned
  /// back from there.
  private static func wipeCrop(
    _ transform: CGAffineTransform, _ size: CGSize, _ direction: String, _ p: Double
  ) -> CGRect {
    let w = size.width
    let h = size.height
    let prog = CGFloat(p)
    let shown: CGRect
    switch direction {
    case "left": shown = CGRect(x: w * (1 - prog), y: 0, width: w * prog, height: h)
    case "down": shown = CGRect(x: 0, y: 0, width: w, height: h * prog)
    case "up": shown = CGRect(x: 0, y: h * (1 - prog), width: w, height: h * prog)
    default: shown = CGRect(x: 0, y: 0, width: w * prog, height: h)
    }
    return shown.applying(transform.inverted())
  }

  // MARK: - Audio

  /// The audio a blend adds to its composition: the mix that cross-fades its
  /// sides, and the stretched copies of their sound the export reads.
  ///
  /// The caller keeps `stretchedAssets` alive until the export is done, and
  /// removes `stretchedFiles` afterwards.
  struct AudioMix {
    let mix: AVMutableAudioMix
    let stretchedAssets: [AVAsset]
    let stretchedFiles: [URL]
  }

  /// Adds each side's audio to [composition] and cross-fades the two along
  /// [curve] over [d], in [steps] ramps; see ``crossfadeRamps``.
  ///
  /// Each side starts or ends at its own clip's volume, through its own
  /// equalizer, limited like the clip where either would clip. A muted side
  /// is left out, and the other fades in or out against silence.
  ///
  /// A side that plays at another speed than its clip's footage, i.e. whose
  /// source span is not [d] long, is stretched to [d] before it goes in, at
  /// unchanged pitch (``stretchedSide``). Scaling its span in the composition
  /// instead left the stretch to the export session's time-pitch processing,
  /// which wedged the export on two such sides: it stopped writing for good
  /// part way through the blend, until the watchdog failed the render.
  static func buildAudioMix(
    composition: AVMutableComposition,
    outAsset: AVURLAsset, outStart: CMTime, outDuration: CMTime,
    inAsset: AVURLAsset, inStart: CMTime, inDuration: CMTime,
    duration d: CMTime, curve: String, steps: Int,
    outgoingAudio: SideAudio, incomingAudio: SideAudio
  ) async throws -> AudioMix? {
    let sides = [
      (
        asset: outAsset, start: outStart, duration: outDuration, audio: outgoingAudio,
        fadesIn: false
      ),
      (
        asset: inAsset, start: inStart, duration: inDuration, audio: incomingAudio,
        fadesIn: true
      ),
    ].filter { ($0.audio.volume ?? 1) > 0 }
    guard !sides.isEmpty else { return nil }
    // Every side's source first: a track added for one side would otherwise
    // play unfaded in the blend when the other has no audio to load.
    var heard: [(side: (fadesIn: Bool, audio: SideAudio), source: SideSource)] = []
    var stretchedAssets: [AVAsset] = []
    var stretchedFiles: [URL] = []
    func discardStretched() {
      for file in stretchedFiles { try? FileManager.default.removeItem(at: file) }
    }
    for side in sides {
      guard let source = try? await MediaInfoExtractor.loadAudioTrack(from: side.asset)
      else {
        discardStretched()
        return nil
      }
      let span = CMTimeRange(start: side.start, duration: side.duration)
      if side.duration == d {
        heard.append(
          ((side.fadesIn, side.audio), SideSource(track: source, range: span, at: .zero)))
        continue
      }
      // Like a muted side, one with no sound to stretch is left out and the
      // other fades against silence.
      guard
        let stretched = await stretchedSide(
          of: side.asset, track: source, span: span, to: d)
      else {
        PluginLog.print("⚠️ Transition audio: a side has no sound to stretch; left out")
        continue
      }
      stretchedAssets.append(stretched.asset)
      stretchedFiles.append(stretched.file)
      heard.append(((side.fadesIn, side.audio), stretched.source))
    }
    guard !heard.isEmpty else { return nil }

    var parameters: [AVMutableAudioMixInputParameters] = []
    for (side, source) in heard {
      guard
        let track = composition.addMutableTrack(
          withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
      else {
        discardStretched()
        return nil
      }
      do {
        try track.insertTimeRange(source.range, of: source.track, at: source.at)
      } catch {
        discardStretched()
        throw error
      }

      let volume = side.audio.volume ?? 1
      let params = AVMutableAudioMixInputParameters(track: track)
      for ramp in crossfadeRamps(
        volume: volume, fadesIn: side.fadesIn, curve: curve, duration: d, steps: steps)
      {
        params.setVolumeRamp(
          fromStartVolume: ramp.from, toEndVolume: ramp.to, timeRange: ramp.range)
      }
      params.audioTapProcessor = AudioMixTap.make(
        volumes: VolumeSchedule(constant: volume),
        equalizers: EqualizerSchedule(constant: side.audio.equalizer))
      parameters.append(params)
    }

    let mix = AVMutableAudioMix()
    mix.inputParameters = parameters
    return AudioMix(mix: mix, stretchedAssets: stretchedAssets, stretchedFiles: stretchedFiles)
  }

  /// Where a side's sound comes from: `range` of `track`, inserted into the
  /// blend at `at`.
  struct SideSource {
    let track: AVAssetTrack
    let range: CMTimeRange
    let at: CMTime
  }

  /// The sound of `span` of `asset` played over `duration`, stretched or
  /// squeezed at unchanged pitch into a temporary PCM file; nil when the span
  /// holds no sound or it cannot be decoded or written.
  ///
  /// Only the part of the span `track` has sound in is stretched, and it goes
  /// in where it falls in the blend: audio that starts late or ends early
  /// leaves silence there, as the clip itself does.
  static func stretchedSide(
    of asset: AVURLAsset, track: AVAssetTrack, span: CMTimeRange, to duration: CMTime
  ) async -> (asset: AVAsset, source: SideSource, file: URL)? {
    let seconds = CMTimeGetSeconds(duration)
    let speed = CMTimeGetSeconds(span.duration) / seconds
    let sound = CMTimeRangeGetIntersection(span, otherRange: await soundRange(of: track))
    // An invalid range compares greater than any time, so `> .zero` alone
    // would pass a track whose time range did not load.
    guard seconds > 0, speed.isFinite, speed > 0, sound.duration.isNumeric,
      sound.duration > .zero,
      let rendered = await AudioPreRenderer.render(
        audioPath: asset.url.path,
        audioStartTime: sound.start,
        audioEndTime: sound.end,
        loop: false,
        targetBodyDuration: CMTimeMultiplyByFloat64(sound.duration, multiplier: 1 / speed),
        playbackSpeed: speed)
    else { return nil }
    let stretched = AVURLAsset(url: rendered.outputURL)
    guard let stretchedTrack = try? await MediaInfoExtractor.loadAudioTrack(from: stretched)
    else {
      try? FileManager.default.removeItem(at: rendered.outputURL)
      return nil
    }
    let at = CMTimeMultiplyByFloat64(sound.start - span.start, multiplier: 1 / speed)
    let available = await TrackEndTrimmer.timeRange(of: stretchedTrack)
    let range = CMTimeRange(
      start: available.start, duration: CMTimeMinimum(available.duration, duration - at))
    guard range.duration > .zero else {
      try? FileManager.default.removeItem(at: rendered.outputURL)
      return nil
    }
    return (stretched, SideSource(track: stretchedTrack, range: range, at: at), rendered.outputURL)
  }

  /// The part of an audio track's time range that holds sound: from where its
  /// first edit with media starts. AVFoundation folds a leading empty edit
  /// into the track's duration rather than into its start (see
  /// ``TrackEndTrimmer/mediaTimeRange(of:)``).
  private static func soundRange(of track: AVAssetTrack) async -> CMTimeRange {
    let range = await TrackEndTrimmer.timeRange(of: track)
    let segments: [AVAssetTrackSegment]
    if #available(iOS 15.0, macOS 13.0, *) {
      segments = (try? await track.load(.segments)) ?? track.segments
    } else {
      segments = track.segments
    }
    guard let media = segments.first(where: { !$0.isEmpty }),
      media.timeMapping.target.start > range.start,
      media.timeMapping.target.start < range.end
    else { return range }
    return CMTimeRange(start: media.timeMapping.target.start, end: range.end)
  }

  /// The volume ramps that fade one side of a blend of duration [d] along
  /// [curve]: the incoming side plays at `volume × p` and the outgoing one at
  /// `volume × (1 − p)`, p being the eased progress, as on Android. A mix
  /// only ramps linearly, so the curve is followed piecewise, one ramp per
  /// easing step like the video in ``applyRamps``, each starting exactly where
  /// the one before it ends.
  ///
  /// p is held within 0...1. An elastic curve springs past its ends, and
  /// Android follows it there, playing one clip louder than its own volume
  /// and the other phase-inverted. A mix has no negative volume, and the tap
  /// limits each side for its own volume only, so here each side stops at its
  /// own volume or at silence through the overshoot instead.
  static func crossfadeRamps(
    volume: Float, fadesIn: Bool, curve: String, duration d: CMTime, steps: Int
  ) -> [(from: Float, to: Float, range: CMTimeRange)] {
    func time(_ k: Int) -> CMTime {
      k == steps ? d : CMTimeMultiplyByFloat64(d, multiplier: Double(k) / Double(steps))
    }
    func gain(_ k: Int) -> Float {
      let p = Float(min(1, max(0, applyEasing(Double(k) / Double(steps), curve: curve))))
      return volume * (fadesIn ? p : 1 - p)
    }
    return (0..<steps).map { k in
      (gain(k), gain(k + 1), CMTimeRange(start: time(k), end: time(k + 1)))
    }
  }

  // MARK: - Export

  /// A pre-render is not progress-reported to the caller (the blends are
  /// short), but it runs through the shared driver — the continuation this
  /// used to wait on was immune to cancellation, so on pre-iOS 18 a transition
  /// kept encoding long after its render job had been cancelled — and, being a
  /// hardware encode of its own, inside the gate slot and under the stall
  /// watchdog like the main encode (#201).
  private static func runExport(
    _ export: AVAssetExportSession, diagnostics: TransitionExportDiagnostics
  ) async throws {
    try await SetupStageExport.run(
      export, diagnostics: diagnostics, label: "ClipTransition",
      failureDomain: "ClipTransitionRenderer")
  }

  // MARK: - Track property loading

  private static func loadPreferredTransform(_ track: AVAssetTrack) async throws
    -> CGAffineTransform
  {
    if #available(iOS 15.0, macOS 13.0, *) {
      return try await track.load(.preferredTransform)
    }
    return track.preferredTransform
  }

  private static func loadNaturalSize(_ track: AVAssetTrack) async throws -> CGSize {
    if #available(iOS 15.0, macOS 13.0, *) {
      return try await track.load(.naturalSize)
    }
    return track.naturalSize
  }

  private static func loadFrameRate(_ track: AVAssetTrack) async throws -> Float {
    let rate: Float
    if #available(iOS 15.0, macOS 13.0, *) {
      rate = (try? await track.load(.nominalFrameRate)) ?? 30
    } else {
      rate = track.nominalFrameRate
    }
    return rate > 0 ? rate : 30
  }

  private static func temporaryURL(for format: String) -> URL {
    let ext = format.lowercased() == "mov" ? "mov" : "mp4"
    let name = "transition_\(Int(Date().timeIntervalSince1970 * 1000))_\(UInt32.random(in: 0...UInt32.max)).\(ext)"
    return FileManager.default.temporaryDirectory.appendingPathComponent(name)
  }
}

/// Diagnostic context for an overlap-transition pre-render, mirroring
/// ``RenderExportDiagnostics`` so a stall surfaces the same shape of message
/// as one on the main encode.
struct TransitionExportDiagnostics: ExportDiagnostics {
  let type: String
  let direction: String
  let durationUs: Int64

  /// e.g. `[progress=0.00 type=dissolve direction=left duration=500ms]`
  func context(progress: Double) -> String {
    String(
      format: "[progress=%.2f type=%@ direction=%@ duration=%ldms]",
      progress, type, direction, Int(durationUs / 1000))
  }

  func timeoutMessage(seconds: Int, progress: Double) -> String {
    "Transition pre-render timed out after \(seconds)s \(context(progress: progress))"
  }

  func stallMessage(seconds: Int, progress: Double) -> String {
    "Transition pre-render stalled after \(seconds)s with no progress "
      + context(progress: progress)
  }
}
