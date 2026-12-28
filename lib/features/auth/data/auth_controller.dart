import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:handy_tdlib/api.dart' as td;

import '../../../core/platform/app_platform.dart';
import '../../../infrastructure/database/app_database.dart';
import '../../../infrastructure/storage/preferences.dart';
import '../../../infrastructure/telegram/telegram_client.dart';
import '../../../infrastructure/telegram/telegram_exception.dart';
import '../../backup/data/watched_folders.dart';
import '../../checkup/data/drive_checkup.dart';
import '../../drive/data/drive_session.dart';
import '../../offline/data/offline_sync.dart';
import '../../photos/data/photos_visibility.dart';
import '../../picker/data/picker_access.dart';
import '../../preview/data/pdf_block_cache.dart';
import '../../share/data/recent_destinations.dart';
import '../../takeout/data/takeout_import.dart';
import '../../transfers/data/transfer_queue.dart';
import '../../trash/data/pending_deletes.dart';

/// Whether TDLib is asking for an account to sign in: one of the steps of
/// signing in, from the phone number to the email code.
bool asksToSignIn(td.AuthorizationState? state) => switch (state) {
  td.AuthorizationStateWaitPhoneNumber() ||
  td.AuthorizationStateWaitOtherDeviceConfirmation() ||
  td.AuthorizationStateWaitCode() ||
  td.AuthorizationStateWaitPassword() ||
  td.AuthorizationStateWaitRegistration() ||
  td.AuthorizationStateWaitEmailAddress() ||
  td.AuthorizationStateWaitEmailCode() => true,
  _ => false,
};

/// Choices the person made on the sign-in screens that TDLib's state alone
/// can't express.
@immutable
class AuthUiState {
  const AuthUiState({this.startedSignIn = false, this.editingPhone = false});

  /// Past the welcome screen in this run of the app.
  final bool startedSignIn;

  /// Wants to type a phone number even though TDLib is showing a QR code or
  /// waiting for a code (to fix a typo, say).
  final bool editingPhone;

  AuthUiState copyWith({bool? startedSignIn, bool? editingPhone}) =>
      AuthUiState(
        startedSignIn: startedSignIn ?? this.startedSignIn,
        editingPhone: editingPhone ?? this.editingPhone,
      );
}

/// Sign-in actions. Each throws a [TelegramException] whose
/// `friendlyMessage` the screen shows as-is.
class AuthController extends Notifier<AuthUiState> {
  TelegramClient get _client => ref.read(telegramClientProvider);
  Preferences get _prefs => ref.read(preferencesProvider);

  /// How long an ended session's data stays on the phone, so signing back
  /// in soon after shows the drive at once.
  static const Duration keepsEndedSessionFor = Duration(days: 7);

  /// Set while [signOut] runs, so the log-out it asks for is not taken for
  /// a session ended from Telegram.
  bool _signingOut = false;

  @override
  AuthUiState build() {
    ref.listen<AsyncValue<td.AuthorizationState>>(
      authStateProvider,
      (_, next) => _onAuthState(next.value),
    );
    return const AuthUiState();
  }

  /// Any log-out ends opening the drive from the one saved when it last
  /// opened, so Home doesn't come back while TDLib starts again signed out.
  ///
  /// A log-out the person didn't ask for here is a session ended from
  /// Telegram: another device tapped Terminate, or the account's own
  /// sessions were cleared. Deletes still waiting out their Undo are
  /// dropped first, so none runs against a drive that has gone and marks
  /// files removed that are still in the channel. Then the drive closes,
  /// which stops the transfer queue and backup, and the moment is kept for
  /// Welcome to explain. The index stays for a week, so signing back in
  /// soon after opens the drive straight away; after that it is wiped, like
  /// a sign-out would have. The drive leaves Android's file picker at once,
  /// though, since the picker reads that index without asking anyone and an
  /// ended session is often a lost phone.
  void _onAuthState(td.AuthorizationState? state) {
    switch (state) {
      case td.AuthorizationStateLoggingOut():
        unawaited(ref.read(driveSnapshotProvider.notifier).clear());
        if (_signingOut) break;
        unawaited(_prefs.setSessionEndedAt(DateTime.now()));
        ref.read(pendingDeletesProvider.notifier).discardAll();
        unawaited(ref.read(pickerEnabledProvider.notifier).set(false));
        ref.read(driveSessionProvider.notifier).close();
      case td.AuthorizationStateReady():
        unawaited(_prefs.clearSessionEnded());
      case td.AuthorizationStateWaitPhoneNumber():
        final endedAt = _prefs.sessionEndedAt;
        if (endedAt != null &&
            DateTime.now().difference(endedAt) > keepsEndedSessionFor) {
          unawaited(wipeDeviceState());
        }
      default:
        break;
    }
  }

  void startSignIn() => state = state.copyWith(startedSignIn: true);

