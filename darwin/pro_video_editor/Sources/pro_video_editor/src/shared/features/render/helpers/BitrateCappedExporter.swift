import AVFoundation
import AudioToolbox
import CoreImage
import Foundation

/// Renders a composition through AVAssetReader → AVAssetWriter so the
/// requested video bitrate is actually enforced.
///
/// `AVAssetExportSession` presets pick their own bitrate (a 1080p preset
/// encodes at 10-16 Mbit/s regardless of the request), so a bitrate cap can
/// only be honored by writing the video track ourselves with
/// `AVVideoAverageBitRateKey` — the same pattern `StopMotionGenerator` uses.
///
/// The reader consumes the composed frames via
/// `AVAssetReaderVideoCompositionOutput`, so the full `AVVideoComposition`
/// (custom compositor with filters/blur/layers/transitions, frame-rate cap,
/// render size) and the `AVAudioMix` (track volumes/fades) behave exactly as
/// they do in the export-session path.
internal enum BitrateCappedExporter {

  /// Serializes every reader/writer touch against the one teardown that
  /// invalidates them.
  ///
  /// `onCancel` runs on the cancelling task's thread while the sample pumps run
  /// on their own queues, so a bare cancellation flag only narrows the window —
  /// the teardown still lands *inside* a pump operation. Two ways that crashes,
  /// both seen in the field:
  ///
  /// - `AVAssetReader.cancelReading` tearing the reader down while a pump sits
  ///   in `copyNextSampleBuffer` faults inside AVFoundation (`EXC_BAD_ACCESS`).
  /// - Arming or finishing an input after `AVAssetWriter.cancelWriting` raises
  ///   `NSInternalInconsistencyException` ("Cannot call method when status is
  ///   4", i.e. `.cancelled`).
  ///
  /// Routing both sides through this gate means a teardown can only ever land
  /// *between* whole operations. A composition read can wait indefinitely
  /// while holding the gate, so cancellation waits for it off the calling
  /// thread (``cancelOffCallerThread``). A pump parked on writer back-pressure
  /// instead holds nothing. The lock is recursive so that arming — which runs
  /// inside the gate — cannot deadlock if AVFoundation ever invokes the pump
  /// block on the arming thread.
  final class SessionGate {
    private let lock = NSRecursiveLock()
    private var ended = false

    /// Runs [body] while the session is live, or returns [fallback] once it has
    /// ended. The fallback doubles as the pump's "nothing more to do" answer,
    /// so a pump that loses the race to a cancel drains instead of touching a
    /// torn-down reader or writer.
    func whileLive<T>(or fallback: T, _ body: () -> T) -> T {
      lock.lock()
      defer { lock.unlock() }
      guard !ended else { return fallback }
      return body()
    }

    /// [whileLive(or:_:)] for teardown-sensitive calls with no result.
    func whileLive(_ body: () -> Void) {
      whileLive(or: ()) { body() }
    }

    /// Ends the session exactly once. Returns `true` only for the caller that
    /// actually ended it, so exactly one owns the teardown and a second cancel
    /// cannot repeat it.
    ///
    /// Taking the lock is what makes the teardown that follows safe: a gated
    /// operation already in flight must release the lock before this can set
    /// the flag, and no later one can start once it is set. By the time this
    /// returns `true`, nothing is touching the reader or writer — so the winner
    /// tears them down *after* this returns, without holding the lock across
    /// AVFoundation calls.
    @discardableResult
    func end() -> Bool {
      lock.lock()
      defer { lock.unlock() }
      guard !ended else { return false }
      ended = true
      return true
    }
  }

  /// Completes a `CheckedContinuation` exactly once, from whichever of the
  /// normal completion path (`group.notify`) or the cancellation handler fires
  /// first.
  ///
  /// The cancellation handler needs this because a writer-input pump parked on a
  /// wedged encoder never calls `group.leave()`, so `group.notify` would never
  /// fire and the task would hang forever — holding the process-wide export
  /// gate. Resuming from `onCancel` unwinds it instead.
  private final class ContinuationTerminator {
    private let lock = NSLock()
    private var cont: CheckedContinuation<Void, Error>?
    private var pending: Result<Void, Error>?
    private var claimed = false

