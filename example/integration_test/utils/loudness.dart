import 'dart:math' as math;
import 'dart:typed_data';

import 'pcm.dart';

/// The integrated loudness of a WAV file in LUFS, as ITU-R BS.1770-4 defines
/// it, or [double.negativeInfinity] when nothing passes the gates.
///
/// Written apart from the native meters, so a test reads the rendered audio
/// with a measurement the render did not take itself. Like them, it counts a
/// one-channel file as the same sound on two channels.
double integratedLoudness(Uint8List wav) {
  final channelCount = _channelCount(wav);
  final channels = [
    for (var c = 0; c < channelCount; c++) Pcm.parseWav(wav, channel: c),
  ];
  final sampleRate = channels.first.sampleRate;
  final weights = switch (channelCount) {
    1 => const [2.0],
    6 => const [1.0, 1.0, 1.0, 0.0, 1.41, 1.41],
    _ => List.filled(channelCount, 1.0),
  };

  final frames = channels.first.samples.length;
  final energy = Float64List(frames);
  for (var c = 0; c < channelCount; c++) {
    final filter = _KWeighting(sampleRate.toDouble());
    final samples = channels[c].samples;
    for (var f = 0; f < frames; f++) {
      final weighted = filter.process(samples[f]);
      energy[f] += weights[c] * weighted * weighted;
    }
  }

  final step = (sampleRate / 10).round();
  final blocks = <double>[];
  for (var start = 0; start + 4 * step <= frames; start += step) {
    var sum = 0.0;
    for (var f = start; f < start + 4 * step; f++) {
      sum += energy[f];
    }
    blocks.add(sum / (4 * step));
  }

  double? gatedMean(bool Function(double loudness) passes) {
    final passed = blocks.where((b) => passes(_loudnessOf(b))).toList();
    if (passed.isEmpty) return null;
    return passed.reduce((a, b) => a + b) / passed.length;
  }

  final absolute = gatedMean((l) => l > -70);
  if (absolute == null) return double.negativeInfinity;
  final relativeGate = _loudnessOf(absolute) - 10;
  final gated = gatedMean((l) => l > -70 && l > relativeGate);
  return gated == null ? double.negativeInfinity : _loudnessOf(gated);
}

double _loudnessOf(double meanSquare) => meanSquare <= 0
    ? double.negativeInfinity
    : -0.691 + 10 * math.log(meanSquare) / math.ln10;

int _channelCount(Uint8List wav) {
  final data = ByteData.sublistView(wav);
  var offset = 12;
  while (offset + 8 <= wav.length) {
    final id = String.fromCharCodes(wav.sublist(offset, offset + 4));
    final size = data.getUint32(offset + 4, Endian.little);
    if (id == 'fmt ') return data.getUint16(offset + 10, Endian.little);
    offset += 8 + size + (size.isOdd ? 1 : 0);
  }
  throw const FormatException('WAV without a fmt chunk');
}

/// One channel's K-weighting: the BS.1770 high shelf and high pass, derived
/// for [sampleRate] by the bilinear transform.
class _KWeighting {
  _KWeighting(double sampleRate) {
    var k = math.tan(math.pi * 1681.974450955533 / sampleRate);
    const q = 0.7071752369554196;
    final vh = math.pow(10, 3.999843853973347 / 20).toDouble();
    final vb = math.pow(vh, 0.4996667741545416).toDouble();
    var a0 = 1 + k / q + k * k;
    _shelf = [
      (vh + vb * k / q + k * k) / a0,
      2 * (k * k - vh) / a0,
      (vh - vb * k / q + k * k) / a0,
      2 * (k * k - 1) / a0,
      (1 - k / q + k * k) / a0,
    ];
    k = math.tan(math.pi * 38.13547087602444 / sampleRate);
    const hq = 0.5003270373238773;
    a0 = 1 + k / hq + k * k;
    _highPass = [1, -2, 1, 2 * (k * k - 1) / a0, (1 - k / hq + k * k) / a0];
  }

  late final List<double> _shelf;
  late final List<double> _highPass;
  var _s1 = 0.0;
  var _s2 = 0.0;
  var _h1 = 0.0;
  var _h2 = 0.0;

  double process(double input) {
    final shelved = _shelf[0] * input + _s1;
    _s1 = _shelf[1] * input - _shelf[3] * shelved + _s2;
    _s2 = _shelf[2] * input - _shelf[4] * shelved;
    final output = _highPass[0] * shelved + _h1;
    _h1 = _highPass[1] * shelved - _highPass[3] * output + _h2;
    _h2 = _highPass[2] * shelved - _highPass[4] * output;
    return output;
  }
}
