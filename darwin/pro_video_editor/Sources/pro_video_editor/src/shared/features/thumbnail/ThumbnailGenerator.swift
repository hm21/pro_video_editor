import AVFoundation
import Foundation

#if canImport(UIKit)
  import UIKit
#elseif canImport(AppKit)
  import AppKit
#endif

/// Service for generating video thumbnail images.
///
/// This class provides functionality to extract frames from video files and convert
/// them into compressed image thumbnails. It supports two extraction modes:
/// - Timestamp-based: Extract frames at specific time positions
/// - Keyframe-based: Extract evenly distributed keyframes (I-frames)
///
/// All operations are performed asynchronously with progress reporting.
class ThumbnailGenerator {

  // MARK: - Public Methods

  /// Asynchronously generates thumbnails from a video file.
  ///
  /// This method determines the extraction mode based on the configuration:
  /// - If timestampsUs is provided, extracts frames at specified timestamps
  /// - If maxOutputFrames is provided, extracts evenly distributed keyframes
  /// - Returns empty list if neither is specified
  ///
  /// All thumbnails are generated in parallel for optimal performance.
  ///
  /// - Parameters:
  ///   - config: Configuration specifying extraction mode, dimensions, and format
  ///   - onProgress: Callback invoked with progress updates (0.0 to 1.0)
  ///   - onComplete: Callback invoked with list of compressed image data on success
  ///   - onError: Callback invoked with error if generation fails
  static func getThumbnails(
    config: ThumbnailConfig,
    onProgress: @escaping (Double) -> Void,
    onComplete: @escaping ([Data]) -> Void,
    onError: @escaping (Error) -> Void
  ) {
    Task {
      let generator: AVAssetImageGenerator
      do {
        generator = try makeGenerator(config: config)
      } catch {
        onError(error)
        return
      }
      let asset = generator.asset

      let times: [NSValue]
      if !config.timestampsUs.isEmpty {
        times = config.timestampsUs.map {
          NSValue(time: CMTime(value: $0, timescale: 1_000_000))
        }
      } else if let maxFrames = config.maxOutputFrames {
        times = await extractKeyframeTimestamps(asset: asset, maxFrames: maxFrames)
      } else {
        onComplete([])
        return
      }

      // The output maps 1:1 to `times`: `result[i]` is the thumbnail for
      // `times[i]` (and therefore for the caller's `timestamps[i]`). A frame that
      // fails or is cancelled is represented positionally as an empty `Data()`
      // rather than being compacted out — dropping it would shift every later
      // frame onto the wrong timestamp. Callers must treat an empty entry as
      // "no thumbnail for this timestamp".
      let results = await generateThumbnailData(
        generator: generator,
        times: times,
        config: config,
        onProgress: onProgress
      )

      onComplete(results)
    }
  }

