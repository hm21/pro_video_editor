// ignore_for_file: public_member_api_docs, sort_constructors_first
import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'package:pro_video_editor/core/models/image/timeline_keyframe_model.dart'
    show sortTimelineKeyframes;
import 'package:pro_video_editor/core/platform/photo_library_video.dart'
    show isPhotoLibraryUrl;
import 'package:pro_video_editor/core/utils/video_effect_frames.dart';
import 'package:pro_video_editor/pro_video_editor.dart';
import 'package:pro_video_editor/shared/utils/parser/double_parser.dart';
import 'package:pro_video_editor/shared/utils/parser/int_parser.dart';
import '../../../shared/utils/unique_task_id.dart';

/// A model describing settings for rendering or exporting a video.
///
/// Includes input video data (a single track of clips or a layered
/// composition), optional overlays, transformations, color filters, audio
/// options, and output format.
class VideoRenderData {
  /// Creates a [VideoRenderData] with the given parameters.
  ///
  /// **Important:** You must provide exactly one of [videoSegments] or
  /// [composition].
  /// - Use [videoSegments] for concatenating one or more videos into one track,
  ///   each with their own trim settings
  /// - Use [composition] for multiple layered tracks that overlap in time or
  ///   space (picture-in-picture, side-by-side, grid)
  VideoRenderData({
    String? id,
    this.qualityConfig,
    this.outputFormat = VideoOutputFormat.mp4,
    this.videoSegments,
    this.composition,
    this.imageLayers,
    this.transform,
    this.enableAudio = true,
    this.trimToCommonTrackEnd = false,
    this.preserveSourceFrameTiming = false,
    this.startTime,
    this.endTime,
    this.colorFilters = const [],
    this.effects = const [],
    this.customEffects = const [],
    this.audioTracks = const [],
    this.blur,
    this.chromaKey,
    this.bitrate,
    this.maxFrameRate,
    this.constantFrameRate,
    this.maxLoudness,
    this.shouldOptimizeForNetworkUse = false,
    this.toneMapHdrToSdr = false,
    this.imageBytesWithCropping = false,
  }) : id = id ?? uniqueTaskId(),
       assert(
         (videoSegments != null ? 1 : 0) + (composition != null ? 1 : 0) == 1,
         'You must provide exactly one of videoSegments or composition',
       ),
       assert(
         videoSegments == null || videoSegments.isNotEmpty,
         'videoSegments must not be empty if provided',
       ),
       assert(
         startTime == null || endTime == null || startTime < endTime,
         'startTime must be before endTime',
       ),
       assert(
         blur == null || blur >= 0,
         '[blur] must be greater than or equal to 0',
       ),
       assert(
         bitrate == null || bitrate > 0,
         '[bitrate] must be greater than 0',
       ),
       assert(
         maxFrameRate == null || maxFrameRate > 0,
         '[maxFrameRate] must be greater than 0',
       ),
       assert(
         constantFrameRate == null || constantFrameRate > 0,
         '[constantFrameRate] must be greater than 0',
       ),
       assert(
         constantFrameRate == null || maxFrameRate == null,
         '[constantFrameRate] and [maxFrameRate] cannot both be set',
       ),
       assert(
         constantFrameRate == null || !preserveSourceFrameTiming,
         '[constantFrameRate] and [preserveSourceFrameTiming] cannot both be '
         'set',
       ),
       assert(
         maxLoudness == null || (maxLoudness >= -70 && maxLoudness <= 0),
         '[maxLoudness] must be between -70 and 0 LUFS',
       ),
       assert(
         _everyKeyHasABackground(composition, chromaKey, videoSegments),
         'A [chromaKey] without a background needs something underneath to '
         'show through, and videoSegments is a single track with nothing '
         'below it — H.264/HEVC carry no alpha, so the keyed area would be '
         'flattened to black. Set chromaKey.backgroundColor or '
         'chromaKey.backgroundImage, or use composition and put the keyed '
         'clip on a layer above another one. Pass '
         'backgroundColor: Color(0xFF000000) if you really do want black.',
       );

  /// Whether every key that can reach the single-track path has a background.
  ///
  /// Checks the per-segment keys as well as the global one: they are resolved
  /// as `segment → global`, so a transparent key set on a single [VideoSegment]
  /// is flattened to black exactly like a transparent global one. The layered
  /// path is exempt — there a lower [VideoLayer] is what shows through.
  static bool _everyKeyHasABackground(
    VideoComposition? composition,
    ChromaKey? chromaKey,
    List<VideoSegment>? videoSegments,
  ) {
    if (composition != null) return true;
    if (chromaKey != null && chromaKey.isTransparent) return false;
    return videoSegments?.every((segment) {
          final key = segment.chromaKey;
          return key == null || !key.isTransparent;
        }) ??
        true;
  }

