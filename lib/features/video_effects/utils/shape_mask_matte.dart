import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter/rendering.dart' show Matrix4;

import '/core/models/image/layer_animation_model.dart';
import '/core/models/image/layer_shape_mask_model.dart';

/// [mask] as it is at [keyframeTime] on its keyframe timeline, without
/// keyframes: its own values when it has none; with them, the first one's
/// before the first keyframe, the last one's after the last, and in between a
/// mix of the two around it along the earlier one's curve. Only the size and
/// the softness are kept at 0 or more, so an elastic or bounce curve may
/// overshoot.
///
/// Mirrors `ShapeMaskConfig.stateAt` of the native renderers.
LayerShapeMask layerShapeMaskAt(LayerShapeMask mask, Duration keyframeTime) {
  final keyframes = mask.keyframes;
  if (keyframes.isEmpty) return mask;
  LayerShapeMask at(LayerShapeMaskKeyframe keyframe) => mask.copyWith(
    center: keyframe.center,
    size: keyframe.size,
    rotation: keyframe.rotation,
    feather: keyframe.feather,
    keyframes: const [],
  );

  final sorted = sortLayerShapeMaskKeyframes(keyframes);
  final first = sorted.first;
  if (keyframeTime <= first.time) return at(first);
  final last = sorted.last;
  if (keyframeTime >= last.time) return at(last);

  var index = 0;
  for (var i = 1; i < sorted.length; i++) {
    if (sorted[i].time > keyframeTime) break;
    index = i;
  }
  final from = sorted[index];
  final to = sorted[index + 1];
  final spanUs = (to.time - from.time).inMicroseconds;
  if (spanUs <= 0) return at(to);

  final eased = easeAnimationCurve(
    from.curve,
    (keyframeTime - from.time).inMicroseconds / spanUs,
  );
  double mix(double a, double b) => a + (b - a) * eased;
  return mask.copyWith(
    center: Offset(
      mix(from.center.dx, to.center.dx),
      mix(from.center.dy, to.center.dy),
    ),
    size: Size(
      math.max(0, mix(from.size.width, to.size.width)),
      math.max(0, mix(from.size.height, to.size.height)),
    ),
    rotation: mix(from.rotation, to.rotation),
    feather: math.max(0, mix(from.feather, to.feather)),
    keyframes: const [],
  );
}

/// [t], from 0 to 1, eased along [curve], as the native renderers ease a
/// layer's animations and keyframes.
double easeAnimationCurve(AnimationCurve curve, double t) {
  switch (curve) {
    case AnimationCurve.linear:
      return t;
    case AnimationCurve.easeIn:
      return t * t;
    case AnimationCurve.easeOut:
      return t * (2 - t);
    case AnimationCurve.easeInOut:
      return t < 0.5 ? 2 * t * t : -1 + (4 - 2 * t) * t;
    case AnimationCurve.easeInCubic:
      return t * t * t;
    case AnimationCurve.easeOutCubic:
      final p = 1 - t;
      return 1 - p * p * p;
    case AnimationCurve.easeInOutCubic:
      return t < 0.5 ? 4 * t * t * t : 1 - math.pow(-2 * t + 2, 3) / 2;
    case AnimationCurve.bounceIn:
      return 1 - easeAnimationCurve(AnimationCurve.bounceOut, 1 - t);
    case AnimationCurve.bounceOut:
      if (t < 1 / 2.75) return 7.5625 * t * t;
      if (t < 2 / 2.75) {
        final t2 = t - 1.5 / 2.75;
        return 7.5625 * t2 * t2 + 0.75;
      }
      if (t < 2.5 / 2.75) {
        final t2 = t - 2.25 / 2.75;
        return 7.5625 * t2 * t2 + 0.9375;
      }
      final t2 = t - 2.625 / 2.75;
      return 7.5625 * t2 * t2 + 0.984375;
    case AnimationCurve.bounceInOut:
      return t < 0.5
          ? (1 - easeAnimationCurve(AnimationCurve.bounceOut, 1 - 2 * t)) / 2
          : (1 + easeAnimationCurve(AnimationCurve.bounceOut, 2 * t - 1)) / 2;
    case AnimationCurve.elasticIn:
      return 1 - easeAnimationCurve(AnimationCurve.elasticOut, 1 - t);
    case AnimationCurve.elasticOut:
      if (t == 0 || t == 1) return t;
      return math.pow(2, -10 * t) *
              math.sin((t - 0.075) * (2 * math.pi) / 0.3) +
          1;
    case AnimationCurve.elasticInOut:
      return t < 0.5
          ? (1 - easeAnimationCurve(AnimationCurve.elasticOut, 1 - 2 * t)) / 2
          : (1 + easeAnimationCurve(AnimationCurve.elasticOut, 2 * t - 1)) / 2;
  }
}

