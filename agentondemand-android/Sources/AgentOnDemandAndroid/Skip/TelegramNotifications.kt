package agent.on.demand.android

import android.app.*
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import dev.g000sha256.tdl.TdlClient
import dev.g000sha256.tdl.TdlResult
import dev.g000sha256.tdl.dto.MessageText
import dev.g000sha256.tdl.dto.ChatTypeSecret
import dev.g000sha256.tdl.dto.NotificationTypeNewMessage
import dev.g000sha256.tdl.dto.UpdateNotificationGroup
import kotlinx.coroutines.*

/** Consume TDLib's notification groups so muted chats and removals stay in sync. */
object TelegramNotifications {
    private const val TAG = "telegram"
    private const val CHANNEL = "telegram_messages"
    const val REPLY = "telegram.reply"
    const val READ = "telegram.read"
    @Volatile var openChat: Long? = null
    @Volatile var foreground = false

    fun clear(context: Context) {
        val nm = context.getSystemService(NotificationManager::class.java)
        nm.activeNotifications.filter { it.tag == TAG }.forEach { nm.cancel(TAG, it.id) }
    }

    suspend fun update(context: Context, td: TdlClient, group: UpdateNotificationGroup) {
        val nm = context.getSystemService(NotificationManager::class.java)
        group.removedNotificationIds.forEach { nm.cancel(TAG, it) }
        if (!nm.areNotificationsEnabled() || (foreground && openChat == group.chatId)) return
        for (item in group.addedNotifications) {
            val type = item.type as? NotificationTypeNewMessage ?: continue
            val message = type.message
            if (message.isOutgoing || message.selfDestructType != null) continue
            val body = (message.content as? MessageText)?.text?.text
            val result = td.getChat(message.chatId)
            val hidden = result !is TdlResult.Success || result.result.type is ChatTypeSecret ||
                message.autoDeleteIn > 0.0 || !type.showPreview
            val title = if (!hidden && result is TdlResult.Success) result.result.title else "Telegram"
            val text = if (!hidden && body?.trimStart()?.startsWith("#") != true) body?.take(220) ?: "New attachment" else "New message"
            val click = context.packageManager.getLaunchIntentForPackage(context.packageName) ?: continue
            click.addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
                .putExtra("telegram.chat", message.chatId)
            val launch = PendingIntent.getActivity(context, item.id, click,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)

            fun action(name: String): PendingIntent {
                val intent = Intent(context, TelegramReplyReceiver::class.java)
                    .setAction(name).setData(Uri.parse("aod://notification/" + item.id))
                    .putExtra("notification", item.id).putExtra("chat", message.chatId).putExtra("message", message.id)
                val mutability = when {
                    name != REPLY -> PendingIntent.FLAG_IMMUTABLE
                    Build.VERSION.SDK_INT >= 31 -> PendingIntent.FLAG_MUTABLE
                    else -> 0
                }
                return PendingIntent.getBroadcast(context, item.id, intent, PendingIntent.FLAG_UPDATE_CURRENT or mutability)
            }
            nm.createNotificationChannel(NotificationChannel(CHANNEL, "Telegram messages", NotificationManager.IMPORTANCE_DEFAULT))
            val reply = Notification.Action.Builder(null, "Reply", action(REPLY))
                .addRemoteInput(RemoteInput.Builder("text").setLabel("Reply in Telegram").build())
            if (Build.VERSION.SDK_INT >= 31) reply.setAuthenticationRequired(true)
            val note = Notification.Builder(context, CHANNEL).setSmallIcon(android.R.drawable.ic_dialog_email)
                .setContentTitle(title).setContentText(text).setContentIntent(launch)
                .setVisibility(Notification.VISIBILITY_PRIVATE).setAutoCancel(true)
                .setCategory(Notification.CATEGORY_MESSAGE)
            if (!hidden) note.addAction(reply.build())
                .addAction(Notification.Action.Builder(null, "Mark read", action(READ)).build())
            if (item.isSilent) note.setGroup("quiet").setGroupAlertBehavior(Notification.GROUP_ALERT_SUMMARY)
            runCatching { nm.notify(TAG, item.id, note.build()) }
        }
    }
}

class TelegramReplyReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val chat = intent.getLongExtra("chat", 0)
        val message = intent.getLongExtra("message", 0)
        val id = intent.getIntExtra("notification", 0)
        if (chat == 0L || message == 0L || id == 0) return
        val text = when (intent.action) {
            TelegramNotifications.REPLY -> RemoteInput.getResultsFromIntent(intent)?.getCharSequence("text")?.toString() ?: return
            TelegramNotifications.READ -> null
            else -> return
        }
        val pending = goAsync()
        CoroutineScope(Dispatchers.IO).launch {
            try {
                val ok = withTimeoutOrNull(7000) { AndroidTdlibHelper.notificationAction(chat, message, text) } == true
                if (ok) context.getSystemService(NotificationManager::class.java).cancel("telegram", id)
                else withContext(Dispatchers.Main) {
                    android.widget.Toast.makeText(context, "Open Telegram in AgentOnDemand to finish.", android.widget.Toast.LENGTH_LONG).show()
                }
            } finally { pending.finish() }
        }
    }
}