  /// Streams thumbnails for every timestamp in `config` as they are decoded.
  ///
  /// Unlike `getThumbnails`, which hands over the whole set once the last frame
  /// is compressed, `onFrame` is invoked for each frame the moment it is ready —
  /// with the indices into `config.timestampsUs` that resolve to it (several
  /// requested timestamps can map to the same frame), the compressed bytes, and
  /// the overall progress (0.0 to 1.0). Delivery order follows decode order,
  /// not request order. A frame that fails to decode is skipped.
  ///
  /// `onComplete` fires once every timestamp has been attempted; `onError`
  /// fires instead when extraction fails or the job is cancelled through the
  /// returned handle (with a `CancellationError`).
  ///
  /// The keyframe mode (`maxOutputFrames`) is not streamable: a config without
  /// timestamps is reported through `onError`.
  static func streamThumbnails(
    config: ThumbnailConfig,
    onFrame: @escaping (_ indices: [Int], _ data: Data, _ progress: Double) -> Void,
    onComplete: @escaping () -> Void,
    onError: @escaping (Error) -> Void
  ) -> ThumbnailJobHandle {
    let generator: AVAssetImageGenerator
    do {
      generator = try makeGenerator(config: config)
    } catch {
      onError(error)
      return ThumbnailJobHandle(cancel: {})
    }

    let task = Task {
      guard !config.timestampsUs.isEmpty else {
        onError(
          NSError(
            domain: "ThumbnailGenerator", code: 400,
            userInfo: [
              NSLocalizedDescriptionKey: "timestamps are required for a thumbnail stream"
            ]))
        return
      }
      let times = config.timestampsUs.map {
        NSValue(time: CMTime(value: $0, timescale: 1_000_000))
      }

      // A cancel that landed before this body ran has nothing in flight for
      // `cancelAllCGImageGeneration` to stop; without this check the legacy
      // path would decode and deliver the whole request first.
      guard !Task.isCancelled else {
        onError(CancellationError())
        return
      }

      _ = await generateThumbnailData(
        generator: generator,
        times: times,
        config: config,
        onProgress: { _ in },
        onFrame: { indices, data, progress in
          // `Task.isCancelled` only sees this task on the ordered path, which
          // delivers from inside it. The legacy path delivers from
          // AVFoundation's own threads, where it is always false — there
          // `cancelAllCGImageGeneration` is what stops frames, by failing
          // every outstanding request so `data` arrives nil.
          guard let data = data, !Task.isCancelled else { return }
          onFrame(indices, data, progress)
        }
      )

      if Task.isCancelled {
        onError(CancellationError())
      } else {
        onComplete()
      }
    }

    return ThumbnailJobHandle {
      task.cancel()
      // Stops the in-flight generation on both the legacy and the async path;
      // outstanding legacy callbacks then fire with `.cancelled` so the
      // continuation still resumes.
      generator.cancelAllCGImageGeneration()
    }
  }

  /// Builds the image generator for `config`, configured with the frame
  /// tolerance the request asks for.
  ///
  /// - Throws: A 404 error when the file at `config.inputPath` does not exist.
  private static func makeGenerator(config: ThumbnailConfig) throws -> AVAssetImageGenerator {
    if !FileManager.default.fileExists(atPath: config.inputPath) {
      throw NSError(
        domain: "ThumbnailGenerator", code: 404,
        userInfo: [NSLocalizedDescriptionKey: "Video file not found at path: \(config.inputPath)"]
      )
    }
    let asset = AVURLAsset(url: URL(fileURLWithPath: config.inputPath))

    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true

    if config.lastFrameTolerance {
      // Use a small tolerance so AVFoundation decodes the
      // nearest frame instead of jumping to a distant keyframe.
      generator.requestedTimeToleranceBefore = CMTime(
        seconds: 0.1, preferredTimescale: 1_000_000)
      generator.requestedTimeToleranceAfter = .zero
    } else {
      generator.requestedTimeToleranceBefore = .zero
      generator.requestedTimeToleranceAfter = .zero
    }
    return generator
  }

  // MARK: - Decoded size

  /// The fewest frames requested at a time. Every request starts decoding at a
  /// key frame again, so a smaller one costs more than it saves.
  private static let minimumFramesPerRequest = 4

  /// How the frames of one request are scaled, read off a frame the generator
  /// hands over at full size.
  ///
  /// The size and transform of the video track are known earlier, but the
  /// generator does not always go by them: it skips a disabled track, for
  /// example, and takes the size of the picture from the format description.
  struct FrameScaling {
    /// How much larger than the thumbnail a frame is decoded. The generator
    /// scales coarsely; the second, finer step down to the thumbnail needs some
    /// pixels to work with.
    private static let oversampling: CGFloat = 2

    /// How many bytes of decoded frames may wait to be compressed.
    private static let decodeAheadBytes: CGFloat = 64 * 1024 * 1024

    /// The size of the thumbnail in pixels.
    let output: CGSize

    /// The size the generator hands the remaining frames over at.
    let decoded: CGSize

    /// What to set as the generator's `maximumSize`; zero does not scale.
    let maximumSize: CGSize

