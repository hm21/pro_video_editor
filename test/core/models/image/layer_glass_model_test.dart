import 'package:flutter_test/flutter_test.dart';
import 'package:pro_video_editor/core/models/image/layer_glass_model.dart';

void main() {
  group('LayerGlass', () {
    const glass = LayerGlass(
      refraction: -16,
      bevel: 6,
      blur: 1.5,
      dispersion: 0.05,
    );

    test('toMap / fromMap roundtrip preserves the optics', () {
      expect(LayerGlass.fromMap(glass.toMap()), glass);
    });

    test('toJson / fromJson roundtrip preserves the optics', () {
      expect(LayerGlass.fromJson(glass.toJson()), glass);
    });

    test('bends nothing without a refraction and keeps a usable bevel', () {
      expect(
        LayerGlass.fromMap(const {}),
        const LayerGlass(refraction: 0, bevel: 1),
      );
    });

    test('copyWith replaces only the given fields', () {
      expect(
        glass.copyWith(refraction: 20, blur: 0),
        const LayerGlass(refraction: 20, bevel: 6, dispersion: 0.05),
      );
      expect(
        glass.copyWith(bevel: 3, dispersion: 0),
        const LayerGlass(refraction: -16, bevel: 3, blur: 1.5),
      );
    });

    test('differs from glass with other optics', () {
      expect(glass, isNot(glass.copyWith(refraction: 16)));
      expect(glass, isNot(glass.copyWith(bevel: 7)));
      expect(glass, isNot(glass.copyWith(blur: 2)));
      expect(glass, isNot(glass.copyWith(dispersion: 0.1)));
    });
  });
}