  /// Creates a [VideoRenderData] with a predefined quality preset.
  ///
  /// This factory constructor simplifies video export by providing common
  /// quality configurations. The preset automatically sets the appropriate
  /// bitrate and resolution.
  ///
  /// Example:
  /// ```dart
  /// var model = VideoRenderData.withQualityPreset(
  ///   videoSegments: [VideoSegment(video: EditorVideo.asset('assets/v.mp4'))],
  ///   qualityPreset: VideoQualityPreset.p1080,
  ///   outputFormat: VideoOutputFormat.mp4,
  /// );
  /// ```
  ///
  /// You can override the preset's resolution by providing a custom
  /// [transform] with scale or crop settings. The bitrate from the preset
  /// will still be used unless explicitly overridden with [bitrateOverride].
  factory VideoRenderData.withQualityPreset({
    List<VideoSegment>? videoSegments,
    VideoComposition? composition,
    required VideoQualityPreset qualityPreset,
    VideoOutputFormat outputFormat = VideoOutputFormat.mp4,
    List<ImageLayer> imageLayers = const [],
    ExportTransform? transform,
    bool enableAudio = true,
    bool trimToCommonTrackEnd = false,
    bool preserveSourceFrameTiming = false,
    Duration? startTime,
    Duration? endTime,
    double? blur,
    ChromaKey? chromaKey,
    int? bitrateOverride,
    int? maxFrameRate,
    int? constantFrameRate,
    double? maxLoudness,
    List<ColorFilter> colorFilters = const [],
    List<VideoEffect> effects = const [],
    List<CustomVideoEffect> customEffects = const [],
    List<VideoAudioTrack> audioTracks = const [],
    bool shouldOptimizeForNetworkUse = false,
    bool toneMapHdrToSdr = false,
    bool imageBytesWithCropping = false,
    String? id,
  }) {
    final qualityConfig = VideoQualityConfig.fromPreset(qualityPreset);

    return VideoRenderData(
      id: id,
      outputFormat: outputFormat,
      videoSegments: videoSegments,
      composition: composition,
      imageLayers: imageLayers,
      transform: transform,
      enableAudio: enableAudio,
      trimToCommonTrackEnd: trimToCommonTrackEnd,
      preserveSourceFrameTiming: preserveSourceFrameTiming,
      startTime: startTime,
      endTime: endTime,
      blur: blur,
      chromaKey: chromaKey,
      bitrate: bitrateOverride ?? qualityConfig.bitrate,
      maxFrameRate: maxFrameRate,
      constantFrameRate: constantFrameRate,
      maxLoudness: maxLoudness,
      colorFilters: colorFilters,
      effects: effects,
      customEffects: customEffects,
      audioTracks: audioTracks,
      qualityConfig: qualityConfig,
      shouldOptimizeForNetworkUse: shouldOptimizeForNetworkUse,
      toneMapHdrToSdr: toneMapHdrToSdr,
      imageBytesWithCropping: imageBytesWithCropping,
    );
  }

  /// Unique ID for the task, useful when running multiple tasks at once.
  final String id;

  /// Configuration class that defines video quality parameters.
  final VideoQualityConfig? qualityConfig;

  /// The target format for the exported video.
  final VideoOutputFormat outputFormat;

  /// A list of video clips to be concatenated into a single output video.
  ///
  /// Each clip can have its own start and end time for trimming. The clips
  /// will be joined in the order they appear in the list.
  ///
  /// **Note:** Exactly one of [videoSegments] or [composition] must be
  /// provided. Use this field for a single track of concatenated clips, and
  /// [composition] when layers overlap in time or space.
  ///
  /// A [ClipTransition] on the **last (or only)** segment wraps back into the
  /// first segment, making the track loop seamlessly (e.g. a dissolve on a
  /// single segment cross-dissolves on restart). See [VideoSegment.transition].
  ///
  /// **Example:**
  /// ```dart
  /// videoSegments: [
  ///   VideoSegment(
  ///     video: EditorVideo.file('video1.mp4'),
  ///     startTime: Duration(seconds: 0),
  ///     endTime: Duration(seconds: 5),
  ///   ),
  ///   VideoSegment(video: EditorVideo.file('video2.mp4')),
  /// ]
  /// ```
  final List<VideoSegment>? videoSegments;

  /// A multi-layer composition for spatially arranging several videos.
  ///
  /// Use this to place videos next to each other, in a grid, or as
  /// picture-in-picture overlays. Each [VideoLayer] is a track with its own
  /// time-ordered clips; layers are composited bottom-to-top.
  ///
  /// **Note:** Exactly one of [videoSegments] or [composition] must be
  /// provided. Use [videoSegments] for a single track of concatenated clips,
  /// and [composition] when layers overlap in time or space.
  final VideoComposition? composition;

  /// A list of image layers with timing information for overlaying on the video
  final List<ImageLayer>? imageLayers;

  /// Transformation settings like resize, rotation, offset, and flipping.
  ///
  /// Used to control how the video or image is positioned and modified during
  /// export.
  final ExportTransform? transform;

  /// Whether to include audio in the exported video.
  ///
  /// **Default**: `true`
  final bool enableAudio;

  /// Whether to end each clip where both of its tracks still have content.
  ///
  /// A source asset's audio and video tracks routinely end tens of
  /// milliseconds apart, because capture and export stop them independently.
  /// The export then spans the longer track and ends on missing audio or a
  /// frozen frame — the seam a looping player replays every cycle. Enabling
  /// this cuts each clip back to the earlier of the two ends.
  ///
  /// It shortens the export by the mismatch, so leave it off when a clip is
  /// meant to outlast its own audio (stop motion held past a short sound).
  /// A gap beyond 500ms is treated as content rather than a track-end
  /// mismatch and is left alone.
  ///
  /// Honoured on Apple platforms only, and ignored when [composition] is set —
  /// the layered path builds its own timeline, where shortening one clip would
  /// shift every layer placed after it. Android decides its per-track output
  /// lengths in `Media3 Transformer` and has no equivalent clamp.
  ///
  /// **Default**: `false`
  final bool trimToCommonTrackEnd;

  /// Optional start time for trimming the entire composition across all
  /// segments.
  ///
  /// Measured after each segment's [VideoSegment.playbackSpeed] or
  /// [VideoSegment.speedRamp] is applied. The trimmed result is the timeline
  /// [audioTracks] are placed on.
  final Duration? startTime;

