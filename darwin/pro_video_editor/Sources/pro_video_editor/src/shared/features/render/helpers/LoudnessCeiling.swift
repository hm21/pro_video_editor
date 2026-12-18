import AVFoundation

/// Keeps an export's sound at or under a loudness ceiling by turning the whole
/// mix down, never up.
///
/// iOS and macOS measure the mix before the export. An asset reader mixes the
/// composition's audio tracks through the same audio mix the export uses, as
/// float in the channels and rate the export writes, and ``LoudnessMeter``
/// measures it (``measure(asset:tracks:audioMix:timeRange:)``). A louder mix
/// is turned down inside every track's tap, after its own limiter
/// (``audioMix(_:turnedDownBy:tracks:)``), so the export comes out exactly
/// that much quieter and nothing is encoded twice. Android measures the
/// finished file instead.
enum LoudnessCeiling {
  /// How far over the ceiling a mix may measure and still count as at it, so
  /// a mix that only rounds above it keeps its level.
  static let toleranceLU = 0.1

  /// The linear gain that brings a mix at [loudness] LUFS down to
  /// [maxLoudness], or nil when it is at or under it (within
  /// ``toleranceLU``) or has no loudness to measure.
  static func gain(loudness: Double, maxLoudness: Double) -> Float? {
    guard loudness.isFinite, loudness > maxLoudness + toleranceLU else { return nil }
    return Float(pow(10, (maxLoudness - loudness) / 20))
  }

