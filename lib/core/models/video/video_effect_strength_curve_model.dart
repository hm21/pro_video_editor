import 'package:flutter/foundation.dart';

import '/shared/utils/parser/double_parser.dart';
import '/shared/utils/parser/int_parser.dart';

/// One point of a [VideoEffectStrengthCurve]: the share of its strength a
/// `VideoEffect` shows at [time].
@immutable
class VideoEffectStrengthPoint {
  /// Creates a point with a [strength] from 0 (nothing of the effect) to 1
  /// (all of it).
  const VideoEffectStrengthPoint({required this.time, required this.strength})
    : assert(
        strength >= 0 && strength <= 1,
        '[strength] must be between 0 and 1',
      );

  /// Creates a point from a map written by [toMap].
  ///
  /// A strength outside 0 to 1 is clamped into it, and one that is not a
  /// number counts as 1.
  factory VideoEffectStrengthPoint.fromMap(Map<String, dynamic> map) {
    return VideoEffectStrengthPoint(
      time: Duration(microseconds: safeParseInt(map['time'])),
      strength: _validStrength(safeParseDouble(map['strength'], fallback: 1)),
    );
  }

  /// Where the point sits, on the same timeline as `VideoEffect.startTime`.
  final Duration time;

  /// The share of the effect's strength at [time], from 0 (nothing of it) to
  /// 1 (all of it).
  final double strength;

  /// Converts the point into a map.
  Map<String, dynamic> toMap() => <String, dynamic>{
    'time': time.inMicroseconds,
    'strength': strength,
  };

  @override
  bool operator ==(Object other) =>
      other is VideoEffectStrengthPoint &&
      other.time == time &&
      other.strength == strength;

  @override
  int get hashCode => Object.hash(time, strength);

  @override
  String toString() =>
      'VideoEffectStrengthPoint(time: $time, strength: $strength)';
}

/// How strong a `VideoEffect` is over time, as a share of its intensity,
/// moving in a straight line from one of its [points] to the next.
///
/// Before the first point the share stays at the first point's, and after the
/// last one at the last point's. A curve without points leaves the effect at
/// its full strength.
///
/// Set one on `VideoEffect.strengthCurve` to make an effect follow something
/// that changes over the video, for example how loud its sound is: a curve
/// with a point every frame of the sound's loudness lets a glow pulse with
/// the bass. The curve scales every frame the effect shows, as a fade does.
@immutable
class VideoEffectStrengthCurve {
  /// Creates a curve through [points], which it sorts by
  /// [VideoEffectStrengthPoint.time].
  ///
  /// Two points may share a time; the strength then jumps there from the one
  /// given first to the one given second.
  ///
  /// A strength outside 0 to 1, which only a release build lets through, is
  /// clamped into it, and NaN counts as 1, as the native renderers read them,
  /// so the preview and the export still agree.
  VideoEffectStrengthCurve(List<VideoEffectStrengthPoint> points)
    : points = List.unmodifiable(_sorted(_valid(points)));

  /// Creates a curve from a map written by [toMap].
  factory VideoEffectStrengthCurve.fromMap(Map<String, dynamic> map) {
    final points = map['points'] as List<dynamic>? ?? const [];
    return VideoEffectStrengthCurve([
      for (final point in points)
        VideoEffectStrengthPoint.fromMap(
          Map<String, dynamic>.from(point as Map),
        ),
    ]);
  }

  /// The points the strength moves through, sorted by time.
  final List<VideoEffectStrengthPoint> points;

  /// Whether the curve leaves the effect at its full strength everywhere.
  bool get isFlat => points.every((point) => point.strength == 1);

  /// The share of the effect's strength at [time], from 0 to 1, on the same
  /// timeline as `VideoEffect.startTime`.
  ///
  /// It is exactly what the export applies at that time, so a preview shows
  /// the same rise and fall.
  double strengthAt(Duration time) {
    if (points.isEmpty) return 1;
    final micros = time.inMicroseconds;
    if (micros <= points.first.time.inMicroseconds) {
      return points.first.strength;
    }
    if (micros >= points.last.time.inMicroseconds) return points.last.strength;

    // The last point at or before [time]; the one after it is later.
    var low = 0;
    var high = points.length - 1;
    while (high - low > 1) {
      final middle = (low + high) >> 1;
      if (points[middle].time.inMicroseconds <= micros) {
        low = middle;
      } else {
        high = middle;
      }
    }
    final from = points[low];
    final to = points[high];
    final span = to.time.inMicroseconds - from.time.inMicroseconds;
    if (span <= 0) return to.strength;
    final t = (micros - from.time.inMicroseconds) / span;
    return from.strength + (to.strength - from.strength) * t;
  }

  /// Converts the curve into a map.
  Map<String, dynamic> toMap() => <String, dynamic>{
    'points': points.map((point) => point.toMap()).toList(),
  };

  /// The points as `[time in µs, strength, time in µs, strength, …]`, the
  /// form the native renderers read in one piece.
  Float64List toChannelData() => Float64List.fromList([
    for (final point in points) ...[
      point.time.inMicroseconds.toDouble(),
      point.strength,
    ],
  ]);

  @override
  bool operator ==(Object other) =>
      other is VideoEffectStrengthCurve && listEquals(other.points, points);

  @override
  int get hashCode => Object.hashAll(points);

  @override
  String toString() => 'VideoEffectStrengthCurve(points: $points)';

  /// [points] with every strength from 0 to 1; see [_validStrength].
  static List<VideoEffectStrengthPoint> _valid(
    List<VideoEffectStrengthPoint> points,
  ) {
    bool isValid(VideoEffectStrengthPoint point) =>
        point.strength >= 0 && point.strength <= 1;
    if (points.every(isValid)) return points;
    return [
      for (final point in points)
        isValid(point)
            ? point
            : VideoEffectStrengthPoint(
                time: point.time,
                strength: _validStrength(point.strength),
              ),
    ];
  }

  /// [points] by time; points that share a time keep their order.
  static List<VideoEffectStrengthPoint> _sorted(
    List<VideoEffectStrengthPoint> points,
  ) {
    var isSorted = true;
    for (var i = 1; i < points.length && isSorted; i++) {
      isSorted = points[i].time >= points[i - 1].time;
    }
    if (isSorted) return points;
    // List.sort is not stable, so the index breaks ties.
    final indexed = [for (var i = 0; i < points.length; i++) (i, points[i])]
      ..sort((a, b) {
        final byTime = a.$2.time.compareTo(b.$2.time);
        return byTime != 0 ? byTime : a.$1.compareTo(b.$1);
      });
    return [for (final (_, point) in indexed) point];
  }
}

/// [strength] clamped into 0 to 1, with NaN as 1: the native renderers read a
/// curve's strengths the same way.
double _validStrength(double strength) =>
    strength.isNaN ? 1 : strength.clamp(0.0, 1.0);