  /// Optional end time for trimming the entire composition across all
  /// segments.
  ///
  /// Measured after each segment's [VideoSegment.playbackSpeed] or
  /// [VideoSegment.speedRamp] is applied.
  final Duration? endTime;

  /// A list of color filters with optional time ranges.
  ///
  /// Each filter applies a color matrix to the video, optionally
  /// restricted to a specific time range.
  final List<ColorFilter> colorFilters;

  /// Visual effects such as glitch or pixelate, with optional time ranges.
  ///
  /// Applied to the video right before [colorFilters], so a filter colors the
  /// distorted picture, and never to [imageLayers]. Where effects overlap in
  /// time they are combined; see [VideoEffectFrame.merge].
  ///
  /// With [imageBytesWithCropping] left `false`, iOS and macOS apply them
  /// after [transform]'s crop and Android before it, so an effect's sizes are
  /// measured against a different frame when both are set. A
  /// [VideoEffect.shapeMask] is measured on the frame before the crop on
  /// every platform.
  ///
  /// **Note:** Ignored on Web, Windows and Linux.
  final List<VideoEffect> effects;

  /// Effects the app implements itself, in native code registered under each
  /// effect's [CustomVideoEffect.id].
  ///
  /// They run first, on the oriented frame and in list order, before
  /// [effects] and [colorFilters]. See [CustomVideoEffect].
  ///
  /// **Note:** Android, iOS and macOS render them; iOS and macOS not yet
  /// together with a [composition].
  final List<CustomVideoEffect> customEffects;

  /// A list of audio tracks with optional time ranges.
  ///
  /// Each track adds audio to the video, optionally restricted to a specific
  /// time range of the exported, trimmed video (see [VideoAudioTrack]).
  final List<VideoAudioTrack> audioTracks;

  /// Amount of blur to apply.
  ///
  /// Higher values result in a stronger blur effect.
  final double? blur;

  /// Removes a solid-colored background ("green screen") from the video.
  ///
  /// Applies to every clip that does not carry its own key: a
  /// [VideoSegment.chromaKey] overrides this, and inside a [composition] a
  /// [VideoLayer.chromaKey] sits between the two. They are never merged.
  ///
  /// Keying runs on the original source colors, so it happens before
  /// [colorFilters] and [blur].
  ///
  /// See [ChromaKey] for how the key is tuned and what the removed area
  /// becomes. Note that a key without a background is only meaningful with
  /// [composition] — see the assert on this constructor.
  ///
  /// **Note:** Ignored on Web, Windows and Linux.
  final ChromaKey? chromaKey;

  /// The maximum bitrate of the video in bits per second.
  ///
  /// This is an upper limit, not a target: when a simple export (a single
  /// clip with no edits) already fits the cap (within a small tolerance) it
  /// is copied losslessly over the fast path (Android transmux / Apple
  /// passthrough) and keeps its own lower bitrate. Anything above the cap —
  /// or any edited/multi-clip export — is re-encoded so the output honors
  /// the cap.
  ///
  /// When `null` (default), no cap is applied and the fast path or platform
  /// preset decides the output bitrate.
  ///
  /// **WARNING Android:** Not all devices support CBR (Constant Bitrate) mode.
  /// If unsupported, the encoder may silently fall back to VBR
  /// (Variable Bitrate), and the actual bitrate may be constrained by
  /// device-specific minimum and maximum limits.
  final int? bitrate;

  /// Caps the frame rate (frames per second) of the exported video.
  ///
  /// This is an upper limit, not a target: when the source plays faster than
  /// [maxFrameRate], frames are dropped to bring it down (e.g. a 60 fps source
  /// capped at `30` is exported at 30 fps). A source that is already at or
  /// below the cap is left untouched.
  ///
  /// Lowering the frame rate reduces the encoding workload and output file
  /// size. When `null` (default), the source frame rate is preserved.
  ///
  /// **Note:** Ignored on Web, Windows and Linux.
  final int? maxFrameRate;

  /// Puts every frame of the exported video on a grid of [constantFrameRate]
  /// frames per second, counted from its start, with no step of the grid
  /// left without a frame up to the end of the video.
  ///
  /// On Android each frame shows the last source frame that starts before the
  /// next one does: what a player paused just before that moment shows. A
  /// source frame a little off the grid keeps a frame of its own, and a frame
  /// the source lacks is filled by the one before it, up to the end of its
  /// clip. On iOS and macOS each frame shows the source frame on screen at
  /// its start.
  ///
  /// Use it when image layers, effects or color filters are timed to the
  /// frames of a fixed frame rate, such as a drawing shown for a single
  /// frame: on the grid, every frame of it is exactly one exported frame.
  /// Camera recordings on Android run at a variable frame rate, with frames a
  /// few milliseconds off the grid and gaps where a frame was dropped, so
  /// without it a layer timed to one frame can show on none or on two.
  ///
  /// When `null` (default), Android keeps the source's frame times, while iOS
  /// and macOS render on a grid of 30 fps or the source's frame rate, if
  /// higher. Set at most one of [maxFrameRate] and [constantFrameRate]: a
  /// release build with both renders at the constant frame rate. With
  /// [preserveSourceFrameTiming], the render fails on iOS and macOS.
  ///
  /// **Note:** Ignored on Web, Windows and Linux.
  final int? constantFrameRate;

