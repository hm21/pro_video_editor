import AVFoundation
import Foundation

/// Builder class for creating video sequences in compositions.
///
/// Handles multiple video clips, audio tracks, volume control,
/// and composition assembly.
internal class VideoSequenceBuilder {

  private let videoClips: [VideoClip]
  private var enableAudio: Bool = true
  private var trimToCommonTrackEnd: Bool = false

  /// Initializes builder with video clips.
  ///
  /// - Parameter videoClips: Array of video clips to process
  init(videoClips: [VideoClip]) {
    self.videoClips = videoClips
  }

  /// Enables or disables audio in the output.
  ///
  /// - Parameter enabled: If true, includes original audio from video clips
  /// - Returns: Self for chaining
  func setEnableAudio(_ enabled: Bool) -> VideoSequenceBuilder {
    self.enableAudio = enabled
    return self
  }

  /// Ends each clip where both of its tracks still have content.
  ///
  /// - Parameter enabled: If true, a clip is cut back to the earlier of its
  ///   video and audio track ends instead of spanning the longer one
  /// - Returns: Self for chaining
  func setTrimToCommonTrackEnd(_ enabled: Bool) -> VideoSequenceBuilder {
    self.trimToCommonTrackEnd = enabled
    return self
  }

  /// Calculates total duration of all video clips combined.
  ///
  /// - Returns: Total duration as CMTime
  func calculateTotalDuration() async -> CMTime {
    var totalDuration = CMTime.zero

    for clip in videoClips {
      let clipDuration = await calculateClipDuration(clip)
      totalDuration = CMTimeAdd(totalDuration, clipDuration)
    }

    let durationMs = Int(totalDuration.seconds * 1000)
    PluginLog.print("🔍 Total video duration: \(durationMs) ms")
    return totalDuration
  }

  /// Calculates duration of a single clip considering trimming.
  private func calculateClipDuration(_ clip: VideoClip) async -> CMTime {
    let url = URL(fileURLWithPath: clip.inputPath)
    guard FileManager.default.fileExists(atPath: url.path) else {
      return .zero
    }

    let asset = AVURLAsset(url: url)
    let assetDuration: CMTime

    if #available(iOS 15.0, macOS 13.0, *) {
      assetDuration = (try? await asset.load(.duration)) ?? .zero
    } else {
      assetDuration = asset.duration
    }

    let startTime = clip.startUs.map { CMTime(value: $0, timescale: 1_000_000) } ?? .zero
    let endTime = clip.endUs.map { CMTime(value: $0, timescale: 1_000_000) } ?? assetDuration

