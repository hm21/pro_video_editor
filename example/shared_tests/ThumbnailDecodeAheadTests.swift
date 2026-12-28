import AVFoundation
import CoreGraphics
import Darwin
import Foundation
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

final class ThumbnailFrameSizeTests: XCTestCase {
  func testAFrameIsDecodedAtTwiceTheThumbnailItFills() {
    let size = ThumbnailGenerator.frameSize(
      video: CGSize(width: 1080, height: 1920), config: thumbnailConfig())
    XCTAssertEqual(size.output, CGSize(width: 144, height: 256))
    XCTAssertEqual(size.decoded, CGSize(width: 288, height: 512))
  }

  func testAFrameIsDecodedAtTwiceTheThumbnailItFitsInto() {
    let size = ThumbnailGenerator.frameSize(
      video: CGSize(width: 1080, height: 1920), config: thumbnailConfig(boxFit: "contain"))
    XCTAssertEqual(size.output, CGSize(width: 108, height: 192))
    XCTAssertEqual(size.decoded, CGSize(width: 216, height: 384))
  }

  func testAThumbnailCloseToTheVideosSizeIsDecodedInFull() {
    let video = CGSize(width: 1080, height: 1920)
    let size = ThumbnailGenerator.frameSize(
      video: video, config: thumbnailConfig(width: 1080, height: 1920))
    XCTAssertEqual(size.output, video)
    XCTAssertEqual(size.decoded, video)
  }

  func testLargeFramesAreRequestedInSmallerGroups() {
    let strip = ThumbnailGenerator.framesPerRequest(decodedSize: CGSize(width: 288, height: 512))
    let full = ThumbnailGenerator.framesPerRequest(decodedSize: CGSize(width: 1080, height: 1920))
    let huge = ThumbnailGenerator.framesPerRequest(decodedSize: CGSize(width: 4320, height: 7680))
    XCTAssertGreaterThan(strip, 40)
    XCTAssertLessThan(full, 10)
    XCTAssertGreaterThan(huge, 0)
    XCTAssertEqual(ThumbnailGenerator.framesPerRequest(decodedSize: nil), full)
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
      [0.2, 0.4, 0.6, 0.8].map {
        (us: Int64((Double(second) + $0) * 1_000_000), color: second)
      }
    }
    entries.append(entries[5])
    entries.shuffle()
    // Thumbnails as large as the video make the groups small.
    let config = thumbnailConfig(
      path: url.path, width: 960, height: 540, timestampsUs: entries.map(\.us))
    XCTAssertLessThan(
      ThumbnailGenerator.framesPerRequest(decodedSize: CGSize(width: 960, height: 540)),
      entries.count)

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
}
