import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:permission_handler/permission_handler.dart';
import 'package:material_ui/material_ui.dart';
import 'package:just_audio/just_audio.dart';
import 'package:audio_service/audio_service.dart';
import 'package:path_provider/path_provider.dart';
import 'package:saf/saf.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

part 'models/track.dart';
part 'screens/player_screen.dart';
part 'widgets/player_widgets.dart';

late WlpAudioHandler wlpAudioHandler;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  wlpAudioHandler = await AudioService.init<WlpAudioHandler>(
    builder: WlpAudioHandler.new,
    config: const AudioServiceConfig(
      androidNotificationChannelId: 'com.wlp.music.audio',
      androidNotificationChannelName: 'WLP Music',
      androidNotificationOngoing: true,
    ),
  );

  runApp(const WlpMusicApp());
}

/// Media-session bridge. Android transport buttons are routed to the
/// playlist/navigation implementation owned by PlayerScreen.
class WlpAudioHandler extends BaseAudioHandler {
  Future<void> Function()? onPlay;
  Future<void> Function()? onPause;
  Future<void> Function()? onStop;
  Future<void> Function()? onNext;
  Future<void> Function()? onPrevious;

  void publishTrack(MediaItem item) => mediaItem.add(item);

  void publishPlayerState({
    required bool playing,
    required ProcessingState processingState,
    required Duration position,
    required Duration bufferedPosition,
    required double speed,
    required bool hasPlaylist,
  }) {
    final controls = <MediaControl>[
      if (hasPlaylist) MediaControl.skipToPrevious,
      playing ? MediaControl.pause : MediaControl.play,
      MediaControl.stop,
      if (hasPlaylist) MediaControl.skipToNext,
    ];
    playbackState.add(PlaybackState(
      controls: controls,
      systemActions: const {
        MediaAction.seek,
        MediaAction.seekForward,
        MediaAction.seekBackward
      },
      androidCompactActionIndices: hasPlaylist ? const [0, 1, 3] : const [0],
      processingState: _mapProcessingState(processingState),
      playing: playing,
      updatePosition: position,
      bufferedPosition: bufferedPosition,
      speed: speed,
    ));
  }

  AudioProcessingState _mapProcessingState(ProcessingState state) {
    switch (state) {
      case ProcessingState.idle:
        return AudioProcessingState.idle;
      case ProcessingState.loading:
        return AudioProcessingState.loading;
      case ProcessingState.buffering:
        return AudioProcessingState.buffering;
      case ProcessingState.ready:
        return AudioProcessingState.ready;
      case ProcessingState.completed:
        return AudioProcessingState.completed;
    }
  }

  @override
  Future<void> play() async => await onPlay?.call();
  @override
  Future<void> pause() async => await onPause?.call();
  @override
  Future<void> stop() async => await onStop?.call();
  @override
  Future<void> skipToNext() async => await onNext?.call();
  @override
  Future<void> skipToPrevious() async => await onPrevious?.call();
}

const Color lime = Color(0xFF9CFF38);
const Color frame = Color(0xFF555568);
const Color blueSelect = Color(0xFF071CDB);

const _audioExtensions = {
  'mp3',
  'wav',
  'flac',
  'aac',
  'm4a',
  'ogg',
  'wma',
  'opus',
  'amr',
  'aiff',
  'aif',
  'ape',
  '3gp',
  'mp4',
};

class WlpMusicApp extends StatelessWidget {
  const WlpMusicApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'WLP Music',
        debugShowCheckedModeBanner: false,
        theme: ThemeData.dark().copyWith(
          scaffoldBackgroundColor: const Color(0xFF171722),
          splashColor: lime.withValues(alpha: .12),
          highlightColor: lime.withValues(alpha: .08),
        ),
        home: const PlayerScreen(),
      );
}
