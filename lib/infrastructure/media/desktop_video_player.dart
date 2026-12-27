import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

/// How long mpv waits for a server to send something. Telegram can need a
/// while to begin sending a file or to go on after a seek, and mpv's own
/// five seconds would call that a failure.
const Duration mpvPatience = Duration(seconds: 60);

/// Has [player] wait [mpvPatience] for what it opens from an address. Asked
/// before it opens anything.
Future<void> waitForTelegram(Player player) async {
  final mpv = player.platform;
  if (mpv is NativePlayer) {
    await mpv.setProperty('network-timeout', '${mpvPatience.inSeconds}');
  }
}

/// Plays the video_player package's videos through mpv on a computer: it
/// plays what the phones' players don't (mkv, HEVC and the like), and is the
/// only player Windows and Linux have.
class DesktopVideoPlayer extends VideoPlayerPlatform {
  DesktopVideoPlayer({@visibleForTesting this._open = MpvVideo.new});

  final VideoEngine Function() _open;
  final Map<int, _Playing> _playing = {};
  int _next = 1;

  /// The code of the error for a video whose first bytes never came, which
  /// another try may put right.
  static const String late = 'late';

  /// Whether [error] says that.
  static bool cameLate(Object? error) => error is PlatformException && error.code == late;

  static void register() {
    MediaKit.ensureInitialized();
    VideoPlayerPlatform.instance = DesktopVideoPlayer();
  }

  @override
  Future<void> init() async {
    for (final id in _playing.keys.toList()) {
      await dispose(id);
    }
  }

  @override
  Future<int?> create(DataSource dataSource) async {
    final address = switch (dataSource.sourceType) {
      DataSourceType.asset =>
        'asset:///${dataSource.package == null ? '' : 'packages/${dataSource.package}/'}'
            '${dataSource.asset}',
      _ => dataSource.uri ?? (throw ArgumentError('A video needs an address')),
    };
    final id = _next++;
    final playing = _playing[id] = _Playing(_open());
    playing.begin();
    await playing.engine.open(address, dataSource.httpHeaders);
    return id;
  }

  @override
  Future<void> dispose(int playerId) async => _playing.remove(playerId)?.dispose();

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) =>
      _playing[playerId]?.events.stream ?? (throw StateError('No video $playerId'));

  @override
  Future<void> setLooping(int playerId, bool looping) async =>
      _playing[playerId]?.engine.setLooping(looping);

  @override
  Future<void> play(int playerId) async => _playing[playerId]?.engine.play();

  @override
  Future<void> pause(int playerId) async => _playing[playerId]?.engine.pause();

  @override
  Future<void> setVolume(int playerId, double volume) async =>
      _playing[playerId]?.engine.setVolume(volume);

  @override
  Future<void> seekTo(int playerId, Duration position) async =>
      _playing[playerId]?.engine.seek(position);

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async =>
      _playing[playerId]?.engine.setSpeed(speed);

  @override
  Future<Duration> getPosition(int playerId) async =>
      _playing[playerId]?.engine.position ?? Duration.zero;

  @override
  Widget buildView(int playerId) =>
      _playing[playerId]?.engine.view() ?? (throw StateError('No video $playerId'));

  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async {}
}

/// What [DesktopVideoPlayer] plays a video with. Tests give their own.
abstract interface class VideoEngine {
  /// Its length and size, once both are known. A recording has no size.
  Stream<({Duration length, Size size})> get ready;
  Stream<bool> get playing;
  Stream<bool> get ended;
  Stream<bool> get waiting;
  Stream<Duration> get buffered;
  Stream<String> get problems;
  Duration get position;

  Future<void> open(String address, Map<String, String> headers);
  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration to);
  Future<void> setLooping(bool on);
  Future<void> setVolume(double volume);
  Future<void> setSpeed(double speed);
  Widget view();
  Future<void> dispose();
}

/// One video, and what is told of it. Nothing but a failure to open is told
/// before it is ready.
class _Playing {
  _Playing(this.engine) {
    _heard.addAll([
      engine.ready.listen((video) {
        if (_ready) return;
        _ready = true;
        _patience.cancel();
        _tell(
          VideoEvent(
            eventType: VideoEventType.initialized,
            duration: video.length,
            size: video.size,
          ),
        );
        for (final event in _held) {
          _tell(event);
        }
        _held.clear();
      }),
      engine.playing.listen(
        (on) => _say(
          VideoEvent(eventType: VideoEventType.isPlayingStateUpdate, isPlaying: on),
        ),
      ),
      engine.ended.listen((on) {
        if (on) _say(VideoEvent(eventType: VideoEventType.completed));
      }),
      engine.waiting.listen(
        (on) => _say(
          VideoEvent(eventType: on ? VideoEventType.bufferingStart : VideoEventType.bufferingEnd),
        ),
      ),
      engine.buffered.listen(
        (to) => _say(
          VideoEvent(
            eventType: VideoEventType.bufferingUpdate,
            buffered: [DurationRange(Duration.zero, to)],
          ),
        ),
      ),
      engine.problems.listen(_failed),
    ]);
  }

