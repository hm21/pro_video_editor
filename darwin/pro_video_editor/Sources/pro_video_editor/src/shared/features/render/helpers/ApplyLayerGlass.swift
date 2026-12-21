import CoreImage
import Foundation
import Metal

/// Bends the part of [image] a glass layer covers.
///
/// [image] is the frame composed so far — the video and every image layer
/// before the glass — and [frame] the rect the layers are laid out in. [map] is
/// the layer placed the way an image layer would be drawn, with its opacity in
/// the alpha: its red channel is where the glass is, its green one how thick.
/// [scale] is how large the layer is next to its size at rest; the optics grow
/// and shrink with it.
///
/// `LayerGlassEffect.kt` and the editor's preview compute the same formula.
func applyLayerGlass(
  _ glass: LayerGlassConfig, to image: CIImage, map: CIImage, frame: CGRect, scale: Double
) -> CIImage {
  guard scale > 0, !frame.isInfinite, !map.extent.isInfinite else { return image }
  // Whole pixels, as the kernel writes them. Outside the map there is no glass.
  let area = map.extent.insetBy(dx: -1, dy: -1).integral.intersection(frame)
  guard !area.isNull, !area.isEmpty else { return image }

  do {
    let bent = try LayerGlassKernel.apply(
      withExtent: area,
      // Over black, as the frame ends up: drawn over the picture below, a half
      // transparent copy of it would brighten it.
      inputs: [
        image.cropped(to: frame).composited(over: CIImage(color: .black).cropped(to: frame)),
        map,
      ],
      arguments: LayerGlassKernel.arguments(
        for: glass.scaled(scale), frame: frame, map: map.extent))
    return bent.cropped(to: area).composited(over: image).cropped(to: image.extent)
  } catch {
    PluginLog.print("[\(Tags.render)] ❌ Glass layer failed: \(error)")
    return image
  }
}

/// Cuts the glass of [map] off with the alpha of [matte], stretched over it.
///
/// Only its cover goes. `applyLayerMatte` would take the thickness along, and
/// the glass would bend the picture at the cut as it does at its own edge.
func applyGlassMatte(_ matte: CIImage, to map: CIImage) -> CIImage {
  guard let stretched = stretchMatte(matte, over: map.extent) else { return map }
  let none = CIVector(x: 0, y: 0, z: 0, w: 0)
  // The alpha of the matte as red, with full green, blue and alpha.
  let cover = stretched.applyingFilter(
    "CIColorMatrix",
    parameters: [
      "inputRVector": CIVector(x: 0, y: 0, z: 0, w: 1),
      "inputGVector": none, "inputBVector": none, "inputAVector": none,
      "inputBiasVector": CIVector(x: 0, y: 1, z: 1, w: 1),
    ])
  return map.applyingFilter(
    "CIMultiplyCompositing", parameters: [kCIInputBackgroundImageKey: cover]
  ).cropped(to: map.extent)
}

extension LayerGlassConfig {
  /// The shader's `p[]`, in its order.
  fileprivate var parameters: [NSNumber] {
    [refraction, bevel, blur, dispersion].map { NSNumber(value: $0) }
  }
}

/// Runs the glass formula on the GPU, one thread per output pixel.
///
/// Compiled from source at runtime, like `ChromaKeyKernel`, so the build needs
/// no `.metal` file.
final class LayerGlassKernel: CIImageProcessorKernel {
  /// The `arguments` keys under which the glass and the rects of the two inputs
  /// travel.
  private static let parametersKey = "parameters"
  private static let frameKey = "frame"
  private static let mapKey = "map"
  private static let parameterCount = 4

  /// The arguments for [glass], bending a picture that fills [frame] through a
  /// map that fills [map].
  static func arguments(for glass: LayerGlassConfig, frame: CGRect, map: CGRect) -> [String: Any]
  {
    [
      parametersKey: glass.parameters,
      frameKey: CIVector(cgRect: frame),
      mapKey: CIVector(cgRect: map.integral),
    ]
  }