  void editPhone() => state = state.copyWith(editingPhone: true);

  void cancelEditPhone() => state = state.copyWith(editingPhone: false);

  /// Goes to the phone number from the QR code, wherever TDLib is: still
  /// waiting for a number, as when a computer has only just asked for a
  /// code, or already showing one, which it is brought back from.
  Future<void> usePhoneNumber() async {
    if (_client.authState is! td.AuthorizationStateWaitOtherDeviceConfirmation) {
      state = state.copyWith(startedSignIn: true, editingPhone: true);
      return;
    }
    state = state.copyWith(startedSignIn: true, editingPhone: false);
    try {
      await _leaveQrCode();
    } on TelegramException catch (e) {
      debugPrint('[Auth] Still at the QR code: $e');
      if (ref.mounted) state = state.copyWith(editingPhone: true);
    }
  }

  /// Brings TDLib from a QR code back to asking for a number. It takes none
  /// while a code waits to be scanned, and the one way back is to end the
  /// session that was never signed in and begin another.
  Future<void> _leaveQrCode() async {
    _signingOut = true;
    try {
      final asks = _client.updates
          .firstWhere(
            (update) =>
                update is td.UpdateAuthorizationState &&
                update.authorizationState is td.AuthorizationStateWaitPhoneNumber,
          )
          .timeout(
            const Duration(seconds: 30),
            onTimeout: () => throw const TelegramException(408, 'Request timeout'),
          );
      await _client.logOut();
      await asks;
    } finally {
      _signingOut = false;
    }
  }

  /// Asks for the QR code a computer opens sign-in on, scanned by a phone
  /// that has Telegram as Telegram Desktop's is. When none can be had,
  /// sign-in goes to the phone number instead. A switch to the number made
  /// while the code was on its way stands.
  Future<void> openWithQrCode() async {
    try {
      await _client.send<td.Ok>(
        const td.RequestQrCodeAuthentication(otherUserIds: []),
      );
    } catch (e) {
      debugPrint('[Auth] No QR code: $e');
      startSignIn();
    }
  }

  Future<void> submitPhone(String phone) async {
    final normalized = phone.replaceAll(RegExp(r'[^\d+]'), '');
    // A code asked for before the person went to the number may have come
    // while they typed it.
    if (_client.authState is td.AuthorizationStateWaitOtherDeviceConfirmation) {
      await _leaveQrCode();
    }
    await _client.send<td.Ok>(
      td.SetAuthenticationPhoneNumber(
        phoneNumber: normalized,
        settings: const td.PhoneNumberAuthenticationSettings(
          allowFlashCall: false,
          allowMissedCall: false,
          isCurrentPhoneNumber: false,
          hasUnknownPhoneNumber: false,
          allowSmsRetrieverApi: false,
          authenticationTokens: [],
        ),
      ),
    );
    state = state.copyWith(editingPhone: false);
  }

  Future<void> requestQrCode() async {
    await _client.send<td.Ok>(
      const td.RequestQrCodeAuthentication(otherUserIds: []),
    );
    state = state.copyWith(editingPhone: false);
  }

  Future<void> submitCode(String code) =>
      _client.send<td.Ok>(td.CheckAuthenticationCode(code: code.trim()));

  Future<void> resendCode() =>
      _client.send<td.Ok>(const td.ResendAuthenticationCode());

  Future<void> submitPassword(String password) =>
      _client.send<td.Ok>(td.CheckAuthenticationPassword(password: password));

  /// Drops a sign-in that reached the wrong account, one waiting for that
  /// account's password. Telegram ties the session to the account that
  /// took its QR code and turns away a new code as already accepted, so
  /// the session is ended and a new one starts at the number, or on a
  /// computer at a new QR code. The index of a drive this device had
  /// stays, as at any other step of signing in.
  Future<void> startOver() async {
    _signingOut = true;
    try {
      state = AuthUiState(startedSignIn: !AppPlatform.isDesktop);
      await _client.logOut();
    } finally {
      _signingOut = false;
    }
  }

  /// Signs out of Telegram and removes every local trace of the drive. The
  /// files themselves stay safe in the channel.
  Future<void> signOut() async {
    _signingOut = true;
    try {
      // Log out first: once TDLib leaves the ready state the app shows the
      // splash, so closing the drive afterwards can't bounce it back into
      // setup for the account that is leaving.
      await _client.logOut();
      await wipeDeviceState();
    } finally {
      _signingOut = false;
    }
  }

