import CoreImage
import Foundation
import XCTest

@testable import pro_video_editor

// Compiled into *both* the iOS and the macOS RunnerTests target (referenced
// from each project as ../shared_tests/…), like LayerBlendTests.swift: the
// compositor is shared Darwin code.

/// Glass bends the picture beneath a layer where its map changes its thickness.
/// `layer_glass_test.dart` checks whole renders against the formula; these pin
/// the kernel's directions and its edges on pixels that are easy to follow.
final class LayerGlassTests: XCTestCase {
  private let frame = CGRect(x: 0, y: 0, width: 64, height: 32)

  func testAStraightEdgeShowsThePictureFromBeyondIt() {
    // Glass on the right half, so its slope rises to the right at x = 32.
    let bent = applyLayerGlass(
      LayerGlassConfig(refraction: -10, bevel: 4, blur: 0, dispersion: 0),
      to: ramp(), map: edgeMap(bevel: 4), frame: frame, scale: 1)

    let pixels = render(bent)
    // The ramp is as bright as its x: 10 pixels left of the edge.
    XCTAssertEqual(value(pixels, x: 32), 22.5, accuracy: 0.6)
    // Left of the glass, and where it is flat, the picture stays.
    XCTAssertEqual(value(pixels, x: 20), 20.5, accuracy: 0.1)
    XCTAssertEqual(value(pixels, x: 58), 58.5, accuracy: 0.1)
  }

  func testAPositiveRefractionShowsWhatLiesFurtherInside() {
    let bent = applyLayerGlass(
      LayerGlassConfig(refraction: 10, bevel: 4, blur: 0, dispersion: 0),
      to: ramp(), map: edgeMap(bevel: 4), frame: frame, scale: 1)

    XCTAssertEqual(value(render(bent), x: 32), 42.5, accuracy: 0.6)
  }

  func testDispersionPartsTheColors() {
    let bent = applyLayerGlass(
      LayerGlassConfig(refraction: -10, bevel: 4, blur: 0, dispersion: 0.5),
      to: ramp(), map: edgeMap(bevel: 4), frame: frame, scale: 1)

    let pixels = render(bent)
    XCTAssertEqual(value(pixels, x: 32, channel: 0), 27.5, accuracy: 0.6)
    XCTAssertEqual(value(pixels, x: 32, channel: 1), 22.5, accuracy: 0.6)
    XCTAssertEqual(value(pixels, x: 32, channel: 2), 17.5, accuracy: 0.6)
  }

  func testAFadedLayerThinsOutItsCoverAndNotItsGlass() {
    let map = placedOverlay(edgeMap(bevel: 4), opacity: 0.5, transform: .identity)
    let bent = applyLayerGlass(
      LayerGlassConfig(refraction: -10, bevel: 4, blur: 0, dispersion: 0),
      to: ramp(), map: map, frame: frame, scale: 1)

    // Halfway between the picture (32.5) and the fully covered one (22.5).
    XCTAssertEqual(value(render(bent), x: 32), 27.5, accuracy: 0.6)
  }

  func testTheOpticsGrowWithTheLayer() {
    let bent = applyLayerGlass(
      LayerGlassConfig(refraction: -5, bevel: 2, blur: 0, dispersion: 0),
      to: ramp(), map: edgeMap(bevel: 4), frame: frame, scale: 2)

    XCTAssertEqual(value(render(bent), x: 32), 22.5, accuracy: 0.6)
  }

  func testGlassAtTheFramesEdgeRepeatsTheEdge() {
    let bent = applyLayerGlass(
      LayerGlassConfig(refraction: -60, bevel: 4, blur: 0, dispersion: 0),
      to: ramp(), map: edgeMap(bevel: 4), frame: frame, scale: 1)

    // 60 pixels left of x = 32 lies outside the frame.
    let pixels = render(bent)
    XCTAssertEqual(value(pixels, x: 32), 0.5, accuracy: 0.6)
    XCTAssertEqual(pixels[(16 * 64 + 32) * 4 + 3], 1, accuracy: 0.001)
  }

  func testThePictureAroundTheGlassStaysAsItIs() {
    let map = edgeMap(bevel: 4).cropped(to: CGRect(x: 24, y: 10, width: 16, height: 12))
    let bent = applyLayerGlass(
      LayerGlassConfig(refraction: -10, bevel: 4, blur: 0, dispersion: 0),
      to: ramp(), map: map, frame: frame, scale: 1)

    let pixels = render(bent)
    XCTAssertEqual(value(pixels, x: 34), 24.5, accuracy: 2)
    for x in Array(0..<23) + Array(41..<64) {
      XCTAssertEqual(value(pixels, x: x), Double(x) + 0.5, accuracy: 0.01)
    }
  }

  func testGlassThatTouchesTheEdgeOfItsMapBendsByTheWholeStep() {
    // Full glass that ends at x = 48 without a rounded edge.
    let map = CIImage(color: CIColor(red: 1, green: 1, blue: 0))
      .cropped(to: CGRect(x: 16, y: 0, width: 32, height: 32))
    let bent = applyLayerGlass(
      LayerGlassConfig(refraction: -3, bevel: 4, blur: 0, dispersion: 0),
      to: ramp(), map: map, frame: frame, scale: 1)

    // The thickness falls by 1 across 2.8 pixels: 1 / 2.8 * 4 * 2.5066 * 3.
    XCTAssertEqual(value(render(bent), x: 47), 47.5 + 10.74, accuracy: 0.3)
  }