  /// The picture is read as far away as the glass bends and blurs it, the map
  /// as far as its slope is measured.
  ///
  /// Neither is read beyond itself, where the shader repeats the picture's
  /// edge and finds no glass: strong glass would ask for a texture many times
  /// the size of the frame.
  override class func roi(
    forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect
  ) -> CGRect {
    guard let parameters = arguments?[parametersKey] as? [NSNumber],
      parameters.count == parameterCount
    else { return outputRect }
    let p = parameters.map { $0.doubleValue }
    // A straight edge bends by the refraction. A step in the thickness, as of
    // glass that touches the edge of its map, bends by 2.5066 / 0.7 of it.
    let reach = input == 0 ? 3.6 * abs(p[0]) * (1 + p[3]) + p[2] : max(1, p[1] * 0.35)
    let margin = CGFloat(reach.rounded(.up) + 1)
    let region = outputRect.insetBy(dx: -margin, dy: -margin)
    guard let bounds = arguments?[input == 0 ? frameKey : mapKey] as? CIVector else {
      return region
    }
    let inside = region.intersection(bounds.cgRectValue)
    return inside.isNull ? outputRect : inside
  }

  // Half floats, as for the chroma key: filterable on every Apple GPU.
  override class func formatForInput(at input: Int32) -> CIFormat { .RGBAh }
  override class var outputFormat: CIFormat { .RGBAh }

  override class func process(
    with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?,
    output: CIImageProcessorOutput
  ) throws {
    guard let inputs, inputs.count == 2,
      let picture = inputs[0].metalTexture,
      let map = inputs[1].metalTexture,
      let destination = output.metalTexture,
      let commandBuffer = output.metalCommandBuffer
    else {
      throw LayerGlassKernelError("needs a Metal-backed CIContext")
    }
    guard let parameters = arguments?[parametersKey] as? [NSNumber],
      parameters.count == parameterCount
    else {
      throw LayerGlassKernelError("missing parameters")
    }
    let pipeline = try LayerGlassPipelines.shared.pipeline(for: commandBuffer.device)
    guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
      throw LayerGlassKernelError("no compute encoder")
    }

    let values = parameters.map { $0.floatValue }
    // Where output texel (0, 0) sits in each input texture. Core Image's y axis
    // points up, but a texture's first row is the top of its region, so the
    // rows line up at the regions' top edges.
    let offsets: [Float] = inputs.flatMap { input in
      [
        Float((output.region.minX - input.region.minX).rounded()),
        Float((input.region.maxY - output.region.maxY).rounded()),
      ]
    }

    encoder.setComputePipelineState(pipeline)
    encoder.setTexture(picture, index: 0)
    encoder.setTexture(map, index: 1)
    encoder.setTexture(destination, index: 2)
    values.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 0) }
    offsets.withUnsafeBytes { encoder.setBytes($0.baseAddress!, length: $0.count, index: 1) }

    // Whole threadgroups, with a bounds check in the shader: dispatching an
    // exact grid needs non-uniform threadgroups, which A9 and A10 lack.
    let groupWidth = pipeline.threadExecutionWidth
    let groupHeight = max(1, pipeline.maxTotalThreadsPerThreadgroup / groupWidth)
    encoder.dispatchThreadgroups(
      MTLSize(
        width: (destination.width + groupWidth - 1) / groupWidth,
        height: (destination.height + groupHeight - 1) / groupHeight,
        depth: 1),
      threadsPerThreadgroup: MTLSize(width: groupWidth, height: groupHeight, depth: 1))
    encoder.endEncoding()
  }
}

/// Why `LayerGlassKernel` could not run.
struct LayerGlassKernelError: Error, CustomStringConvertible {
  let description: String

  init(_ description: String) {
    self.description = "Glass kernel: \(description)"
  }
}

