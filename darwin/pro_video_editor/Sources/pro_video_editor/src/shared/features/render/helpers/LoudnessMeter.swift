import Foundation

/// Measures the integrated loudness of a programme in LUFS, as ITU-R BS.1770-4
/// defines it: K-weighted, in 400 ms blocks that overlap by 75 %, gated at
/// -70 LUFS and then 10 LU below the level of the blocks that passed.
///
/// Feed it interleaved samples in order with ``add(_:)``, then read
/// ``integratedLoudness()``. The Android export measures with the same
/// algorithm.
///
/// A one-channel programme counts as the same sound on two channels (dual
/// mono): that is what a viewer hears from it on a phone or a pair of
/// speakers, and it makes a mono render read the same as its stereo twin.
/// BS.1770 alone weights a lone channel once, which reads 3 dB lower.
struct LoudnessMeter {
  /// Blocks quieter than this never count.
  static let absoluteGateLUFS = -70.0

  /// Blocks this far under the level of the louder blocks do not count.
  static let relativeGateLU = -10.0

  private static let stepsPerBlock = 4

  private let channelCount: Int
  private let weights: [Double]
  private var filters: [KWeighting]

  /// Frames in one 100 ms step; a block is ``stepsPerBlock`` of them.
  private let stepFrames: Int

  /// The weighted energy of the step in progress and its frame count.
  private var stepEnergy = 0.0
  private var stepFill = 0

  /// The energies of the last ``stepsPerBlock`` whole steps, oldest first.
  private var recentSteps: [Double] = []

  /// The mean square, channels weighted, of every whole block so far.
  private var blocks: [Double] = []

  /// A meter for samples at [sampleRate] frames per second with
  /// [channelCount] channels per frame.
  init(sampleRate: Double, channelCount: Int) {
    let channels = max(channelCount, 1)
    self.channelCount = channels
    weights = Self.channelWeights(channels)
    filters = Array(repeating: KWeighting(sampleRate: sampleRate), count: channels)
    stepFrames = max(Int((sampleRate / 10).rounded()), 1)
  }

  /// Adds interleaved [samples] at full scale ±1. A trailing partial frame
  /// is ignored.
  mutating func add(_ samples: UnsafeBufferPointer<Float>) {
    let end = samples.count / channelCount * channelCount
    var index = 0
    while index < end {
      var energy = 0.0
      for channel in 0..<channelCount {
        let weighted = filters[channel].process(Double(samples[index + channel]))
        energy += weights[channel] * weighted * weighted
      }
      addFrame(energy)
      index += channelCount
    }
  }

  /// Adds interleaved [samples] at full scale ±1.
  mutating func add(_ samples: [Float]) {
    samples.withUnsafeBufferPointer { add($0) }
  }

  /// The integrated loudness of everything added so far, in LUFS, or
  /// `-infinity` when nothing passed the gates: silence, or less than one
  /// 400 ms block.
  func integratedLoudness() -> Double {
    guard let absolute = gatedMean({ Self.loudness(ofMeanSquare: $0) > Self.absoluteGateLUFS })
    else { return -.infinity }
    let relativeGate = Self.loudness(ofMeanSquare: absolute) + Self.relativeGateLU
    guard
      let gated = gatedMean({
        let loudness = Self.loudness(ofMeanSquare: $0)
        return loudness > Self.absoluteGateLUFS && loudness > relativeGate
      })
    else { return -.infinity }
    return Self.loudness(ofMeanSquare: gated)
  }

  /// The loudness, in LUFS, of a weighted mean square.
  static func loudness(ofMeanSquare meanSquare: Double) -> Double {
    meanSquare <= 0 ? -.infinity : -0.691 + 10 * log10(meanSquare)
  }

  private mutating func addFrame(_ energy: Double) {
    stepEnergy += energy
    stepFill += 1
    guard stepFill >= stepFrames else { return }

    if recentSteps.count == Self.stepsPerBlock { recentSteps.removeFirst() }
    recentSteps.append(stepEnergy)
    stepEnergy = 0
    stepFill = 0
    if recentSteps.count == Self.stepsPerBlock {
      blocks.append(recentSteps.reduce(0, +) / Double(Self.stepsPerBlock * stepFrames))
    }
  }

  /// The mean of the blocks that pass [gate], or nil when none does.
  private func gatedMean(_ gate: (Double) -> Bool) -> Double? {
    var sum = 0.0
    var count = 0
    for block in blocks where gate(block) {
      sum += block
      count += 1
    }
    return count == 0 ? nil : sum / Double(count)
  }

  /// The BS.1770 weight of each channel: 1 for the front channels, 1.41 for
  /// the surrounds and 0 for the LFE of a 5.1 layout (L R C LFE Ls Rs), and 2
  /// for a lone channel; see the type.
  private static func channelWeights(_ channelCount: Int) -> [Double] {
    switch channelCount {
    case 1: return [2]
    case 6: return [1, 1, 1, 0, 1.41, 1.41]
    default: return Array(repeating: 1, count: channelCount)
    }
  }

  /// One channel's two-stage K-weighting filter, in direct form II
  /// transposed.
  private struct KWeighting {
    private let shelf: (b0: Double, b1: Double, b2: Double, a1: Double, a2: Double)
    private let highPass: (a1: Double, a2: Double)
    private var s1 = 0.0
    private var s2 = 0.0
    private var h1 = 0.0
    private var h2 = 0.0

    init(sampleRate: Double) {
      let rate = max(sampleRate, 1)

      // The high shelf of stage 1, as BS.1770 gives it for 48 kHz, derived
      // for any rate by the bilinear transform.
      let shelfQ = 0.7071752369554196
      var k = tan(Double.pi * 1681.974450955533 / rate)
      let vh = pow(10, 3.999843853973347 / 20)
      let vb = pow(vh, 0.4996667741545416)
      var a0 = 1 + k / shelfQ + k * k
      shelf = (
        b0: (vh + vb * k / shelfQ + k * k) / a0,
        b1: 2 * (k * k - vh) / a0,
        b2: (vh - vb * k / shelfQ + k * k) / a0,
        a1: 2 * (k * k - 1) / a0,
        a2: (1 - k / shelfQ + k * k) / a0
      )

      // The high pass of stage 2 (RLB weighting): b = 1, -2, 1.
      let highPassQ = 0.5003270373238773
      k = tan(Double.pi * 38.13547087602444 / rate)
      a0 = 1 + k / highPassQ + k * k
      highPass = (a1: 2 * (k * k - 1) / a0, a2: (1 - k / highPassQ + k * k) / a0)
    }

    mutating func process(_ input: Double) -> Double {
      let shelved = shelf.b0 * input + s1
      s1 = shelf.b1 * input - shelf.a1 * shelved + s2
      s2 = shelf.b2 * input - shelf.a2 * shelved
      let output = shelved + h1
      h1 = -2 * shelved - highPass.a1 * output + h2
      h2 = shelved - highPass.a2 * output
      return output
    }
  }
}
