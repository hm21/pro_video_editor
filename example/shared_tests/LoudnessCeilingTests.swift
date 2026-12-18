import AVFoundation
import Foundation
import XCTest

@testable import pro_video_editor

// Compiled into *both* the iOS and the macOS RunnerTests target (referenced
// from each project as ../shared_tests/…): the loudness meter and the
// turn-down are shared Darwin code.

// MARK: - Loudness meter

/// Pins ``LoudnessMeter`` to the EBU Tech 3341 reference signals for ITU-R
/// BS.1770 integrated loudness, like the Android meter's tests.
final class LoudnessMeterTests: XCTestCase {
  func testReadsA1kHzStereoSineAtMinus23DBFSAsMinus23LUFS() {
    var meter = LoudnessMeter(sampleRate: 48_000, channelCount: 2)
    meter.add(sine(sampleRate: 48_000, channels: 2, dbfs: -23, seconds: 20))

    XCTAssertEqual(meter.integratedLoudness(), -23, accuracy: 0.1)
  }

  func testGatesOutTheQuietPartsAroundAProgramme() {
    // EBU Tech 3341 case 4: -72, -36, -23, -36 and -72 dBFS.
    var meter = LoudnessMeter(sampleRate: 48_000, channelCount: 2)
    for (dbfs, seconds) in [(-72.0, 10.0), (-36, 10), (-23, 60), (-36, 10), (-72, 10)] {
      meter.add(sine(sampleRate: 48_000, channels: 2, dbfs: dbfs, seconds: seconds))
    }

    XCTAssertEqual(meter.integratedLoudness(), -23, accuracy: 0.1)
  }

  func testMeasuresTheSameAt44_1kHz() {
    var meter = LoudnessMeter(sampleRate: 44_100, channelCount: 2)
    meter.add(sine(sampleRate: 44_100, channels: 2, dbfs: -23, seconds: 20))

    XCTAssertEqual(meter.integratedLoudness(), -23, accuracy: 0.1)
  }

  func testReadsOneChannelAsTheSameSoundOnTwo() {
    var meter = LoudnessMeter(sampleRate: 48_000, channelCount: 1)
    meter.add(sine(sampleRate: 48_000, channels: 1, dbfs: -23, seconds: 20))

    XCTAssertEqual(meter.integratedLoudness(), -23, accuracy: 0.1)
  }

  func testHasNoLoudnessForSilenceOrLessThanOneBlock() {
    var silent = LoudnessMeter(sampleRate: 48_000, channelCount: 2)
    silent.add([Float](repeating: 0, count: 48_000 * 2 * 5))
    var short = LoudnessMeter(sampleRate: 48_000, channelCount: 2)
    short.add(sine(sampleRate: 48_000, channels: 2, dbfs: -10, seconds: 0.3))

    XCTAssertEqual(silent.integratedLoudness(), -.infinity)
    XCTAssertEqual(short.integratedLoudness(), -.infinity)
  }
}

// MARK: - Loudness ceiling

/// Pins that the ceiling only ever turns a mix down, by how much, and that a
/// mix turned down by ``LoudnessCeiling/audioMix(_:turnedDownBy:tracks:)``
/// measures exactly that much lower, with and without a track's own tap.
final class LoudnessCeilingTests: XCTestCase {
  private var files: [URL] = []

  override func tearDown() {
    for file in files { try? FileManager.default.removeItem(at: file) }
    files = []
    super.tearDown()
  }

  func testTurnsALouderMixDownToTheCeiling() throws {
    let gain = try XCTUnwrap(LoudnessCeiling.gain(loudness: -8, maxLoudness: -14))

    XCTAssertEqual(20 * log10(Double(gain)), -6, accuracy: 1e-4)
  }

  func testLeavesAMixAtOrUnderTheCeilingAsItIs() {
    XCTAssertNil(LoudnessCeiling.gain(loudness: -14, maxLoudness: -14))
    XCTAssertNil(LoudnessCeiling.gain(loudness: -13.95, maxLoudness: -14))
    XCTAssertNil(LoudnessCeiling.gain(loudness: -30, maxLoudness: -14))
    XCTAssertNil(LoudnessCeiling.gain(loudness: -.infinity, maxLoudness: -14))
  }