  /// Derives iOS/macOS composition frame times from the source video track.
  ///
  /// Use this when every source picture and its timestamp must survive effects,
  /// including fractional or variable frame rates. Defaults to `false`, leaving
  /// the renderer's ordinary fixed composition clock unchanged.
  ///
  /// On iOS/macOS this requires exactly one forward video segment at its
  /// original speed, without transitions, speed ramps, a layered composition,
  /// [maxFrameRate] or [constantFrameRate]. Unsupported combinations fail the
  /// render.
  /// Other platforms ignore this option.
  final bool preserveSourceFrameTiming;

  /// The loudest the exported audio may be, in LUFS.
  ///
  /// The render measures the integrated loudness of the exported mix as
  /// ITU-R BS.1770 defines it and, when the mix is louder than
  /// [maxLoudness], turns all of it down by the same gain until it sits at
  /// [maxLoudness]. A mix at or below it, or less than 0.1 LU above it, is
  /// exported as it is: the render never turns audio up. `-14` is the level
  /// most streaming platforms play at.
  ///
  /// The gain comes after the limiter that keeps boosted clips and audio
  /// tracks below -1 dBFS, so it lowers the peaks along with the level and
  /// cannot clip. On iOS and macOS the render reads the mix once before
  /// encoding it and lowers it while encoding. On Android it measures the
  /// encoded audio and, only when it is too loud, encodes the audio once
  /// more at the lower level, copying the video as it is.
  ///
  /// Measuring reads the whole audio a second time, which adds to the
  /// export time. When `null` (default), the audio keeps its level. Ignored
  /// when [enableAudio] is `false`.
  ///
  /// **Note:** Ignored on Web, Windows and Linux.
  final double? maxLoudness;

  /// Whether to optimize the video for network streaming (fast start).
  ///
  /// When `true`, the video metadata (moov atom) is moved to the beginning
  /// of the file, enabling progressive playback/streaming in browsers and
  /// media players.
  ///
  /// This fixes the "mdat before moov" issue where the video index is at
  /// the END of the file instead of the beginning, preventing browsers from
  /// streaming progressively.
  ///
  /// **Default**: `false`
  ///
  /// **Recommended:** Keep this `true` for videos intended for web playback
  /// or streaming. Set it to `false` if file size or encoding speed is
  /// more critical than streaming capability.
  final bool shouldOptimizeForNetworkUse;

  /// Whether to convert an HDR source (HLG or PQ, usually 10-bit HEVC) to
  /// SDR, so the export is 8-bit BT.709 in the codec of [outputFormat].
  ///
  /// **Android:** without it an HDR source stays HDR, and since H.264 cannot
  /// carry HDR, an [VideoOutputFormat.mp4] export of it comes out as 10-bit
  /// HEVC. With it the export tone-maps while it renders, in the same pass
  /// as the trim and scale, so only the exported range is decoded: through
  /// OpenGL where the GPU supports `GL_EXT_YUV_target`, otherwise through the
  /// decoder (Android 12 and later, on devices whose decoder can). A device
  /// with neither fails the render.
  ///
  /// A render that converts its 10-bit HEVC sources beforehand anyway still
  /// does so, in a pass of its own over the whole file: one with several
  /// clips, a color filter, blur, chroma key, effect, image layer or layer
  /// mask. So does one with a reversed clip or an overlap transition.
  ///
  /// An SDR source is left as it is, and still copied where nothing changes.
  ///
  /// **iOS, macOS:** ignored, an H.264 export of an HDR source is already
  /// SDR there.
  ///
  /// **Default**: `false`
  final bool toneMapHdrToSdr;

  /// Whether to apply cropping to the image overlay along with the video.
  ///
  /// When `false` (default), the [imageLayers] overlays are scaled to match
  /// the **final** video dimensions (after cropping). The overlay covers the
  /// entire output frame.
  ///
  /// When `true`, the [imageLayers] overlays are scaled to match the
  /// **original** video dimensions (before cropping), and then the same crop
  /// is applied to both the video and the overlay together. This is useful
  /// when the overlay contains elements that should be cropped in sync with
  /// the video content.
  ///
  /// **Default**: `false`
  ///
  /// **Example:**
  /// - `false`: Overlay stretches to fill the cropped output
  /// - `true`: Overlay is cropped together with the video
  final bool imageBytesWithCropping;

  /// Returns a [Stream] of [ProgressModel] objects that provides updates on
  /// the progress of the video rendering process associated with this model's
  /// [id].
  ///
  /// The stream is obtained from the [ProVideoEditor] singleton instance and
  /// is specific to the current video's identifier.
  Stream<ProgressModel> get progressStream {
    return ProVideoEditor.instance.progressStreamById(id);
  }