    return CMTimeSubtract(endTime, startTime)
  }

  /// Builds the video composition with all clips.
  ///
  /// - Parameter composition: Composition to build into
  /// - Returns: Tuple containing video track, audio tracks, render size, frame rate, and clip instructions
  func build(in composition: AVMutableComposition) async throws -> VideoSequenceResult {
    guard !videoClips.isEmpty else {
      throw NSError(
        domain: "VideoSequenceBuilder",
        code: 1,
        userInfo: [NSLocalizedDescriptionKey: "Video clips cannot be empty"]
      )
    }

    PluginLog.print("🎬 Building video sequence with \(videoClips.count) clips")
    PluginLog.print("🔊 Audio enabled: \(enableAudio)")

    var totalDuration = CMTime.zero
    var maxRenderSize = CGSize.zero
    var maxFrameRate: Float = 30.0
    var originalAudioTracks: [AVMutableCompositionTrack] = []
    var clipInstructions: [ClipInstruction] = []
    var reversedAudioTempURLs: [URL] = []

    // Create single video track for all clips
    guard
      let compositionVideoTrack = composition.addMutableTrack(
        withMediaType: .video,
        preferredTrackID: kCMPersistentTrackID_Invalid
      )
    else {
      throw NSError(
        domain: "VideoSequenceBuilder",
        code: 2,
        userInfo: [NSLocalizedDescriptionKey: "Failed to create video track"]
      )
    }

    // Create single shared audio track for all clips (if enabled)
    var sharedAudioTrack: AVMutableCompositionTrack?
    if enableAudio {
      sharedAudioTrack = composition.addMutableTrack(
        withMediaType: .audio,
        preferredTrackID: kCMPersistentTrackID_Invalid
      )
      if sharedAudioTrack != nil {
        PluginLog.print("🔊 Created SHARED audio track for all clips (will prevent empty segments)")
      }
    }

    // Process each video clip
    for (index, clip) in videoClips.enumerated() {
      PluginLog.print("📹 Processing clip \(index): \(clip.inputPath)")

      let url = URL(fileURLWithPath: clip.inputPath)
      guard FileManager.default.fileExists(atPath: url.path) else {
        PluginLog.print("❌ ERROR: Video file does not exist: \(clip.inputPath)")
        throw NSError(
          domain: "VideoSequenceBuilder",
          code: 3,
          userInfo: [
            NSLocalizedDescriptionKey: "Video file does not exist: \(clip.inputPath)"
          ]
        )
      }

      let asset = AVURLAsset(url: url)

      // Load video track
      let videoTrack = try await MediaInfoExtractor.loadVideoTrack(from: asset)

      // Get video properties
      let naturalSize = videoTrack.naturalSize
      // A clip cut down to its window by the HDR pre-transcode carries the
      // cadence measured from its frames; the short file's average misreads it.
      let nominalFrameRate = clip.frameRateOverride ?? videoTrack.nominalFrameRate
      let preferredTransform = videoTrack.preferredTransform

      // Calculate corrected size (accounting for rotation)
      let displaySize = naturalSize.applying(preferredTransform)
      let correctedSize = CGSize(
        width: abs(displaySize.width),
        height: abs(displaySize.height)
      )

      // Log video properties
      let angle = atan2(preferredTransform.b, preferredTransform.a)
      let degrees = angle * 180 / .pi
      PluginLog.print("📹 Clip \(index) properties:")
      PluginLog.print("   - Natural size: \(naturalSize.width) x \(naturalSize.height)")
      PluginLog.print(
        "   - Rotation: \(degrees)° (transform: [\(preferredTransform.a), \(preferredTransform.b), \(preferredTransform.c), \(preferredTransform.d), \(preferredTransform.tx), \(preferredTransform.ty)])"
      )
      PluginLog.print("   - Display size: \(correctedSize.width) x \(correctedSize.height)")
      PluginLog.print("   - Frame rate: \(nominalFrameRate) fps")

      // Update max render size
      let grownSize = Self.frameSize(maxRenderSize, adding: correctedSize)
      if grownSize != maxRenderSize {
        let oldSize = maxRenderSize
        maxRenderSize = grownSize
        PluginLog.print(
          "   - ⬆️ Max render size updated: \(oldSize.width)x\(oldSize.height) → \(maxRenderSize.width)x\(maxRenderSize.height)"
        )
      }

      // Update max frame rate
      if nominalFrameRate > maxFrameRate {
        maxFrameRate = nominalFrameRate
      }

      // Calculate time range for this clip
      let clipTimeRange = await Self.playedTimeRange(
        for: clip, from: asset, videoTrack: videoTrack,
        trimToCommonTrackEnd: trimToCommonTrackEnd && enableAudio, label: "Clip \(index)")
      let clipDuration = clipTimeRange.duration
      let insertStart = totalDuration
      let sourceRanges: [CMTimeRange]
      if clip.reverseVideo {
        sourceRanges = reverseTimeRanges(
          for: clipTimeRange,
          frameDuration: frameDuration(for: nominalFrameRate)
        )
      } else {
        sourceRanges = [clipTimeRange]
      }

      // Insert video clip into the composition track.
      var segmentInsertTime = insertStart
      for sourceRange in sourceRanges {
        try compositionVideoTrack.insertTimeRange(
          sourceRange,
          of: videoTrack,
          at: segmentInsertTime
        )
        segmentInsertTime = CMTimeAdd(segmentInsertTime, sourceRange.duration)
      }
      if clip.reverseVideo {
        PluginLog.print("⏪ Clip \(index) reversed with \(sourceRanges.count) frame slice(s)")
      }

      // Apply per-clip playback speed by scaling the inserted segment, once
      // for a constant speed and once per step for a speed ramp. The global
      // config.playbackSpeed is still applied via composition instructions in
      // `applyPlaybackSpeed` and is multiplicative.
      let speedScales = Self.speedScales(for: clip, at: insertStart, duration: clipDuration)
      for scale in speedScales {
        compositionVideoTrack.scaleTimeRange(scale.range, toDuration: scale.duration)
      }
      let effectiveDuration =
        speedScales.isEmpty
        ? clipDuration : speedScales.reduce(CMTime.zero) { CMTimeAdd($0, $1.duration) }
      if !speedScales.isEmpty {
        let speed =
          clip.speedRamp.map { "ramp of \($0.steps.count) step(s)" }
          ?? "\(clip.playbackSpeed ?? 1)×"
        PluginLog.print(
          "⏩ Clip \(index) playback speed: \(speed) (duration \(String(format: "%.2f", clipDuration.seconds))s → \(String(format: "%.2f", effectiveDuration.seconds))s)"
        )
      }

      // Store instruction for this clip segment
      let sourceFrameDuration =
        nominalFrameRate > 0
        ? CMTime(seconds: 1 / Double(nominalFrameRate), preferredTimescale: 1_000_000) : .zero
      clipInstructions.append(
        ClipInstruction(
          timeRange: CMTimeRange(start: insertStart, duration: effectiveDuration),
          sourceStart: clipTimeRange.start,
          sourceFrameDuration: sourceFrameDuration,
          sourceFirstFrame: clip.frameBlending
            ? await TrackEndTrimmer.mediaTimeRange(of: videoTrack).start : .zero,
          transform: preferredTransform,
          naturalSize: naturalSize,
          renderSize: correctedSize
        ))

      // Add audio to shared track if enabled
      if enableAudio,
        let audioTrack = try? await MediaInfoExtractor.loadAudioTrack(from: asset),
        let clipAudioTrack = sharedAudioTrack
      {
        PluginLog.print("🔊 Processing audio for clip \(index)...")
        PluginLog.print("   ✅ Audio track loaded from asset")
        PluginLog.print("      Track ID: \(audioTrack.trackID)")
        PluginLog.print(
          "      Duration: \(String(format: "%.2f", audioTrack.timeRange.duration.seconds))s"
        )
        PluginLog.print("      Format: \(audioTrack.mediaType)")

        do {
          // A muted clip's sound is never heard, so its scaled source keeps the
          // track continuous without decoding and resampling it first.
          if let ramp = clip.speedRamp, (clip.volume ?? 1) > 0,
            let rendered = await Self.rampAudio(
              for: clip,
              ramp: ramp,
              sourceRange: clipTimeRange,
              outputDuration: effectiveDuration,
              tempURLs: &reversedAudioTempURLs)
          {
            // Already plays at the ramp's speeds, so it goes in unscaled. A
            // track holds its asset weakly, so the asset has to outlive the
            // insert.
            try withExtendedLifetime(rendered.asset) {
              try clipAudioTrack.insertTimeRange(
                CMTimeRange(
                  start: rendered.track.timeRange.start,
                  duration: CMTimeMinimum(rendered.track.timeRange.duration, effectiveDuration)),
                of: rendered.track,
                at: insertStart)
            }
            PluginLog.print("   ✅ Speed-ramp audio inserted (\(rendered.duration.seconds)s)")
          } else if clip.reverseVideo {
            // True PCM-level reversal: decode → reverse samples → CAF/PCM.
            // Keep the reversed audio at its decoded duration; padding it to
            // the video duration changes the exported audio timing on iOS.
            if let reversed = await AudioReverser.reverse(
              inputPath: clip.inputPath,
              startTime: clipTimeRange.start,
              endTime: CMTimeRangeGetEnd(clipTimeRange)
            ) {
              reversedAudioTempURLs.append(reversed.outputURL)
              let reversedAsset = AVURLAsset(url: reversed.outputURL)
              let reversedTracks: [AVAssetTrack]
              if #available(macOS 12.0, iOS 15.0, *) {
                reversedTracks = (try? await reversedAsset.loadTracks(withMediaType: .audio)) ?? []
              } else {
                reversedTracks = reversedAsset.tracks(withMediaType: .audio)
              }
              if let reversedTrack = reversedTracks.first {
                let reversedTrackRange = reversedTrack.timeRange
                let clampedDuration = CMTimeMinimum(reversedTrackRange.duration, clipDuration)
                let reversedRange = CMTimeRange(
                  start: reversedTrackRange.start,
                  duration: clampedDuration
                )
                try clipAudioTrack.insertTimeRange(
                  reversedRange,
                  of: reversedTrack,
                  at: insertStart
                )
                for scale in speedScales {
                  clipAudioTrack.scaleTimeRange(scale.range, toDuration: scale.duration)
                }
                PluginLog.print(
                  "   ✅ Reversed audio inserted (CAF/PCM, \(reversed.duration.seconds)s)"
                )
              }
            } else {
              PluginLog.print("   ⚠️ AudioReverser returned nil, skipping audio for reversed clip")
            }
          } else {
            var audioInsertTime = insertStart
            for sourceRange in sourceRanges {
              try clipAudioTrack.insertTimeRange(
                sourceRange,
                of: audioTrack,
                at: audioInsertTime
              )
              audioInsertTime = CMTimeAdd(audioInsertTime, sourceRange.duration)
            }
            for scale in speedScales {
              clipAudioTrack.scaleTimeRange(scale.range, toDuration: scale.duration)
            }
            PluginLog.print("   ✅ Audio inserted into SHARED track!")
          }
          PluginLog.print(
            "      Source time range: \(String(format: "%.2f", clipTimeRange.start.seconds))s - \(String(format: "%.2f", (clipTimeRange.start + clipTimeRange.duration).seconds))s"
          )
          PluginLog.print(
            "      Inserted at composition time: \(String(format: "%.2f", totalDuration.seconds))s"
          )
        } catch {
          PluginLog.print("   ❌ ERROR inserting audio: \(error.localizedDescription)")
          PluginLog.print("      Error details: \(error)")
        }
      }

      totalDuration = CMTimeAdd(totalDuration, effectiveDuration)
      PluginLog.print("✅ Clip \(index) added successfully")
      PluginLog.print("   - Duration: \(String(format: "%.2f", effectiveDuration.seconds))s")
      PluginLog.print(
        "   - Time range in composition: \(String(format: "%.2f", insertStart.seconds))s - \(String(format: "%.2f", totalDuration.seconds))s"
      )
    }

    PluginLog.print("")
    PluginLog.print("📊 ===== VIDEO SEQUENCE SUMMARY =====")
    PluginLog.print("   Total clips: \(videoClips.count)")
    PluginLog.print("   Total duration: \(String(format: "%.2f", totalDuration.seconds))s")
    PluginLog.print("   Max render size: \(maxRenderSize.width) x \(maxRenderSize.height)")
    PluginLog.print("   Max frame rate: \(maxFrameRate) fps")
    PluginLog.print("   Clip instructions: \(clipInstructions.count)")

    // Handle shared audio track - add to result if it has segments, otherwise remove from composition
    if let audioTrack = sharedAudioTrack {
      if !audioTrack.segments.isEmpty {
        originalAudioTracks.append(audioTrack)
      } else {
        PluginLog.print("   ⚠️ Shared audio track has no segments - removing from composition")
        composition.removeTrack(audioTrack)
      }
    } else {
      PluginLog.print("   🔊 AUDIO TRACKS: 0 (no audio track created)")
    }

    PluginLog.print("=====================================")
    PluginLog.print("")

    return VideoSequenceResult(
      videoTrack: compositionVideoTrack,
      audioTracks: originalAudioTracks,
      totalDuration: totalDuration,
      renderSize: maxRenderSize,
      frameRate: maxFrameRate,
      clipInstructions: clipInstructions,
      reversedAudioTempURLs: reversedAudioTempURLs
    )
  }

  /// The frame of a sequence that needed `frame` so far, once a clip shown at
  /// `clipSize` joins it: a clip wider or taller than the frame sets it anew.
  static func frameSize(_ frame: CGSize, adding clipSize: CGSize) -> CGSize {
    clipSize.width > frame.width || clipSize.height > frame.height ? clipSize : frame
  }

  /// One `scaleTimeRange` call: the composition range a stretch of a clip
  /// takes at its own speed, and the duration it plays for.
  struct SpeedScale: Equatable {
    let range: CMTimeRange
    let duration: CMTime
  }

  /// The `scaleTimeRange` calls that play `clip`'s segment, inserted at
  /// `insertStart` for `duration`, at the clip's speed: one for a constant
  /// `playbackSpeed`, one per step for a speed ramp, and none at the clip's
  /// own speed.
  ///
  /// The calls come last stretch first: scaling a range moves everything
  /// after it, so this order leaves the range of every call still to come
  /// where it was computed. Applying the same calls to the video and the audio
  /// track keeps them in step.
  static func speedScales(
    for clip: VideoClip, at insertStart: CMTime, duration: CMTime
  ) -> [SpeedScale] {
    guard duration > .zero else { return [] }
    if let ramp = clip.speedRamp {
      let fine = CMTimeConvertScale(duration, timescale: 1_000_000, method: .roundHalfAwayFromZero)
      func offset(_ position: Double) -> CMTime {
        position >= 1 ? duration : CMTimeMultiplyByFloat64(fine, multiplier: max(0, position))
      }
      var scales: [SpeedScale] = []
      for step in ramp.steps.reversed() {
        let start = offset(step.start)
        let length = CMTimeSubtract(offset(step.end), start)
        guard length > .zero else { continue }
        scales.append(
          SpeedScale(
            range: CMTimeRange(start: CMTimeAdd(insertStart, start), duration: length),
            duration: CMTimeMultiplyByFloat64(length, multiplier: 1.0 / step.speed)))
      }
      return scales
    }
    guard let speed = clip.playbackSpeed, speed > 0, speed != 1.0 else { return [] }
    return [
      SpeedScale(
        range: CMTimeRange(start: insertStart, duration: duration),
        duration: CMTimeMultiplyByFloat64(duration, multiplier: 1.0 / Float64(speed)))
    ]
  }

  /// The sound of [clip] under its speed [ramp], rendered to play for
  /// [outputDuration] by `RampAudioRenderer`, with every temporary file it
  /// wrote appended to [tempURLs]. The ramp runs along the clip as it plays,
  /// so a reversed clip's sound is reversed first.
  ///
  /// AVFoundation drops tens of milliseconds around each time-scaled audio
  /// edit, and a ramp has one edit per step; the rendered sound needs none.
  /// `nil` when the clip has no sound or a step fails, and the caller scales
  /// the source's sound instead.
  private static func rampAudio(
    for clip: VideoClip,
    ramp: SpeedRamp,
    sourceRange: CMTimeRange,
    outputDuration: CMTime,
    tempURLs: inout [URL]
  ) async -> (asset: AVAsset, track: AVAssetTrack, duration: CMTime)? {
    var inputPath = clip.inputPath
    var start = sourceRange.start
    if clip.reverseVideo {
      guard
        let reversed = await AudioReverser.reverse(
          inputPath: clip.inputPath,
          startTime: sourceRange.start,
          endTime: CMTimeRangeGetEnd(sourceRange))
      else { return nil }
      tempURLs.append(reversed.outputURL)
      inputPath = reversed.outputURL.path
      start = .zero
    }
    guard
      let rendered = await RampAudioRenderer.render(
        inputPath: inputPath,
        startTime: start,
        endTime: CMTimeAdd(start, sourceRange.duration),
        ramp: ramp,
        outputDuration: outputDuration)
    else { return nil }
    tempURLs.append(rendered.outputURL)

    let asset = AVURLAsset(url: rendered.outputURL)
    let tracks: [AVAssetTrack]
    if #available(macOS 12.0, iOS 15.0, *) {
      tracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
    } else {
      tracks = asset.tracks(withMediaType: .audio)
    }
    guard let track = tracks.first else { return nil }
    return (asset, track, rendered.duration)
  }

  /// The part of a clip's source the composition plays: its own range,
  /// clamped to the video track's frames (`TrackEndTrimmer.mediaTimeRange`)
  /// and, with `trimToCommonTrackEnd`, cut back to where the audio track also
  /// has content.
  ///
  /// The overlap pre-render lays the clips out with this as well
  /// (`RenderVideo.preRenderTransitions`), so a clip takes the same time there
  /// as in the composition.
  static func playedTimeRange(
    for clip: VideoClip, from asset: AVAsset, videoTrack: AVAssetTrack,
    trimToCommonTrackEnd: Bool, label: String
  ) async -> CMTimeRange {
    let rawClipTimeRange = await calculateTimeRange(
      for: clip, from: asset, videoTrack: videoTrack)

    // Clamp clip range to the video track's actual available range.
    // Some MP4 files have a container duration slightly longer than the video
    // track's decoded frames. Without clamping, insertTimeRange silently truncates
    // the insert but the ClipInstruction keeps the longer duration, creating a gap
    // where AVFoundation calls the compositor with no source frame available
    // (sourceTrackIDs empty), causing a RENDER_ERROR crash. The same gap opens
    // at the head when a short delay holds the first frame back, and the
    // compositor's fallback renders it as a black first frame.
    let videoTrackTimeRange = await TrackEndTrimmer.mediaTimeRange(of: videoTrack)
    let clampedRange = CMTimeRangeGetIntersection(
      rawClipTimeRange, otherRange: videoTrackTimeRange)
    let clipTimeRange = clampedRange.duration > .zero ? clampedRange : rawClipTimeRange

    // The video clamp above leaves a range the audio track cannot fill when
    // the two tracks end apart, `insertTimeRange` silently inserts what
    // exists, and the export ends on a stretch of missing audio — the seam a
    // looping player replays every cycle. Cut the clip back to where both
    // tracks still have content instead.
    if trimToCommonTrackEnd,
      let trimmed = await TrackEndTrimmer.trimmedRange(clipTimeRange, in: asset, label: label)
    {
      return trimmed
    }
    return clipTimeRange
  }

  /// Calculates time range for a clip considering start/end trimming. A trim
  /// a fraction of a microsecond off a picture's start cuts at that start
  /// (`PictureStartSnapping`).
  private static func calculateTimeRange(
    for clip: VideoClip, from asset: AVAsset, videoTrack: AVAssetTrack
  ) async -> CMTimeRange {
    let startTime: CMTime
    let endTime: CMTime

    if let startUs = clip.startUs {
      startTime = await PictureStartSnapping.snapped(
        CMTime(value: startUs, timescale: 1_000_000), on: videoTrack)
    } else {
      startTime = .zero
    }

    if let endUs = clip.endUs {
      endTime = await PictureStartSnapping.snapped(
        CMTime(value: endUs, timescale: 1_000_000), on: videoTrack)
    } else {
      let assetDuration: CMTime
      if #available(macOS 12.0, iOS 15.0, *) {
        assetDuration = (try? await asset.load(.duration)) ?? .zero
      } else {
        assetDuration = asset.duration
      }
      endTime = assetDuration
    }

    let duration = CMTimeSubtract(endTime, startTime)
    return CMTimeRange(start: startTime, duration: duration)
  }

  /// Returns a frame-sized duration used for reverse rendering slices.
  private func frameDuration(for nominalFrameRate: Float) -> CMTime {
    let fps = nominalFrameRate > 0 ? nominalFrameRate : 30.0
    let timescale = max(1, Int32(fps.rounded()))
    return CMTime(value: 1, timescale: timescale)
  }

  /// Builds forward-playable source slices ordered from the end of the range to the start.
  private func reverseTimeRanges(for timeRange: CMTimeRange, frameDuration: CMTime) -> [CMTimeRange]
  {
    var ranges: [CMTimeRange] = []
    var cursorEnd = CMTimeRangeGetEnd(timeRange)
    var remainingDuration = timeRange.duration

    while CMTimeCompare(remainingDuration, CMTime.zero) > 0 {
      let sliceDuration: CMTime
      if CMTimeCompare(remainingDuration, frameDuration) < 0 {
        sliceDuration = remainingDuration
      } else {
        sliceDuration = frameDuration
      }
      let sliceStart = CMTimeSubtract(cursorEnd, sliceDuration)
      ranges.append(CMTimeRange(start: sliceStart, duration: sliceDuration))
      cursorEnd = sliceStart
      remainingDuration = CMTimeSubtract(remainingDuration, sliceDuration)
    }

    return ranges
  }
}