  func testAMaskCutsTheGlassWithoutGivingItAnEdge() {
    let flat = CIImage(color: CIColor(red: 1, green: 1, blue: 0)).cropped(to: frame)
    let matte = CIImage(color: CIColor(red: 1, green: 1, blue: 1))
      .cropped(to: CGRect(x: 0, y: 0, width: 32, height: 32))
      .composited(over: CIImage(color: .clear).cropped(to: frame))
    let glass = LayerGlassConfig(refraction: -10, bevel: 4, blur: 0, dispersion: 0)

    let cut = render(
      applyLayerGlass(
        glass, to: ramp(), map: applyGlassMatte(matte, to: flat), frame: frame, scale: 1))
    let bent = render(
      applyLayerGlass(
        glass, to: ramp(), map: applyGlassMatte(matte, to: edgeMap(bevel: 4)), frame: frame,
        scale: 1))

    // Flat glass shows the picture as it is, up to where it is cut.
    for x in 2..<62 {
      XCTAssertEqual(value(cut, x: x), Double(x) + 0.5, accuracy: 0.1, "x = \(x)")
    }
    // The glass right of x = 32 is cut away whole.
    XCTAssertEqual(value(bent, x: 34), 34.5, accuracy: 0.1)
  }

  func testGlassOverAHalfTransparentPictureDoesNotBrightenIt() {
    let faded = placedOverlay(ramp(), opacity: 0.5, transform: .identity)
    let bent = applyLayerGlass(
      LayerGlassConfig(refraction: 0, bevel: 4, blur: 0, dispersion: 0),
      to: faded, map: CIImage(color: CIColor(red: 1, green: 1, blue: 0)).cropped(to: frame),
      frame: frame, scale: 1)

    XCTAssertEqual(value(render(bent), x: 40), 20.25, accuracy: 0.1)
  }

  func testThePictureIsNeverReadBeyondTheFrameNorTheMapBeyondItself() {
    let map = CGRect(x: 10, y: 10, width: 20, height: 10)
    let arguments = LayerGlassKernel.arguments(
      for: LayerGlassConfig(refraction: 1e6, bevel: 1e5, blur: 1e5, dispersion: 1),
      frame: frame, map: map)
    let output = CGRect(x: 12, y: 12, width: 4, height: 4)

    XCTAssertEqual(
      LayerGlassKernel.roi(forInput: 0, arguments: arguments, outputRect: output), frame)
    XCTAssertEqual(
      LayerGlassKernel.roi(forInput: 1, arguments: arguments, outputRect: output), map)
  }

  func testALayerScaledToNothingLeavesThePictureAsItIs() {
    let image = ramp()

    let bent = applyLayerGlass(
      LayerGlassConfig(refraction: -10, bevel: 4, blur: 0, dispersion: 0),
      to: image, map: edgeMap(bevel: 4), frame: frame, scale: 0)

    XCTAssertTrue(bent === image)
  }

  func testAnUnreadableGlassStillIsGlass() {
    XCTAssertNil(LayerGlassConfig.fromArguments(nil))
    XCTAssertEqual(
      LayerGlassConfig.fromArguments(["bevel": -3, "blur": -1, "dispersion": 4]),
      LayerGlassConfig(refraction: 0, bevel: 1, blur: 0, dispersion: 1))
  }

  func testGlassIsNeverDrawnAsPartOfAStaticRun() throws {
    let arguments: [String: Any] = [
      "imageData": try XCTUnwrap(
        Data(
          base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
        ))
    ]
    let plain = try XCTUnwrap(ImageLayerConfig.fromArguments(arguments))
    let glass = try XCTUnwrap(
      ImageLayerConfig.fromArguments(
        arguments.merging(["glass": ["refraction": -4, "bevel": 2]]) { $1 }))

    XCTAssertTrue(isStaticImageLayer(plain))
    XCTAssertFalse(isStaticImageLayer(glass))
  }

  // MARK: - Pictures

  /// A gray ramp as bright, in 1/64, as the middle of each pixel's x.
  private func ramp() -> CIImage {
    bitmap { x, _ in
      let value = (Float(x) + 0.5) / 64
      return [value, value, value, 1]
    }
  }

  /// Glass from x = 32 on, its edge rounded by a blur of `bevel`.
  private func edgeMap(bevel: Double) -> CIImage {
    bitmap { x, _ in
      let distance = Double(x) + 0.5 - 32
      let height = 0.5 * (1 + erf(distance / (bevel * 2.0.squareRoot())))
      return [distance > 0 ? 1 : 0, Float(height), 0, 1]
    }
  }

  private func bitmap(_ color: (Int, Int) -> [Float]) -> CIImage {
    var values: [Float] = []
    for y in 0..<32 { for x in 0..<64 { values += color(x, y) } }
    return CIImage(
      bitmapData: values.withUnsafeBufferPointer { Data(buffer: $0) },
      bytesPerRow: 64 * 16, size: frame.size, format: .RGBAf, colorSpace: nil)
  }

  private func render(_ image: CIImage) -> [Float] {
    let context = CIContext(options: [.workingColorSpace: NSNull()])
    var pixels = [Float](repeating: 0, count: 64 * 32 * 4)
    context.render(
      image, toBitmap: &pixels, rowBytes: 64 * 16, bounds: frame, format: .RGBAf,
      colorSpace: nil)
    return pixels
  }

  /// The brightness at `x` in the middle row, in pixels of the ramp.
  private func value(_ pixels: [Float], x: Int, channel: Int = 0) -> Double {
    Double(pixels[(16 * 64 + x) * 4 + channel] * 64)
  }
}
