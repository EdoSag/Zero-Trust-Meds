package dev.sagron.zerotrustmeds

import android.content.Intent
import android.os.Bundle
import bz.zerotrust.core.ZtSameSigner
import dev.sagron.zt_keyboard_pick.ZtKeyboardPick
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * FlutterFragmentActivity, not FlutterActivity: the biometric prompt
 * (local_auth) needs a FragmentActivity.
 *
 * Caregiver invite links the app was opened with are kept by the core's
 * plugin (ZtJoinLinks in zero_trust_core) until the unlocked app takes them.
 *
 * ZT Keyboard's "Insert from ZT apps" key goes through Core's zt_keyboard_pick
 * ([ZtKeyboardPick]): the keyboard opens Meds, the user unlocks and taps what to type.
 *
 * Channel `zt_meds/medical_id_share` answers ZT Phone asking for a Medical ID
 * (see [MedicalIdShare]).
 */
class MainActivity : FlutterFragmentActivity() {
    /** ZT Phone is waiting for a Medical ID the user agrees to share (see [MedicalIdShare]). */
    private var sharingMedicalId = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // ZT Keyboard's "Insert from ZT apps" key (Core's zt_keyboard_pick): only another
        // Zero-Trust app, signed with this app's key, may ask; anyone else is answered
        // nothing and the screen closes. The Dart side reads the request once unlocked.
        ZtKeyboardPick.onCreate(this)
        if (MedicalIdShare.isRequest(intent)) {
            // Only another Zero-Trust app may ask; anyone else gets nothing.
            if (callerAllowed()) sharingMedicalId = true else MedicalIdShare.answer(this, null)
        }
    }

    /**
     * Whether this screen was opened, for an answer, by another app signed with this
     * app's key (the core's [ZtSameSigner]). Android only names the caller when it
     * waits for an answer, and that name cannot be faked by the caller.
     */
    private fun callerAllowed(): Boolean = ZtSameSigner.trustedCaller(this) != null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "zt_meds/medical_id_share")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    // configureFlutterEngine runs inside super.onCreate, before
                    // sharingMedicalId is set, so the question is answered from the intent
                    // and the caller check.
                    "isRequest" -> result.success(
                        MedicalIdShare.isRequest(intent) && callerAllowed()
                    )
                    "finish" -> {
                        if (sharingMedicalId) {
                            sharingMedicalId = false
                            MedicalIdShare.answer(this, call.argument<String>("card"))
                        }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        // A pick request is only honoured when it opens its own screen (onCreate), where
        // Android tells who is asking.
        if (ZtKeyboardPick.isPick(intent) || MedicalIdShare.isRequest(intent)) return
        setIntent(intent)
    }
}