  /// Forgets everything this phone keeps about the drive, while the files
  /// stay in the channel. Whatever has to forget a drive (signing out, a
  /// session ended from Telegram, another account signing in) calls this
  /// instead of clearing stores itself, so there is one list of what a drive
  /// leaves on the phone.
  ///
  /// The sync checkpoints go with the index. Kept on their own, they would
  /// tell the next sign-in that the channel was already read, and it would
  /// open an empty drive and back every photo up again. They are cleared
  /// before the index, so a wipe cut short still ends in a full read. The
  /// note of a session ended from Telegram goes too, and so does which
  /// account the index belonged to: what both described is gone. So do
  /// when the drive was last checked and when its backed-up photos were
  /// last matched against the index, which were findings about this drive.
  ///
  /// Backup's records go with the rest of the database, so the note of when
  /// a pass last looked through the whole library goes too, with what it
  /// counted, and the next pass looks through everything again. So does what
  /// the background backup job last did, which was about this drive.
  ///
  /// Deletes still waiting out their Undo are dropped before anything
  /// else, so nothing is deleted once the drive has gone, from Telegram or
  /// from the phone over the Welcome screen. The drive saved for opening
  /// Home before Telegram answers goes with the session, so the next start
  /// waits for whoever signs in. What they would have deleted is
  /// still in the channel for the next sign-in. Files kept available offline
  /// go with the index that knew about them, or nothing would find them
  /// again, and so do the pages of PDFs read in the app, which are pieces of
  /// the drive's documents. So do changes made without a connection that
  /// haven't reached Telegram yet, as the question before signing out says.
  ///
  /// App settings (theme, app lock, Save memory, photo backup choices, Back
  /// up on its own included, the folders Photos keeps out, how much Free up
  /// space keeps on the phone, the player's last speed for audio and for
  /// video) and the drive channel remembered per account
  /// stay, and so do whether Telegrive has asked to post notifications,
  /// when a swiped-away backup reminder may come back, when the background
  /// check last ran and what Android calls this phone, which are about the
  /// phone. So do the
  /// monthly mobile data limit and what this period has used of it: they
  /// belong to the phone's data plan, and TDLib starts its counters over
  /// after a sign-out, so the use counted so far has to carry on. The 'Also
  /// delete from this phone' answer, Photos' Show for kept-out folders and
  /// Only over Wi-Fi for files kept offline don't: whoever signs in next
  /// starts with all three off. The chats files were
  /// last sent to go too, since they belong to the account that sent them,
  /// and so do the recent upload folders, and with them their targets in the
  /// system share sheet, so no folder name of this drive is left in other
  /// apps. The phone folders watched for new files go, and Android gets
  /// back the access to each, so no grant is left that nothing uses. When
  /// the phone's caches were last trimmed is forgotten as well,
  /// so the next drive to open trims them once straight away. The drive
  /// leaves Android's file picker, and the picker's bridge to the stream
  /// server goes with it, so whoever signs in next turns the picker on for
  /// their own drive. Anything new
  /// that the phone keeps per drive, whether a table, a preference or a
  /// file, adds its cleanup here.
  Future<void> wipeDeviceState() async {
    ref.read(pendingDeletesProvider.notifier).discardAll();
    ref.read(driveSessionProvider.notifier).close();
    await ref.read(driveSnapshotProvider.notifier).clear();
    final prefs = ref.read(preferencesProvider);
    for (final chatId in prefs.syncedChatIds) {
      await prefs.forgetChannel(chatId);
    }
    await prefs.clearSessionEnded();
    await prefs.clearLastUserId();
    await prefs.clearCheckupLastRun();
    await prefs.clearBackupVerified();
    await prefs.forgetBackupFullScan();
    await prefs.forgetBackgroundRun();
    await prefs.setDeletePhoneCopyToo(false);
    await prefs.setOfflineWifiOnly(false);
    await prefs.forgetRecentSendChats();
    await prefs.forgetCacheSweptAt();
    await ref.read(pickerEnabledProvider.notifier).set(false);
    await deletePickerBridge();
    ref.invalidate(checkupLastRunProvider);
    ref.invalidate(revealHiddenProvider);
    ref.invalidate(offlineSyncProvider);
    await ref.read(recentDestinationsProvider.notifier).clear();
    await ref.read(watchedFoldersProvider.notifier).forgetAll();
    await ref.read(takeoutImportProvider.notifier).forgetAll();
    await ref.read(appDatabaseProvider).clearAll();
    await _deleteOfflineCopies();
    await deletePdfBlockCache();
    // A wipe that outlives the controller has no sign-in screens to reset.
    if (ref.mounted) state = const AuthUiState();
  }

  /// A copy that can't be deleted now stays behind rather than stopping the
  /// rest of the sign-out.
  static Future<void> _deleteOfflineCopies() async {
    try {
      final offline = await TransferQueue.offlineDirectory();
      if (await offline.exists()) await offline.delete(recursive: true);
    } catch (e) {
      debugPrint('[Auth] Could not delete the offline copies: $e');
    }
  }
}

final authControllerProvider = NotifierProvider<AuthController, AuthUiState>(
  AuthController.new,
);
