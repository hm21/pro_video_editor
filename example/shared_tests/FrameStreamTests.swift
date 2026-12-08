import AVFoundation
import CoreGraphics
import Foundation
import XCTest

#if os(iOS)
  import Flutter
#else
  import FlutterMacOS
#endif

@testable import pro_video_editor

// Compiled into *both* the iOS and the macOS RunnerTests target (referenced
// from each project as ../shared_tests/…): the frame stream is shared Darwin
// code.

// MARK: - Format argument

/// How `startFrameStream` reads its `format` argument.
final class FrameStreamFormatTests: XCTestCase {
  private func arguments(format: Any?) -> [String: Any] {
    var args: [String: Any] = [
      "id": "frames-1", "inputPath": "/tmp/clip.mp4", "outputWidth": 128, "outputHeight": 256,
    ]
    if let format { args["format"] = format }
    return args
  }

  func testAStreamWithoutAFormatIsLuma() {
    XCTAssertEqual(FrameStreamFormat(argument: nil), .luma)
    XCTAssertEqual(FrameStreamFormat(argument: NSNull()), .luma)
    XCTAssertEqual(FrameStreamConfig.fromArguments(arguments(format: nil))?.format, .luma)
  }

  func testTheNamedFormatIsRead() {
    XCTAssertEqual(FrameStreamConfig.fromArguments(arguments(format: "luma"))?.format, .luma)
    XCTAssertEqual(FrameStreamConfig.fromArguments(arguments(format: "rgb"))?.format, .rgb)
  }

  func testAnUnknownFormatIsRejected() {
    XCTAssertNil(FrameStreamFormat(argument: "bgra"))
    XCTAssertNil(FrameStreamFormat(argument: 3))
    XCTAssertNil(FrameStreamConfig.fromArguments(arguments(format: "bgra")))
  }

  func testTheErrorForAnUnknownFormatNamesIt() {
    let done = expectation(description: "result")
    ProVideoEditorPlugin().handle(
      FlutterMethodCall(methodName: "startFrameStream", arguments: arguments(format: "bgra"))
    ) { result in
      let error = result as? FlutterError
      XCTAssertEqual(error?.code, "INVALID_ARGUMENTS")
      XCTAssertEqual(error?.message, "Unknown frame format 'bgra'")
      done.fulfill()
    }
    wait(for: [done], timeout: 1)
  }
}

// MARK: - Orientation

/// Frames come out turned the way the track's preferred transform shows the
/// video. Each clip is 128 x 64 with a red top-left quadrant on black; the
/// marker must land in the quadrant the transform maps that corner to.
final class FrameStreamOrientationTests: XCTestCase {
  private let width = 128
  private let height = 64

  func testAnUnturnedClip() async throws {
    try await assertMarkerFollows(.identity)
  }

