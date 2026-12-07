import CoreImage
import Foundation

/// Draws a shape mask the way a render draws an effect's `shapeMask`, so a
/// preview outside this plugin, such as a video player's, masks an effect as
/// the exported file will.
///
/// Keeps the last mask it drew, so a mask that holds still between keyframes
/// is drawn once. Safe to use from several threads.
public final class ShapeMaskMatte: @unchecked Sendable {
  private let renderer: ShapeMaskRenderer

  /// The mask in `arguments`, a map written by the Dart
  /// `LayerShapeMask.toMap`, or nil when it holds none.
  public init?(arguments: Any?) {
    guard let config = ShapeMaskConfig.from(arguments) else { return nil }
    renderer = ShapeMaskRenderer(config: config)
  }

  /// The mask `keyframeTimeUs` into its keyframes, as an alpha matte of
  /// `size` pixels with its extent at the origin.
  public func matte(atKeyframeUs keyframeTimeUs: Int64, size: CGSize) -> CIImage {
    renderer.matte(atKeyframeUs: keyframeTimeUs, size: size)
  }

  /// `effected` where `matte`'s alpha lets it through and `image` elsewhere,
  /// within `image`'s extent: the blend a render lays a masked effect's
  /// picture over the frame with.
  public static func blend(_ effected: CIImage, over image: CIImage, matte: CIImage) -> CIImage {
    effected.applyingFilter(
      "CIBlendWithAlphaMask",
      parameters: [kCIInputBackgroundImageKey: image, kCIInputMaskImageKey: matte]
    ).cropped(to: image.extent)
  }
}