  func testATrackWithoutTapIsTurnedDownByTheGain() async throws {
    let (composition, track) = try await composition(dbfs: -12)
    let before = try await LoudnessCeiling.measure(
      asset: composition, tracks: [track], audioMix: nil, timeRange: nil)

    let lowered = LoudnessCeiling.audioMix(nil, turnedDownBy: decibels(-6), tracks: [track])
    let after = try await LoudnessCeiling.measure(
      asset: composition, tracks: [track], audioMix: lowered, timeRange: nil)

    XCTAssertEqual(before, -12, accuracy: 0.2)
    XCTAssertEqual(after - before, -6, accuracy: 0.05)
  }

  /// The gain sits after the track's own limiter: a boosted, limited track
  /// comes out exactly as limited as it measured, only quieter.
  func testALimitedTrackIsTurnedDownAfterItsLimiter() async throws {
    let (composition, track) = try await composition(dbfs: -3)
    let boosted = AVMutableAudioMixInputParameters(track: track)
    boosted.setVolumeSteps([
      (range: CMTimeRange(start: .zero, duration: composition.duration), volume: 3)
    ])
    let mix = AVMutableAudioMix()
    mix.inputParameters = [boosted]
    let before = try await LoudnessCeiling.measure(
      asset: composition, tracks: [track], audioMix: mix, timeRange: nil)

    let lowered = LoudnessCeiling.audioMix(mix, turnedDownBy: decibels(-6), tracks: [track])
    let after = try await LoudnessCeiling.measure(
      asset: composition, tracks: [track], audioMix: lowered, timeRange: nil)

    XCTAssertEqual(after - before, -6, accuracy: 0.05)
  }

  /// A cancel that comes before the read starts must not start a cancelled
  /// reader, which raises an exception and takes the app down.
  func testACancelledMeasurementStopsBeforeItReads() async throws {
    let (composition, track) = try await composition(dbfs: -12)
    let measurement = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await LoudnessCeiling.measure(
        asset: composition, tracks: [track], audioMix: nil, timeRange: nil)
    }

    do {
      let loudness = try await measurement.value
      XCTFail("A cancelled measurement read \(loudness) LUFS")
    } catch is CancellationError {}
  }

  // MARK: Helpers

  private func decibels(_ value: Double) -> Float {
    Float(pow(10, value / 20))
  }

  /// A composition holding 6 s of a 1 kHz stereo sine whose peak is [dbfs].
  private func composition(
    dbfs: Double
  ) async throws -> (AVMutableComposition, AVAssetTrack) {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("loudness_\(UUID().uuidString).caf")
    files.append(url)
    let format = try XCTUnwrap(
      AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2))
    let samples = sine(sampleRate: 48_000, channels: 1, dbfs: dbfs, seconds: 6)
    let buffer = try XCTUnwrap(
      AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)))
    buffer.frameLength = buffer.frameCapacity
    for channel in 0..<2 {
      let data = try XCTUnwrap(buffer.floatChannelData)[channel]
      for (index, sample) in samples.enumerated() { data[index] = sample }
    }
    do {
      let file = try AVAudioFile(forWriting: url, settings: format.settings)
      try file.write(from: buffer)
    }

    let asset = AVURLAsset(url: url)
    let source = try XCTUnwrap(asset.tracks(withMediaType: .audio).first)
    let composition = AVMutableComposition()
    let track = try XCTUnwrap(
      composition.addMutableTrack(
        withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
    try track.insertTimeRange(
      CMTimeRange(start: .zero, duration: asset.duration), of: source, at: .zero)
    return (composition, track)
  }
}

/// A 1 kHz sine whose peak is [dbfs], the same on every channel, interleaved.
private func sine(sampleRate: Double, channels: Int, dbfs: Double, seconds: Double) -> [Float] {
  let amplitude = pow(10, dbfs / 20)
  let frames = Int(sampleRate * seconds)
  var samples = [Float](repeating: 0, count: frames * channels)
  for frame in 0..<frames {
    let value = Float(amplitude * sin(2 * Double.pi * 1_000 * Double(frame) / sampleRate))
    for channel in 0..<channels { samples[frame * channels + channel] = value }
  }
  return samples
}