  func testAClipTurnedAQuarterClockwise() async throws {
    try await assertMarkerFollows(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 64, ty: 0))
  }

  func testAClipTurnedUpsideDown() async throws {
    try await assertMarkerFollows(CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 128, ty: 64))
  }

  func testAClipTurnedAQuarterCounterclockwise() async throws {
    try await assertMarkerFollows(CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 128))
  }

  func testAMirroredClip() async throws {
    try await assertMarkerFollows(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 128, ty: 0))
  }

  func testAMirroredClipTurnedAQuarterClockwise() async throws {
    try await assertMarkerFollows(CGAffineTransform(a: 0, b: -1, c: -1, d: 0, tx: 64, ty: 128))
  }

  func testAMirroredClipTurnedUpsideDown() async throws {
    try await assertMarkerFollows(CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: 64))
  }

  func testAMirroredClipTurnedAQuarterCounterclockwise() async throws {
    try await assertMarkerFollows(CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0))
  }

  /// Checks the RGB and the luma stream of a clip tagged with `transform`.
  private func assertMarkerFollows(
    _ transform: CGAffineTransform, file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    let url = try await writeClip(transform: transform)
    let source = CGRect(x: 0, y: 0, width: width, height: height)
    let shown = source.applying(transform)
    let marker = CGPoint(x: width / 4, y: height / 4).applying(transform)
    let expected = (
      right: marker.x - shown.minX > shown.width / 2,
      bottom: marker.y - shown.minY > shown.height / 2
    )

    for format in ["rgb", "luma"] {
      let frame = try await firstFrame(of: url, format: format)
      XCTAssertEqual(
        frame.width > frame.height, shown.width > shown.height,
        "\(format) frame is \(frame.width)x\(frame.height)", file: file, line: line)
      let channels = format == "rgb" ? 3 : 1
      // The marker's middle, and the middle of the quadrant across from it.
      let column = expected.right ? frame.width * 3 / 4 : frame.width / 4
      let row = expected.bottom ? frame.height * 3 / 4 : frame.height / 4
      func pixel(_ x: Int, _ y: Int) -> [UInt8] {
        let start = (y * frame.width + x) * channels
        return Array(frame.bytes[start..<start + channels])
      }
      let marked = pixel(column, row)
      let opposite = pixel(frame.width - 1 - column, frame.height - 1 - row)
      if format == "rgb" {
        XCTAssertGreaterThan(marked[0], 180, "rgb marker \(marked)", file: file, line: line)
        XCTAssertLessThan(marked[1], 60, "rgb marker \(marked)", file: file, line: line)
        XCTAssertLessThan(marked[2], 60, "rgb marker \(marked)", file: file, line: line)
        XCTAssertLessThan(opposite[0], 40, "rgb across \(opposite)", file: file, line: line)
      } else {
        // Red's luma is about 76 on black.
        XCTAssertGreaterThan(marked[0], 50, "luma marker \(marked)", file: file, line: line)
        XCTAssertLessThan(opposite[0], 25, "luma across \(opposite)", file: file, line: line)
      }
    }
  }

  private func firstFrame(
    of url: URL, format: String
  ) async throws -> (width: Int, height: Int, bytes: [UInt8]) {
    let config = try XCTUnwrap(
      FrameStreamConfig.fromArguments([
        "id": UUID().uuidString, "inputPath": url.path, "outputWidth": 64, "outputHeight": 64,
        "format": format,
      ]))
    return try await withCheckedThrowingContinuation { continuation in
      var first: (width: Int, height: Int, bytes: [UInt8])?
      _ = FrameStreamExtractor.streamFrames(
        config: config,
        onFrame: { _, width, height, bytes, _ in
          if first == nil { first = (width, height, [UInt8](bytes)) }
        },
        onComplete: {
          if let first {
            continuation.resume(returning: first)
          } else {
            continuation.resume(throwing: CancellationError())
          }
        },
        onError: { continuation.resume(throwing: $0) })
    }
  }

  /// A few frames of the marker picture, tagged with `transform`, in a file
  /// removed after the test.
  private func writeClip(transform: CGAffineTransform) async throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("frame-orientation-\(UUID().uuidString).mp4")
    addTeardownBlock { try? FileManager.default.removeItem(at: url) }

    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let video = AVAssetWriterInput(
      mediaType: .video,
      outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
      ])
    video.expectsMediaDataInRealTime = false
    video.transform = transform
    let pixels = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: video,
      sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
      ])
    writer.add(video)
    XCTAssertTrue(writer.startWriting(), String(describing: writer.error))
    writer.startSession(atSourceTime: .zero)

    let frames = 3
    var next = 0
    while next < frames {
      guard video.isReadyForMoreMediaData else {
        try await Task.sleep(nanoseconds: 1_000_000)
        continue
      }
      pixels.append(
        try markerPicture(), withPresentationTime: CMTime(value: Int64(next), timescale: 30))
      next += 1
    }
    video.markAsFinished()
    await writer.finishWriting()
    XCTAssertEqual(writer.status, .completed, String(describing: writer.error))
    return url
  }

  /// Black with a red top-left quadrant, as BGRA.
  private func markerPicture() throws -> CVPixelBuffer {
    var buffer: CVPixelBuffer?
    let status = CVPixelBufferCreate(
      kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, nil, &buffer)
    XCTAssertEqual(status, kCVReturnSuccess)
    let picture = try XCTUnwrap(buffer)
    CVPixelBufferLockBaseAddress(picture, [])
    defer { CVPixelBufferUnlockBaseAddress(picture, []) }
    let rowBytes = CVPixelBufferGetBytesPerRow(picture)
    let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(picture))
      .assumingMemoryBound(to: UInt8.self)
    for y in 0..<height {
      for x in 0..<width {
        let pixel = base + y * rowBytes + x * 4
        let red: UInt8 = x < width / 2 && y < height / 2 ? 255 : 0
        pixel[0] = 0
        pixel[1] = 0
        pixel[2] = red
        pixel[3] = 255
      }
    }
    return picture
  }
}
