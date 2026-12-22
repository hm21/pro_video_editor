import CoreImage
import XCTest

@testable import pro_video_editor

// Compiled into *both* the iOS and the macOS RunnerTests target (referenced
// from each project as ../shared_tests/…).

/// How a Dart `ClipTransition.custom` finds the app's implementation. The
/// drawing itself is covered by integration_test/custom_clip_transition_test.dart.
final class CustomClipTransitionTests: XCTestCase {
  private final class ShowsIncoming: CustomClipTransitionRenderer {
    func render(_ frame: CustomClipTransitionFrame) -> CIImage { frame.incoming }
  }

  private func arguments(id: String?) -> [String: Any] {
    var args: [String: Any] = [
      "type": "custom", "params": ["rings": 3], "durationUs": NSNumber(value: 500_000),
      "curve": "easeOut", "direction": "up",
    ]
    args["id"] = id
    return args
  }

  private func clip(id: String?) throws -> VideoClip {
    let config = try XCTUnwrap(ClipTransitionConfig.fromArguments(arguments(id: id)))
    return VideoClip(inputPath: "clip.mp4", transition: config)
  }

  func testReadsTheIdAndParamsAndOverlapsTheClips() throws {
    let config = try XCTUnwrap(try clip(id: "test.ripple").transition)

    XCTAssertEqual(config.custom?.id, "test.ripple")
    XCTAssertEqual(config.custom?.params["rings"] as? Int, 3)
    XCTAssertTrue(config.isOverlap)
    XCTAssertFalse(config.isDip)
  }

  func testTheFactoryGetsTheParams() throws {
    var received: [String: Any] = [:]
    CustomClipTransitions.register("test.params") { params in
      received = params
      return ShowsIncoming()
    }
    defer { CustomClipTransitions.unregister("test.params") }

    _ = try XCTUnwrap(try clip(id: "test.params").transition?.custom).makeRenderer()

    XCTAssertEqual(received["rings"] as? Int, 3)
  }

  func testValidatingNamesAnIdNothingIsRegisteredUnder() throws {
    CustomClipTransitions.register("test.known") { _ in ShowsIncoming() }
    defer { CustomClipTransitions.unregister("test.known") }
    let known = try clip(id: "test.known")
    let missing = try clip(id: "test.missing")

    XCTAssertNoThrow(
      try CustomClipTransitionConfig.validate([known, VideoClip(inputPath: "clip.mp4")]))
    XCTAssertThrowsError(try CustomClipTransitionConfig.validate([known, missing])) {
      XCTAssertTrue($0.localizedDescription.contains("test.missing"))
    }
    XCTAssertThrowsError(try CustomClipTransitionConfig.validate([try clip(id: nil)]))
  }
}