    /// How many frames are requested at a time.
    ///
    /// The generator decodes ahead of its reader without a limit. When the CPU
    /// is busy, compressing falls behind the hardware decoder, and every frame
    /// of the request ends up in memory at once: 500 frames of a 1080p video
    /// took over 2 GB, enough for iOS to end the app.
    let framesPerRequest: Int

    init(picture: CGSize, bytesPerPixel: Int, config: ThumbnailConfig) {
      output = scaledSize(
        of: picture, targetWidth: config.outputWidth, targetHeight: config.outputHeight,
        boxFit: config.boxFit)
      let scale =
        max(output.width / picture.width, output.height / picture.height) * Self.oversampling
      if scale < 1 {
        decoded = CGSize(
          width: (picture.width * scale).rounded(.up),
          height: (picture.height * scale).rounded(.up))
        maximumSize = decoded
      } else {
        decoded = picture
        maximumSize = .zero
      }
      let frameBytes = decoded.width * decoded.height * CGFloat(max(1, bytesPerPixel))
      framesPerRequest = max(minimumFramesPerRequest, Int(Self.decodeAheadBytes / frameBytes))
    }

    init(fullSizeFrame image: CGImage, config: ThumbnailConfig) {
      self.init(
        picture: CGSize(width: image.width, height: image.height),
        bytesPerPixel: image.bitsPerPixel / 8, config: config)
    }

    /// The size of the thumbnail made of `image`.
    ///
    /// A frame scaled by the generator has lost up to a pixel to rounding, so
    /// its own size would not always give the exact `output`. A picture of
    /// another shape, from a video that changes its size, keeps its own.
    func outputSize(for image: CGImage) -> CGSize? {
      let isScaled =
        abs(CGFloat(image.width) - decoded.width) <= 2
        && abs(CGFloat(image.height) - decoded.height) <= 2
      return isScaled ? output : nil
    }
  }

  /// Limits `generator` to the size `count` thumbnails need.
  ///
  /// Returns `nil`, and leaves the frames at full size, for a few thumbnails,
  /// which are not worth the extra frame it takes, and for a video whose start
  /// cannot be decoded.
  private static func limitFrameSize(
    of generator: AVAssetImageGenerator, count: Int, config: ThumbnailConfig
  ) async -> FrameScaling? {
    guard count > minimumFramesPerRequest else { return nil }

    // Any frame shows the size, so take the one that is decoded fastest.
    let tolerance = (generator.requestedTimeToleranceBefore, generator.requestedTimeToleranceAfter)
    generator.requestedTimeToleranceBefore = .positiveInfinity
    generator.requestedTimeToleranceAfter = .positiveInfinity
    defer {
      (generator.requestedTimeToleranceBefore, generator.requestedTimeToleranceAfter) = tolerance
    }
    let frame: CGImage?
    if #available(iOS 16.0, macOS 13.0, *) {
      frame = try? await generator.image(at: .zero).image
    } else {
      frame = try? generator.copyCGImage(at: .zero, actualTime: nil)
    }
    guard let frame else { return nil }

