import AVFoundation
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import XCTest

@testable import pro_video_editor

// Compiled into *both* the iOS and the macOS RunnerTests target (referenced
// from each project as ../shared_tests/…): the thumbnail generator is shared
// Darwin code.

private func thumbnailConfig(
  path: String = "/tmp/clip.mp4", boxFit: String = "cover", width: Int = 144, height: Int = 192,
  format: String = "png", timestampsUs: [Int64] = [0]
) -> ThumbnailConfig {
  ThumbnailConfig(
    id: "decode-ahead", inputPath: path, fileExtension: "mp4", boxFit: boxFit,
    outputFormat: format, jpegQuality: 100, outputWidth: width, outputHeight: height,
    timestampsUs: timestampsUs, maxOutputFrames: nil, lastFrameTolerance: false)
}

/// The memory iOS counts against the app, in bytes.
private func memoryFootprint() -> Int {
  var info = task_vm_info_data_t()
  var count = mach_msg_type_number_t(
    MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
  let result = withUnsafeMutablePointer(to: &info) {
    $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
      task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
    }
  }
  return result == KERN_SUCCESS ? Int(info.phys_footprint) : 0
}

// MARK: - Sizes

final class ThumbnailFrameScalingTests: XCTestCase {
  private let portrait = CGSize(width: 1080, height: 1920)

  private func scaling(
    of picture: CGSize, bytesPerPixel: Int = 4, config: ThumbnailConfig = thumbnailConfig()
  ) -> ThumbnailGenerator.FrameScaling {
    ThumbnailGenerator.FrameScaling(
      picture: picture, bytesPerPixel: bytesPerPixel, config: config)
  }

  func testAFrameIsDecodedAtTwiceTheThumbnailItFills() {
    let filling = scaling(of: portrait)
    XCTAssertEqual(filling.output, CGSize(width: 144, height: 256))
    XCTAssertEqual(filling.maximumSize, CGSize(width: 288, height: 512))
  }

  func testAFrameIsDecodedAtTwiceTheThumbnailItFitsInto() {
    let fitting = scaling(of: portrait, config: thumbnailConfig(boxFit: "contain"))
    XCTAssertEqual(fitting.output, CGSize(width: 108, height: 192))
    XCTAssertEqual(fitting.maximumSize, CGSize(width: 216, height: 384))
  }

  func testAThumbnailCloseToTheSizeOfThePictureIsDecodedInFull() {
    let full = scaling(of: portrait, config: thumbnailConfig(width: 1080, height: 1920))
    XCTAssertEqual(full.output, portrait)
    XCTAssertEqual(full.maximumSize, .zero)
  }

  /// The generator may round a scaled frame down, which must not cost the
  /// thumbnail a pixel.
  func testARoundedFrameStillGivesTheExactThumbnail() throws {
    let filling = scaling(of: portrait)
    XCTAssertEqual(
      filling.outputSize(for: try image(width: 287, height: 511)), CGSize(width: 144, height: 256))
    XCTAssertNil(filling.outputSize(for: try image(width: 512, height: 288)), "another shape")
  }

  private func image(width: Int, height: Int) throws -> CGImage {
    let context = CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    return try XCTUnwrap(context?.makeImage())
  }

  func testAGroupHoldsFewerFramesTheLargerTheyAre() {
    let large = thumbnailConfig(width: 4320, height: 7680)
    let strip = scaling(of: portrait).framesPerRequest
    let full = scaling(of: portrait, config: large).framesPerRequest
    let fullHdr = scaling(of: portrait, bytesPerPixel: 8, config: large).framesPerRequest
    XCTAssertEqual(strip, 113)
    XCTAssertEqual(full, 8)
    XCTAssertEqual(fullHdr, 4)
    XCTAssertEqual(
      scaling(of: CGSize(width: 4320, height: 7680), config: large).framesPerRequest, 4)
  }
}

// MARK: - Decoding ahead

final class ThumbnailDecodeAheadTests: XCTestCase {
  /// Streams `config` and calls `onFrame` for every frame, on the thread that
  /// compressed it.
  private func stream(
    _ config: ThumbnailConfig, onFrame: @escaping ([Int], Data) -> Void
  ) -> Error? {
    let ended = expectation(description: "stream ends")
    var failure: Error?
    let handle = ThumbnailGenerator.streamThumbnails(
      config: config,
      onFrame: { indices, data, _ in onFrame(indices, data) },
      onComplete: { ended.fulfill() },
      onError: { error in
        failure = error
        ended.fulfill()
      })
    wait(for: [ended], timeout: 120)
    withExtendedLifetime(handle) {}
    return failure
  }