  /// Converts the model into a serializable map.
  Future<Map<String, dynamic>> toAsyncMap() async {
    var transform = this.transform ?? const ExportTransform();

    double? scaleX = transform.scaleX;
    double? scaleY = transform.scaleY;

    // Exact output canvas size (with contain-fit letterboxing) requested via a
    // custom quality resolution. Resolved natively, mutually exclusive with the
    // scale path below.
    int? outputWidth;
    int? outputHeight;

    // Handle quality config
    if (qualityConfig != null && scaleX == null && scaleY == null) {
      final resolution = qualityConfig!.resolution;
      if (videoSegments != null &&
          qualityConfig!.preset == VideoQualityPreset.custom &&
          resolution != null) {
        // A custom resolution is treated as the literal output size: the video
        // is scaled to fit inside it (preserving aspect ratio) and centered,
        // with black padding filling the rest. Presets keep the aspect-
        // preserving scale below so they don't force content onto their canvas.
        outputWidth = resolution.width.round();
        outputHeight = resolution.height.round();
      } else {
        final targetVideo =
            (videoSegments != null && videoSegments!.isNotEmpty
                ? videoSegments!.first.video
                : null) ??
            composition?.layers.first.clips.first.video;
        if (targetVideo != null) {
          final meta = await ProVideoEditor.instance.getMetadata(targetVideo);
          final originalResolution = meta.resolution;
          final targetResolution = resolution ?? originalResolution;
          final sx = targetResolution.width / originalResolution.width;
          final sy = targetResolution.height / originalResolution.height;
          final scale = sx < sy ? sx : sy;
          scaleX = scale;
          scaleY = scale;
        }
      }
    }

    // Convert video clips to map format.
    List<Map<String, dynamic>>? videoSegmentsMaps;
    if (videoSegments != null) {
      videoSegmentsMaps = await Future.wait(
        videoSegments!.map((clip) => clip.toAsyncMap()),
      );
    }

    final colorFilterMaps = colorFilters
        .map(
          (f) => {
            'matrix': f.matrix,
            'startUs': f.startTime?.inMicroseconds,
            'endUs': f.endTime?.inMicroseconds,
          },
        )
        .toList();

    // The native renderers get each effect as a table of frames to play back,
    // so what an effect looks like is defined here and nowhere else. Only its
    // fades and its strength curve they work out per frame themselves, as the
    // preview does.
    final effectMaps = [
      for (final effect in effects)
        if (videoEffectIsDrawn(effect))
          if (effect.triggers.isEmpty)
            {
              'startUs': effect.startTime?.inMicroseconds,
              'endUs': effect.endTime?.inMicroseconds,
              'frameRate': videoEffectFrameRate,
              'stride': VideoEffectFrame.stride,
              'frames': Float64List.fromList(
                bakeVideoEffectFrames(
                  effect.type,
                  effect.intensity,
                  params: effect.params,
                ),
              ),
              ..._fadeMap(effect),
              ..._strengthCurveMap(effect),
              ..._shapeMaskMap(effect),
            }
          else
            ?_triggeredEffectMap(effect),
    ];

    final audioTrackMaps = await Future.wait(
      audioTracks.map(
        (t) async => {
          'path': await _audioTrackPath(t.path),
          'volume': t.volume,
          'playbackSpeed': t.playbackSpeed,
          'speedRamp': t.speedRamp?.toChannelSteps(),
          'loop': t.loop,
          'audioStartUs': t.audioStartTime?.inMicroseconds,
          'audioEndUs': t.audioEndTime?.inMicroseconds,
          'startUs': t.startTime?.inMicroseconds,
          'endUs': t.endTime?.inMicroseconds,
          'fadeInUs': t.fadeInDuration.inMicroseconds,
          'fadeOutUs': t.fadeOutDuration.inMicroseconds,
          'equalizer': t.equalizer?.toMap(),
          if (t.volumeCurve case final curve? when !curve.isFlat)
            'volumeCurve': curve.toChannelData(),
        },
      ),
    );

    final imageLayerMaps = imageLayers == null
        ? <Map<String, dynamic>>[]
        : await Future.wait(
            imageLayers!.map(
              (layer) async => {
                // A file-backed layer image travels as a path and is opened
                // only while it is decoded; see
                // [EditorLayerImage.toChannelSource].
                ...await layer.image.toChannelSource(
                  pathKey: 'imagePath',
                  dataKey: 'imageData',
                ),
                'startUs': layer.startTime?.inMicroseconds,
                'endUs': layer.endTime?.inMicroseconds,
                'x': layer.offset?.dx.toInt(),
                'y': layer.offset?.dy.toInt(),
                'width': layer.size?.width,
                'height': layer.size?.height,
                'rotation': layer.rotation,
                'loop': layer.loop,
                'animationOffsetUs': layer.animationOffset.inMicroseconds,
                'animations': layer.animations.map((a) => a.toMap()).toList(),
                'animationStartUs': layer.animationStartTime?.inMicroseconds,
                'animationEndUs': layer.animationEndTime?.inMicroseconds,
                'censor': layer.censor?.toMap(),
                'audioVisualizer': layer.audioVisualizer?.toChannelMap(),
                'blendMode': layer.blendMode.name,
                // A stretched layer has no placement for keyframes to move.
                'keyframes': layer.offset == null
                    ? const <Map<String, dynamic>>[]
                    : sortTimelineKeyframes(
                        layer.keyframes,
                      ).map((k) => k.toMap()).toList(),
                'keyframeClock': layer.keyframeClock
                    .map((p) => p.toMap())
                    .toList(),
                'shapeMask': layer.shapeMask?.toMap(),
                'frames': await Future.wait(
                  layer.frames.map((frame) => frame.toChannelMap()),
                ),
                'glass': layer.glass?.toMap(),
              },
            ),
          );

    return {
      ...transform.toMap(),
      'id': id,
      'videoClips': videoSegmentsMaps,
      'composition': composition != null
          ? await composition!.toAsyncMap()
          : null,
      'imageLayers': imageLayerMaps,
      'colorFilters': colorFilterMaps,
      'effects': effectMaps,
      'customEffects': customEffects.map((e) => e.toChannelMap()).toList(),
      'audioTracks': audioTrackMaps,
      'enableAudio': enableAudio,
      'trimToCommonTrackEnd': trimToCommonTrackEnd,
      'outputFormat': outputFormat.name,
      'blur': blur,
      'chromaKey': await chromaKey?.toAsyncMap(),
      // Fall back to the quality config's bitrate when no explicit bitrate is
      // set, so a `qualityConfig` used on its own is still applied.
      'bitrate': bitrate ?? qualityConfig?.bitrate,
      'maxFrameRate': maxFrameRate,
      'constantFrameRate': constantFrameRate,
      'maxLoudness': maxLoudness,
      'preserveSourceFrameTiming': preserveSourceFrameTiming,
      'scaleX': scaleX,
      'scaleY': scaleY,
      'outputWidth': outputWidth,
      'outputHeight': outputHeight,
      // Global trim across the whole timeline (for videoSegments and
      // compositions).
      'startUs': startTime?.inMicroseconds,
      'endUs': endTime?.inMicroseconds,
      'shouldOptimizeForNetworkUse': shouldOptimizeForNetworkUse,
      'toneMapHdrToSdr': toneMapHdrToSdr,
      'imageBytesWithCropping': imageBytesWithCropping,
    };
  }