    let scaling = FrameScaling(fullSizeFrame: frame, config: config)
    generator.maximumSize = scaling.maximumSize
    return scaling
  }

  // MARK: - Frame extraction

  /// Decodes every requested frame and returns the compressed thumbnails aligned
  /// index-for-index with `times`.
  ///
  /// The returned array is always `times.count` long. Each slot holds the
  /// compressed image for the timestamp at the same index, or an empty `Data()`
  /// when that frame failed or was cancelled. This positional, stable
  /// representation lets the caller map `result[i]` to `timestamps[i]` without
  /// any reordering or compaction.
  ///
  /// `onFrame`, when given, is invoked once per decoded frame with the indices
  /// it resolves to, its compressed bytes (`nil` when the frame failed or was
  /// cancelled) and the overall progress — before the frame is written into
  /// the returned array.
  ///
  /// Module-internal so the RunnerTests can look at the generator it was given.
  static func generateThumbnailData(
    generator: AVAssetImageGenerator,
    times: [NSValue],
    config: ThumbnailConfig,
    onProgress: @escaping (Double) -> Void,
    onFrame: ThumbnailFrameCallback? = nil
  ) async -> [Data] {
    // An empty request must resolve immediately; feeding an empty array to the
    // generator would never invoke a completion handler and hang the caller.
    guard !times.isEmpty else { return [] }

    if #available(iOS 16.0, macOS 13.0, *) {
      return await generateThumbnailDataOrdered(
        generator: generator, times: times, config: config, onProgress: onProgress,
        onFrame: onFrame)
    }

    return await generateThumbnailDataConcurrent(
      generator: generator, times: times, config: config, onProgress: onProgress,
      onFrame: onFrame)
  }

  /// Per-frame delivery used by the streaming path: the result indices the
  /// frame resolves to, its compressed bytes (`nil` on failure), and the
  /// overall progress.
  typealias ThumbnailFrameCallback = (_ indices: [Int], _ data: Data?, _ progress: Double) -> Void

  /// Modern path (iOS 16+/macOS 13+): consume the ordered
  /// `AVAssetImageGenerator.images(for:)` async sequence.
  ///
  /// Elements arrive serially, so no locking is needed, but the write index is
  /// still derived from each element's `requestedTime` — never from a running
  /// counter — so the alignment guarantee holds regardless of delivery order.
  @available(iOS 16.0, macOS 13.0, *)
  private static func generateThumbnailDataOrdered(
    generator: AVAssetImageGenerator,
    times: [NSValue],
    config: ThumbnailConfig,
    onProgress: @escaping (Double) -> Void,
    onFrame: ThumbnailFrameCallback? = nil
  ) async -> [Data] {
    let (distinct, indicesByKey) = distinctTimesAndIndexMap(times)
    var resultData = [Data?](repeating: nil, count: times.count)
    var completed = 0
    let start = Date().timeIntervalSince1970

    let scaling = await limitFrameSize(of: generator, count: distinct.count, config: config)
    let groupSize = scaling?.framesPerRequest ?? minimumFramesPerRequest

    for first in stride(from: 0, to: distinct.count, by: groupSize) where !Task.isCancelled {
      let group = distinct[first..<min(first + groupSize, distinct.count)].map { $0.timeValue }
      for await frame in generator.images(for: group) {
        // A cancelled stream stops at the next frame instead of decoding the
        // rest; `cancelAllCGImageGeneration` usually ends the sequence first.
        if Task.isCancelled { break }
        let indices = indicesByKey[timeKey(frame.requestedTime)] ?? []

        var data: Data?
        do {
          let cgImage = try frame.image
          let rendered = autoreleasepool {
            makeThumbnailData(cgImage, config: config, scaling: scaling)
          }
          data = rendered
          let elapsed = Int((Date().timeIntervalSince1970 - start) * 1000)
          PluginLog.print(
            "[\(indices.first ?? -1)] ✅ frame in \(elapsed) ms (\(rendered.count) bytes)")
        } catch {
          PluginLog.print(
            "[\(indices.first ?? -1)] ❌ frame failed: \(error.localizedDescription)")
        }

        // Fan the single decoded frame out to every index that requested this
        // timestamp, so duplicate timestamps all stay aligned.
        for index in indices {
          resultData[index] = data
        }

        completed += 1
        let progress = Double(completed) / Double(distinct.count)
        onFrame?(indices, data, progress)
        onProgress(progress)
      }
    }

    return resultData.map { $0 ?? Data() }
  }

  /// Legacy path (pre-iOS 16 / macOS 13): `generateCGImagesAsynchronously(forTimes:)`
  /// guarantees neither ordered nor serial delivery — on modern OS builds the
  /// completion handler can fire concurrently and out of order (observed on
  /// iOS 26.5).
  ///
  /// Every shared value (`resultData`, `completed`, `resumed`) is therefore
  /// mutated under a single lock, the write indices are resolved from
  /// `requestedTime`, and the continuation is resumed exactly once even when
  /// frames fail or cancel.
  ///
  /// The generator is handed only the *distinct* requested times, so it invokes
  /// its callback exactly once per key — the completion count can always reach
  /// `distinctCount` and resume the continuation, rather than wedging when the
  /// same timestamp is requested more than once.
  ///
  /// Left at module-internal (not `private`) so the RunnerTests can exercise this
  /// legacy path directly on modern OS versions, which otherwise always take the
  /// ordered async path above.
  static func generateThumbnailDataConcurrent(
    generator: AVAssetImageGenerator,
    times: [NSValue],
    config: ThumbnailConfig,
    onProgress: @escaping (Double) -> Void,
    onFrame: ThumbnailFrameCallback? = nil
  ) async -> [Data] {
    let (distinct, indicesByKey) = distinctTimesAndIndexMap(times)
    let distinctCount = distinct.count

    // This API takes all times at once, so only the size of the frames can be
    // limited.
    let scaling = await limitFrameSize(of: generator, count: distinctCount, config: config)

    // A cancel that landed during that frame had no other request to stop.
    guard !Task.isCancelled else { return times.map { _ in Data() } }

    return await withCheckedContinuation { continuation in
      let lock = NSLock()
      var resultData = [Data?](repeating: nil, count: times.count)
      var completed = 0
      var resumed = false
      let start = Date().timeIntervalSince1970

      generator.generateCGImagesAsynchronously(forTimes: distinct) {
        requestedTime, cgImage, _, _, error in

        // Resize + compress happen off the lock; only shared-state mutation is
        // guarded so heavy decoding still runs concurrently.
        var data: Data?
        if let cgImage = cgImage {
          data = autoreleasepool { makeThumbnailData(cgImage, config: config, scaling: scaling) }
        }

        lock.lock()
        let indices = indicesByKey[timeKey(requestedTime)] ?? []
        // Fan the single decoded frame out to every index that requested this
        // timestamp, so duplicate timestamps all stay aligned.
        for index in indices {
          resultData[index] = data
        }
        completed += 1
        let progress = Double(completed) / Double(distinctCount)
        let shouldResume = completed == distinctCount && !resumed
        if shouldResume { resumed = true }
        let payload = shouldResume ? resultData.map { $0 ?? Data() } : nil
        // Delivered under the lock: completion handlers fire concurrently, so
        // outside it frame N+1 could be handed over before frame N (progress
        // running backwards) and the last frame's handler could resume the
        // continuation — and with it the stream's `done` — before a sibling
        // had delivered its frame. The callback only dispatches, so the lock
        // is held for microseconds.
        onFrame?(indices, data, progress)
        lock.unlock()

        if let data = data {
          let elapsed = Int((Date().timeIntervalSince1970 - start) * 1000)
          PluginLog.print("[\(indices.first ?? -1)] ✅ frame in \(elapsed) ms (\(data.count) bytes)")
        } else {
          let message = error?.localizedDescription ?? "Unknown error"
          PluginLog.print("[\(indices.first ?? -1)] ❌ frame failed: \(message)")
        }

        onProgress(progress)

        if let payload = payload {
          continuation.resume(returning: payload)
        }
      }
    }
  }

  /// Splits the requested `times` into the *distinct* times to hand the generator
  /// and a map from each time's stable key to every result index that requested
  /// it.
  ///
  /// The generator is called with distinct times only, so it invokes its callback
  /// exactly once per key; that single frame is then fanned out to every index in
  /// the key's bucket. This keeps `result[i]` aligned to `times[i]` even when the
  /// same timestamp is requested more than once, and guarantees the completion
  /// count can always reach the number of distinct times — so the continuation
  /// resumes instead of wedging.
  private static func distinctTimesAndIndexMap(
    _ times: [NSValue]
  ) -> (distinct: [NSValue], indicesByKey: [String: [Int]]) {
    var indicesByKey: [String: [Int]] = [:]
    var distinct: [NSValue] = []
    for (i, value) in times.enumerated() {
      let key = timeKey(value.timeValue)
      if indicesByKey[key] == nil {
        distinct.append(value)
      }
      indicesByKey[key, default: []].append(i)
    }
    return (distinct, indicesByKey)
  }

  /// Stable dictionary key for a requested `CMTime`.
  ///
  /// Every requested time is built with timescale `1_000_000` and the generators
  /// return the requested time unchanged, so an exact `(value, timescale)` key
  /// matches reliably without any floating-point comparison.
  private static func timeKey(_ time: CMTime) -> String {
    "\(time.value)/\(time.timescale)"
  }

  /// Resizes a decoded frame to the configured bounds and compresses it into the
  /// configured output format.
  private static func makeThumbnailData(
    _ cgImage: CGImage, config: ThumbnailConfig, scaling: FrameScaling?
  ) -> Data {
    let output =
      scaling?.outputSize(for: cgImage)
      ?? scaledSize(
        of: CGSize(width: cgImage.width, height: cgImage.height),
        targetWidth: config.outputWidth, targetHeight: config.outputHeight,
        boxFit: config.boxFit)
    let resized = resizeCGImage(cgImage, to: output)

    return compressCGImage(
      resized,
      format: config.outputFormat,
      jpegQuality: config.jpegQuality
    )
  }

  // MARK: - Keyframe timestamps

  private static func extractKeyframeTimestamps(
    asset: AVAsset,
    maxFrames: Int
  ) async -> [NSValue] {

    let duration: CMTime

    if #available(iOS 15.0, macOS 13.0, *) {
      do {
        duration = try await asset.load(.duration)
      } catch {
        PluginLog.print("❌ Failed to load duration: \(error)")
        return []
      }
    } else {
      duration = asset.duration
    }

    guard duration.seconds.isFinite, duration.seconds > 0 else {
      return []
    }

    let safeFrames = max(1, maxFrames)
    let step = duration.seconds / Double(safeFrames)

    return (0..<safeFrames).map { i in
      let time = CMTime(
        seconds: Double(i) * step,
        preferredTimescale: 1_000_000
      )
      return NSValue(time: time)
    }
  }

  // MARK: - Image processing

  /// The whole pixels a picture of `size` takes when it is scaled to fit into
  /// ("contain") or to fill ("cover") the target, keeping its aspect ratio.
  private static func scaledSize(
    of size: CGSize, targetWidth: Int, targetHeight: Int, boxFit: String
  ) -> CGSize {
    let widthRatio = CGFloat(targetWidth) / size.width
    let heightRatio = CGFloat(targetHeight) / size.height

    let scale: CGFloat = {
      switch boxFit.lowercased() {
      case "cover": return max(widthRatio, heightRatio)
      default: return min(widthRatio, heightRatio)
      }
    }()

    return CGSize(
      width: max(1, Int(size.width * scale)), height: max(1, Int(size.height * scale)))
  }

  private static func resizeCGImage(_ cgImage: CGImage, to size: CGSize) -> CGImage {
    let context = CGContext(
      data: nil,
      width: Int(size.width),
      height: Int(size.height),
      bitsPerComponent: 8,
      bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!

    context.interpolationQuality = .high
    context.draw(cgImage, in: CGRect(origin: .zero, size: size))

    return context.makeImage()!
  }

  // MARK: - Compression

  private static func compressCGImage(
    _ cgImage: CGImage,
    format: String,
    jpegQuality: Int
  ) -> Data {

    let quality = CGFloat(jpegQuality) / 100.0
    let isPng = format.lowercased() == "png"

    #if canImport(UIKit)
      let image = UIImage(cgImage: cgImage)

      if isPng {
        return image.pngData() ?? Data()
      } else {
        return image.jpegData(compressionQuality: quality) ?? Data()
      }

    #elseif canImport(AppKit)
      let bitmapRep = NSBitmapImageRep(cgImage: cgImage)

      if isPng {
        return bitmapRep.representation(using: .png, properties: [:]) ?? Data()
      } else {
        return bitmapRep.representation(
          using: .jpeg,
          properties: [.compressionFactor: quality]
        ) ?? Data()
      }
    #else
      return Data()
    #endif
  }
}
