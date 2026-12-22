import CoreImage
import Foundation

/// The clip transitions an app implements itself, by id.
///
/// A Dart `ClipTransition.custom` names one of these ids; every render that
/// plays it asks the registered factory for a renderer and draws each frame of
/// the transition with it. Register before the first render, for example in the
/// app delegate:
///
/// ```swift
/// CustomClipTransitions.register("my.ripple") { params in Ripple(params) }
/// ```
///
/// A render that names an id nothing is registered under fails.
public enum CustomClipTransitions {
  /// Creates the renderer of one transition from the Dart
  /// `ClipTransition.params`.
  public typealias Factory = (_ params: [String: Any]) -> CustomClipTransitionRenderer

  private static let lock = NSLock()
  private static var factories: [String: Factory] = [:]

  /// Registers `factory` under `id`, replacing whatever was registered there.
  public static func register(_ id: String, factory: @escaping Factory) {
    precondition(!id.isEmpty, "A custom clip transition id must not be empty")
    lock.lock()
    defer { lock.unlock() }
    factories[id] = factory
  }

  /// Removes what is registered under `id`; transitions that already started
  /// keep it.
  public static func unregister(_ id: String) {
    lock.lock()
    defer { lock.unlock() }
    factories[id] = nil
  }

  /// Whether something is registered under `id`.
  public static func isRegistered(_ id: String) -> Bool {
    factory(for: id) != nil
  }

  static func factory(for id: String) -> Factory? {
    lock.lock()
    defer { lock.unlock() }
    return factories[id]
  }
}

/// Draws one custom clip transition, frame by frame, with Core Image.
///
/// The compositor calls ``render(_:)`` on its own threads and may render
/// several frames at once, so keep the renderer free of mutable state: every
/// frame brings everything it needs.
public protocol CustomClipTransitionRenderer: AnyObject {
  /// Returns the picture of the transition at `frame`. The result is cropped
  /// to the frame's extent, and black shows where it leaves the frame open.
  func render(_ frame: CustomClipTransitionFrame) -> CIImage
}

/// One frame of a transition a ``CustomClipTransitionRenderer`` draws.
public struct CustomClipTransitionFrame {
  /// The outgoing clip's frame, upright, with its extent's origin at zero.
  public let outgoing: CIImage

  /// The incoming clip's frame, with the same extent as ``outgoing``.
  public let incoming: CIImage

  /// The size of both frames in pixels.
  public let size: CGSize

  /// The transition's progress after its Dart `ClipTransition.curve`, 0 on its
  /// first frame, which should show only ``outgoing``, and 1 on its last,
  /// which should show only ``incoming``. An elastic curve overshoots that
  /// range.
  public let progress: Double

  /// The progress before the curve, always from 0 to 1.
  public let linearProgress: Double

  /// Time since the transition's start, in microseconds.
  public let timeUs: Int64

  /// How long the transition lasts, in microseconds.
  public let durationUs: Int64

  /// The Dart `ClipTransition.direction`.
  public let direction: CustomClipTransitionDirection
}

/// The direction a transition moves toward; see the Dart
/// `ClipTransitionDirection`.
public enum CustomClipTransitionDirection: String, Sendable {
  case left
  case right
  case up
  case down
}