  /// The decoder is far ahead of a reader this slow. At the size of the video,
  /// the 60 frames waiting for it would take some 480 MB.
  func testSmallThumbnailsAreNotDecodedAtTheSizeOfTheVideo() throws {
    try assertASlowReaderStaysSmall(width: 144, height: 192)
  }

  /// Thumbnails as large as the video cannot be decoded smaller, so only the
  /// size of a group keeps their number down.
  func testLargeThumbnailsDoNotPileUp() throws {
    try assertASlowReaderStaysSmall(width: 1080, height: 1920)
  }

  private func assertASlowReaderStaysSmall(
    width: Int, height: Int, file: StaticString = #filePath, line: UInt = #line
  ) throws {
    let url = try ThumbnailTimestampFixture.makeColorVideo(
      colors: Array(ThumbnailTimestampFixture.palette.prefix(2)),
      size: CGSize(width: 1080, height: 1920))
    defer { try? FileManager.default.removeItem(at: url) }
    let timestampsUs = (0..<60).map { Int64($0) * 33_000 }

    let before = memoryFootprint()
    var peak = before
    var delivered = 0
    let error = stream(
      thumbnailConfig(
        path: url.path, width: width, height: height, format: "jpeg", timestampsUs: timestampsUs)
    ) { _, _ in
      delivered += 1
      usleep(20_000)
      peak = max(peak, memoryFootprint())
    }

    XCTAssertNil(error, file: file, line: line)
    XCTAssertEqual(delivered, timestampsUs.count, file: file, line: line)
    XCTAssertGreaterThan(before, 0, file: file, line: line)
    XCTAssertLessThan(
      (peak - before) / (1024 * 1024), 200, "MB of decoded frames piled up", file: file,
      line: line)
  }

  /// A request larger than one group still yields each frame once, at its own
  /// index, however the timestamps are ordered.
  func testARequestOfSeveralGroupsStaysAligned() throws {
    let palette = ThumbnailTimestampFixture.palette
    let url = try ThumbnailTimestampFixture.makeColorVideo(
      colors: palette, size: CGSize(width: 960, height: 540))
    defer { try? FileManager.default.removeItem(at: url) }

    var entries = palette.indices.flatMap { second in
      stride(from: 0.1, to: 0.95, by: 0.1).map {
        (us: Int64((Double(second) + $0) * 1_000_000), color: second)
      }
    }
    entries.append(entries[5])
    entries.shuffle()
    // Thumbnails as large as the video make the groups small.
    let config = thumbnailConfig(
      path: url.path, width: 960, height: 540, timestampsUs: entries.map(\.us))
    let distinct = Set(entries.map(\.us)).count
    XCTAssertLessThan(
      ThumbnailGenerator.FrameScaling(
        picture: CGSize(width: 960, height: 540), bytesPerPixel: 4, config: config
      ).framesPerRequest * 2,
      distinct, "three groups")

    var seen: [Int] = []
    let error = stream(config) { indices, data in
      seen += indices
      guard let color = ThumbnailTimestampFixture.decodedColor(data) else {
        return XCTFail("frame \(indices) could not be decoded")
      }
      let band = ThumbnailTimestampFixture.nearestPaletteIndex(color, palette: palette)
      for index in indices {
        XCTAssertEqual(band, entries[index].color, "frame \(index) shows another moment")
      }
    }

    XCTAssertNil(error)
    XCTAssertEqual(seen.sorted(), Array(entries.indices))
  }

  /// A few thumbnails are decoded in full, more of them at twice their size.
  func testMoreThanAFewThumbnailsLimitTheGenerator() throws {
    let url = try ThumbnailTimestampFixture.makeColorVideo(
      colors: Array(ThumbnailTimestampFixture.palette.prefix(1)),
      size: CGSize(width: 1080, height: 1920))
    defer { try? FileManager.default.removeItem(at: url) }

    XCTAssertEqual(maximumSize(afterThumbnails: 4, of: url), .zero)
    XCTAssertEqual(maximumSize(afterThumbnails: 12, of: url), CGSize(width: 288, height: 512))
    XCTAssertEqual(
      maximumSize(afterThumbnails: 12, of: url, concurrently: true),
      CGSize(width: 288, height: 512))
  }

  private func maximumSize(
    afterThumbnails count: Int, of url: URL, concurrently: Bool = false
  ) -> CGSize {
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
    generator.appliesPreferredTrackTransform = true
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    let times = (0..<count).map {
      NSValue(time: CMTime(value: CMTimeValue($0) * 50_000, timescale: 1_000_000))
    }
    let config = thumbnailConfig(path: url.path)
    let done = expectation(description: "\(count) thumbnails")
    Task {
      let thumbnails =
        concurrently
        ? await ThumbnailGenerator.generateThumbnailDataConcurrent(
          generator: generator, times: times, config: config, onProgress: { _ in })
        : await ThumbnailGenerator.generateThumbnailData(
          generator: generator, times: times, config: config, onProgress: { _ in })
      XCTAssertEqual(thumbnails.map(pixelSize), Array(repeating: "144x256", count: count))
      done.fulfill()
    }
    wait(for: [done], timeout: 60)
    return generator.maximumSize
  }

