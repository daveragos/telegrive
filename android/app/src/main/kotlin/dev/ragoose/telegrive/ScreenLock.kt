package dev.ragoose.telegrive

import android.app.Activity
import android.app.KeyguardManager
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.os.Build
import androidx.activity.result.ActivityResultLauncher
import androidx.activity.result.contract.ActivityResultContracts
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.plugin.common.MethodChannel

/**
 * The phone's own check of its fingerprint or screen lock, on Android 10
 * and older. There the check is a screen of the system's, shown over the
 * app, which goes to the background for it and comes back with the answer
 * as an activity result. Android 11 and newer draw their prompt over the
 * app while it stays in front, and local_auth asks there.
 *
 * Asked through the biometric prompt instead, Android 10 drops the answer
 * once Use PIN is picked: it cancels the request as the PIN's screen opens
 * and has nobody to tell when the PIN is right.
 *
 * An activity can only register for a result before it is started, so
 * MainActivity creates this in onCreate.
 */
class ScreenLock(private val activity: FlutterFragmentActivity) {
    private val launcher: ActivityResultLauncher<Intent> =
        activity.registerForActivityResult(ActivityResultContracts.StartActivityForResult()) {
            pending?.success(it.resultCode == Activity.RESULT_OK)
            pending = null
        }

    /** The Dart call waiting for the check. */
    private var pending: MethodChannel.Result? = null

    /** Whether this Android checks the lock on a screen of its own. */
    val hasOwnScreen: Boolean
        get() = Build.VERSION.SDK_INT < Build.VERSION_CODES.R

    /**
     * Shows the check, saying [reason], and answers whether it passed.
     * False too with a check already up, or on a phone with no lock set.
     */
    fun confirm(reason: String?, result: MethodChannel.Result) {
        if (pending != null) {
            result.success(false)
            return
        }
        val keyguard = activity.getSystemService(Context.KEYGUARD_SERVICE) as KeyguardManager
        @Suppress("DEPRECATION")
        val intent = keyguard.createConfirmDeviceCredentialIntent(null, reason)
        if (intent == null) {
            result.success(false)
            return
        }
        pending = result
        try {
            launcher.launch(intent)
        } catch (e: ActivityNotFoundException) {
            pending = null
            result.success(false)
        }
    }
}
