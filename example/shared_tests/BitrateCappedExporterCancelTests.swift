import AVFoundation
import Foundation
import XCTest

@testable import pro_video_editor

// Compiled into *both* the iOS and the macOS RunnerTests target, like the
// other files in shared_tests.

/// Cancelling a bitrate-capped export never waits for a pump.
///
/// A pump holds the export's gate for a whole `copyNextSampleBuffer`, and a
/// custom compositor can keep that call waiting indefinitely. Cancellation
/// runs on whichever thread cancels — the platform thread for a `cancelTask`
/// from Dart — so a cancel that waited for the gate froze the host app.
///
/// A cancel that loses the session runs `finish` again once its limit is
/// over, so these tests count `finish` calls with semaphores, never with an
/// `XCTestExpectation` that a late call would over-fulfill after the test.
class BitrateCappedExporterCancelTests: XCTestCase {
  /// Longer than any of these tests waits, so a losing cancel never gives up
  /// while a test is still looking.
  private let longLimit: TimeInterval = 60

  /// A pump stuck in a read: holds [gate] until [release] is signalled.
  private func holdGate(
    _ gate: BitrateCappedExporter.SessionGate,
    until release: DispatchSemaphore
  ) {
    let holding = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
      gate.whileLive {
        holding.signal()
        release.wait()
      }
    }
    XCTAssertEqual(holding.wait(timeout: .now() + 5), .success, "the pump never took the gate")
  }

  /// Calls `cancelOffCallerThread` on its own thread and reports whether
  /// that call came back within [timeout], so a cancel that blocks fails the
  /// test instead of hanging it.
  private func cancelReturns(
    within timeout: TimeInterval,
    _ cancel: @escaping () -> Void
  ) -> Bool {
    let returned = DispatchSemaphore(value: 0)
    Thread.detachNewThread {
      cancel()
      returned.signal()
    }
    return returned.wait(timeout: .now() + timeout) == .success
  }

  func testCancelReturnsWhileAPumpHoldsTheGate() {
    let gate = BitrateCappedExporter.SessionGate()
    let release = DispatchSemaphore(value: 0)
    holdGate(gate, until: release)
    let tornDown = expectation(description: "torn down")
    let finished = expectation(description: "finished")

    let returned = cancelReturns(within: 1) {
      BitrateCappedExporter.cancelOffCallerThread(
        session: gate,
        limit: self.longLimit,
        teardown: { tornDown.fulfill() },
        finish: { _ in finished.fulfill() })
    }

    XCTAssertTrue(returned, "cancel waited for the pump to release the gate")
    release.signal()
    wait(for: [tornDown, finished], timeout: 5, enforceOrder: true)
  }

  func testTeardownWaitsForThePumpAndRunsBeforeFinish() {
    let gate = BitrateCappedExporter.SessionGate()
    let release = DispatchSemaphore(value: 0)
    holdGate(gate, until: release)
    let lock = NSLock()
    var events: [String] = []
    let finished = expectation(description: "finished")

    let returned = cancelReturns(within: 1) {
      BitrateCappedExporter.cancelOffCallerThread(
        session: gate,
        limit: self.longLimit,
        teardown: { lock.withLock { events.append("teardown") } },
        finish: { _ in
          lock.withLock { events.append("finish") }
          finished.fulfill()
        })
    }

    XCTAssertTrue(returned, "cancel waited for the pump to release the gate")
    // The pump is still reading: tearing the reader down now is the
    // `EXC_BAD_ACCESS` the gate exists to prevent.
    XCTAssertEqual(lock.withLock { events }, [], "teardown ran inside the pump's read")

    release.signal()
    wait(for: [finished], timeout: 5)
    XCTAssertEqual(lock.withLock { events }, ["teardown", "finish"])
  }

  func testOnlyTheFirstCancelTearsDown() {
    let gate = BitrateCappedExporter.SessionGate()
    let lock = NSLock()
    var teardowns = 0
    let finished = DispatchSemaphore(value: 0)

    for _ in 0..<2 {
      BitrateCappedExporter.cancelOffCallerThread(
        session: gate,
        limit: longLimit,
        teardown: { lock.withLock { teardowns += 1 } },
        finish: { _ in finished.signal() })
    }

    XCTAssertEqual(finished.wait(timeout: .now() + 5), .success)
    XCTAssertEqual(finished.wait(timeout: .now() + 0.5), .timedOut, "the losing cancel finished")
    XCTAssertEqual(lock.withLock { teardowns }, 1)
  }

  func testCancelDoesNotFinishWhileAnotherCancelIsTearingDown() {
    let gate = BitrateCappedExporter.SessionGate()
    let tearingDown = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let firstFinished = DispatchSemaphore(value: 0)
    let secondFinished = DispatchSemaphore(value: 0)
    let lock = NSLock()
    var secondTeardowns = 0

    BitrateCappedExporter.cancelOffCallerThread(
      session: gate,
      limit: longLimit,
      teardown: {
        tearingDown.signal()
        release.wait()
      },
      finish: { _ in firstFinished.signal() })
    XCTAssertEqual(tearingDown.wait(timeout: .now() + 5), .success)

    BitrateCappedExporter.cancelOffCallerThread(
      session: gate,
      limit: longLimit,
      teardown: { lock.withLock { secondTeardowns += 1 } },
      finish: { _ in secondFinished.signal() })
    let prematureFinish = secondFinished.wait(timeout: .now() + 1)
    release.signal()
    XCTAssertEqual(firstFinished.wait(timeout: .now() + 5), .success)
    XCTAssertEqual(prematureFinish, .timedOut, "completion ran before teardown ended")
    XCTAssertEqual(lock.withLock { secondTeardowns }, 0, "the second cancel tore down")
  }

  func testCancelLeavesCompletionToTheFinalizingWriter() {
    let gate = BitrateCappedExporter.SessionGate()
    // The normal completion path has claimed the writer for finishWriting.
    XCTAssertTrue(gate.end())
    let finished = DispatchSemaphore(value: 0)
    let lock = NSLock()
    var teardowns = 0

    BitrateCappedExporter.cancelOffCallerThread(
      session: gate,
      limit: longLimit,
      teardown: { lock.withLock { teardowns += 1 } },
      finish: { _ in finished.signal() })

    XCTAssertEqual(
      finished.wait(timeout: .now() + 1), .timedOut,
      "cancel finished the export while the writer was finalizing")
    XCTAssertEqual(lock.withLock { teardowns }, 0, "the finalizing writer was torn down")
  }

  /// A `finishWriting` stuck behind a wedged encoder never calls back. The
  /// cancel must still complete the export, or the task would hold the
  /// process-wide export gate forever.
  func testCancelGivesUpOnAFinalizingWriterThatNeverReports() {
    let gate = BitrateCappedExporter.SessionGate()
    XCTAssertTrue(gate.end())
    let finished = DispatchSemaphore(value: 0)
    let lock = NSLock()
    var teardowns = 0

    let start = Date()
    BitrateCappedExporter.cancelOffCallerThread(
      session: gate,
      limit: 0.3,
      teardown: { lock.withLock { teardowns += 1 } },
      finish: { _ in finished.signal() })

    XCTAssertEqual(finished.wait(timeout: .now() + 5), .success, "cancel never gave up")
    XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(start), 0.3, "gave up before the limit")
    XCTAssertEqual(lock.withLock { teardowns }, 0, "the finalizing writer was torn down")
  }

  /// A read that never returns keeps the reader from being torn down, but not
  /// the export from ending. What is left is torn down once the read returns.
  func testCancelGivesUpOnAReadThatDoesNotReturn() {
    let gate = BitrateCappedExporter.SessionGate()
    let release = DispatchSemaphore(value: 0)
    holdGate(gate, until: release)
    let lock = NSLock()
    var events: [String] = []
    let finished = DispatchSemaphore(value: 0)

    BitrateCappedExporter.cancelOffCallerThread(
      session: gate,
      limit: 0.3,
      teardown: { lock.withLock { events.append("teardown") } },
      finish: { timedOut in
        lock.withLock { events.append(timedOut ? "gave up" : "finish") }
        finished.signal()
      })

    XCTAssertEqual(finished.wait(timeout: .now() + 5), .success, "cancel never gave up")
    XCTAssertEqual(lock.withLock { events }, ["gave up"], "teardown ran inside the pump's read")

    release.signal()
    XCTAssertEqual(finished.wait(timeout: .now() + 5), .success, "the late teardown never ran")
    XCTAssertEqual(lock.withLock { events }, ["gave up", "teardown", "finish"])
  }

  /// A pump whose read returns after the cancel must stop there. If it only
  /// lost the session once the teardown got the gate, it could still append
  /// the frame and report progress for a job that has already ended.
  func testAPumpStopsAtTheFirstStepAfterACancel() {
    let gate = BitrateCappedExporter.SessionGate()
    let holding = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    let stepped = DispatchSemaphore(value: 0)
    let lock = NSLock()
    var steps = 0

    Thread.detachNewThread {
      gate.whileLive {
        holding.signal()
        release.wait()
        // The teardown cannot have got the gate yet, so only a session the
        // cancel ended at once turns this step away.
        gate.whileLive { lock.withLock { steps += 1 } }
      }
      gate.whileLive { lock.withLock { steps += 1 } }
      stepped.signal()
    }
    XCTAssertEqual(holding.wait(timeout: .now() + 5), .success, "the pump never took the gate")

    BitrateCappedExporter.cancelOffCallerThread(
      session: gate, limit: 0.1, teardown: {}, finish: { _ in })
    Thread.sleep(forTimeInterval: 0.3)
    release.signal()

    XCTAssertEqual(stepped.wait(timeout: .now() + 5), .success)
    XCTAssertEqual(lock.withLock { steps }, 0, "the pump went on after the cancel")
  }
}

