package agent.on.demand.android

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.Context
import android.content.Intent
import android.os.Build
import android.service.quicksettings.TileService
import android.widget.RemoteViews

/** A launch always opens the controls. Only an explicit Talk press starts audio. */
object VoiceLauncher {
    const val OPEN = "agent.on.demand.android.OPEN_VOICE"
    fun intent(ctx: Context) = Intent(ctx, MainActivity::class.java)
        .setAction(OPEN).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
    fun pending(ctx: Context): PendingIntent =
        PendingIntent.getActivity(ctx, 61, intent(ctx), PendingIntent.FLAG_IMMUTABLE)
}

class VoiceWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        val widget = RemoteViews(context.packageName, R.layout.voice_widget)
        widget.setOnClickPendingIntent(R.id.voice_button, VoiceLauncher.pending(context))
        ids.forEach { manager.updateAppWidget(it, widget) }
    }
}

class VoiceTile : TileService() {
    @Suppress("DEPRECATION")
    override fun onClick() {
        super.onClick()
        if (Build.VERSION.SDK_INT >= 34) startActivityAndCollapse(VoiceLauncher.pending(this))
        else startActivityAndCollapse(VoiceLauncher.intent(this))
    }
}