/// Instruction for a single clip in the sequence.
internal struct ClipInstruction {
  let timeRange: CMTimeRange
  /// The time in the clip's file that plays at `timeRange.start`.
  let sourceStart: CMTime
  /// The frame duration of the clip's file; zero when it is unknown.
  let sourceFrameDuration: CMTime
  /// The time in the clip's file of its first frame.
  let sourceFirstFrame: CMTime
  let transform: CGAffineTransform
  let naturalSize: CGSize
  let renderSize: CGSize
}

/// Result of building a video sequence.
internal struct VideoSequenceResult {
  let videoTrack: AVMutableCompositionTrack
  let audioTracks: [AVMutableCompositionTrack]
  let totalDuration: CMTime
  let renderSize: CGSize
  let frameRate: Float
  let clipInstructions: [ClipInstruction]
  /// Temporary audio files written for reversed clips and for clips under a
  /// speed ramp. Must be deleted after the export session finishes.
  let reversedAudioTempURLs: [URL]
}

/// Holds the data needed to construct an AVMutableVideoComposition without
/// requiring that deprecated type in intermediate function signatures.
internal struct VideoCompositionData {
  var instructions: [AVVideoCompositionInstructionProtocol]
  let frameDuration: CMTime
  var renderSize: CGSize
  /// One window per stabilized clip; single-track path only.
  var stabilizationWindows: [StabilizationWindow] = []
  /// One window per clip with keyframes; single-track path only.
  var motionWindows: [MotionWindow] = []
  /// One window per frame-blended clip; single-track path only.
  var frameBlendWindows: [FrameBlendWindow] = []
  /// The track of next source frames the blended clips mix in, `nil`
  /// without frame-blended clips.
  var frameBlendTrackID: CMPersistentTrackID? = nil
}

