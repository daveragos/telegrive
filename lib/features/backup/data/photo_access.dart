import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:jni/jni.dart';
import 'package:jni_flutter/jni_flutter.dart';
import 'package:photo_manager/photo_manager.dart';

/// Whether Telegrive may see the phone's photos, asked without showing
/// anything, from the app or from a job that runs while it is closed.
///
/// On Android, photo_manager answers only on an engine that has an
/// activity, and a job's engine has none. The application's context is
/// there on both, so Android is asked through that.
abstract final class PhotoAccess {
  /// Any one of these lets photos be read: the first on Android 12 and
  /// older, the next two from Android 13, and the last when the person
  /// chose which photos to show, from Android 14. A version that doesn't
  /// know one of them answers that it isn't held.
  static const List<String> _permissions = [
    'android.permission.READ_EXTERNAL_STORAGE',
    'android.permission.READ_MEDIA_IMAGES',
    'android.permission.READ_MEDIA_VIDEO',
    'android.permission.READ_MEDIA_VISUAL_USER_SELECTED',
  ];

  /// PackageManager.PERMISSION_GRANTED.
  static const int _granted = 0;

  static bool Function(String permission)? _holds;

  /// Tests answer for Android here.
  @visibleForTesting
  static set holds(bool Function(String permission)? value) => _holds = value;

  /// True when some or all photos may be read, false when the phone says
  /// they may not. It throws when the phone can't be asked, so not knowing
  /// is never taken for a refusal.
  static Future<bool> granted() async {
    final holds = _holds ?? (!kIsWeb && Platform.isAndroid ? _heldOnAndroid : null);
    if (holds != null) return _permissions.any(holds);
    final state = await PhotoManager.getPermissionState(
      requestOption: const PermissionRequestOption(),
    );
    return state.hasAccess;
  }

  static bool _heldOnAndroid(String permission) => using((arena) {
    final context = androidApplicationContext..releasedBy(arena);
    final type = JClass.forName('android/content/Context')..releasedBy(arena);
    final name = permission.toJString()..releasedBy(arena);
    return type.instanceMethodId('checkSelfPermission', '(Ljava/lang/String;)I')(
          context,
          jint.type,
          [name],
        ) ==
        _granted;
  });
}