/// `LayerGlassKernel`'s compiled pipeline, one per GPU.
///
/// Compiling takes a while, so it happens once per device; the compositor
/// renders frames concurrently, hence the lock.
private final class LayerGlassPipelines: @unchecked Sendable {
  static let shared = LayerGlassPipelines()

  private let lock = NSLock()
  private var pipelines: [UInt64: MTLComputePipelineState] = [:]

  func pipeline(for device: MTLDevice) throws -> MTLComputePipelineState {
    lock.lock()
    defer { lock.unlock() }
    if let pipeline = pipelines[device.registryID] { return pipeline }

    let library = try device.makeLibrary(source: layerGlassKernelSource, options: nil)
    guard let function = library.makeFunction(name: "layerGlass") else {
      throw LayerGlassKernelError("layerGlass missing from the compiled library")
    }
    let pipeline = try device.makeComputePipelineState(function: function)
    pipelines[device.registryID] = pipeline
    return pipeline
  }
}

/// The glass formula as a Metal compute shader. `p` holds the refraction, the
/// bevel, the blur and the dispersion; `offsets` where output texel (0, 0) sits
/// in the picture and in the map.
///
/// Colors arrive and leave premultiplied. The map's thickness is read straight:
/// a fading layer thins out its cover, not its glass.
///
/// The slope is the difference across `reach` pixels on either side. A straight
/// edge blurred by the bevel has the slope 1 / (bevel * sqrt(2 * pi)), which the
/// bend is measured against.
private let layerGlassKernelSource = """
  #include <metal_stdlib>
  using namespace metal;

  constexpr sampler smooth(coord::pixel, address::clamp_to_edge, filter::linear);
  constexpr sampler inside(coord::pixel, address::clamp_to_zero, filter::linear);

  static float thicknessAt(texture2d<float, access::sample> map, float2 at) {
    float4 c = map.sample(inside, at);
    return c.a > 0.0 ? c.g / c.a : 0.0;
  }

  kernel void layerGlass(
      texture2d<float, access::sample> picture [[texture(0)]],
      texture2d<float, access::sample> map [[texture(1)]],
      texture2d<float, access::write> destination [[texture(2)]],
      constant float *p [[buffer(0)]],
      constant float2 *offsets [[buffer(1)]],
      uint2 gid [[thread_position_in_grid]]) {
    if (gid.x >= destination.get_width() || gid.y >= destination.get_height()) {
      return;
    }
    float2 at = float2(gid) + 0.5 + offsets[0];
    float2 onMap = float2(gid) + 0.5 + offsets[1];
    float cover = map.sample(inside, onMap).r;
    // Nothing rather than the picture: Core Image repeats the outermost pixels
    // of a processor's output beyond it, over the picture around the glass.
    if (cover <= 0.0) {
      destination.write(float4(0.0), gid);
      return;
    }

    float reach = max(1.0, p[1] * 0.35);
    float2 slope = float2(
        thicknessAt(map, onMap + float2(reach, 0.0)) - thicknessAt(map, onMap - float2(reach, 0.0)),
        thicknessAt(map, onMap + float2(0.0, reach)) - thicknessAt(map, onMap - float2(0.0, reach)))
        / (2.0 * reach);
    float2 bend = slope * p[1] * 2.5066 * p[0];

    float4 seen = float4(0.0);
    for (int i = 0; i < 9; i++) {
      float angle = float(i) * 0.7853982;
      float2 from = at + (i < 8 ? float2(cos(angle), sin(angle)) * p[2] : float2(0.0));
      float4 straight = picture.sample(smooth, from + bend);
      seen += (i < 8 ? 0.1 : 0.2) * float4(
          picture.sample(smooth, from + bend * (1.0 - p[3])).r,
          straight.g,
          picture.sample(smooth, from + bend * (1.0 + p[3])).b,
          straight.a);
    }
    destination.write(mix(picture.sample(smooth, at), seen, cover), gid);
  }
  """