  /// Creates a copy with updated values.
  VideoRenderData copyWith({
    String? id,
    VideoQualityConfig? qualityConfig,
    VideoOutputFormat? outputFormat,
    List<VideoSegment>? videoSegments,
    VideoComposition? composition,
    List<ImageLayer>? imageLayers,
    ExportTransform? transform,
    bool? enableAudio,
    bool? trimToCommonTrackEnd,
    Duration? startTime,
    Duration? endTime,
    List<ColorFilter>? colorFilters,
    List<VideoEffect>? effects,
    List<CustomVideoEffect>? customEffects,
    List<VideoAudioTrack>? audioTracks,
    double? blur,
    ChromaKey? chromaKey,
    int? bitrate,
    int? maxFrameRate,
    int? constantFrameRate,
    double? maxLoudness,
    bool? preserveSourceFrameTiming,
    bool? shouldOptimizeForNetworkUse,
    bool? toneMapHdrToSdr,
    bool? imageBytesWithCropping,
  }) {
    return VideoRenderData(
      id: id ?? this.id,
      qualityConfig: qualityConfig ?? this.qualityConfig,
      outputFormat: outputFormat ?? this.outputFormat,
      videoSegments: videoSegments ?? this.videoSegments,
      composition: composition ?? this.composition,
      imageLayers: imageLayers ?? this.imageLayers,
      transform: transform ?? this.transform,
      enableAudio: enableAudio ?? this.enableAudio,
      trimToCommonTrackEnd: trimToCommonTrackEnd ?? this.trimToCommonTrackEnd,
      startTime: startTime ?? this.startTime,
      endTime: endTime ?? this.endTime,
      colorFilters: colorFilters ?? this.colorFilters,
      effects: effects ?? this.effects,
      customEffects: customEffects ?? this.customEffects,
      audioTracks: audioTracks ?? this.audioTracks,
      blur: blur ?? this.blur,
      chromaKey: chromaKey ?? this.chromaKey,
      bitrate: bitrate ?? this.bitrate,
      maxFrameRate: maxFrameRate ?? this.maxFrameRate,
      constantFrameRate: constantFrameRate ?? this.constantFrameRate,
      maxLoudness: maxLoudness ?? this.maxLoudness,
      preserveSourceFrameTiming:
          preserveSourceFrameTiming ?? this.preserveSourceFrameTiming,
      shouldOptimizeForNetworkUse:
          shouldOptimizeForNetworkUse ?? this.shouldOptimizeForNetworkUse,
      toneMapHdrToSdr: toneMapHdrToSdr ?? this.toneMapHdrToSdr,
      imageBytesWithCropping:
          imageBytesWithCropping ?? this.imageBytesWithCropping,
    );
  }

  /// What the native renderers open an audio track from: the file a photo
  /// library `ph://` URL resolves to, like [EditorVideo.content], or else
  /// [path] as it is, which Android also reads a `content://` URI from.
  static Future<String> _audioTrackPath(String path) async {
    if (!isPhotoLibraryUrl(path)) return path;
    return EditorVideo.content(path).contentOrSafeFilePath();
  }

  /// [effect]'s map for the native renderers when it has triggers, or `null`
  /// when none of them fires.
  ///
  /// Its table covers every trigger step from the effect's start until the
  /// last hit has played, and its window ends there too, so the renderers,
  /// which repeat a table once it runs out, never play a hit twice.
  static Map<String, dynamic>? _triggeredEffectMap(VideoEffect effect) {
    final start = effect.startTime ?? Duration.zero;
    final steps = videoEffectTriggerSteps(
      effect.triggers,
      start: start,
      end: effect.endTime,
    );
    if (steps.isEmpty) return null;
    final length = videoEffectTriggeredLengthOf(effect.type, steps);
    // The first microsecond past the table, rounded up: the renderers floor a
    // time to its step, so every microsecond before it still falls in the
    // table, as it does for the preview.
    final tableEnd =
        start +
        Duration(
          microseconds:
              (length * Duration.microsecondsPerSecond +
                  videoEffectTriggerFrameRate -
                  1) ~/
              videoEffectTriggerFrameRate,
        );
    final end = effect.endTime;
    return {
      'startUs': start.inMicroseconds,
      'endUs': (end != null && end < tableEnd ? end : tableEnd).inMicroseconds,
      'frameRate': videoEffectTriggerFrameRate,
      'stride': VideoEffectFrame.stride,
      'frames': bakeTriggeredVideoEffectFrames(
        effect.type,
        effect.intensity,
        steps,
        params: effect.params,
      ),
      ..._fadeMap(effect),
      ..._strengthCurveMap(effect),
      ..._shapeMaskMap(effect),
    };
  }

