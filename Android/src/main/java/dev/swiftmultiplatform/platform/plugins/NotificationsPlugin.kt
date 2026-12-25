package dev.swiftmultiplatform.platform.plugins

import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.SystemClock
import androidx.activity.ComponentActivity
import dev.swiftmultiplatform.platform.*

/** The ids of the notifications that the user taps. One tapped before anyone listens (the tap started the app) waits. */
internal object NotificationTaps {
    const val EXTRA = "dev.swiftmultiplatform.notification"
    private val waiting = ArrayList<Int>()
    private val listeners = ArrayList<(Int) -> Unit>()

    fun watch(activity: ComponentActivity) {
        // Coming back from the list of recent apps gives the old intent again.
        if (activity.intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY == 0) take(activity.intent)
        activity.addOnNewIntentListener { take(it) }
    }
    private fun take(intent: Intent) {
        if (!intent.hasExtra(EXTRA)) return
        val id = intent.getIntExtra(EXTRA, 0)
        intent.removeExtra(EXTRA)
        if (listeners.isEmpty()) waiting.add(id) else listeners.toList().forEach { it(id) }
    }
    fun listen(listener: (Int) -> Unit): () -> Unit {
        listeners.add(listener)
        waiting.forEach(listener)
        waiting.clear()
        return { listeners.remove(listener) }
    }
}

/** A scheduled notification's time has come. */
class NotificationAlarm : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        show(context, intent.getIntExtra("id", 0), intent.getStringExtra("channel") ?: return,
            intent.getStringExtra("title") ?: "", intent.getStringExtra("text") ?: "")
    }
    companion object {
        internal fun show(context: Context, id: Int, channel: String, title: String, text: String) {
            val manager = context.getSystemService(NotificationManager::class.java)
            // The status bar draws only the alpha, so a launcher icon shows as a blot: an app's own `compose_notification` goes first.
            val own = context.resources.getIdentifier("compose_notification", "drawable", context.packageName)
            val icon = own.takeIf { it != 0 } ?: context.applicationInfo.icon.takeIf { it != 0 } ?: android.R.drawable.ic_dialog_info
            val builder = Notification.Builder(context, channel).setSmallIcon(icon).setContentTitle(title).setContentText(text)
                .setAutoCancel(true)
            // A tap brings the app back and says which one it was.
            context.packageManager.getLaunchIntentForPackage(context.packageName)?.let {
                it.putExtra(NotificationTaps.EXTRA, id).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
                builder.setContentIntent(PendingIntent.getActivity(context, id, it,
                    PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT))
            }
            manager.notify(id, builder.build())
        }
        /** One alarm for each notification id: the data makes the intents different. */
        internal fun intent(context: Context, id: Int) =
            Intent(context, NotificationAlarm::class.java).setData(Uri.parse("compose-notification:$id")).putExtra("id", id)
    }
}

class NotificationsPlugin : AndroidCapabilityPlugin {
    private fun manager(context: Context) = context.getSystemService(NotificationManager::class.java)

    override fun registerCapabilities(dispatcher: AndroidCapabilityDispatcher) {
        dispatcher.capability("notifications.channel") { request ->
            val importance = if (request.field("high")) NotificationManager.IMPORTANCE_HIGH else NotificationManager.IMPORTANCE_DEFAULT
            manager(request.context).createNotificationChannel(NotificationChannel(request.field("id"), request.field<String>("name"), importance))
            request.success()
        }
        dispatcher.capability("notifications.post") { request ->
            val context = request.context
            if (!manager(context).areNotificationsEnabled()) return@capability request.failure("denied", "Notifications are off")
            val id = request.field<Long>("id").toInt()
            val delay = request.field<Long>("delay")
            val alarms = context.getSystemService(AlarmManager::class.java)
            val alarm = NotificationAlarm.intent(context, id)
            // The one posted or scheduled before with this id is replaced.
            PendingIntent.getBroadcast(context, 0, alarm, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_NO_CREATE)?.let(alarms::cancel)
            if (delay > 0) {
                alarm.putExtra("channel", request.field<String>("channel")).putExtra("title", request.field<String>("title"))
                    .putExtra("text", request.field<String>("text"))
                // Not exact to the second: that needs a permission of its own. A restart of the device drops it.
                alarms.setAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP, SystemClock.elapsedRealtime() + delay * 1000,
                    PendingIntent.getBroadcast(context, 0, alarm, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT))
            } else {
                NotificationAlarm.show(context, id, request.field("channel"), request.field("title"), request.field("text"))
            }
            request.success()
        }
        dispatcher.capability("notifications.cancel") { request ->
            val context = request.context
            val id = (request.input as Long).toInt()
            PendingIntent.getBroadcast(context, 0, NotificationAlarm.intent(context, id),
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_NO_CREATE)
                ?.let(context.getSystemService(AlarmManager::class.java)::cancel)
            manager(context).cancel(id)
            request.success()
        }
    }

    override fun registerStreams(streamHub: AndroidStreamHub) {
        streamHub.stream("notifications.tap") { _, _, emit -> NotificationTaps.listen { emit(it.toLong()) } }
    }
}
