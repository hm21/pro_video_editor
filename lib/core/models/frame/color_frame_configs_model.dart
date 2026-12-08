import 'frame_stream_configs_model.dart';

/// Configuration for streaming every frame of a video range as raw RGB.
///
/// Meant for analysis that needs color, such as checking a video for
/// flashing or saturated red: frames are decoded in one forward pass, turned
/// upright and scaled down to fit [outputSize], and delivered as 8-bit sRGB
/// without any image encoding.
class ColorFrameConfigs extends FrameStreamConfigs {
  /// Creates a [ColorFrameConfigs].
  ColorFrameConfigs({
    required super.video,
    required super.outputSize,
    super.startTime,
    super.endTime,
    super.maxFrameRate,
    super.maxParallelDecoders,
    super.id,
  });

  @override
  Map<String, dynamic> toMap() => {...super.toMap(), 'format': 'rgb'};
}