  final VideoEngine engine;

  /// Holds what is told until somebody listens.
  final StreamController<VideoEvent> events = StreamController<VideoEvent>();
  final List<StreamSubscription<Object?>> _heard = [];
  final List<VideoEvent> _held = [];
  bool _ready = false;
  bool _over = false;

  late final Timer _patience = Timer(
    mpvPatience + const Duration(seconds: 15),
    () => _fail(DesktopVideoPlayer.late, 'Nothing came'),
  );

  void _tell(VideoEvent event) {
    if (!events.isClosed) events.add(event);
  }

  void _say(VideoEvent event) => _ready ? _tell(event) : _held.add(event);

  void _fail(String code, String message) {
    if (_over || events.isClosed) return;
    _over = true;
    _patience.cancel();
    events.addError(PlatformException(code: code, message: message));
  }

  void _failed(String problem) {
    if (_ready) {
      if (!events.isClosed) events.addError(PlatformException(code: '', message: problem));
    } else if (problem.startsWith('Failed to open')) {
      _fail(DesktopVideoPlayer.late, problem);
    } else if (problem.startsWith('Failed to recognize') || problem.startsWith('No video or audio')) {
      _fail('unreadable', problem);
    } else {
      // A complaint on the way to opening, which it may well still do.
      debugPrint('[Video] $problem');
    }
  }

  /// Starts counting how long it takes to open.
  void begin() => _patience;

  Future<void> dispose() async {
    _over = true;
    _patience.cancel();
    for (final subscription in _heard) {
      await subscription.cancel();
    }
    await engine.dispose();
    // Nobody may ever have listened, and then closing never ends.
    unawaited(events.close());
  }
}

/// A video played by mpv, drawn into a texture.
class MpvVideo implements VideoEngine {
  MpvVideo() {
    _picture = VideoController(_player);
  }

  final Player _player = Player();
  late final VideoController _picture;

  @override
  late final Stream<({Duration length, Size size})> ready = _whenReady();

  Stream<({Duration length, Size size})> _whenReady() {
    late final StreamController<({Duration length, Size size})> out;
    final heard = <StreamSubscription<Object?>>[];
    Size? size;
    void look() {
      final length = _player.state.duration;
      if (size case final size? when length > Duration.zero && !out.isClosed) {
        out.add((length: length, size: size));
      }
    }

    out = StreamController(
      onListen: () => heard.addAll([
        _player.stream.duration.listen((_) => look()),
        _player.stream.videoParams.listen((params) {
          final (width, height) = (params.dw ?? 0, params.dh ?? 0);
          if (width > 0 && height > 0) size = Size(width.toDouble(), height.toDouble());
          look();
        }),
        _player.stream.tracks.listen((tracks) {
          // Of each kind there are always two that stand for "auto" and
          // "none", so with only those it is a recording.
          if (tracks.video.length == 2 && tracks.audio.length > 2) size = Size.zero;
          look();
        }),
      ]),
      onCancel: () async {
        for (final subscription in heard) {
          await subscription.cancel();
        }
      },
    );
    return out.stream;
  }

  @override
  Stream<bool> get playing => _player.stream.playing;
  @override
  Stream<bool> get ended => _player.stream.completed;
  @override
  Stream<bool> get waiting => _player.stream.buffering;
  @override
  Stream<Duration> get buffered => _player.stream.buffer;
  @override
  Stream<String> get problems => _player.stream.error;
  @override
  Duration get position => _player.state.position;

  @override
  Future<void> open(String address, Map<String, String> headers) async {
    await waitForTelegram(_player);
    await _player.open(Media(address, httpHeaders: headers), play: false);
  }

  @override
  Future<void> play() => _player.play();
  @override
  Future<void> pause() => _player.pause();
  @override
  Future<void> seek(Duration to) => _player.seek(to);
  @override
  Future<void> setLooping(bool on) =>
      _player.setPlaylistMode(on ? PlaylistMode.single : PlaylistMode.none);
  @override
  Future<void> setVolume(double volume) => _player.setVolume(volume * 100);
  @override
  Future<void> setSpeed(double speed) => _player.setRate(speed);

  @override
  Widget view() => Video(
    key: ValueKey(_picture),
    controller: _picture,
    wakelock: false,
    controls: NoVideoControls,
    fill: const Color(0x00000000),
    pauseUponEnteringBackgroundMode: false,
    resumeUponEnteringForegroundMode: false,
  );

  @override
  Future<void> dispose() => _player.dispose();
}