/// A bitrate-capped export whose compositor holds a frame (#302) keeps its own
/// job waiting, never the next one.
///
/// Every test runs its exports the way the render does, inside an
/// ``ExportGate`` slot and under the ``ExportWatchdog``.
class BitrateCappedExporterHeldFrameTests: XCTestCase {
  private let teardownLimit: TimeInterval = 1
  private var directory: URL!
  private var source: URL!

  private var output: URL { directory.appendingPathComponent("output.mp4") }

  override func setUp() async throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("held_frame_\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    source = directory.appendingPathComponent("source.mp4")
    try await writeClip(to: source)
    HoldingCompositor.reset()
  }

  override func tearDown() async throws {
    HoldingCompositor.letGo()
    try? FileManager.default.removeItem(at: directory)
  }

  func testTheNextExportStartsAfterACancelledExportThatHoldsAFrame() async throws {
    let held = try await startExportThatHoldsAFrame()

    held.cancel()

    try await expectTheNextExportToFinish(after: held) { error in
      XCTAssertTrue(error is CancellationError, "ended with \(error)")
    }
  }

  func testTheNextExportStartsAfterTheWatchdogEndedAnExportThatHoldsAFrame() async throws {
    let held = try await startExportThatHoldsAFrame(stallTimeout: 1)

    try await expectTheNextExportToFinish(after: held) { error in
      XCTAssertEqual((error as NSError).domain, ExportWatchdog.errorDomain)
    }
  }