/// Placement of one video layer inside a layered composition window.
///
/// The compositor uses this to position, scale and blend a single track's frame
/// onto the composition canvas. `targetRect` is in canvas pixels with a
/// top-left origin; the compositor converts to CoreImage's bottom-left space.
internal struct LayerPlacement: Sendable {
  let trackID: CMPersistentTrackID
  /// Layer opacity (0...1).
  let opacity: Float
  /// Destination rectangle in canvas pixels (top-left origin). When `nil`, the
  /// layer fills the whole canvas.
  let targetRect: CGRect?
  /// Scale mode within `targetRect`: "fill", "contain" or "cover".
  let fit: String
  /// Clockwise turn of the whole placed box around its own centre, in radians.
  /// `targetRect` stays the unrotated rectangle, and the source is clipped to
  /// it before the turn, so `cover` overflow is cut at the box edge.
  let rotation: Double
  /// The source track's preferred transform (orientation metadata).
  let preferredTransform: CGAffineTransform
  /// The source display size after applying `preferredTransform`.
  let displaySize: CGSize
  /// Chroma key for this layer, resolved as `clip ?? layer ?? global`.
  /// Applied to the layer's own source frame, before it reaches the canvas.
  let chromaKey: ChromaKeyConfig?
  /// The layer's alpha matte, stretched over the upright source frame after
  /// the chroma key and before the frame is placed; `nil` shows it whole.
  var matte: LayerMatte? = nil
  /// The layer's placement over time, on the composition timeline; see
  /// `resolved(atUs:renderSize:)`.
  var keyframes: [KeyframeConfig] = []
  /// The clock `keyframes` are timed on; see `KeyframeClock`.
  var keyframeClock: KeyframeClock = .output
  /// How the layer's frame combines with the canvas composed below it; see
  /// `blendLayer`.
  var blendMode: LayerBlendMode = .normal
  /// The layer's shape mask, drawn for each frame where `matte` is applied;
  /// `nil` shows the frame whole.
  var shapeMask: ShapeMaskRenderer? = nil
}