  /// [effect]'s mask for the native renderers, or nothing without one, so an
  /// effect without a mask is sent as it was before masks existed.
  ///
  /// The renderers combine the effects with the same mask and the same start
  /// into one picture (see [VideoEffect.shapeMask]), which the mask's
  /// keyframes are timed from.
  static Map<String, dynamic> _shapeMaskMap(VideoEffect effect) => {
    if (effect.shapeMask case final mask?) 'shapeMask': mask.toMap(),
  };

  /// [effect]'s fades for the native renderers, or nothing without fades, so
  /// an effect without them is sent as it was before they existed.
  ///
  /// The renderers fade every frame by `VideoEffect.fadeAt`'s arithmetic over
  /// the effect's own window: from its start to `fadeEndUs`, its `endTime`, or
  /// to the end of the rendered video where that is `null`. A triggered
  /// effect's `endUs` is where its table ends, which is why the end is sent
  /// on its own.
  static Map<String, dynamic> _fadeMap(VideoEffect effect) {
    assert(
      !effect.fadeIn.isNegative && !effect.fadeOut.isNegative,
      'fadeIn and fadeOut must not be negative',
    );
    if (effect.fadeIn <= Duration.zero && effect.fadeOut <= Duration.zero) {
      return const {};
    }
    return {
      'fadeInUs': effect.fadeIn.inMicroseconds,
      'fadeOutUs': effect.fadeOut.inMicroseconds,
      'fadeEndUs': effect.endTime?.inMicroseconds,
    };
  }

  /// [effect]'s strength curve for the native renderers, as
  /// `VideoEffectStrengthCurve.toChannelData` lays it out, or nothing when it
  /// has none or one that keeps it at full strength, so such an effect is
  /// sent as it was before curves existed.
  ///
  /// The renderers scale every frame by the curve's share at the frame's time,
  /// on the same timeline as `startUs`, exactly as `VideoEffect.strengthAt`
  /// works it out, and multiply it with the fades.
  static Map<String, dynamic> _strengthCurveMap(VideoEffect effect) {
    final curve = effect.strengthCurve;
    if (curve == null || curve.points.isEmpty || curve.isFlat) {
      return const {};
    }
    return {'strengthCurve': curve.toChannelData()};
  }

  Map<String, dynamic> toMap() {
    return <String, dynamic>{
      'id': id,
      'qualityConfig': qualityConfig?.toMap(),
      'outputFormat': outputFormat.name,
      'videoSegments': videoSegments?.map((x) => x.toMap()).toList(),
      'composition': composition?.toMap(),
      'imageLayers': imageLayers?.map((x) => x.toMap()).toList(),
      'transform': transform?.toMap(),
      'enableAudio': enableAudio,
      'trimToCommonTrackEnd': trimToCommonTrackEnd,
      'startTime': startTime?.inMicroseconds,
      'endTime': endTime?.inMicroseconds,
      'colorFilters': colorFilters.map((x) => x.toMap()).toList(),
      'effects': effects.map((x) => x.toMap()).toList(),
      'customEffects': customEffects.map((x) => x.toMap()).toList(),
      'audioTracks': audioTracks.map((x) => x.toMap()).toList(),
      'blur': blur,
      'chromaKey': chromaKey?.toMap(),
      'bitrate': bitrate,
      'maxFrameRate': maxFrameRate,
      'constantFrameRate': constantFrameRate,
      'maxLoudness': maxLoudness,
      'preserveSourceFrameTiming': preserveSourceFrameTiming,
      'shouldOptimizeForNetworkUse': shouldOptimizeForNetworkUse,
      'toneMapHdrToSdr': toneMapHdrToSdr,
      'imageBytesWithCropping': imageBytesWithCropping,
    };
  }

  factory VideoRenderData.fromMap(Map<String, dynamic> map) {
    return VideoRenderData(
      id: map['id'] as String,
      qualityConfig: map['qualityConfig'] != null
          ? VideoQualityConfig.fromMap(
              map['qualityConfig'] as Map<String, dynamic>,
            )
          : null,
      outputFormat: VideoOutputFormat.values.byName(
        map['outputFormat'] as String,
      ),
      videoSegments: map['videoSegments'] != null
          ? List<VideoSegment>.from(
              (map['videoSegments'] as List).map<VideoSegment>(
                (x) => VideoSegment.fromMap(x as Map<String, dynamic>),
              ),
            )
          : null,
      composition: map['composition'] != null
          ? VideoComposition.fromMap(map['composition'] as Map<String, dynamic>)
          : null,
      imageLayers: map['imageLayers'] != null
          ? List<ImageLayer>.from(
              (map['imageLayers'] as List).map<ImageLayer>(
                (x) => ImageLayer.fromMap(x as Map<String, dynamic>),
              ),
            )
          : null,
      transform: map['transform'] != null
          ? ExportTransform.fromMap(map['transform'] as Map<String, dynamic>)
          : null,
      enableAudio: map['enableAudio'] as bool,
      trimToCommonTrackEnd: map['trimToCommonTrackEnd'] as bool? ?? false,
      startTime: map['startTime'] != null
          ? Duration(microseconds: safeParseInt(map['startTime']))
          : null,
      endTime: map['endTime'] != null
          ? Duration(microseconds: safeParseInt(map['endTime']))
          : null,
      colorFilters: List<ColorFilter>.from(
        (map['colorFilters'] as List).map<ColorFilter>(
          (x) => ColorFilter.fromMap(x as Map<String, dynamic>),
        ),
      ),
      effects: map['effects'] != null
          ? List<VideoEffect>.from(
              (map['effects'] as List).map<VideoEffect>(
                (x) => VideoEffect.fromMap(x as Map<String, dynamic>),
              ),
            )
          : const [],
      customEffects: map['customEffects'] != null
          ? List<CustomVideoEffect>.from(
              (map['customEffects'] as List).map<CustomVideoEffect>(
                (x) => CustomVideoEffect.fromMap(x as Map<String, dynamic>),
              ),
            )
          : const [],
      audioTracks: List<VideoAudioTrack>.from(
        (map['audioTracks'] as List).map<VideoAudioTrack>(
          (x) => VideoAudioTrack.fromMap(x as Map<String, dynamic>),
        ),
      ),
      blur: tryParseDouble(map['blur']),
      chromaKey: map['chromaKey'] != null
          ? ChromaKey.fromMap(map['chromaKey'] as Map<String, dynamic>)
          : null,
      bitrate: map['bitrate'] != null ? safeParseInt(map['bitrate']) : null,
      preserveSourceFrameTiming: map['preserveSourceFrameTiming'] == true,
      maxFrameRate: map['maxFrameRate'] != null
          ? safeParseInt(map['maxFrameRate'])
          : null,
      constantFrameRate: map['constantFrameRate'] != null
          ? safeParseInt(map['constantFrameRate'])
          : null,
      maxLoudness: tryParseDouble(map['maxLoudness']),
      shouldOptimizeForNetworkUse: map['shouldOptimizeForNetworkUse'] as bool,
      toneMapHdrToSdr: map['toneMapHdrToSdr'] == true,
      imageBytesWithCropping: map['imageBytesWithCropping'] as bool,
    );
  }