  func testACancelledExportLeavesNothingAtItsPath() async throws {
    try Data("an earlier export".utf8).write(to: output)
    let held = try await startExportThatHoldsAFrame()

    held.cancel()
    HoldingCompositor.letGo()
    _ = await held.result

    XCTAssertEqual(
      try FileManager.default.contentsOfDirectory(atPath: directory.path), ["source.mp4"])
  }

  /// The file only reaches its path once it is complete, so a path it can
  /// never reach has to fail before the encode and not after it.
  func testAMissingOutputFolderFailsBeforeTheFirstFrame() async throws {
    let missing = directory.appendingPathComponent("missing/output.mp4")

    do {
      try await export(with: PassingCompositor.self, to: missing)
      XCTFail("exported into a folder that does not exist")
    } catch {
      XCTAssertEqual((error as NSError).domain, NSCocoaErrorDomain, "ended with \(error)")
    }
    XCTAssertEqual(PassingCompositor.composedFrames, 0)
  }

  /// A folder that does not let go of its file: the export cannot replace that
  /// file, so it must not empty it either.
  func testAFileThatCannotBeReplacedKeepsItsContent() async throws {
    let folder = directory.appendingPathComponent("locked")
    let file = folder.appendingPathComponent("output.mp4")
    let earlier = Data("an earlier export".utf8)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try earlier.write(to: file)
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
    }