extension LayerPlacement {
  /// The destination box, turn and opacity of the layer at [timeUs] on the
  /// composition timeline.
  ///
  /// Without keyframes these are `targetRect`, `rotation` and `opacity`. A
  /// keyframe's corner replaces the box's top-left corner, its scale grows or
  /// shrinks the box around its center, and its rotation and opacity replace
  /// the layer's. A layer without a box fills the canvas of [renderSize],
  /// which keyframes may then move off it. `fit` stays. Mirrors
  /// `SegmentKeyframeAnimator` on Android.
  func resolved(atUs timeUs: Int64, renderSize: CGSize)
    -> (rect: CGRect?, rotation: Double, opacity: Float)
  {
    guard
      let keyframe = keyframePlacement(
        keyframes, atUs: keyframeClock.keyframeTimeUs(timeUs))
    else {
      return (targetRect, rotation, opacity)
    }
    let box = targetRect ?? CGRect(origin: .zero, size: renderSize)
    let width = box.width * CGFloat(keyframe.scale)
    let height = box.height * CGFloat(keyframe.scale)
    let rect = CGRect(
      x: CGFloat(keyframe.x) + (box.width - width) / 2,
      y: CGFloat(keyframe.y) + (box.height - height) / 2,
      width: width,
      height: height)
    return (rect, keyframe.rotation, Float(keyframe.opacity))
  }
}

