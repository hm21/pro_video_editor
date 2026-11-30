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
  private let toneLevel: Float = 0.25

  /// A tone's RMS is its amplitude / √2; a fold to mono at constant power
  /// makes it 3 dB louder, 0.25 instead of 0.177.
  private var toneRMS: Float { toneLevel / sqrt(2) }

  /// The assets and compositions a test reads through, held until it ends:
  /// a track does not keep its asset alive.
  private var retained: [AnyObject] = []

  override func tearDown() {
    retained.removeAll()
    super.tearDown()
  }

  func testAMonoClipUnderAStereoSongMixesToStereo() async throws {
    let format = try await format(
      of: composition([[tone(channels: 1, level: 0)], [tone(channels: 2, level: toneLevel)]]))

    XCTAssertEqual(format.channels, 2)
  }

  func testAStereoTrackFirstStillMixesToStereo() async throws {
    let format = try await format(
      of: composition([[tone(channels: 2, level: toneLevel)], [tone(channels: 1, level: 0)]]))

    XCTAssertEqual(format.channels, 2)
  }

  func testOnlyMonoTracksStayMono() async throws {
    let format = try await format(
      of: composition([
        [tone(channels: 1, level: toneLevel), tone(channels: 1, level: 0)],
        [tone(channels: 1, level: 0)],
      ]))

    XCTAssertEqual(format.channels, 1)
  }

  func testAStereoClipAfterAMonoClipMixesToStereo() async throws {
    // The clips of a sequence share one composition track, so the stereo
    // clip is that track's second format, not a track of its own.
    let format = try await format(
      of: composition([[tone(channels: 1, level: toneLevel), tone(channels: 2, level: toneLevel)]]))

    XCTAssertEqual(format.channels, 2)
  }

  func testTheHighestSampleRateOfAnyTrackIsKept() async throws {
    let overlaid = try await format(
      of: composition([
        [tone(channels: 1, level: toneLevel, sampleRate: 16_000)],
        [tone(channels: 2, level: toneLevel, sampleRate: 48_000)],
      ]))
    let sequenced = try await format(
      of: composition([
        [
          tone(channels: 1, level: toneLevel, sampleRate: 16_000),
          tone(channels: 1, level: toneLevel, sampleRate: 48_000),
        ]
      ]))

    XCTAssertEqual(overlaid.sampleRate, 48_000)
    XCTAssertEqual(sequenced.sampleRate, 48_000)
  }

  func testAStereoSongOverAMonoClipKeepsItsLevel() async throws {
    let levels = try await mixedLevels(
      of: composition([[tone(channels: 1, level: 0)], [tone(channels: 2, level: toneLevel)]]))

    XCTAssertEqual(levels.count, 2)
    for level in levels {
      XCTAssertEqual(level, toneRMS, accuracy: 0.005)
    }
  }

  func testAMonoClipUnderAStereoSongKeepsItsLevelOnBothChannels() async throws {
    let levels = try await mixedLevels(
      of: composition([[tone(channels: 1, level: toneLevel)], [tone(channels: 2, level: 0)]]))

    XCTAssertEqual(levels.count, 2)
    for level in levels {
      XCTAssertEqual(level, toneRMS, accuracy: 0.005)
    }
  }

  func testAStereoClipAfterAMonoClipKeepsItsLevel() async throws {
    let levels = try await mixedLevels(
      of: composition([[tone(channels: 1, level: 0), tone(channels: 2, level: toneLevel)]]),
      from: 1, to: 2)

    XCTAssertEqual(levels.count, 2)
    for level in levels {
      XCTAssertEqual(level, toneRMS, accuracy: 0.005)
    }
  }

  // MARK: - Helpers

  /// One second of a 440 Hz tone at [level] on every one of [channels], in a
  /// file removed after the test. Level 0 writes silence.
  private func tone(
    channels: AVAudioChannelCount, level: Float, sampleRate: Double = 44_100
  ) throws -> AVURLAsset {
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
    let asset = AVURLAsset(url: url)
    retained.append(asset)
    return asset
  }

  /// A composition with one audio track per entry of [tracks], each playing
  /// its assets one after another from the start, as the export lays the
  /// clips of a sequence on one track and every custom track on its own.
  private func composition(_ tracks: [[AVURLAsset]]) async throws -> AVMutableComposition {
    let composition = AVMutableComposition()
    retained.append(composition)
    for assets in tracks {
      let track = composition.addMutableTrack(
        withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)!
      var at = CMTime.zero
      for asset in assets {
        let source = try await asset.loadTracks(withMediaType: .audio)[0]
        let duration = try await asset.load(.duration)
        try track.insertTimeRange(
          CMTimeRange(start: .zero, duration: duration), of: source, at: at)
        at = CMTimeAdd(at, duration)
      }
    }
    return composition
  }

  private func format(of composition: AVComposition) async -> BitrateCappedExporter.AudioFormat {
    await BitrateCappedExporter.audioFormat(for: composition.tracks(withMediaType: .audio))
  }

  /// Mixes [composition] the way the bitrate-capped export reads it and
  /// returns the RMS of each channel of the mix between [start] and [end]
  /// seconds (its end without one), away from the edges.
  private func mixedLevels(
    of composition: AVComposition, from start: Double = 0, to end: Double? = nil
  ) async throws -> [Float] {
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
    let edge = Int(format.sampleRate / 10)
    let first = Int(start * format.sampleRate) + edge
    let last = min(frames, end.map { Int($0 * format.sampleRate) } ?? frames) - edge
    guard first < last else {
      XCTFail("The mix holds \(frames) frames, too few to measure")
      return []
    }
    return (0..<channels).map { channel in
      var sum = 0.0
      for frame in first..<last {
        let sample = Double(samples[frame * channels + channel]) / Double(Int16.max)
        sum += sample * sample
      }
      return Float(sqrt(sum / Double(last - first)))
    }
  }
}
