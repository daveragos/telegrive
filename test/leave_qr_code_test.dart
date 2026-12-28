import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:handy_tdlib/api.dart' as td;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:telegrive/features/auth/data/auth_controller.dart';
import 'package:telegrive/infrastructure/storage/preferences.dart';
import 'package:telegrive/infrastructure/telegram/telegram_client.dart';
import 'package:telegrive/infrastructure/telegram/telegram_exception.dart';

import 'support/fake_telegram.dart';

/// Telegram as TDLib has it: no number while a QR code waits to be scanned.
class _Telegram extends FakeTelegram {
  _Telegram() : super(signedIn: false);

  final sent = <td.TdFunction>[];

  void goes(td.AuthorizationState state) =>
      receive(td.UpdateAuthorizationState(authorizationState: state).toJson());

  @override
  Future<td.TdObject?> answer(td.TdFunction function) async {
    sent.add(function);
    if (function is td.LogOut) {
      scheduleMicrotask(() {
        goes(const td.AuthorizationStateLoggingOut());
        goes(const td.AuthorizationStateWaitPhoneNumber());
      });
    }
    if (function is td.SetAuthenticationPhoneNumber &&
        authState is! td.AuthorizationStateWaitPhoneNumber) {
      throw const TelegramException(400, 'Call to setAuthenticationPhoneNumber unexpected');
    }
    return const td.Ok();
  }
}

const _code = td.AuthorizationStateWaitOtherDeviceConfirmation(link: 'tg://login?token=a');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Telegram telegram;
  late ProviderContainer container;
  late AuthController auth;

  setUp(() async {
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.setMockInitialValues({});
    final shared = await SharedPreferences.getInstance();
    telegram = _Telegram();
    container = ProviderContainer(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(shared),
        telegramClientProvider.overrideWithValue(telegram),
      ],
    );
    auth = container.read(authControllerProvider.notifier);
    telegram.goes(const td.AuthorizationStateWaitPhoneNumber());
  });
  tearDown(() => container.dispose());

  test('going to the number from a code brings Telegram back to asking for one', () async {
    telegram.goes(_code);
    await auth.usePhoneNumber();
    expect(telegram.authState, isA<td.AuthorizationStateWaitPhoneNumber>());
    expect(container.read(authControllerProvider).startedSignIn, isTrue);
    await auth.submitPhone('+251 911 000 000');
    // Nobody was signed in, so no session is said to have ended.
    expect(container.read(preferencesProvider).sessionEndedAt, isNull);
  });

  test('a code that comes while a number is typed gives way to it', () async {
    await auth.usePhoneNumber();
    expect(telegram.sent.whereType<td.LogOut>(), isEmpty);
    telegram.goes(_code);
    await auth.submitPhone('+251911000000');
    expect(telegram.sent.last, isA<td.SetAuthenticationPhoneNumber>());
  });
}
