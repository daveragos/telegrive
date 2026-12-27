import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:telegrive/infrastructure/media/desktop_video_player.dart';
import 'package:video_player/video_player.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

/// An engine that shows nothing and says what the test has it say.
class _Engine implements VideoEngine {
  static final made = <_Engine>[];

  _Engine() {
    made.add(this);
  }

  final readySays = StreamController<({Duration length, Size size})>.broadcast();
  final playingSays = StreamController<bool>.broadcast();
  final endedSays = StreamController<bool>.broadcast();
  final waitingSays = StreamController<bool>.broadcast();
  final bufferedSays = StreamController<Duration>.broadcast();
  final problemSays = StreamController<String>.broadcast();
  String? opened;
  double volume = 1;
  bool disposed = false;

  @override
  Duration position = Duration.zero;

  @override
  Stream<({Duration length, Size size})> get ready => readySays.stream;
  @override
  Stream<bool> get playing => playingSays.stream;
  @override
  Stream<bool> get ended => endedSays.stream;
  @override
  Stream<bool> get waiting => waitingSays.stream;
  @override
  Stream<Duration> get buffered => bufferedSays.stream;
  @override
  Stream<String> get problems => problemSays.stream;

  @override
  Future<void> open(String address, Map<String, String> headers) async => opened = address;
  @override
  Future<void> play() async => playingSays.add(true);
  @override
  Future<void> pause() async => playingSays.add(false);
  @override
  Future<void> seek(Duration to) async => position = to;
  @override
  Future<void> setLooping(bool on) async {}
  @override
  Future<void> setVolume(double value) async => volume = value;
  @override
  Future<void> setSpeed(double speed) async {}
  @override
  Widget view() => const SizedBox.expand();
  @override
  Future<void> dispose() async => disposed = true;
}

void main() {
  late VideoPlayerPlatform before;
  setUp(() {
    before = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = DesktopVideoPlayer(open: _Engine.new);
    _Engine.made.clear();
  });
  tearDown(() => VideoPlayerPlatform.instance = before);

  /// Opens a video as the player's page does, and says how that ended.
  Future<(VideoPlayerController, List<Object?>)> open(WidgetTester tester) async {
    final controller = VideoPlayerController.networkUrl(Uri.parse('http://127.0.0.1/film.mkv'));
    final outcome = <Object?>[];
    unawaited(controller.initialize().then((_) => outcome.add('ready'), onError: outcome.add));
    await tester.pump();
    return (controller, outcome);
  }

  /// Lets go of a video. What that waits for ends outside the test's clock.
  Future<void> close(WidgetTester tester, VideoPlayerController controller) async {
    unawaited(controller.dispose());
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 2)));
      await tester.pump();
    }
  }

  const film = (length: Duration(hours: 2), size: Size(1920, 1080));

  testWidgets('a film that takes its time still opens', (tester) async {
    final (controller, outcome) = await open(tester);
    final engine = _Engine.made.single;
    expect(engine.opened, 'http://127.0.0.1/film.mkv');
    await tester.pump(const Duration(seconds: 50));
    expect(outcome, isEmpty);

    engine.readySays.add(film);
    await tester.pump();
    expect(outcome, ['ready']);
    expect(controller.value.duration, film.length);
    expect(controller.value.size, film.size);

    await controller.play();
    await tester.pump();
    expect(controller.value.isPlaying, isTrue);
    engine.waitingSays.add(true);
    await tester.pump();
    expect(controller.value.isBuffering, isTrue);
    await controller.pause();
    engine.endedSays.add(true);
    await tester.pump();
    expect(controller.value.isCompleted, isTrue);
    await close(tester, controller);
    expect(engine.disposed, isTrue);
  });

  testWidgets('one that never comes says so, and can be tried again', (tester) async {
    final (controller, outcome) = await open(tester);
    _Engine.made.single.problemSays.add('Failed to open http://127.0.0.1/film.mkv.');
    await tester.pump();
    expect(DesktopVideoPlayer.cameLate(outcome.single), isTrue);
    await close(tester, controller);

    final (again, second) = await open(tester);
    _Engine.made.last.readySays.add(film);
    await tester.pump();
    expect(second, ['ready']);
    await close(tester, again);
  });

  testWidgets('one nothing is ever heard of ends too', (tester) async {
    final (controller, outcome) = await open(tester);
    await tester.pump(mpvPatience + const Duration(seconds: 16));
    expect(DesktopVideoPlayer.cameLate(outcome.single), isTrue);
    await close(tester, controller);
  });

  testWidgets('a file mpv can\'t read is not late, and a small complaint is nothing', (
    tester,
  ) async {
    final (controller, outcome) = await open(tester);
    _Engine.made.single.problemSays.add('Could not set up hardware decoding.');
    await tester.pump();
    expect(outcome, isEmpty);
    _Engine.made.single.problemSays.add('Failed to recognize file format.');
    await tester.pump();
    expect(outcome.single, isA<PlatformException>());
    expect(DesktopVideoPlayer.cameLate(outcome.single), isFalse);
    await close(tester, controller);
  });

  testWidgets('one closed while it opens leaves nothing behind', (tester) async {
    final (controller, outcome) = await open(tester);
    await close(tester, controller);
    await tester.pump(const Duration(minutes: 3));
    expect(_Engine.made.single.disposed, isTrue);
    expect(outcome, isEmpty);
  });
}
