package dev.sagron.zerotrustmeds

import android.app.Activity
import android.content.Intent

/**
 * ZT Phone's "Medical ID": ZT Phone opens this app and asks for one person's Medical ID,
 * to show on the lock screen in an emergency.
 *
 * Only a Zero-Trust app may ask (same check as [TextPick]: the caller must carry this
 * app's own signature). Nothing leaves before the vault is unlocked as usual and the
 * user has picked the person and tapped Share. The answer is that one card, as JSON.
 */
object MedicalIdShare {
    const val ACTION = "bz.zerotrust.action.READ_MEDICAL_ID"
    const val EXTRA_CARD = "bz.zerotrust.extra.MEDICAL_ID"

    fun isRequest(intent: Intent?): Boolean = intent?.action == ACTION

    fun answer(activity: Activity, card: String?) {
        if (card.isNullOrEmpty()) {
            activity.setResult(Activity.RESULT_CANCELED)
        } else {
            activity.setResult(Activity.RESULT_OK, Intent().putExtra(EXTRA_CARD, card))
        }
        activity.finish()
    }
}
