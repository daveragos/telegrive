import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:telegrive/features/backup/data/backup_controller.dart';
import 'package:telegrive/features/backup/data/backup_worker.dart';
import 'package:telegrive/features/backup/data/photo_access.dart';
import 'package:telegrive/features/drive/data/drive_session.dart';
import 'package:telegrive/features/drive/data/drive_sync.dart';
import 'package:telegrive/infrastructure/database/app_database.dart';
import 'package:telegrive/infrastructure/storage/preferences.dart';
import 'package:workmanager/workmanager.dart';

import 'support/fake_telegram.dart';

/// Android's scheduler, noting which jobs it was given.
class _Scheduler extends WorkmanagerPlatform {
  final List<String> armed = [];

  @override
  Future<void> registerOneOffTask(
    String uniqueName,
    String taskName, {
    Map<String, dynamic>? inputData,
    Duration? initialDelay,
    Constraints? constraints,
    ExistingWorkPolicy? existingWorkPolicy,
    BackoffPolicy? backoffPolicy,
    Duration? backoffPolicyDelay,
    String? tag,
    OutOfQuotaPolicy? outOfQuotaPolicy,
    ForegroundServiceConfig? foregroundServiceConfig,
    bool expedited = false,
  }) async => armed.add(uniqueName);
}

class _Backup extends BackupController {
  @override
  BackupState build() => const BackupState(phase: BackupPhase.upToDate);
}

class _Sync extends DriveSync {
  @override
  SyncState build() => const SyncState();

  @override
  Future<void> whenIdle() async {}
}

const _periodic = 'telegrive.backup-check';
const _trigger = 'telegrive.media-trigger';
const _backupRun = 'telegrive.backup-run';

/// The scheduled checks as Android runs them with the app closed: on an
/// engine with no activity, where photo_manager can count the photos but
/// fails when it is asked for the permission.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const photos = MethodChannel('com.fluttercandies/photo_manager');
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');

  late Directory support;
  late _Scheduler scheduler;
  late SharedPreferences shared;

  setUp(() {
    support = Directory.systemTemp.createTempSync('telegrive_check');
    messenger.setMockMethodCallHandler(pathProvider, (_) async => support.path);
    // The plugin picks its platform the first time it is made.
    Workmanager();
    WorkmanagerPlatform.instance = scheduler = _Scheduler();
    BackupWorker.supported = true;
    PhotoAccess.holds = (permission) => permission.endsWith('READ_MEDIA_IMAGES');
  });
  tearDown(() {
    BackupWorker.supported = null;
    PhotoAccess.holds = null;
    messenger
      ..setMockMethodCallHandler(photos, null)
      ..setMockMethodCallHandler(pathProvider, null);
    support.deleteSync(recursive: true);
  });

  /// A phone with backup on and [waiting] new photos, or a library that
  /// can't be counted when that is null.
  Future<void> phone({int? waiting = 3, Map<String, Object> stored = const {}}) async {
    messenger.setMockMethodCallHandler(
      photos,
      (call) async => switch (call.method) {
        'getAssetCount' when waiting != null => waiting,
        'getAssetPathList' => {'data': <Object>[]},
        _ => throw PlatformException(
          code: 'error',
          message: 'Attempt to invoke virtual method \'java.lang.Class '
              'java.lang.Object.getClass()\' on a null object reference',
        ),
      },
    );
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.setMockInitialValues({
      BackupPrefKeys.enabled: true,
      BackupPrefKeys.unattended: true,
      ...stored,
    });
    shared = await SharedPreferences.getInstance();
  }

  final morning = DateTime(2026, 12, 9, 9);
  DateTime? checked() => Preferences(shared).backgroundChecked;

  for (final task in [_periodic, _trigger]) {
    test('$task counts the new photos, hands them on and says so', () async {
      await phone();
      await BackupWorker.run(task, now: morning);
      // Arming the trigger again ends its run, so that comes last.
      expect(scheduler.armed, [_backupRun, if (task == _trigger) _trigger]);
      expect(shared.getInt(BackupPrefKeys.notifiedCount), 3);
      expect(checked(), morning);
    });
  }

  test('a refusal is a check that worked', () async {
    PhotoAccess.holds = (_) => false;
    await phone();
    await BackupWorker.run(_periodic, now: morning);
    expect(scheduler.armed, isEmpty);
    expect(shared.getInt(BackupPrefKeys.notifiedCount), isNull);
    expect(checked(), morning);
  });

  for (final (what, ask) in [
    ('the permission', () => PhotoAccess.holds = (_) => throw StateError('no context')),
    ('the count', () {}),
  ]) {
    test('not knowing $what is no check, and the next photo starts another', () async {
      ask();
      await phone(waiting: null);
      await expectLater(BackupWorker.run(_trigger, now: morning), throwsA(anything));
      expect(checked(), isNull);
      expect(shared.getInt(BackupPrefKeys.notifiedCount), isNull);
      expect(scheduler.armed, [_trigger]);
    });
  }

  test('nothing is looked at with backup off', () async {
    await phone(stored: {BackupPrefKeys.enabled: false});
    await BackupWorker.run(_periodic, now: morning);
    expect(checked(), isNull);
    expect(scheduler.armed, isEmpty);
  });

  test('a backup pass gets past the permission too', () async {
    await phone(
      stored: {
        BackupPrefKeys.mobileData: BackupMobileData.all.name,
        'full_sync_$testChatId': DateTime.now().millisecondsSinceEpoch,
      },
    );
    final db = AppDatabase(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(shared),
        appDatabaseProvider.overrideWithValue(db),
        driveSessionProvider.overrideWith(TestSession.new),
        driveSyncProvider.overrideWith(_Sync.new),
        backupControllerProvider.overrideWith(_Backup.new),
      ],
    );
    addTearDown(() async {
      container.dispose();
      await db.close();
    });
    Future<BackupState> pass() async {
      await container.read(backupControllerProvider.notifier).run();
      return container.read(backupControllerProvider);
    }

    expect((await pass()).error, isNull);
    expect((await pass()).phase, BackupPhase.upToDate);
    PhotoAccess.holds = (_) => false;
    expect((await pass()).phase, BackupPhase.needsPermission);
    PhotoAccess.holds = (_) => throw StateError('no context');
    expect((await pass()).phase, BackupPhase.stopped);
  });
}
