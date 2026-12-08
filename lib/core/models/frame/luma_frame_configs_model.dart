import 'frame_stream_configs_model.dart';

/// Configuration for streaming every frame of a video range as raw luma.
///
/// Meant for motion analysis such as `VideoStabilizationAnalyzer`: frames are
/// decoded in one forward pass, turned upright and scaled down to fit
/// [outputSize], and delivered as 8-bit grayscale without any image
/// encoding.
class LumaFrameConfigs extends FrameStreamConfigs {
  /// Creates a [LumaFrameConfigs].
  LumaFrameConfigs({
    required super.video,
    required super.outputSize,
    super.startTime,
    super.endTime,
    super.maxFrameRate,
    super.maxParallelDecoders,
    super.id,
  });
}