/// Paints [mask], without keyframes (see [layerShapeMaskAt]), over an image
/// of [size] into [canvas], from its origin: opaque white where the image
/// shows, transparent where it does not, partly transparent across a soft
/// edge. Only the alpha counts.
///
/// The same drawing as the native `ShapeMaskPainter`, so the preview masks
/// what the export masks: a hard edge is an anti-aliased fill, a soft one the
/// same fill blurred by a Gaussian of `feather / 2.56`, a linear edge a
/// straight gradient, and an inverted mask everything but the shape.
void paintLayerShapeMask(Canvas canvas, Size size, LayerShapeMask mask) {
  if (size.isEmpty) return;
  final bounds = Offset.zero & size;
  final featherPx = mask.feather * size.shortestSide;
  final pivot = Offset(
    mask.center.dx * size.width,
    mask.center.dy * size.height,
  );
  const shown = Color(0xFFFFFFFF);
  const hidden = Color(0x00FFFFFF);
  canvas
    ..save()
    ..clipRect(bounds);

  if (mask.shape == LayerShapeMaskShape.linear) {
    final reach = [
      bounds.topLeft,
      bounds.topRight,
      bounds.bottomLeft,
      bounds.bottomRight,
    ].map((corner) => (corner - pivot).distance).reduce(math.max);
    final paint = Paint()..color = shown;
    canvas
      ..translate(pivot.dx, pivot.dy)
      ..rotate(mask.rotation);
    if (featherPx > 0) {
      paint.shader = ui.Gradient.linear(
        Offset(0, -featherPx / 2),
        Offset(0, featherPx / 2),
        mask.invert ? const [hidden, shown] : const [shown, hidden],
      );
      canvas.drawRect(Rect.fromLTRB(-reach, -reach, reach, reach), paint);
    } else if (mask.invert) {
      canvas.drawRect(Rect.fromLTRB(-reach, 0, reach, reach), paint);
    } else {
      canvas.drawRect(Rect.fromLTRB(-reach, -reach, reach, 0), paint);
    }
    canvas.restore();
    return;
  }

  final rect = Rect.fromCenter(
    center: pivot,
    width: mask.size.width * size.width,
    height: mask.size.height * size.height,
  );
  final place = Matrix4.identity()
    ..translateByDouble(pivot.dx, pivot.dy, 0, 1)
    ..rotateZ(mask.rotation)
    ..scaleByDouble(mask.mirrored ? -1 : 1, 1, 1, 1)
    ..translateByDouble(-pivot.dx, -pivot.dy, 0, 1);
  final path = _outline(mask, rect).transform(place.storage);

  final paint = Paint()..color = shown;
  // A Gaussian edge goes from about 10 % to 90 % over 2.56 sigma, which is
  // the distance the feather promises.
  final sigma = featherPx / 2.56;
  if (sigma > 0) paint.maskFilter = MaskFilter.blur(BlurStyle.normal, sigma);
  if (mask.invert) {
    canvas
      ..saveLayer(bounds, Paint())
      ..drawRect(bounds, Paint()..color = shown);
    paint.blendMode = BlendMode.dstOut;
    canvas
      ..drawPath(path, paint)
      ..restore();
  } else {
    canvas.drawPath(path, paint);
  }
  canvas.restore();
}

/// The outline [mask]'s shape fills in [rect], not yet mirrored or turned.
Path _outline(LayerShapeMask mask, Rect rect) {
  switch (mask.shape) {
    case LayerShapeMaskShape.ellipse:
      return Path()..addOval(rect);
    case LayerShapeMaskShape.rectangle:
      final radius = mask.cornerRadius * rect.shortestSide / 2;
      return Path()
        ..addRRect(RRect.fromRectAndRadius(rect, Radius.circular(radius)));
    case LayerShapeMaskShape.heart:
      return _heart(rect);
    case LayerShapeMaskShape.star:
      return _polygon(_unitStar, rect);
    case LayerShapeMaskShape.triangle:
      return _polygon(const [Offset(0.5, 0), Offset(1, 1), Offset(0, 1)], rect);
    case LayerShapeMaskShape.diamond:
      return _polygon(const [
        Offset(0.5, 0),
        Offset(1, 0.5),
        Offset(0.5, 1),
        Offset(0, 0.5),
      ], rect);
    case LayerShapeMaskShape.hexagon:
      return _polygon(const [
        Offset(0.5, 0),
        Offset(1, 0.25),
        Offset(1, 0.75),
        Offset(0.5, 1),
        Offset(0, 0.75),
        Offset(0, 0.25),
      ], rect);
    case LayerShapeMaskShape.speechBubble:
      return _speechBubble(rect);
    case LayerShapeMaskShape.linear:
      return Path()..addRect(rect);
    case LayerShapeMaskShape.custom:
      return _customOutline(mask.points, mask.cornerRadius, rect);
  }
}

