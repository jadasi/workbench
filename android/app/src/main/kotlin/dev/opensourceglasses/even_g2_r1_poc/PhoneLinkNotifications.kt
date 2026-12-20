package dev.opensourceglasses.even_g2_r1_poc

import android.Manifest
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import java.util.concurrent.atomic.AtomicInteger

/**
 * "Open on phone" notifications for link rows selected on the glasses (HUD
 * contract revision 11). The notification carries only the row label; tapping
 * it opens the address with ACTION_VIEW. Nothing opens without that tap, and
 * the address and label are never logged.
 */
object PhoneLinkNotifications {
    private const val CHANNEL_ID = "workbench_glasses_links"
    private const val FIRST_NOTIFICATION_ID = 41_000
    private const val MAX_URL_BYTES = 2048
    private const val MAX_LABEL_CHARACTERS = 120
    private val nextId = AtomicInteger(FIRST_NOTIFICATION_ID)

    /** Returns true when the notification was posted. */
    fun post(context: Context, url: String, label: String): Boolean {
        val uri = Uri.parse(url)
        val scheme = uri.scheme?.lowercase()
        if (url.toByteArray(Charsets.UTF_8).size > MAX_URL_BYTES ||
            (scheme != "https" && scheme != "http") ||
            uri.host.isNullOrEmpty() ||
            uri.userInfo != null
        ) {
            return false
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.POST_NOTIFICATIONS,
            ) != PackageManager.PERMISSION_GRANTED
        ) {
            return false
        }
        ensureChannel(context)
        val view = Intent(Intent.ACTION_VIEW, uri)
            .addCategory(Intent.CATEGORY_BROWSABLE)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        val id = nextId.getAndIncrement()
        val pending = PendingIntent.getActivity(
            context,
            id,
            view,
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_ONE_SHOT,
        )
        val title = label.trim().ifEmpty { "Link from glasses" }
            .take(MAX_LABEL_CHARACTERS)
        val notification = NotificationCompat.Builder(context, CHANNEL_ID)
            .setSmallIcon(context.applicationInfo.icon)
            .setContentTitle(title)
            .setContentText("Tap to open on phone (${uri.host})")
            .setCategory(NotificationCompat.CATEGORY_RECOMMENDATION)
            .setPriority(NotificationCompat.PRIORITY_HIGH)
            .setAutoCancel(true)
            .setContentIntent(pending)
            .build()
        return try {
            NotificationManagerCompat.from(context).notify(id, notification)
            true
        } catch (_: SecurityException) {
            false
        }
    }

    private fun ensureChannel(context: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            return
        }
        val channel = NotificationChannel(
            CHANNEL_ID,
            "Links from glasses",
            NotificationManager.IMPORTANCE_HIGH,
        ).apply {
            description = "Links you chose to open on the phone from the glasses"
        }
        context.getSystemService(NotificationManager::class.java)
            .createNotificationChannel(channel)
    }
}