    /// Registers the continuation. If [finish] already ran (the task was
    /// cancelled before the continuation body executed), resumes it at once.
    func attach(_ continuation: CheckedContinuation<Void, Error>) {
      lock.lock()
      if let pending = pending {
        self.pending = nil
        lock.unlock()
        continuation.resume(with: pending)
      } else {
        cont = continuation
        lock.unlock()
      }
    }

    /// Resumes the continuation once; later calls are ignored. Returns `true`
    /// only for the call that actually completed it.
    ///
    /// [beforeResuming] runs for that call only, after it claimed completion
    /// and before the task resumes. Removing the partial output there means a
    /// late caller can never delete a file, and the winner deletes it before
    /// the export gate lets a retry write to the same path.
    @discardableResult
    func finish(
      _ result: Result<Void, Error>, beforeResuming prepare: () -> Void = {}
    ) -> Bool {
      lock.lock()
      if claimed {
        lock.unlock()
        return false
      }
      claimed = true
      lock.unlock()
      prepare()
      lock.lock()
      let continuation = cont
      cont = nil
      if continuation == nil { pending = result }
      lock.unlock()
      continuation?.resume(with: result)
      return true
    }
  }

  /// Converts composed frames tagged with other primaries or another transfer
  /// function than BT.709 to BT.709, so the BT.709 tag of the output describes
  /// them.
  ///
  /// The custom compositor works without color management, so the frames of a
  /// BT.601 source reach the writer still in its SMPTE-C or EBU primaries. The
  /// export-session path converts those to BT.709, but `AVAssetWriter` (like
  /// VideoToolbox's pixel transfer) treats them as BT.709 and only relabels
  /// them, which oversaturates reds and greens. Untagged and BT.709 frames, all
  /// others in practice, pass through untouched.
  ///
  /// Used from the video pump's queue only.
  private final class BT709Conformer {
    private static let attachments: [CFString: CFString] = [
      kCVImageBufferColorPrimariesKey: kCVImageBufferColorPrimaries_ITU_R_709_2,
      kCVImageBufferTransferFunctionKey: kCVImageBufferTransferFunction_ITU_R_709_2,
    ]

    /// The space CoreMedia reads a BT.709-tagged frame in, so a BT.709 frame
    /// would come out of the conversion unchanged.
    private let colorSpace = CVImageBufferCreateColorSpaceFromAttachments(
      attachments as CFDictionary)?.takeRetainedValue()
    private lazy var context = CIContext(options: [.cacheIntermediates: false])
    private var pool: CVPixelBufferPool?

    /// [sample] converted to BT.709 when its frame is tagged otherwise, else
    /// [sample] itself; also [sample] itself if the conversion fails, which
    /// leaves the writer to relabel it.
    func conform(_ sample: CMSampleBuffer) -> CMSampleBuffer {
      guard let source = CMSampleBufferGetImageBuffer(sample),
        Self.needsConversion(source),
        let colorSpace,
        let target = makeBuffer(like: source)
      else { return sample }

      let image = CIImage(cvImageBuffer: source)
      context.render(image, to: target, bounds: image.extent, colorSpace: colorSpace)
      for (key, value) in Self.attachments {
        CVBufferSetAttachment(target, key, value, .shouldPropagate)
      }

      var timing = CMSampleTimingInfo()
      var format: CMVideoFormatDescription?
      var converted: CMSampleBuffer?
      guard
        CMSampleBufferGetSampleTimingInfo(sample, at: 0, timingInfoOut: &timing) == noErr,
        CMVideoFormatDescriptionCreateForImageBuffer(
          allocator: kCFAllocatorDefault, imageBuffer: target,
          formatDescriptionOut: &format) == noErr,
        let format,
        CMSampleBufferCreateReadyWithImageBuffer(
          allocator: kCFAllocatorDefault, imageBuffer: target, formatDescription: format,
          sampleTiming: &timing, sampleBufferOut: &converted) == noErr,
        let converted
      else { return sample }
      return converted
    }