    do {
      try await export(with: PassingCompositor.self, to: file)
      XCTFail("replaced a file its folder does not let go of")
    } catch {
      XCTAssertEqual((error as NSError).domain, NSCocoaErrorDomain, "ended with \(error)")
    }
    XCTAssertEqual(try Data(contentsOf: file), earlier)
  }

  // MARK: - Helpers

  /// Starts an export and returns once it is stuck reading the held frame.
  private func startExportThatHoldsAFrame(
    stallTimeout: TimeInterval = 20
  ) async throws -> Task<Void, Error> {
    let held = Task {
      try await self.export(with: HoldingCompositor.self, stallTimeout: stallTimeout)
    }
    try await waitUntil("the compositor never held a frame") { HoldingCompositor.isHolding }
    // The compositor starts ahead of the export. A cancel before the export
    // reads would find no read in flight and tear it down at once.
    try await Task.sleep(nanoseconds: 500_000_000)
    return held
  }

  /// Exports to the path of [held] while its frame is still held, then lets
  /// the frame go and checks that [held] leaves that export's file and slot
  /// alone.
  private func expectTheNextExportToFinish(
    after held: Task<Void, Error>,
    heldEndsWith check: (Error) -> Void
  ) async throws {
    let start = Date()
    let ended = Task { () -> TimeInterval in
      _ = await held.result
      return Date().timeIntervalSince(start)
    }
    // Lets the test fail rather than hang when the slot is never released.
    let giveUp = Task {
      try await Task.sleep(nanoseconds: 20_000_000_000)
      HoldingCompositor.letGo()
    }
    defer { giveUp.cancel() }
    try await export(with: PassingCompositor.self)
    XCTAssertTrue(HoldingCompositor.isHolding, "the next export waited for the held frame")
    let heldFor = await ended.value
    XCTAssertGreaterThan(heldFor, teardownLimit * 0.95, "the export was not stuck in a read")

    switch await held.result {
    case .success: XCTFail("the export finished without its frame")
    case .failure(let error): check(error)
    }

    let exported = try Data(contentsOf: output)
    let duration = try await AVURLAsset(url: output).load(.duration).seconds
    XCTAssertEqual(duration, 1, accuracy: 0.1)

    // The reader keeps its compositor, so the compositor going away is the
    // late teardown being through.
    HoldingCompositor.letGo()
    try await waitUntil("the held export was never torn down") {
      HoldingCompositor.instance == nil
    }

    XCTAssertEqual(try Data(contentsOf: output), exported, "the late teardown touched the file")
    try await expectOneFreeSlot()
  }

  /// Fails when more or less than one export can run at a time.
  private func expectOneFreeSlot() async throws {
    let lock = NSLock()
    var entered = 0
    var releases: [CheckedContinuation<Void, Never>] = []
    let jobs = (0..<2).map { _ in
      Task {
        try await withExportSlot {
          await withCheckedContinuation { (release: CheckedContinuation<Void, Never>) in
            lock.withLock {
              entered += 1
              releases.append(release)
            }
          }
        }
      }
    }
    try await waitUntil("the slot was never released") { lock.withLock { entered } > 0 }
    try await Task.sleep(nanoseconds: 300_000_000)
    XCTAssertEqual(lock.withLock { entered }, 1, "the slot was released twice")

    for expected in 1...2 {
      try await waitUntil("a job never got the slot") { lock.withLock { entered } >= expected }
      lock.withLock { releases.removeFirst() }.resume()
    }
    for job in jobs { try await job.value }
  }

  private func export(
    with compositor: AVVideoCompositing.Type,
    to url: URL? = nil,
    stallTimeout: TimeInterval = 20
  ) async throws {
    let asset = AVURLAsset(url: source)
    let track = try await asset.loadTracks(withMediaType: .video)[0]
    let instruction = AVMutableVideoCompositionInstruction()
    instruction.timeRange = CMTimeRange(start: .zero, duration: try await asset.load(.duration))
    instruction.layerInstructions = [AVMutableVideoCompositionLayerInstruction(assetTrack: track)]
    let composition = AVMutableVideoComposition()
    composition.frameDuration = CMTime(value: 1, timescale: 30)
    composition.renderSize = CGSize(width: 320, height: 240)
    composition.customVideoCompositorClass = compositor
    composition.instructions = [instruction]

    try await withExportSlot {
      try await ExportWatchdog.run(
        diagnostics: RenderExportDiagnostics(mode: "bitrate-capped", bitrate: 500_000),
        exportTimeout: 0,
        stallTimeout: stallTimeout,
        onProgress: { _ in },
        cancel: {},
        body: { progress in
          try await BitrateCappedExporter.export(
            asset: asset,
            videoComposition: composition,
            audioMix: nil,
            outputURL: url ?? self.output,
            fileType: .mp4,
            videoBitrate: 500_000,
            timeRange: nil,
            optimizeForNetworkUse: true,
            teardownLimit: self.teardownLimit,
            onProgress: progress)
        })
    }
  }

  private func waitUntil(
    _ failure: String, _ condition: () -> Bool
  ) async throws {
    let deadline = Date().addingTimeInterval(10)
    while !condition() {
      guard Date() < deadline else {
        XCTFail(failure)
        throw CancellationError()
      }
      try await Task.sleep(nanoseconds: 20_000_000)
    }
  }

  /// Writes one second of grey frames.
  private func writeClip(to url: URL) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(
      mediaType: .video,
      outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: 320,
        AVVideoHeightKey: 240,
      ])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: input,
      sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: 320,
        kCVPixelBufferHeightKey as String: 240,
      ])
    writer.add(input)
    XCTAssertTrue(writer.startWriting())
    writer.startSession(atSourceTime: .zero)
    for frame in 0..<30 {
      var buffer: CVPixelBuffer?
      CVPixelBufferPoolCreatePixelBuffer(nil, try XCTUnwrap(adaptor.pixelBufferPool), &buffer)
      let pixels = try XCTUnwrap(buffer)
      CVPixelBufferLockBaseAddress(pixels, [])
      memset(
        CVPixelBufferGetBaseAddress(pixels), Int32(frame * 8),
        CVPixelBufferGetDataSize(pixels))
      CVPixelBufferUnlockBaseAddress(pixels, [])
      while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
      XCTAssertTrue(
        adaptor.append(
          pixels, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 30)))
    }
    input.markAsFinished()
    await writer.finishWriting()
    XCTAssertEqual(writer.status, .completed)
  }
}

