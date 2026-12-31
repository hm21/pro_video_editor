import AVFoundation
import CoreGraphics
import XCTest

@testable import pro_video_editor

// Compiled into *both* the iOS and the macOS RunnerTests target (referenced
// from each project as ../shared_tests/…): the transition pre-render is shared
// Darwin code.

/// Blends of a clip whose file only marks its picture as turned.
///
/// Android's muxer, among others, writes a rotation matrix without the
/// translation that moves the turned picture back into the frame. Such a clip
/// has to blend exactly like one stored upright with the same picture.
final class TurnedClipTransitionTests: XCTestCase {
  private typealias Color = (r: UInt8, g: UInt8, b: UInt8)

  private struct Turn {
    let name: String
    let matrix: CGAffineTransform
  }

  private static let quarter = Turn(
    name: "90°", matrix: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 0, ty: 0))
  private static let half = Turn(
    name: "180°", matrix: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 0, ty: 0))
  private static let threeQuarters = Turn(
    name: "270°", matrix: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 0))

  /// The size every clip shows at.
  private let shown = CGSize(width: 192, height: 320)
  private let fps: Int32 = 30
  private let frames = 15

  func testDissolveBlendsAClipTurnedByAQuarter() async throws {
    try await assertBlendsLikeAnUprightClip(Self.quarter, type: "dissolve")
  }

  func testDissolveBlendsAClipTurnedByAHalf() async throws {
    try await assertBlendsLikeAnUprightClip(Self.half, type: "dissolve")
  }

  func testDissolveBlendsAClipTurnedByThreeQuarters() async throws {
    try await assertBlendsLikeAnUprightClip(Self.threeQuarters, type: "dissolve")
  }

  func testSlideMovesATurnedClip() async throws {
    for direction in ["left", "up"] {
      try await assertBlendsLikeAnUprightClip(Self.quarter, type: "slide", direction: direction)
    }
  }

  func testPushMovesATurnedClip() async throws {
    for direction in ["right", "down"] {
      try await assertBlendsLikeAnUprightClip(
        Self.threeQuarters, type: "push", direction: direction)
    }
  }

  func testWipeRevealsATurnedClipInItsDirection() async throws {
    for direction in ["left", "right", "up", "down"] {
      try await assertBlendsLikeAnUprightClip(Self.quarter, type: "wipe", direction: direction)
    }
    for direction in ["left", "down"] {
      try await assertBlendsLikeAnUprightClip(Self.half, type: "wipe", direction: direction)
    }
    for direction in ["right", "up"] {
      try await assertBlendsLikeAnUprightClip(
        Self.threeQuarters, type: "wipe", direction: direction)
    }
  }

  func testWipeRevealsAPortraitRecordingFromAnIPhoneInItsDirection() async throws {
    let portrait = Turn(
      name: "90° moved into the frame",
      matrix: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: shown.width, ty: 0))
    for direction in ["left", "down"] {
      try await assertBlendsLikeAnUprightClip(portrait, type: "wipe", direction: direction)
    }
  }

  /// The whole export of a video that loops: its last clip's transition leads
  /// back to its start.
  func testALoopingVideoBlendsATurnedClipIntoItsStart() async throws {
    let upright = try await writeClip(outgoing, matrix: .identity)
    let turned = try await writeClip(outgoing, matrix: Self.quarter.matrix)

    assertSame(try await exportLoop(of: turned), try await exportLoop(of: upright), "loop")
  }

  // MARK: - Pictures

  /// Four colored quadrants, so a picture that is missing, turned or moved
  /// shows.
  private func outgoing(_ point: CGPoint) -> Color {
    switch (point.x < shown.width / 2, point.y < shown.height / 2) {
    case (true, true): return (230, 30, 30)
    case (false, true): return (230, 200, 30)
    case (true, false): return (120, 30, 30)
    case (false, false): return (230, 120, 160)
    }
  }

  private func incoming(_ point: CGPoint) -> Color {
    switch (point.x < shown.width / 2, point.y < shown.height / 2) {
    case (true, true): return (30, 30, 230)
    case (false, true): return (30, 200, 230)
    case (true, false): return (30, 120, 30)
    case (false, false): return (150, 220, 150)
    }
  }

  // MARK: - Checks

  /// Checks that a clip turned by `turn` blends like an upright one with the
  /// same picture, both as the outgoing and as the incoming clip.
  private func assertBlendsLikeAnUprightClip(
    _ turn: Turn, type: String, direction: String = "left",
    file: StaticString = #filePath, line: UInt = #line
  ) async throws {
    let uprightA = try await writeClip(outgoing, matrix: .identity)
    let uprightB = try await writeClip(incoming, matrix: .identity)
    let turnedA = try await writeClip(outgoing, matrix: turn.matrix)
    let turnedB = try await writeClip(incoming, matrix: turn.matrix)
    let what = "\(type) \(direction), \(turn.name)"

    let expected = try await blend(uprightA, into: uprightB, type: type, direction: direction)
    assertSame(
      try await blend(turnedA, into: uprightB, type: type, direction: direction), expected,
      "\(what), outgoing", file: file, line: line)
    assertSame(
      try await blend(uprightA, into: turnedB, type: type, direction: direction), expected,
      "\(what), incoming", file: file, line: line)
  }

  /// The colors of a blend's frames early, halfway and late, at the middle of
  /// each cell of a grid over the frame.
  private func blend(
    _ outgoing: URL, into incoming: URL, type: String, direction: String = "left"
  ) async throws -> [[Color]] {
    let durationUs = Int64(frames) * 1_000_000 / Int64(fps)
    let rendered = try await ClipTransitionRenderer.render(
      outgoingPath: outgoing.path, outTailStartUs: 0, outTailEndUs: durationUs,
      incomingPath: incoming.path, inHeadStartUs: 0, inHeadEndUs: durationUs,
      outputDurationUs: durationUs, type: type, direction: direction, curve: "linear",
      includeAudio: false, outputFormat: "mp4")
    let url = try XCTUnwrap(rendered, "\(type) was not rendered").outputURL
    defer { try? FileManager.default.removeItem(at: url) }
    return try colors(of: url, atFrames: [3, 7, 11])
  }

  /// Exports `clip` alone with a slide of six frames back to its start, and
  /// returns the colors of a frame before the slide and of two within it.
  private func exportLoop(of clip: URL) async throws -> [[Color]] {
    let output = FileManager.default.temporaryDirectory
      .appendingPathComponent("turned-loop-\(UUID().uuidString).mp4")
    defer { try? FileManager.default.removeItem(at: output) }
    let config = try XCTUnwrap(
      RenderConfig.fromArguments([
        "videoClips": [
          [
            "inputPath": clip.path,
            "transition": [
              "type": "slide", "durationUs": 200_000, "curve": "linear", "direction": "left",
            ],
          ]
        ],
        "outputPath": output.path, "outputFormat": "mp4",
      ]))
    let settled = expectation(description: "export settles")
    var failure: Error?
    RenderVideo.render(
      config: config, onProgress: { _ in },
      onComplete: { _ in settled.fulfill() },
      onError: {
        failure = $0
        settled.fulfill()
      })
    await fulfillment(of: [settled], timeout: 120)
    if let failure { throw failure }

    // The slide takes its six frames from both ends of the clip. A cut would
    // keep all fifteen.
    let duration = try await AVURLAsset(url: output).load(.duration).seconds
    XCTAssertEqual(duration, 0.3, accuracy: 0.05, "the loop was not blended")
    return try colors(of: output, atFrames: [1, 5, 7])
  }

  private func colors(of video: URL, atFrames indexes: [Int]) throws -> [[Color]] {
    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: video))
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    return try indexes.map { frame in
      let image = try generator.copyCGImage(
        at: CMTime(value: CMTimeValue(frame), timescale: fps), actualTime: nil)
      XCTAssertEqual(CGSize(width: image.width, height: image.height), shown)
      return try colors(of: image)
    }
  }

  private func colors(of image: CGImage) throws -> [Color] {
    let width = image.width
    let height = image.height
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    try bytes.withUnsafeMutableBytes { buffer in
      let context = try XCTUnwrap(
        CGContext(
          data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
          bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    }
    let cell = 32
    return stride(from: cell / 2, to: height, by: cell).flatMap { y in
      stride(from: cell / 2, to: width, by: cell).map { x in
        let i = (y * width + x) * 4
        return (bytes[i], bytes[i + 1], bytes[i + 2])
      }
    }
  }

  private func assertSame(
    _ actual: [[Color]], _ expected: [[Color]], _ message: String,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    for (index, (frame, reference)) in zip(actual, expected).enumerated() {
      let worst = zip(frame, reference).map { a, b in
        max(
          abs(Int(a.r) - Int(b.r)), abs(Int(a.g) - Int(b.g)), abs(Int(a.b) - Int(b.b)))
      }.max() ?? .max
      // Each clip and each blend is encoded on its own.
      XCTAssertLessThan(
        worst, 25, "\(message): frame \(index) differs from the upright clip's", file: file,
        line: line)
    }
  }

  // MARK: - Clips

  /// A clip showing `picture`, stored turned the way `matrix` undoes, in a
  /// file removed after the test. The matrix goes in as it is, so a bare one
  /// lacks the translation the turned picture needs.
  private func writeClip(_ picture: (CGPoint) -> Color, matrix: CGAffineTransform) async throws
    -> URL
  {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("turned-clip-\(UUID().uuidString).mp4")
    addTeardownBlock { try? FileManager.default.removeItem(at: url) }

    let turned = shown.applying(matrix.inverted())
    let stored = CGSize(width: abs(turned.width), height: abs(turned.height))
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let video = AVAssetWriterInput(
      mediaType: .video,
      outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(stored.width),
        AVVideoHeightKey: Int(stored.height),
      ])
    video.expectsMediaDataInRealTime = false
    video.transform = matrix
    let pixels = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: video,
      sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: Int(stored.width),
        kCVPixelBufferHeightKey as String: Int(stored.height),
      ])
    writer.add(video)
    XCTAssertTrue(writer.startWriting(), String(describing: writer.error))
    writer.startSession(atSourceTime: .zero)

    let frame = try storedFrame(picture, size: stored, matrix: matrix)
    var next = 0
    while next < frames {
      guard video.isReadyForMoreMediaData else {
        try await Task.sleep(nanoseconds: 1_000_000)
        continue
      }
      pixels.append(frame, withPresentationTime: CMTime(value: CMTimeValue(next), timescale: fps))
      next += 1
    }
    video.markAsFinished()
    await writer.finishWriting()
    XCTAssertEqual(writer.status, .completed, String(describing: writer.error))

    let track = try XCTUnwrap(AVURLAsset(url: url).tracks(withMediaType: .video).first)
    XCTAssertEqual(track.preferredTransform, matrix, "the file does not carry the matrix")
    return url
  }

  /// The stored pixels, as BGRA, of a frame that `matrix` turns into
  /// `picture`.
  private func storedFrame(
    _ picture: (CGPoint) -> Color, size: CGSize, matrix: CGAffineTransform
  ) throws -> CVPixelBuffer {
    var buffer: CVPixelBuffer?
    let status = CVPixelBufferCreate(
      kCFAllocatorDefault, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA, nil,
      &buffer)
    XCTAssertEqual(status, kCVReturnSuccess)
    let frame = try XCTUnwrap(buffer)
    CVPixelBufferLockBaseAddress(frame, [])
    defer { CVPixelBufferUnlockBaseAddress(frame, []) }
    let rowBytes = CVPixelBufferGetBytesPerRow(frame)
    let base = try XCTUnwrap(CVPixelBufferGetBaseAddress(frame))
      .assumingMemoryBound(to: UInt8.self)
    let origin = CGRect(origin: .zero, size: size).applying(matrix).origin
    for y in 0..<Int(size.height) {
      for x in 0..<Int(size.width) {
        let point = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5).applying(matrix)
        let color = picture(CGPoint(x: point.x - origin.x, y: point.y - origin.y))
        let pixel = base + y * rowBytes + x * 4
        pixel[0] = color.b
        pixel[1] = color.g
        pixel[2] = color.r
        pixel[3] = 255
      }
    }
    return frame
  }
}