    private static func needsConversion(_ buffer: CVImageBuffer) -> Bool {
      attachments.contains { key, bt709 in
        attachment(key, of: buffer).map { $0 != bt709 as String } ?? false
      }
    }

    private static func attachment(_ key: CFString, of buffer: CVImageBuffer) -> String? {
      if #available(iOS 15.0, macOS 12.0, *) {
        return CVBufferCopyAttachment(buffer, key, nil) as? String
      }
      #if os(iOS)
        return CVBufferGetAttachment(buffer, key, nil)?.takeUnretainedValue() as? String
      #else
        return nil
      #endif
    }

    /// A BGRA buffer the size of [source], from a pool made on first use.
    private func makeBuffer(like source: CVImageBuffer) -> CVPixelBuffer? {
      let width = CVPixelBufferGetWidth(source)
      let height = CVPixelBufferGetHeight(source)
      if pool == nil {
        let attributes: [String: Any] = [
          kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
          kCVPixelBufferWidthKey as String: width,
          kCVPixelBufferHeightKey as String: height,
          kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ]
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &pool)
      }
      guard let pool else { return nil }
      var buffer: CVPixelBuffer?
      CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
      guard let buffer, CVPixelBufferGetWidth(buffer) == width,
        CVPixelBufferGetHeight(buffer) == height
      else { return nil }
      return buffer
    }
  }

  /// Exports [asset] to [outputURL], encoding video as H.264 with
  /// `AVVideoAverageBitRateKey` set to [videoBitrate] and audio as AAC.
  ///
  /// - Parameters:
  ///   - asset: The (composed) asset to render.
  ///   - videoComposition: Video composition applied while reading frames.
  ///   - audioMix: Optional audio mix applied while reading audio.
  ///   - outputURL: Destination file (replaced if it exists).
  ///   - fileType: Output container type (.mp4 / .mov).
  ///   - videoBitrate: Target average video bitrate in bits per second.
  ///   - timeRange: Optional global trim range, in asset time.
  ///   - optimizeForNetworkUse: Writes the moov atom at the front when true.
  ///   - onProgress: Called with progress in 0.0...0.99 while encoding.
  ///
  /// Cancellation: responds to task cancellation (the render job handle
  /// cancels the surrounding task); the partial output file is removed.
  static func export(
    asset: AVAsset,
    videoComposition: AVVideoComposition,
    audioMix: AVAudioMix?,
    outputURL: URL,
    fileType: AVFileType,
    videoBitrate: Int,
    timeRange: CMTimeRange?,
    optimizeForNetworkUse: Bool,
    onProgress: @escaping (Double) -> Void
  ) async throws {
    let videoTracks = try await loadTracks(from: asset, mediaType: .video)
    guard !videoTracks.isEmpty else {
      throw error(1, "No video tracks to export")
    }
    let audioTracks = try await loadTracks(from: asset, mediaType: .audio)

    // The writer refuses to overwrite an existing file.
    try? FileManager.default.removeItem(at: outputURL)

    // Reader: composed video frames + mixed audio.
    let reader = try AVAssetReader(asset: asset)
    if let timeRange = timeRange {
      reader.timeRange = timeRange
    }

    let videoOutput = AVAssetReaderVideoCompositionOutput(
      videoTracks: videoTracks,
      videoSettings: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
      ])
    videoOutput.videoComposition = videoComposition
    videoOutput.alwaysCopiesSampleData = false
    guard reader.canAdd(videoOutput) else {
      throw error(2, "Cannot add video composition output to reader")
    }
    reader.add(videoOutput)

    // Writer: H.264 at the requested bitrate, AAC audio.
    let writer = try AVAssetWriter(outputURL: outputURL, fileType: fileType)
    writer.shouldOptimizeForNetworkUse = optimizeForNetworkUse

    let width = evenDimension(videoComposition.renderSize.width)
    let height = evenDimension(videoComposition.renderSize.height)
    let videoSettings: [String: Any] = [
      AVVideoCodecKey: AVVideoCodecType.h264,
      AVVideoWidthKey: width,
      AVVideoHeightKey: height,
      // Tag the color space, as the export-session path does. Frames in other
      // primaries are converted first (`BT709Conformer`): the writer would only
      // relabel them.
      AVVideoColorPropertiesKey: VideoColorProperties.bt709,
      AVVideoCompressionPropertiesKey: [
        AVVideoAverageBitRateKey: videoBitrate,
        // Disable B-frames. Frame reordering forces a composition-time offset
        // (ctts / an edit list) and a decoder reorder buffer that must be
        // flushed and refilled at every loop restart. On short looped clips
        // that refill intermittently starves AVPlayerItemVideoOutput — the
        // player delivers no frame for a whole loop while audio keeps playing.
        // An all-P-frame stream decodes linearly and loops cleanly.
        AVVideoAllowFrameReorderingKey: false,
        // Keep keyframes frequent so a loop seek to zero (and any scrub) lands
        // on or near an IDR instead of decoding a long GOP first.
        AVVideoMaxKeyFrameIntervalDurationKey: 1.0,
      ],
    ]
    let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
    videoInput.expectsMediaDataInRealTime = false
    guard writer.canAdd(videoInput) else {
      throw error(3, "Cannot add video input to writer")
    }
    writer.add(videoInput)

    // Audio: read the mixed tracks as interleaved LPCM downmixed to at most
    // stereo (an explicit channel layout makes the reader downmix >2-channel
    // surround sources deterministically), then re-encode to AAC. The reader
    // output and writer input are only added once BOTH are confirmed, so a
    // rejected writer input never leaves an undrained output on the reader.
    var audioOutput: AVAssetReaderAudioMixOutput?
    var audioInput: AVAssetWriterInput?
    if !audioTracks.isEmpty {
      let format = await audioFormat(for: audioTracks)
      let output = AVAssetReaderAudioMixOutput(
        audioTracks: audioTracks, audioSettings: readerLPCMSettings(format))
      output.audioMix = audioMix
      output.alwaysCopiesSampleData = false
      let input = AVAssetWriterInput(
        mediaType: .audio, outputSettings: writerAACSettings(format))
      input.expectsMediaDataInRealTime = false
      if reader.canAdd(output) && writer.canAdd(input) {
        reader.add(output)
        writer.add(input)
        audioOutput = output
        audioInput = input
      } else {
        PluginLog.print("⚠️ Cannot wire audio reader/writer - exporting video only")
      }
    }

    // Progress is derived from the video PTS against the exported duration.
    let assetDuration: CMTime
    if #available(iOS 15.0, macOS 13.0, *) {
      assetDuration = try await asset.load(.duration)
    } else {
      assetDuration = asset.duration
    }
    let exportStart = timeRange?.start ?? .zero
    let totalSeconds = CMTimeGetSeconds(timeRange?.duration ?? assetDuration)

    guard reader.startReading() else {
      throw reader.error ?? error(4, "AVAssetReader.startReading failed")
    }
    guard writer.startWriting() else {
      reader.cancelReading()
      throw writer.error ?? error(5, "AVAssetWriter.startWriting failed")
    }
    writer.startSession(atSourceTime: exportStart)

    let session = SessionGate()
    let terminator = ContinuationTerminator()

    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
        terminator.attach(cont)
        let group = DispatchGroup()
        let conformer = BT709Conformer()

        pump(
          input: videoInput, output: videoOutput, group: group,
          queue: DispatchQueue(label: "ch.waio.pro_video_editor.bitrate_export.video"),
          session: session,
          prepare: conformer.conform
        ) { sample in
          guard totalSeconds > 0 else { return }
          let pts = CMSampleBufferGetPresentationTimeStamp(sample)
          let seconds = CMTimeGetSeconds(CMTimeSubtract(pts, exportStart))
          // Reserve 1.0 for after finishWriting, like the export-session path.
          onProgress(min(max(seconds / totalSeconds, 0), 0.99))
        }

        if let audioInput = audioInput, let audioOutput = audioOutput {
          pump(
            input: audioInput, output: audioOutput, group: group,
            queue: DispatchQueue(label: "ch.waio.pro_video_editor.bitrate_export.audio"),
            session: session,
            onSample: nil)
        }

        group.notify(queue: DispatchQueue(label: "ch.waio.pro_video_editor.bitrate_export.done")) {
          // Exactly one path owns teardown/finalization and completion. A
          // cancellation may still be tearing down after ending the session;
          // leave its continuation alone until that cleanup has finished.
          guard session.end() else { return }
          if reader.status == .failed {
            writer.cancelWriting()
            let failure = reader.error ?? error(6, "Reading composed frames failed")
            terminator.finish(.failure(failure)) {
              try? FileManager.default.removeItem(at: outputURL)
            }
            return
          }
          if writer.status == .failed {
            reader.cancelReading()
            let failure = writer.error ?? error(7, "Writing encoded samples failed")
            terminator.finish(.failure(failure)) {
              try? FileManager.default.removeItem(at: outputURL)
            }
            return
          }
          // Finalizing owns the writer from here: `cancelWriting` concurrent
          // with `finishWriting` is not safe. A cancel arriving now waits for
          // this callback, so a retry at the same path cannot race the writer
          // still touching the output — unless the callback never comes (see
          // ``finalizeCancelGrace``); a late callback then reports nothing.
          writer.finishWriting {
            if writer.status == .completed {
              terminator.finish(.success(()))
            } else {
              let failure =
                writer.error ?? error(8, "Writer finished with status \(writer.status.rawValue)")
              terminator.finish(.failure(failure)) {
                try? FileManager.default.removeItem(at: outputURL)
              }
            }
          }
        }
      }
    } onCancel: {
      // Ending the session stops the pumps (their next gated step returns the
      // "done" fallback) and guarantees none is mid-operation, so the teardown
      // cannot land inside one. Complete the continuation directly too — a
      // pump parked on a wedged encoder (isReadyForMoreMediaData stuck false)
      // is never re-invoked to observe the cancel, so group.notify would never
      // fire and the task would hang holding the export gate.
      cancelOffCallerThread(
        session: session,
        grace: finalizeCancelGrace,
        teardown: {
          reader.cancelReading()
          writer.cancelWriting()
        },
        finish: {
          terminator.finish(.failure(CancellationError())) {
            try? FileManager.default.removeItem(at: outputURL)
          }
        })
    }
  }

  /// How long a cancel that lost the session to the finalizing writer waits
  /// for `finishWriting` to call back before it completes the export as
  /// cancelled anyway. A healthy finalize, even the moov rewrite of a large
  /// file, reports well within it; one stuck behind a wedged encoder would
  /// otherwise keep the task, and with it the process-wide export gate,
  /// forever. Giving up leaves that writer running, so only a writer that is
  /// already stuck can still race a retry at the same path.
  static let finalizeCancelGrace: TimeInterval = 30

  /// Claims [session], then runs [teardown] and [finish] on a dispatch queue.
  /// Losing the claim leaves completion to the path that owns the session —
  /// the finalizing writer — and runs only [finish], after [grace], in case
  /// that path never reports. [finish] must complete the export at most once.
  ///
  /// `onCancel` runs synchronously on whichever thread cancels: the platform
  /// thread for a `cancelTask` from Dart, a cooperative-pool thread for the
  /// stall watchdog. `end()` waits for a pump to step out of the gate, and a
  /// pump holds it for a whole `copyNextSampleBuffer`, which the custom
  /// compositor can keep waiting indefinitely; `cancelWriting` blocks too. On
  /// the platform thread that froze the host app. Dispatching this wait also
  /// avoids blocking a Swift cooperative-pool thread during cancellation.
  ///
  /// The order is unchanged: the reader is still never torn down inside a
  /// read, and the export still reports only after its reader and writer are
  /// gone, so a job restarted under the same id cannot have its output
  /// removed by its predecessor. A read that never returns still keeps the
  /// cleanup, and with it the task, waiting; the cancelling thread does not.
  static func cancelOffCallerThread(
    session: SessionGate,
    grace: TimeInterval,
    teardown: @escaping () -> Void,
    finish: @escaping () -> Void
  ) {
    DispatchQueue.global(qos: .userInitiated).async {
      guard session.end() else {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + grace, execute: finish)
        return
      }
      teardown()
      finish()
    }
  }

  // MARK: - Sample pumping

  /// Copies samples from [output] into [input] on [queue] until the source is
  /// drained, an append fails, or [session] ends, passing each through
  /// [prepare] first when given. Calls `group.leave()` exactly once when this
  /// track is done.
  ///
  /// Every reader/writer call goes through [session], so a cancel racing this
  /// pump can only land between whole operations — see ``SessionGate``.
  private static func pump(
    input: AVAssetWriterInput,
    output: AVAssetReaderOutput,
    group: DispatchGroup,
    queue: DispatchQueue,
    session: SessionGate,
    prepare: ((CMSampleBuffer) -> CMSampleBuffer)? = nil,
    onSample: ((CMSampleBuffer) -> Void)?
  ) {
    group.enter()
    var finished = false  // Confined to [queue]; guards double-leave.

    // Arming is gated too: `requestMediaDataWhenReady` on an input whose writer
    // was already cancelled raises "Cannot call method when status is 4".
    let armed = session.whileLive(or: false) {
      input.requestMediaDataWhenReady(on: queue) {
        while input.isReadyForMoreMediaData {
          if finished { return }

          // `nil` covers both "source drained" and "the session ended under
          // us"; `false` from the append covers both "writer moved to .failed"
          // (surfaced after both pumps stop) and the same lost race. Every one
          // of them means this track is done.
          // Prepared outside the gate: that touches neither the reader nor the
          // writer, so a cancel need not wait for it.
          let sample: CMSampleBuffer? = session.whileLive(or: nil) {
            output.copyNextSampleBuffer()
          }.map { prepare?($0) ?? $0 }
          if let sample, session.whileLive(or: false, { input.append(sample) }) {
            onSample?(sample)
            continue
          }

          finished = true
          session.whileLive { input.markAsFinished() }
          group.leave()
          return
        }
      }
      return true
    }

    // The session ended before this pump was ever armed, so the block will
    // never run: balance the `enter` here instead.
    if !armed { group.leave() }
  }

  // MARK: - Helpers

  private static func loadTracks(
    from asset: AVAsset, mediaType: AVMediaType
  ) async throws -> [AVAssetTrack] {
    if #available(iOS 15.0, macOS 13.0, *) {
      return try await asset.loadTracks(withMediaType: mediaType)
    } else {
      return asset.tracks(withMediaType: mediaType)
    }
  }

  /// The decoded audio format the reader delivers and the writer encodes.
  ///
  /// [channels] is clamped to at most stereo and [sampleRate] to a rate AAC
  /// accepts ([aacSampleRate(for:)]). Only an all-mono mix stays mono; stereo
  /// and any surround layout (5.1, 7.1, …) resolve to stereo, and the reader is
  /// given an explicit channel layout ([readerLPCMSettings]) so it performs
  /// the downmix deterministically instead of leaving multichannel reduction
  /// to the AAC encoder (whose implicit behavior varies by OS version).
  struct AudioFormat {
    let sampleRate: Double
    let channels: Int
  }

  /// The format to mix [tracks] into: stereo as soon as any of them carries
  /// stereo, at the highest sample rate among them.
  ///
  /// Every format of every track counts. The clips of a sequence share one
  /// composition track, so a stereo clip after a mono recording is a second
  /// format of that track rather than a track of its own.
  ///
  /// The format used to follow the first format of the first track alone.
  /// With a mono recording first, a stereo song or clip was folded into mono
  /// at constant power (0.707 L + 0.707 R), which plays what the two channels
  /// share 3 dB louder than in a preview; a mono track mixed into stereo
  /// plays at its own level on both channels. A song over a 16 kHz recording
  /// was likewise resampled to 16 kHz. A track without a readable format
  /// counts as stereo at 44.1 kHz.
  static func audioFormat(for tracks: [AVAssetTrack]) async -> AudioFormat {
    var sampleRate = 0.0
    var channels = 1

    for track in tracks {
      let descriptions = await basicDescriptions(of: track)
      if descriptions.isEmpty {
        sampleRate = max(sampleRate, 44_100)
        channels = 2
      }
      for basic in descriptions {
        sampleRate = max(sampleRate, basic.mSampleRate > 0 ? basic.mSampleRate : 44_100)
        channels = max(channels, basic.mChannelsPerFrame > 0 ? Int(basic.mChannelsPerFrame) : 2)
      }
    }

    return AudioFormat(
      sampleRate: aacSampleRate(for: sampleRate > 0 ? sampleRate : 44_100),
      channels: tracks.isEmpty ? 2 : min(channels, 2))
  }

  /// The stream descriptions of every audio format in [track]: one per
  /// source format its segments play.
  private static func basicDescriptions(
    of track: AVAssetTrack
  ) async -> [AudioStreamBasicDescription] {
    let formatDescriptions: [Any]
    if #available(iOS 15.0, macOS 13.0, *) {
      formatDescriptions = (try? await track.load(.formatDescriptions)) ?? []
    } else {
      formatDescriptions = track.formatDescriptions
    }
    return formatDescriptions.compactMap { description in
      CMAudioFormatDescriptionGetStreamBasicDescription(description as! CMFormatDescription)?
        .pointee
    }
  }

  /// The sample rates the AAC encoder takes, as listed by
  /// `kAudioFormatProperty_AvailableEncodeSampleRates`.
  private static let aacSampleRates: [Double] = [
    8_000, 11_025, 12_000, 16_000, 22_050, 24_000, 32_000, 44_100, 48_000,
  ]

  /// The lowest AAC sample rate at or above [sampleRate], or 48 kHz above
  /// that; the reader resamples to it.
  ///
  /// At any other rate (7.35, 37.8, 47.952 kHz) `AVAssetWriterInput` or the
  /// reader output raises an `NSInvalidArgumentException` that crashes the
  /// app. Rounding up keeps the source's full bandwidth.
  static func aacSampleRate(for sampleRate: Double) -> Double {
    return aacSampleRates.first { $0 >= sampleRate } ?? aacSampleRates.last!
  }

  /// Interleaved 16-bit LPCM reader settings at [format], or 32-bit float
  /// ones when [float] is set. The explicit channel count plus
  /// [channelLayoutData] make `AVAssetReaderAudioMixOutput` downmix a
  /// >2-channel source to the target layout up front, rather than vending the
  /// source channel count and leaving the downmix to the AAC encoder.
  static func readerLPCMSettings(_ format: AudioFormat, float: Bool = false) -> [String: Any] {
    return [
      AVFormatIDKey: kAudioFormatLinearPCM,
      AVSampleRateKey: format.sampleRate,
      AVNumberOfChannelsKey: format.channels,
      AVChannelLayoutKey: channelLayoutData(channels: format.channels),
      AVLinearPCMBitDepthKey: float ? 32 : 16,
      AVLinearPCMIsFloatKey: float,
      AVLinearPCMIsBigEndianKey: false,
      AVLinearPCMIsNonInterleaved: false,
    ]
  }

  /// AAC writer settings matching the reader's LPCM channel count/sample rate.
  private static func writerAACSettings(_ format: AudioFormat) -> [String: Any] {
    var settings: [String: Any] = [
      AVFormatIDKey: kAudioFormatMPEG4AAC,
      AVSampleRateKey: format.sampleRate,
      AVNumberOfChannelsKey: format.channels,
    ]
    if let bitrate = aacBitrate(sampleRate: format.sampleRate, channels: format.channels) {
      settings[AVEncoderBitRateKey] = bitrate
    }
    return settings
  }

  /// The AAC bitrate for [sampleRate]/[channels]: [preferred] when the
  /// encoder accepts it, otherwise the highest rate below it that it does.
  ///
  /// AAC-LC limits the bitrate per sample rate and channel count (22.05 kHz
  /// mono tops out at 64 kbps, 16 kHz stereo at 96 kbps), and AVAssetWriter
  /// fails the whole render with -11861 (`AVErrorUnsupportedOutputSettings`)
  /// on a rate outside that range. Returns nil when the encoder cannot be
  /// queried, so the writer falls back to its own default.
  static func aacBitrate(
    sampleRate: Double, channels: Int, preferred: Int = 128_000
  ) -> Int? {
    let channelCount = UInt32(channels)
    var input = AudioStreamBasicDescription(
      mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM,
      mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
      mBytesPerPacket: 2 * channelCount, mFramesPerPacket: 1,
      mBytesPerFrame: 2 * channelCount, mChannelsPerFrame: channelCount,
      mBitsPerChannel: 16, mReserved: 0)
    var output = AudioStreamBasicDescription(
      mSampleRate: sampleRate, mFormatID: kAudioFormatMPEG4AAC, mFormatFlags: 0,
      mBytesPerPacket: 0, mFramesPerPacket: 1024, mBytesPerFrame: 0,
      mChannelsPerFrame: channelCount, mBitsPerChannel: 0, mReserved: 0)
    var converter: AudioConverterRef?
    guard AudioConverterNew(&input, &output, &converter) == noErr,
      let converter = converter
    else { return nil }
    defer { AudioConverterDispose(converter) }

    var size: UInt32 = 0
    guard
      AudioConverterGetPropertyInfo(
        converter, kAudioConverterApplicableEncodeBitRates, &size, nil) == noErr,
      size > 0
    else { return nil }
    var ranges = [AudioValueRange](
      repeating: AudioValueRange(),
      count: Int(size) / MemoryLayout<AudioValueRange>.stride)
    guard
      AudioConverterGetProperty(
        converter, kAudioConverterApplicableEncodeBitRates, &size, &ranges) == noErr
    else { return nil }
    // The info call over-reports the size; the get call trims it to the
    // ranges actually written.
    let applicable = ranges.prefix(Int(size) / MemoryLayout<AudioValueRange>.stride)
      .filter { $0.mMaximum > 0 }
    guard !applicable.isEmpty else { return nil }

    let preferredRate = Double(preferred)
    let fitting = applicable.filter { $0.mMinimum <= preferredRate }
      .map { min($0.mMaximum, preferredRate) }
    if let best = fitting.max() { return Int(best) }
    return applicable.map { $0.mMinimum }.min().map { Int($0) }
  }

  /// Encodes a mono or stereo `AudioChannelLayout` as `Data` for
  /// `AVChannelLayoutKey`.
  private static func channelLayoutData(channels: Int) -> Data {
    var layout = AudioChannelLayout()
    layout.mChannelLayoutTag =
      channels == 1 ? kAudioChannelLayoutTag_Mono : kAudioChannelLayoutTag_Stereo
    return Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size)
  }

  /// Rounds a render dimension to the nearest even integer (H.264
  /// requirement), with a minimum of 2.
  private static func evenDimension(_ value: CGFloat) -> Int {
    let rounded = Int(value.rounded())
    return max(2, rounded - (rounded % 2))
  }

  private static func error(_ code: Int, _ message: String) -> NSError {
    return NSError(
      domain: "BitrateCappedExporter", code: code,
      userInfo: [NSLocalizedDescriptionKey: message])
  }
}
