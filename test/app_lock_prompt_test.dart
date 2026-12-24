import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:telegrive/features/lock/data/app_lock.dart';
import 'package:telegrive/infrastructure/storage/preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const security = MethodChannel('telegrive/security');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  /// What Dart asked of Android, in order: the method, and the reason a
  /// check was asked with.
  late List<(String, Object?)> asked;

  /// Android says whether it checks the lock on a screen of its own
  /// ([ownScreen]; null for an Android that fails to say), and that screen
  /// answers [passes].
  void android({required bool? ownScreen, bool passes = true}) {
    messenger.setMockMethodCallHandler(security, (call) async {
      asked.add((call.method, call.arguments));
      switch (call.method) {
        case 'lockHasOwnScreen':
          if (ownScreen == null) throw PlatformException(code: 'failed');
          return ownScreen;
        case 'confirmLock':
          return passes;
        default:
          return null;
      }
    });
  }

  /// An app lock that is on, and so starts locked.
  Future<ProviderContainer> locked() async {
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.setMockInitialValues({'app_lock': true});
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(container.dispose);
    expect(container.read(appLockProvider).locked, isTrue);
    return container;
  }

  Iterable<(String, Object?)> checks() => asked.where((call) => call.$1 == 'confirmLock');

  setUp(() => asked = []);

  tearDown(() {
    messenger.setMockMethodCallHandler(security, null);
    debugDefaultTargetPlatformOverride = null;
  });

  group('Where Android checks the lock on a screen of its own', () {
    test('that screen is asked, with the reason, and its yes unlocks', () async {
      android(ownScreen: true);
      final container = await locked();

      expect(await container.read(appLockProvider.notifier).unlock(), isTrue);

      expect(checks(), [('confirmLock', 'Unlock Telegrive')]);
      expect(container.read(appLockProvider).locked, isFalse);
    });

    test('its no leaves the app locked, and nothing asks again by itself', () async {
      android(ownScreen: true, passes: false);
      final container = await locked();

      expect(await container.read(appLockProvider.notifier).unlock(), isFalse);

      expect(checks(), hasLength(1));
      expect(container.read(appLockProvider).locked, isTrue);
    });

    test('Android says so once, however often the lock is asked for', () async {
      android(ownScreen: true, passes: false);
      final lock = (await locked()).read(appLockProvider.notifier);

      await lock.unlock();
      await lock.unlock();

      expect(asked.where((call) => call.$1 == 'lockHasOwnScreen'), hasLength(1));
      expect(checks(), hasLength(2));
    });

    test('the app coming back from that screen does not count as leaving', () async {
      android(ownScreen: true);
      final container = await locked();
      final lock = container.read(appLockProvider.notifier);
      await lock.setAfter(LockAfter.immediately);

      final unlocking = lock.unlock();
      lock.didChangeAppLifecycleState(AppLifecycleState.paused);
      lock.didChangeAppLifecycleState(AppLifecycleState.resumed);

      expect(await unlocking, isTrue);
      expect(container.read(appLockProvider).locked, isFalse);
    });
  });

  group('Where the prompt is drawn over the app', () {
    test('Android\'s own screen is not asked', () async {
      android(ownScreen: false);
      final container = await locked();

      // No fingerprint plugin answers in a test, so the prompt fails.
      expect(await container.read(appLockProvider.notifier).unlock(), isFalse);

      expect(checks(), isEmpty);
      expect(container.read(appLockProvider).locked, isTrue);
    });

    test('nor is it when Android fails to say which it has', () async {
      android(ownScreen: null);
      await (await locked()).read(appLockProvider.notifier).unlock();
      expect(checks(), isEmpty);

      messenger.setMockMethodCallHandler(security, null);
      await (await locked()).read(appLockProvider.notifier).unlock();
      expect(checks(), isEmpty);
    });

    test('nor on an iPhone or a Mac, which are not asked which they have', () async {
      android(ownScreen: true);
      for (final platform in [TargetPlatform.iOS, TargetPlatform.macOS]) {
        debugDefaultTargetPlatformOverride = platform;
        await (await locked()).read(appLockProvider.notifier).unlock();
      }
      expect(asked.where((call) => call.$1 != 'setPrivateRecents'), isEmpty);
    });
  });
}
