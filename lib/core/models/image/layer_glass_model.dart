import 'dart:convert';

import 'package:pro_video_editor/shared/utils/parser/double_parser.dart';

/// Turns an [ImageLayer] into glass that bends the picture beneath it, such
/// as a text whose letters are cut from glass.
///
/// The layer's image is not drawn. It is an opaque map of the glass, black
/// where there is none:
///
/// - **Red** is where the glass is, from 0 (none) to 1. Anti-aliased edges
///   blend with the picture.
/// - **Green** is how thick it is: the red shape behind a Gaussian blur with
///   the standard deviation [bevel]. Leave room for the blur around the
///   shape.
///
/// Light bends where the thickness changes. A pixel shows the picture
/// [refraction] pixels away along the slope at a straight edge, less where the
/// glass is flatter, and the picture right behind it where the glass is flat.
/// The slope is read from the map where it lies on the frame, so a turned,
/// flipped, scaled or animated layer bends the right way.
///
/// The picture is everything beneath the layer: the video with its
/// [VideoRenderData.effects], [VideoRenderData.colorFilters] and
/// [VideoRenderData.blur], and every image layer that comes before it in
/// [VideoRenderData.imageLayers]. Draw the light on the glass, its shadow and
/// its tint with an ordinary image layer after it.
///
/// Every glass layer is one more pass over the whole frame on Android. Glass
/// that changes over time, such as a text that reveals its words, exports
/// faster as one [ImageLayer.sequence] than as a layer for each of its steps.
///
/// ```dart
/// ImageLayer(
///   image: EditorLayerImage.memory(glassMapPng),
///   offset: const Offset(120, 540),
///   size: const Size(840, 300),
///   glass: const LayerGlass(refraction: -16, bevel: 6, blur: 1.5),
/// );
/// ```
class LayerGlass {
  /// Creates glass with the given optics.
  const LayerGlass({
    required this.refraction,
    required this.bevel,
    this.blur = 0,
    this.dispersion = 0,
  }) : assert(bevel > 0, 'bevel must be greater than 0'),
       assert(blur >= 0, 'blur must not be negative'),
       assert(
         dispersion >= 0 && dispersion <= 1,
         'dispersion must be between 0 and 1',
       );

  /// Creates glass from [toMap]'s output.
  factory LayerGlass.fromMap(Map<String, dynamic> map) {
    return LayerGlass(
      refraction: safeParseDouble(map['refraction']),
      bevel: safeParseDouble(map['bevel'], fallback: 1),
      blur: safeParseDouble(map['blur']),
      dispersion: safeParseDouble(map['dispersion']),
    );
  }

  /// Creates glass from [toJson]'s output.
  factory LayerGlass.fromJson(String source) =>
      LayerGlass.fromMap(json.decode(source) as Map<String, dynamic>);

  /// How far away a straight edge shows the picture from, in pixels of the
  /// frame [ImageLayer.offset] and [ImageLayer.size] are measured in.
  ///
  /// A positive value shows what lies further inside the glass, as a
  /// magnifying lens does; a negative one what lies beyond its edge, so the
  /// picture around the glass flows into it.
  final double refraction;

  /// The standard deviation of the blur that made the map's green channel, in
  /// the same pixels: how wide the rounded edge of the glass is.
  final double bevel;

  /// How far the picture behind the glass blurs, in the same pixels.
  ///
  /// **Default**: `0`, which keeps it sharp.
  final double blur;

  /// How far the colors part where the glass bends them, as a share of
  /// [refraction]: red bends that much less than green and blue that much
  /// more, which leaves colored fringes on the edges.
  ///
  /// **Default**: `0`, which bends every color alike.
  final double dispersion;

  /// Returns a copy with the given fields replaced.
  LayerGlass copyWith({
    double? refraction,
    double? bevel,
    double? blur,
    double? dispersion,
  }) {
    return LayerGlass(
      refraction: refraction ?? this.refraction,
      bevel: bevel ?? this.bevel,
      blur: blur ?? this.blur,
      dispersion: dispersion ?? this.dispersion,
    );
  }

  /// Converts the glass into a map, for saving it and for the native
  /// renderers.
  Map<String, dynamic> toMap() {
    return <String, dynamic>{
      'refraction': refraction,
      'bevel': bevel,
      'blur': blur,
      'dispersion': dispersion,
    };
  }

  /// Converts the glass into JSON.
  String toJson() => json.encode(toMap());

  @override
  bool operator ==(Object other) =>
      other is LayerGlass &&
      other.refraction == refraction &&
      other.bevel == bevel &&
      other.blur == blur &&
      other.dispersion == dispersion;

  @override
  int get hashCode => Object.hash(refraction, bevel, blur, dispersion);

  @override
  String toString() =>
      'LayerGlass(refraction: $refraction, bevel: $bevel, blur: $blur, '
      'dispersion: $dispersion)';
}