  String toJson() => json.encode(toMap());

  factory VideoRenderData.fromJson(String source) =>
      VideoRenderData.fromMap(json.decode(source) as Map<String, dynamic>);

  @override
  String toString() {
    return 'VideoRenderData(id: $id, '
        'qualityConfig: $qualityConfig, '
        'outputFormat: $outputFormat, '
        'videoSegments: $videoSegments, '
        'composition: $composition, '
        'imageLayers: $imageLayers, '
        'transform: $transform, '
        'enableAudio: $enableAudio, '
        'trimToCommonTrackEnd: $trimToCommonTrackEnd, '
        'startTime: $startTime, '
        'endTime: $endTime, '
        'colorFilters: $colorFilters, '
        'effects: $effects, '
        'customEffects: $customEffects, '
        'audioTracks: $audioTracks, '
        'blur: $blur, '
        'chromaKey: $chromaKey, '
        'bitrate: $bitrate, '
        'maxFrameRate: $maxFrameRate, '
        'constantFrameRate: $constantFrameRate, '
        'maxLoudness: $maxLoudness, '
        'preserveSourceFrameTiming: $preserveSourceFrameTiming, '
        'shouldOptimizeForNetworkUse: $shouldOptimizeForNetworkUse, '
        'toneMapHdrToSdr: $toneMapHdrToSdr, '
        'imageBytesWithCropping: $imageBytesWithCropping)';
  }

  @override
  bool operator ==(covariant VideoRenderData other) {
    if (identical(this, other)) return true;

    return other.id == id &&
        other.qualityConfig == qualityConfig &&
        other.outputFormat == outputFormat &&
        listEquals(other.videoSegments, videoSegments) &&
        other.composition == composition &&
        listEquals(other.imageLayers, imageLayers) &&
        other.transform == transform &&
        other.enableAudio == enableAudio &&
        other.trimToCommonTrackEnd == trimToCommonTrackEnd &&
        other.startTime == startTime &&
        other.endTime == endTime &&
        listEquals(other.colorFilters, colorFilters) &&
        listEquals(other.effects, effects) &&
        listEquals(other.customEffects, customEffects) &&
        listEquals(other.audioTracks, audioTracks) &&
        other.blur == blur &&
        other.chromaKey == chromaKey &&
        other.bitrate == bitrate &&
        other.maxFrameRate == maxFrameRate &&
        other.constantFrameRate == constantFrameRate &&
        other.maxLoudness == maxLoudness &&
        other.preserveSourceFrameTiming == preserveSourceFrameTiming &&
        other.shouldOptimizeForNetworkUse == shouldOptimizeForNetworkUse &&
        other.toneMapHdrToSdr == toneMapHdrToSdr &&
        other.imageBytesWithCropping == imageBytesWithCropping;
  }

  @override
  int get hashCode {
    return id.hashCode ^
        qualityConfig.hashCode ^
        outputFormat.hashCode ^
        videoSegments.hashCode ^
        composition.hashCode ^
        imageLayers.hashCode ^
        transform.hashCode ^
        enableAudio.hashCode ^
        trimToCommonTrackEnd.hashCode ^
        startTime.hashCode ^
        endTime.hashCode ^
        colorFilters.hashCode ^
        effects.hashCode ^
        customEffects.hashCode ^
        audioTracks.hashCode ^
        blur.hashCode ^
        chromaKey.hashCode ^
        bitrate.hashCode ^
        maxFrameRate.hashCode ^
        constantFrameRate.hashCode ^
        maxLoudness.hashCode ^
        preserveSourceFrameTiming.hashCode ^
        shouldOptimizeForNetworkUse.hashCode ^
        toneMapHdrToSdr.hashCode ^
        imageBytesWithCropping.hashCode;
  }
}

/// Supported video output formats for export.
enum VideoOutputFormat {
  /// MPEG-4 Part 14, widely supported.
  mp4,

  /// mov format.
  ///
  /// Only supported on macos and ios.
  mov,
}
