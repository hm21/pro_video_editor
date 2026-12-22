import Foundation

/// The custom part of a clip transition: the id its implementation is
/// registered under and its settings.
///
/// Mirrors `id` and `params` of the Dart `ClipTransition`. The params are the
/// property-list values the platform channel decoded, never mutated, hence
/// `@unchecked`.
struct CustomClipTransitionConfig: @unchecked Sendable {
  let id: String
  let params: [String: Any]

  /// A renderer for one transition.
  ///
  /// - Throws: when nothing is registered under ``id``.
  func makeRenderer() throws -> CustomClipTransitionRenderer {
    try registeredFactory()(params)
  }

  private func registeredFactory() throws -> CustomClipTransitions.Factory {
    guard let factory = CustomClipTransitions.factory(for: id) else {
      throw NSError(
        domain: "CustomClipTransitions", code: 1,
        userInfo: [
          NSLocalizedDescriptionKey: "No custom clip transition is registered under \"\(id)\""
        ])
    }
    return factory
  }

  /// Checks that every custom transition of `clips` has an implementation.
  ///
  /// A transition that cannot be rendered turns into a hard cut, which would
  /// hide a misspelled id, so the render checks before it starts.
  ///
  /// - Throws: when nothing is registered under a transition's id.
  static func validate(_ clips: [VideoClip]) throws {
    for clip in clips {
      _ = try clip.transition?.custom?.registeredFactory()
    }
  }
}
