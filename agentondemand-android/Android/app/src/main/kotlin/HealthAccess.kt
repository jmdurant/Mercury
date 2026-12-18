package agent.on.demand.android

import android.app.Activity
import android.app.AlertDialog
import android.content.Intent
import android.os.Bundle
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.health.connect.client.HealthConnectClient
import androidx.health.connect.client.PermissionController
import androidx.health.connect.client.permission.HealthPermission
import androidx.health.connect.client.records.*
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import kotlinx.coroutines.launch

private const val explanation = "AgentOnDemand can read heart rate, steps, workouts and sleep to answer requests. With your agent consent, summaries can be sent to a connected gateway or Telegram chat. No health records are written. Revoke access in Health Connect."

class HealthPermissionsRationaleActivity : Activity() {
    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        AlertDialog.Builder(this).setTitle("Health data use").setMessage(explanation)
            .setPositiveButton("Close", null).setOnDismissListener { finish() }.show()
    }
}

class HealthAccess(private val host: ComponentActivity) {
    private val types = linkedMapOf(
        "Heart rate" to HealthPermission.getReadPermission(HeartRateRecord::class),
        "Steps" to HealthPermission.getReadPermission(StepsRecord::class),
        "Sleep" to HealthPermission.getReadPermission(SleepSessionRecord::class),
        "Workouts" to HealthPermission.getReadPermission(ExerciseSessionRecord::class)
    )
    private val launcher = host.registerForActivityResult(PermissionController.createRequestPermissionResultContract()) {
        status("Health Connect returned. Review health access to see current permissions.")
    }
    private fun status(message: String) = Toast.makeText(host, message, Toast.LENGTH_LONG).show()
    private var checking = false

    fun show() {
        if (checking || !host.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)) return
        checking = true
        host.lifecycleScope.launch {
            try {
                if (HealthConnectClient.getSdkStatus(host) != HealthConnectClient.SDK_AVAILABLE) {
                    status("Health Connect is unavailable. Check installation and updates on this device.")
                    return@launch
                }
                val granted = HealthConnectClient.getOrCreate(host).permissionController.getGrantedPermissions()
                if (!host.lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)) return@launch
                val summary = types.entries.joinToString("\n") { (name, permission) ->
                    "$name — " + if (permission in granted) "Allowed" else "Not allowed"
                }
                val dialog = AlertDialog.Builder(host).setTitle("Health Connect")
                    .setMessage("$summary\n\n$explanation")
                    .setNegativeButton("Close", null)
                    .setNeutralButton("Manage") { _, _ ->
                        runCatching { host.startActivity(Intent(HealthConnectClient.ACTION_HEALTH_CONNECT_SETTINGS)) }
                            .onFailure { status("Open Health Connect in Android Settings.") }
                    }
                val missing = types.values.toSet() - granted
                if (missing.isNotEmpty()) dialog.setPositiveButton("Choose access") { _, _ ->
                    runCatching { launcher.launch(missing) }.onFailure { status("Open Health Connect to change access.") }
                }
                dialog.show()
            } catch (_: Exception) {
                if (!host.isDestroyed) status("Could not check access. Open Health Connect in Android Settings.")
            } finally { checking = false }
        }
    }
}