  /// The integrated loudness, in LUFS, of [tracks] of [asset] mixed through
  /// [audioMix] over [timeRange] (all of it when nil), or `-infinity` when
  /// nothing in it passes the meter's gates.
  ///
  /// Reads the mix in the format ``BitrateCappedExporter`` writes, as 32-bit
  /// float, so a mix that sums past full scale is measured as it is rather
  /// than clipped.
  ///
  /// - Throws: `CancellationError` when the task is cancelled, or the reader's
  ///   error when it cannot read the mix.
  static func measure(
    asset: AVAsset,
    tracks: [AVAssetTrack],
    audioMix: AVAudioMix?,
    timeRange: CMTimeRange?
  ) async throws -> Double {
    guard !tracks.isEmpty else { return -.infinity }
    let format = await BitrateCappedExporter.audioFormat(for: tracks)
    let reader = try AVAssetReader(asset: asset)
    if let timeRange { reader.timeRange = timeRange }
    let output = AVAssetReaderAudioMixOutput(
      audioTracks: tracks,
      audioSettings: BitrateCappedExporter.readerLPCMSettings(format, float: true))
    output.audioMix = audioMix
    output.alwaysCopiesSampleData = false
    guard reader.canAdd(output) else {
      throw NSError(
        domain: "LoudnessCeiling", code: 1,
        userInfo: [NSLocalizedDescriptionKey: "Cannot read the audio mix"])
    }
    reader.add(output)

    let cancelled = CancelFlag()
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        queue.async {
          // A cancel that came before the read starts: starting a reader
          // that was cancelled raises an exception, so it is never started.
          guard !cancelled.isRaised else {
            continuation.resume(throwing: CancellationError())
            return
          }
          guard reader.startReading() else {
            continuation.resume(
              throwing: reader.error
                ?? NSError(
                  domain: "LoudnessCeiling", code: 2,
                  userInfo: [NSLocalizedDescriptionKey: "Cannot start reading the audio mix"]))
            return
          }
          var meter = LoudnessMeter(sampleRate: format.sampleRate, channelCount: format.channels)
          var samples: [Float] = []
          while !cancelled.isRaised, let buffer = output.copyNextSampleBuffer() {
            guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
            let count = CMBlockBufferGetDataLength(block) / MemoryLayout<Float>.size
            if samples.count < count { samples = [Float](repeating: 0, count: count) }
            let status = samples.withUnsafeMutableBytes { bytes in
              CMBlockBufferCopyDataBytes(
                block, atOffset: 0, dataLength: count * MemoryLayout<Float>.size,
                destination: bytes.baseAddress!)
            }
            guard status == kCMBlockBufferNoErr else { continue }
            samples.withUnsafeBufferPointer {
              meter.add(UnsafeBufferPointer(rebasing: $0[0..<count]))
            }
          }
          // Cancelled here, between two buffers, on the reading queue: a
          // cancel while copyNextSampleBuffer runs can fault inside
          // AVFoundation (see BitrateCappedExporter).
          if cancelled.isRaised {
            reader.cancelReading()
            continuation.resume(throwing: CancellationError())
            return
          }
          switch reader.status {
          case .completed:
            continuation.resume(returning: meter.integratedLoudness())
          case .cancelled:
            continuation.resume(throwing: CancellationError())
          default:
            continuation.resume(
              throwing: reader.error
                ?? NSError(
                  domain: "LoudnessCeiling", code: 2,
                  userInfo: [NSLocalizedDescriptionKey: "Reading the audio mix failed"]))
          }
        }
      }
    } onCancel: {
      cancelled.raise()
    }
  }

  /// [audioMix] with every one of [tracks] turned down by [gain], after the
  /// volume, equalizer and limiter the mix gives it.
  ///
  /// A track that already has a tap gets the gain on that tap, which the
  /// export then runs again; any other track gets a tap of its own. The
  /// volumes and ramps the mix sets are kept as they are.
  static func audioMix(
    _ audioMix: AVAudioMix?,
    turnedDownBy gain: Float,
    tracks: [AVAssetTrack]
  ) -> AVAudioMix {
    let existing = audioMix?.inputParameters ?? []
    let mix = AVMutableAudioMix()
    mix.inputParameters = tracks.map { track in
      let parameters =
        existing.first { $0.trackID == track.trackID }
        .map { $0.mutableCopy() as! AVMutableAudioMixInputParameters }
        ?? AVMutableAudioMixInputParameters(track: track)
      if let tap = parameters.audioTapProcessor {
        AudioMixTap.context(of: tap).outputGain = gain
      } else {
        parameters.audioTapProcessor = AudioMixTap.make(
          volumes: VolumeSchedule(constant: 1), outputGain: gain)
      }
      return parameters
    }
    return mix
  }

  /// Turns [audioMix] down when [tracks] of [composition] mix louder than
  /// [maxLoudness] over [timeRange]; see the type. Returns the mix to export,
  /// which is [audioMix] itself when no turn-down is needed or the mix
  /// cannot be measured.
  static func apply(
    maxLoudness: Double,
    composition: AVAsset,
    tracks: [AVAssetTrack],
    audioMix: AVAudioMix?,
    timeRange: CMTimeRange?
  ) async throws -> AVAudioMix? {
    guard !tracks.isEmpty else { return audioMix }
    let startedAt = Date()
    let loudness: Double
    do {
      loudness = try await measure(
        asset: composition, tracks: tracks, audioMix: audioMix, timeRange: timeRange)
    } catch let error as CancellationError {
      throw error
    } catch {
      // The export still plays; it is only louder than asked.
      PluginLog.print("⚠️ Loudness: measuring the mix failed (\(error)); level kept")
      return audioMix
    }
    let milliseconds = Int(Date().timeIntervalSince(startedAt) * 1000)
    guard let gain = gain(loudness: loudness, maxLoudness: maxLoudness) else {
      PluginLog.print(
        "🔊 Loudness: mix at \(String(format: "%.2f", loudness)) LUFS, ceiling "
          + "\(String(format: "%.2f", maxLoudness)) LUFS, measured in \(milliseconds) ms")
      return audioMix
    }
    PluginLog.print(
      "🔉 Loudness: mix at \(String(format: "%.2f", loudness)) LUFS, turning it down by "
        + "\(String(format: "%.2f", maxLoudness - loudness)) dB to the "
        + "\(String(format: "%.2f", maxLoudness)) LUFS ceiling, measured in \(milliseconds) ms")
    return Self.audioMix(audioMix, turnedDownBy: gain, tracks: tracks)
  }

  /// Whether the sound of the file at [path] is louder than [maxLoudness],
  /// so it cannot be copied as it is. False when it cannot be measured.
  static func exceeds(_ maxLoudness: Double, path: String) async -> Bool {
    let asset = AVURLAsset(url: URL(fileURLWithPath: path))
    let tracks: [AVAssetTrack]
    if #available(iOS 15.0, macOS 12.0, *) {
      tracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
    } else {
      tracks = asset.tracks(withMediaType: .audio)
    }
    guard
      let loudness = try? await measure(
        asset: asset, tracks: tracks, audioMix: nil, timeRange: nil)
    else { return false }
    return gain(loudness: loudness, maxLoudness: maxLoudness) != nil
  }

  private static let queue = DispatchQueue(label: "ch.waio.pro_video_editor.loudness")

  /// Raised by a cancelled measurement, read by the reading queue, which
  /// alone touches the reader; see ``measure(asset:tracks:audioMix:timeRange:)``.
  private final class CancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var raised = false

    var isRaised: Bool {
      lock.lock()
      defer { lock.unlock() }
      return raised
    }

    func raise() {
      lock.lock()
      raised = true
      lock.unlock()
    }
  }
}
