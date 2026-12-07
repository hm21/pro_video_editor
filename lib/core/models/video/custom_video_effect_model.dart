import 'dart:convert';

import 'package:flutter/foundation.dart';

import '/core/models/image/layer_shape_mask_model.dart';
import '/shared/models/time_range_mixin.dart';
import '/shared/utils/parser/int_parser.dart';

/// A video effect the app implements itself, in native code it registers with
/// the plugin under [id].
///
/// The plugin renders it on every frame between [startTime] and [endTime],
/// right after the frame is decoded and before the built-in
/// `VideoRenderData.effects`, so it sees the clip as recorded. It hands the
/// effect the current frame and, when the effect asks for them, earlier frames
/// of the same clip, which lets an effect such as an echo trail look the same
/// however the video is played or seeked.
///
/// Register the implementation before rendering, on Android:
///
/// ```kotlin
/// CustomVideoEffects.register("my.echo") { params -> EchoRenderer(params) }
/// ```
///
/// and on iOS and macOS:
///
/// ```swift
/// CustomVideoEffects.register("my.echo") { params in EchoRenderer(params) }
/// ```
///
/// A render that names an [id] nothing is registered under fails.
///
/// **Note:** Android, iOS and macOS export custom effects. On iOS and macOS a
/// render with a `VideoRenderData.composition` skips them for now. Web,
/// Windows, Linux and `VideoEffectPreview` ignore them.
@immutable
class CustomVideoEffect with TimeRangeMixin {
  /// Creates a custom effect, rendered by whatever is registered under [id].
  const CustomVideoEffect({
    required this.id,
    this.params = const {},
    this.startTime,
    this.endTime,
    this.shapeMask,
  }) : assert(id != '', 'id must not be empty');

  /// Reads an effect written by [toMap].
  factory CustomVideoEffect.fromMap(Map<String, dynamic> map) {
    return CustomVideoEffect(
      id: map['id'] as String,
      params: Map<String, Object?>.from(map['params'] as Map? ?? const {}),
      startTime: map['startTime'] != null
          ? Duration(microseconds: safeParseInt(map['startTime']))
          : null,
      endTime: map['endTime'] != null
          ? Duration(microseconds: safeParseInt(map['endTime']))
          : null,
      shapeMask: map['shapeMask'] is Map
          ? LayerShapeMask.fromMap(
              Map<String, dynamic>.from(map['shapeMask'] as Map),
            )
          : null,
    );
  }

  /// The name the native implementation is registered under.
  ///
  /// Prefix it with your app or package, like `divine.echo`, so it cannot
  /// collide with another package's effect.
  final String id;

  /// Settings handed to the native implementation as they are.
  ///
  /// Values must be types the platform channel can carry: `null`, `bool`,
  /// numbers, `String`, and lists and maps of those.
  final Map<String, Object?> params;

  @override
  final Duration? startTime;

  @override
  final Duration? endTime;

  /// A shape the effect is limited to, or `null` to apply it to the whole
  /// frame.
  ///
  /// The plugin hands the implementation the frame as usual and then blends
  /// what it drew with that frame through the mask: the effect shows inside
  /// the shape, the frame as it was outside, softly across a
  /// [LayerShapeMask.feather]ed edge, and the other way round when the mask
  /// is [LayerShapeMask.invert]ed. The implementation itself needs to know
  /// nothing of it, and the earlier frames it is handed are the same as
  /// without a mask.
  ///
  /// The shape is measured in fractions of the video as it is exported,
  /// turned and flipped by `VideoRenderData.transform`, before its crop and
  /// scale. Its [LayerShapeMask.keyframes] are timed from [startTime], the
  /// start of the rendered video when it has none.
  final LayerShapeMask? shapeMask;

  /// The entry the native renderers read, with its time range in
  /// microseconds on the rendered video.
  Map<String, dynamic> toChannelMap() => <String, dynamic>{
    'id': id,
    'params': params,
    'startUs': startTime?.inMicroseconds,
    'endUs': endTime?.inMicroseconds,
    if (shapeMask case final mask?) 'shapeMask': mask.toMap(),
  };

  /// Converts the effect into a map.
  Map<String, dynamic> toMap() => <String, dynamic>{
    'id': id,
    'params': params,
    'startTime': startTime?.inMicroseconds,
    'endTime': endTime?.inMicroseconds,
    if (shapeMask case final mask?) 'shapeMask': mask.toMap(),
  };

  /// Converts the effect into JSON.
  String toJson() => json.encode(toMap());

  @override
  bool operator ==(Object other) =>
      other is CustomVideoEffect &&
      other.id == id &&
      _deepEquals(other.params, params) &&
      other.startTime == startTime &&
      other.endTime == endTime &&
      other.shapeMask == shapeMask;

  @override
  int get hashCode =>
      Object.hash(id, _deepHash(params), startTime, endTime, shapeMask);

  @override
  String toString() =>
      'CustomVideoEffect(id: $id, params: $params, '
      'startTime: $startTime, endTime: $endTime, shapeMask: $shapeMask)';
}

/// Whether [a] and [b] hold the same values, looking into nested lists and
/// maps, so params that were built twice still compare equal.
bool _deepEquals(Object? a, Object? b) {
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final key in a.keys) {
      if (!b.containsKey(key) || !_deepEquals(a[key], b[key])) return false;
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_deepEquals(a[i], b[i])) return false;
    }
    return true;
  }
  return a == b;
}

/// A hash that agrees with [_deepEquals].
int _deepHash(Object? value) {
  if (value is Map) {
    return Object.hashAllUnordered(
      value.entries.map((e) => Object.hash(e.key, _deepHash(e.value))),
    );
  }
  if (value is List) return Object.hashAll(value.map(_deepHash));
  return value.hashCode;
}