/// Hands every source frame through unchanged.
private class PassingCompositor: NSObject, AVVideoCompositing {
  private static let countLock = NSLock()
  private static var count = 0

  static var composedFrames: Int { countLock.withLock { count } }
  static func resetCount() { countLock.withLock { count = 0 } }

  private let queue = DispatchQueue(label: "PassingCompositor")

  let sourcePixelBufferAttributes: [String: Any]? = [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
  ]
  let requiredPixelBufferAttributesForRenderContext: [String: Any] = [
    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
  ]

  func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

  func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
    queue.async {
      self.willCompose()
      Self.countLock.withLock { Self.count += 1 }
      guard let track = request.sourceTrackIDs.first?.int32Value,
        let frame = request.sourceFrame(byTrackID: track)
      else {
        request.finish(with: NSError(domain: "PassingCompositor", code: 1))
        return
      }
      request.finish(withComposedVideoFrame: frame)
    }
  }

  func willCompose() {}
}

/// Holds its first frame until ``letGo()``.
///
/// The first and not a later one: the frames before it would let the export
/// wait for its encoder instead of for the frame.
private final class HoldingCompositor: PassingCompositor {
  private static let condition = NSCondition()
  private static var released = false
  private static var holding = false
  private static weak var current: HoldingCompositor?

  /// The compositor holding, or having held, a frame, while it exists.
  static var instance: HoldingCompositor? { condition.withLock { current } }
  static var isHolding: Bool { condition.withLock { holding } }

  static func reset() {
    resetCount()
    condition.withLock {
      released = false
      holding = false
      current = nil
    }
  }

  static func letGo() {
    condition.withLock {
      released = true
      condition.broadcast()
    }
  }

  override func willCompose() {
    Self.condition.withLock {
      guard !Self.released else { return }
      Self.current = self
      Self.holding = true
      while !Self.released { Self.condition.wait() }
      Self.holding = false
    }
  }
}
