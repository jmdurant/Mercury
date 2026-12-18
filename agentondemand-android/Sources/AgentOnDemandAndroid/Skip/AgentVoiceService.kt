package agent.on.demand.android

import android.app.*
import android.content.Context
import android.content.Intent
import android.os.IBinder
import androidx.core.content.ContextCompat

/** Only runs for a voice session the user has already started in the app. */
class AgentVoiceService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == END || !active) {
            if (active) {
                AndroidVoiceAudioHelper.stop()
                AndroidTdlibHelper.emit("end_voice", "")
            }
            stopSelf()
            return START_NOT_STICKY
        }
        val channel = "live_voice"
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(channel, "Live agent voice", NotificationManager.IMPORTANCE_LOW)
        )
        val end = PendingIntent.getService(this, 0, Intent(this, javaClass).setAction(END), PendingIntent.FLAG_IMMUTABLE)
        val open = packageManager.getLaunchIntentForPackage(packageName)?.let {
            PendingIntent.getActivity(this, 0, it.addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP), PendingIntent.FLAG_IMMUTABLE)
        }
        val notification = Notification.Builder(this, channel)
            .setSmallIcon(android.R.drawable.ic_btn_speak_now)
            .setContentTitle("OpenClaw voice session")
            .setContentText("Return to the app or end this session.")
            .setContentIntent(open).setOngoing(true).setOnlyAlertOnce(true)
            .addAction(Notification.Action.Builder(null, "End session", end).build())
            .build()
        try {
            startForeground(4417, notification)
        } catch (_: RuntimeException) {
            AndroidVoiceAudioHelper.stop()
            AndroidTdlibHelper.emit("end_voice", "")
            stopSelf()
        }
        return START_NOT_STICKY
    }

    companion object {
        private const val END = "agent.on.demand.android.END_VOICE"
        @Volatile private var active = false
        private var application: Context? = null

        fun start(context: Context) {
            application = context.applicationContext
            active = true
            ContextCompat.startForegroundService(context, Intent(context, AgentVoiceService::class.java))
        }

        fun stop() {
            active = false
            application?.let { it.stopService(Intent(it, AgentVoiceService::class.java)) }
            application = null
        }
    }
}