/// Custom video composition instruction that explicitly provides source track IDs.
/// This is required for older iOS versions (e.g., iPhone 7, iOS 15) where
/// AVMutableVideoCompositionInstruction doesn't properly derive track IDs
/// from layer instructions when using a custom video compositor.
internal class CustomVideoCompositionInstruction: NSObject, AVVideoCompositionInstructionProtocol,
  @unchecked Sendable
{
  let timeRange: CMTimeRange
  let enablePostProcessing: Bool = false
  let backgroundColor: CGColor?
  let layerInstructions: [AVVideoCompositionLayerInstruction]

  /// Whether the picture can change between output frames that show the
  /// same source frames. Without it AVFoundation reuses the frame composed
  /// before: a frame-blended clip froze every blend after the first at its
  /// weight, and on an output frame no new source frame started in, layers,
  /// filters, effects and keyframes kept the previous frame's state, so a
  /// layer shown for that frame alone was missing.
  ///
  /// A render that draws nothing by time stays without it: AVFoundation then
  /// leaves out a last output frame that starts a fraction of a millisecond
  /// before the video ends, instead of making the video a frame longer.
  var containsTweening: Bool {
    frameBlendTrackID != kCMPersistentTrackID_Invalid
      || compositorConfig?.drawsByTime == true
      || layerPlacements.contains { !$0.keyframes.isEmpty || $0.shapeMask != nil }
  }

  /// The render's compositor configuration, applied by
  /// `VideoCompositor.configureIfNeeded(from:)` on the session's first request.
  ///
  /// Written once during setup, before the composition is handed to
  /// AVFoundation, and only read from the compositing threads afterwards.
  var compositorConfig: VideoCompositorConfig?

  /// `true` when this instruction composites several overlapping video layers
  /// rather than a single clip.
  let isLayered: Bool

  /// Per-layer placement for layered instructions, ordered bottom-to-top.
  let layerPlacements: [LayerPlacement]

  /// The single-track path's video track: the first required track.
  let primaryTrackID: CMPersistentTrackID

  /// Copies of the video track, delayed for custom effects that read earlier
  /// frames; empty unless a custom effect asks for them.
  let historyTrackIDs: [CMPersistentTrackID]

  /// The track showing, on frame-blended clips, the source frame after the
  /// one the video track shows (see `applyFrameBlendTrack`); invalid when no
  /// clip is blended.
  let frameBlendTrackID: CMPersistentTrackID

  private let _requiredSourceTrackIDs: [NSValue]
  var requiredSourceTrackIDs: [NSValue]? {
    return _requiredSourceTrackIDs
  }

  var passthroughTrackID: CMPersistentTrackID {
    return kCMPersistentTrackID_Invalid
  }

  init(
    timeRange: CMTimeRange,
    sourceTrackID: CMPersistentTrackID,
    layerInstructions: [AVVideoCompositionLayerInstruction],
    backgroundColor: CGColor? = nil,
    historyTrackIDs: [CMPersistentTrackID] = [],
    frameBlendTrackID: CMPersistentTrackID = kCMPersistentTrackID_Invalid
  ) {
    self.timeRange = timeRange
    let blendTrackIDs =
      frameBlendTrackID == kCMPersistentTrackID_Invalid ? [] : [frameBlendTrackID]
    self._requiredSourceTrackIDs = ([sourceTrackID] + historyTrackIDs + blendTrackIDs).map {
      NSNumber(value: $0)
    }
    self.layerInstructions = layerInstructions
    self.backgroundColor = backgroundColor
    self.isLayered = false
    self.layerPlacements = []
    self.primaryTrackID = sourceTrackID
    self.historyTrackIDs = historyTrackIDs
    self.frameBlendTrackID = frameBlendTrackID
    super.init()
  }

  /// Whether the instruction requires tracks besides the video, so the
  /// video's frame has to be asked for by its id.
  var requiresExtraTracks: Bool {
    !historyTrackIDs.isEmpty || frameBlendTrackID != kCMPersistentTrackID_Invalid
  }

  /// This single-track instruction, also requiring `trackIDs`, the delayed
  /// copies of the video track custom effects read earlier frames from.
  func addingHistoryTracks(_ trackIDs: [CMPersistentTrackID]) -> CustomVideoCompositionInstruction {
    CustomVideoCompositionInstruction(
      timeRange: timeRange,
      sourceTrackID: primaryTrackID,
      layerInstructions: layerInstructions,
      backgroundColor: backgroundColor,
      historyTrackIDs: historyTrackIDs + trackIDs,
      frameBlendTrackID: frameBlendTrackID)
  }

  /// This single-track instruction, also requiring `trackID`, the track of
  /// next source frames frame-blended clips mix in.
  func addingFrameBlendTrack(_ trackID: CMPersistentTrackID) -> CustomVideoCompositionInstruction {
    CustomVideoCompositionInstruction(
      timeRange: timeRange,
      sourceTrackID: primaryTrackID,
      layerInstructions: layerInstructions,
      backgroundColor: backgroundColor,
      historyTrackIDs: historyTrackIDs,
      frameBlendTrackID: trackID)
  }

  /// Layered initializer. `placements` lists every layer visible during
  /// `timeRange`, ordered bottom-to-top; the compositor composites them in that
  /// order over `backgroundColor`.
  init(
    timeRange: CMTimeRange,
    layerPlacements: [LayerPlacement],
    backgroundColor: CGColor? = nil
  ) {
    self.timeRange = timeRange
    self._requiredSourceTrackIDs = layerPlacements.map { NSNumber(value: $0.trackID) }
    self.layerInstructions = []
    self.backgroundColor = backgroundColor
    self.isLayered = true
    self.layerPlacements = layerPlacements
    self.primaryTrackID = layerPlacements.first?.trackID ?? kCMPersistentTrackID_Invalid
    self.historyTrackIDs = []
    self.frameBlendTrackID = kCMPersistentTrackID_Invalid
    super.init()
  }
}