  /// The callback API does not know about tasks, so a cancel that lands while the
  /// size is read has to be noticed before the request starts.
  func testTheCallbackPathDoesNotStartAfterACancel() throws {
    let url = try ThumbnailTimestampFixture.makeColorVideo(
      colors: Array(ThumbnailTimestampFixture.palette.prefix(1)))
    defer { try? FileManager.default.removeItem(at: url) }
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
    let times = (0..<12).map {
      NSValue(time: CMTime(value: CMTimeValue($0) * 50_000, timescale: 1_000_000))
    }

    let done = expectation(description: "the request ends")
    Task {
      withUnsafeCurrentTask { $0?.cancel() }
      let thumbnails = await ThumbnailGenerator.generateThumbnailDataConcurrent(
        generator: generator, times: times, config: thumbnailConfig(path: url.path),
        onProgress: { _ in }, onFrame: { _, _, _ in XCTFail("a frame after the cancel") })
      XCTAssertEqual(thumbnails, Array(repeating: Data(), count: times.count))
      done.fulfill()
    }
    wait(for: [done], timeout: 30)
  }

  /// The generator skips the disabled landscape track and turns the other one
  /// upright. Taking the size from the first track would stretch the pictures.
  func testThumbnailsKeepTheShapeOfThePictureShown() throws {
    let palette = ThumbnailTimestampFixture.palette
    let hidden = try ThumbnailTimestampFixture.makeColorVideo(
      colors: [palette[0]], size: CGSize(width: 1920, height: 1080))
    let shown = try ThumbnailTimestampFixture.makeColorVideo(
      colors: [palette[1]], size: CGSize(width: 1280, height: 720))
    let url = try joinTracks([
      (hidden, isEnabled: false, transform: .identity),
      (shown, isEnabled: true, transform: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 720, ty: 0)),
    ])
    defer { for file in [hidden, shown, url] { try? FileManager.default.removeItem(at: file) } }

    var sizes: [String] = []
    let error = stream(
      thumbnailConfig(path: url.path, timestampsUs: (0..<12).map { Int64($0) * 50_000 })
    ) { _, data in
      sizes.append(pixelSize(data))
      guard let color = ThumbnailTimestampFixture.decodedColor(data) else {
        return XCTFail("a thumbnail could not be decoded")
      }
      XCTAssertEqual(ThumbnailTimestampFixture.nearestPaletteIndex(color, palette: palette), 1)
    }

    XCTAssertNil(error)
    XCTAssertEqual(sizes, Array(repeating: "144x256", count: 12))
  }

  /// Copies the video of each file into its own track of a new one.
  private func joinTracks(
    _ sources: [(url: URL, isEnabled: Bool, transform: CGAffineTransform)]
  ) throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("pve_tracks_\(UUID().uuidString).mp4")
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    var copies: [(reader: AVAssetReader, output: AVAssetReaderTrackOutput, input: AVAssetWriterInput)] = []
    for source in sources {
      let asset = AVURLAsset(url: source.url)
      let track = try XCTUnwrap(asset.tracks(withMediaType: .video).first)
      let reader = try AVAssetReader(asset: asset)
      let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
      reader.add(output)
      let input = AVAssetWriterInput(
        mediaType: .video, outputSettings: nil,
        sourceFormatHint: (track.formatDescriptions.first as! CMFormatDescription))
      input.marksOutputTrackAsEnabled = source.isEnabled
      input.transform = source.transform
      writer.add(input)
      copies.append((reader, output, input))
    }
    XCTAssertTrue(writer.startWriting())
    writer.startSession(atSourceTime: .zero)

    let written = DispatchGroup()
    for (index, copy) in copies.enumerated() {
      XCTAssertTrue(copy.reader.startReading())
      written.enter()
      copy.input.requestMediaDataWhenReady(on: DispatchQueue(label: "track \(index)")) {
        while copy.input.isReadyForMoreMediaData {
          guard let sample = copy.output.copyNextSampleBuffer() else {
            copy.input.markAsFinished()
            return written.leave()
          }
          copy.input.append(sample)
        }
      }
    }
    written.wait()
    let finished = DispatchSemaphore(value: 0)
    writer.finishWriting { finished.signal() }
    finished.wait()
    XCTAssertEqual(writer.status, .completed)
    return url
  }
}

private func pixelSize(_ data: Data) -> String {
  guard let source = CGImageSourceCreateWithData(data as CFData, nil),
    let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
  else { return "unreadable" }
  return "\(image.width)x\(image.height)"
}
