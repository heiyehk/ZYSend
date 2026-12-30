package io.github.heiyehk.zysend

import android.app.NotificationManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

class NotificationActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        if (intent == null) return
        val logicalId = intent.getStringExtra(MainActivity.EXTRA_NOTIFICATION_ID) ?: return
        val actionId = intent.getStringExtra(MainActivity.EXTRA_ACTION_ID) ?: return
        val androidId = intent.getIntExtra(
            MainActivity.EXTRA_ANDROID_ID,
            MainActivity.notificationIntId(logicalId)
        )
        val keys = intent.getStringArrayListExtra(MainActivity.EXTRA_PAYLOAD_KEYS) ?: arrayListOf()
        val values = intent.getStringArrayListExtra(MainActivity.EXTRA_PAYLOAD_VALUES) ?: arrayListOf()
        val payload = HashMap<String, String>()
        val count = minOf(keys.size, values.size)
        for (i in 0 until count) {
            payload[keys[i]] = values[i]
        }

        if (actionId != "open") {
            val manager = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            manager?.cancel(androidId)
        }

        MainActivity.dispatchNotificationAction(logicalId, actionId, payload)
    }
}
