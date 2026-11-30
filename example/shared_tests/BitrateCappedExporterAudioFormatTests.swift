import AVFoundation
import XCTest

@testable import pro_video_editor

// Compiled into *both* the iOS and the macOS RunnerTests target, like the
// other files in shared_tests.

/// The bitrate-capped export mixes its audio into a format that plays every
/// track at its own level.
///
/// The mix used to take its channel count from the first track. A video
/// recorded in mono with a stereo song over it came out mono, and the song's
/// shared centre played 3 dB louder than in the editor's preview.
final class BitrateCappedExporterAudioFormatTests: XCTestCase {
  private let sampleRate = 44_100.0
  private let toneLevel: Float = 0.25

  func testAMonoClipUnderAStereoSongMixesToStereo() async throws {
    let tracks = try await compositionTracks(
      tone(channels: 1, level: 0), tone(channels: 2, level: toneLevel))

    let format = await BitrateCappedExporter.audioFormat(for: tracks)

    XCTAssertEqual(format.channels, 2)
  }

  func testAStereoTrackFirstStillMixesToStereo() async throws {
    let tracks = try await compositionTracks(
      tone(channels: 2, level: toneLevel), tone(channels: 1, level: 0))

    let format = await BitrateCappedExporter.audioFormat(for: tracks)

    XCTAssertEqual(format.channels, 2)
  }

  func testOnlyMonoTracksStayMono() async throws {
    let tracks = try await compositionTracks(
      tone(channels: 1, level: toneLevel), tone(channels: 1, level: 0))

    let format = await BitrateCappedExporter.audioFormat(for: tracks)

    XCTAssertEqual(format.channels, 1)
  }

  func testAStereoSongOverAMonoClipKeepsItsLevel() async throws {
    let levels = try await mixedLevels(
      tone(channels: 1, level: 0), tone(channels: 2, level: toneLevel))

    // A tone's RMS is its amplitude / √2; a fold to mono at constant power
    // made it 3 dB louder, 0.25 instead of 0.177.
    XCTAssertEqual(levels.count, 2)
    for level in levels {
      XCTAssertEqual(level, toneLevel / sqrt(2), accuracy: 0.005)
    }
  }

  func testAMonoClipUnderAStereoSongKeepsItsLevelOnBothChannels() async throws {
    let levels = try await mixedLevels(
      tone(channels: 1, level: toneLevel), tone(channels: 2, level: 0))

    XCTAssertEqual(levels.count, 2)
    for level in levels {
      XCTAssertEqual(level, toneLevel / sqrt(2), accuracy: 0.005)
    }
  }

  // MARK: - Helpers

  /// One second of a 440 Hz tone at [level] on every one of [channels], in a
  /// file removed after the test. Level 0 writes silence.
  private func tone(channels: AVAudioChannelCount, level: Float) throws -> AVURLAsset {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("audio-format-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("tone.caf")
    let frames = AVAudioFrameCount(sampleRate)
    let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: channels)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
    buffer.frameLength = frames
    for channel in 0..<Int(channels) {
      for frame in 0..<Int(frames) {
        buffer.floatChannelData![channel][frame] =
          level * sin(Float(frame) * 2 * .pi * 440 / Float(sampleRate))
      }
    }
    try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
    return AVURLAsset(url: url)
  }

  /// A composition with [first] and [second] laid over each other, as the
  /// export lays a clip's sound and a custom track; returns its audio tracks
  /// in that order.
  private func compositionTracks(
    _ first: AVURLAsset, _ second: AVURLAsset
  ) async throws -> [AVAssetTrack] {
    try await composition(first, second).tracks(withMediaType: .audio)
  }

  private func composition(
    _ first: AVURLAsset, _ second: AVURLAsset
  ) async throws -> AVMutableComposition {
    let composition = AVMutableComposition()
    for asset in [first, second] {
      let source = try await asset.loadTracks(withMediaType: .audio)[0]
      let duration = try await asset.load(.duration)
      let track = composition.addMutableTrack(
        withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!
      try track.insertTimeRange(
        CMTimeRange(start: .zero, duration: duration), of: source, at: .zero)
    }
    return composition
  }

  /// Mixes [first] and [second] the way the bitrate-capped export reads them
  /// and returns the RMS of each channel of the mix, away from its edges.
  private func mixedLevels(_ first: AVURLAsset, _ second: AVURLAsset) async throws -> [Float] {
    let composition = try await composition(first, second)
    let tracks = composition.tracks(withMediaType: .audio)
    let format = await BitrateCappedExporter.audioFormat(for: tracks)
    let reader = try AVAssetReader(asset: composition)
    let output = AVAssetReaderAudioMixOutput(
      audioTracks: tracks, audioSettings: BitrateCappedExporter.readerLPCMSettings(format))
    reader.add(output)
    XCTAssertTrue(reader.startReading())

    var samples: [Int16] = []
    while let buffer = output.copyNextSampleBuffer() {
      guard let block = CMSampleBufferGetDataBuffer(buffer) else { continue }
      let length = CMBlockBufferGetDataLength(block)
      var chunk = [Int16](repeating: 0, count: length / MemoryLayout<Int16>.size)
      chunk.withUnsafeMutableBytes { bytes in
        _ = CMBlockBufferCopyDataBytes(
          block, atOffset: 0, dataLength: length, destination: bytes.baseAddress!)
      }
      samples.append(contentsOf: chunk)
    }
    XCTAssertEqual(reader.status, .completed)

    let channels = format.channels
    let frames = samples.count / channels
    let edge = Int(sampleRate / 10)
    return (0..<channels).map { channel in
      var sum = 0.0
      for frame in edge..<(frames - edge) {
        let sample = Double(samples[frame * channels + channel]) / Double(Int16.max)
        sum += sample * sample
      }
      return Float(sqrt(sum / Double(frames - 2 * edge)))
    }
  }
}