/// The corners of a five-pointed star, a point at the top, fitted to a unit
/// box, as the native renderers and pro_image_editor draw it.
final List<Offset> _unitStar = () {
  const innerRadius = 0.455;
  final corners = [
    for (var i = 0; i < 10; i++)
      Offset(
        math.cos(-math.pi / 2 + i * math.pi / 5) * (i.isEven ? 1 : innerRadius),
        math.sin(-math.pi / 2 + i * math.pi / 5) * (i.isEven ? 1 : innerRadius),
      ),
  ];
  final left = corners[8].dx;
  final top = corners[0].dy;
  final right = corners[2].dx;
  final bottom = corners[4].dy;
  return [
    for (final corner in corners)
      Offset(
        (corner.dx - left) / (right - left),
        (corner.dy - top) / (bottom - top),
      ),
  ];
}();

/// [corners], in fractions of [rect], joined into a closed outline.
Path _polygon(List<Offset> corners, Rect rect) => Path()
  ..addPolygon([
    for (final corner in corners)
      Offset(
        rect.left + corner.dx * rect.width,
        rect.top + corner.dy * rect.height,
      ),
  ], true);

/// The closed outline through [points], in fractions of [rect], each corner
/// rounded by [roundness], from 0 to 1: cut off that far to the middle of the
/// edges on either side of it and bridged with a quadratic curve that bends
/// towards it.
Path _customOutline(List<Offset> points, double roundness, Rect rect) {
  if (points.length < 3) return Path();
  if (roundness <= 0) return _polygon(points, rect);
  final corners = [
    for (final point in points)
      Offset(
        rect.left + point.dx * rect.width,
        rect.top + point.dy * rect.height,
      ),
  ];
  final path = Path();
  for (var i = 0; i < corners.length; i++) {
    final corner = corners[i];
    final previous = corners[(i - 1 + corners.length) % corners.length];
    final next = corners[(i + 1) % corners.length];
    final from = Offset.lerp(corner, previous, roundness / 2)!;
    final to = Offset.lerp(corner, next, roundness / 2)!;
    if (i == 0) {
      path.moveTo(from.dx, from.dy);
    } else {
      path.lineTo(from.dx, from.dy);
    }
    path.quadraticBezierTo(corner.dx, corner.dy, to.dx, to.dy);
  }
  return path..close();
}

/// The Material Design heart (24 dp `favorite` icon), fitted to [rect].
Path _heart(Rect rect) {
  double x(double u) => rect.left + u * rect.width;
  double y(double v) => rect.top + v * rect.height;
  void cubic(
    Path path,
    double x1,
    double y1,
    double x2,
    double y2,
    double x3,
    double y3,
  ) => path.cubicTo(x(x1), y(y1), x(x2), y(y2), x(x3), y(y3));
  final path = Path()
    ..moveTo(x(0.5), y(1))
    ..lineTo(x(0.4275), y(0.92807));
  cubic(path, 0.17, 0.67357, 0, 0.50572, 0, 0.29973);
  cubic(path, 0, 0.13188, 0.121, 0, 0.275, 0);
  cubic(path, 0.362, 0, 0.4455, 0.04414, 0.5, 0.1139);
  cubic(path, 0.5545, 0.04414, 0.638, 0, 0.725, 0);
  cubic(path, 0.879, 0, 1, 0.13188, 1, 0.29973);
  cubic(path, 1, 0.50572, 0.83, 0.67357, 0.5725, 0.92861);
  return path..close();
}

/// A speech bubble filling [rect]: a body with round corners over its top
/// four fifths, and below it a tail from the body's bottom edge, near its
/// left end, down to the bottom of [rect].
Path _speechBubble(Rect rect) {
  final w = rect.width;
  final h = rect.height;
  final bodyBottom = h * 0.8;
  // At most a fifth of the body's width, so a corner never reaches the tail.
  final r = math.min(w, bodyBottom) * 0.2;
  final radius = Radius.circular(r);
  final l = rect.left;
  final t = rect.top;
  return Path()
    ..moveTo(l + r, t)
    ..lineTo(l + w - r, t)
    ..arcToPoint(Offset(l + w, t + r), radius: radius)
    ..lineTo(l + w, t + bodyBottom - r)
    ..arcToPoint(Offset(l + w - r, t + bodyBottom), radius: radius)
    ..lineTo(l + w * 0.42, t + bodyBottom)
    ..lineTo(l + w * 0.12, t + h)
    ..lineTo(l + w * 0.2, t + bodyBottom)
    ..lineTo(l + r, t + bodyBottom)
    ..arcToPoint(Offset(l, t + bodyBottom - r), radius: radius)
    ..lineTo(l, t + r)
    ..arcToPoint(Offset(l + r, t), radius: radius)
    ..close();
}

/// Renders [mask] at [keyframeTime] into an image of [width] x [height]
/// pixels, the matte the preview stretches over an effect's picture.
ui.Image renderShapeMaskMatte(
  LayerShapeMask mask,
  Duration keyframeTime, {
  required int width,
  required int height,
}) {
  final recorder = ui.PictureRecorder();
  paintLayerShapeMask(
    Canvas(recorder),
    Size(width.toDouble(), height.toDouble()),
    layerShapeMaskAt(mask, keyframeTime),
  );
  final picture = recorder.endRecording();
  try {
    return picture.toImageSync(width, height);
  } finally {
    picture.dispose();
  }
}
