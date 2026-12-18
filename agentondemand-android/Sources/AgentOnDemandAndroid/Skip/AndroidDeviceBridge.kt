package agent.on.demand.android

import android.Manifest
import android.app.Activity
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.SharedPreferences
import android.content.pm.PackageManager
import android.content.Intent
import android.location.Location
import android.location.LocationManager
import android.net.Uri
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.os.BatteryManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey
import com.google.mlkit.vision.barcode.common.Barcode
import com.google.mlkit.vision.codescanner.GmsBarcodeScannerOptions
import com.google.mlkit.vision.codescanner.GmsBarcodeScanning
import java.lang.ref.WeakReference

interface TelegramPhotoHost { fun choosePhoto(chat: Long, title: String, allowOnce: Boolean) }

interface HealthAccessHost { fun reviewHealthAccess() }

object AndroidDeviceBridge {
    private const val PREFS_NAME = "agentondemand_secure_prefs"
    private const val CHANNEL_ALERTS = "agent_alerts"
    private const val SERVICE_TYPE = "_openclaw-gw._tcp."

    private val mainHandler = Handler(Looper.getMainLooper())
    @Volatile private var activityRef: WeakReference<Activity>? = null
    @Volatile private var securePrefs: SharedPreferences? = null
    @Volatile private var nsdManager: NsdManager? = null
    @Volatile private var discoveryListener: NsdManager.DiscoveryListener? = null

    fun attachActivity(activity: Activity) {
        activityRef = WeakReference(activity)
    }

    fun detachActivity(activity: Activity) {
        if (activityRef?.get() === activity) activityRef = null
    }

    fun choosePhoto(chat: Long, title: String, allowOnce: Boolean) {
        mainHandler.post { (activityRef?.get() as? TelegramPhotoHost)?.choosePhoto(chat, title, allowOnce) }
    }

    fun selectLauncher(callback: (String) -> Unit) {
        mainHandler.post {
            val activity = activityRef?.get() ?: return@post
            val pm = activity.packageManager
            val query = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
            val targets = pm.queryIntentActivities(query, 0)
                .filter { it.activityInfo.exported && it.activityInfo.packageName != activity.packageName }
                .distinctBy { it.activityInfo.packageName }
                .sortedBy { it.loadLabel(pm).toString().lowercase() }
            val items = targets.map { it.loadLabel(pm).toString() + "\n" + it.activityInfo.packageName }
            android.app.AlertDialog.Builder(activity)
                .setTitle("Allow one app")
                .setItems(items.toTypedArray()) { _, index -> callback(targets[index].activityInfo.packageName) }
                .setNeutralButton("Clear") { _, _ -> callback("") }
                .setNegativeButton("Cancel", null).show()
        }
    }

    fun launchSelected(context: Context, packageName: String): Boolean = runCatching {
        val intent = context.packageManager.getLaunchIntentForPackage(packageName) ?: return false
        if (intent.component?.packageName != packageName || packageName == context.packageName) return false
        context.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        true
    }.getOrDefault(false)

    fun requestRecordAudioPermission() {
        val act = activityRef?.get() ?: return
        ActivityCompat.requestPermissions(act, arrayOf(Manifest.permission.RECORD_AUDIO), 4101)
    }

    fun showHealthAccess() {
        mainHandler.post { (activityRef?.get() as? HealthAccessHost)?.reviewHealthAccess() }
    }

    fun requestRuntimePermissions() {
        val act = activityRef?.get() ?: return
        val needed = mutableListOf<String>()
        if (ContextCompat.checkSelfPermission(act, Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            needed.add(Manifest.permission.RECORD_AUDIO)
        }
        if (ContextCompat.checkSelfPermission(act, Manifest.permission.ACCESS_COARSE_LOCATION) != PackageManager.PERMISSION_GRANTED) {
            needed.add(Manifest.permission.ACCESS_COARSE_LOCATION)
        }
        if (ContextCompat.checkSelfPermission(act, Manifest.permission.READ_CALENDAR) != PackageManager.PERMISSION_GRANTED) {
            needed.add(Manifest.permission.READ_CALENDAR)
        }
        if (Build.VERSION.SDK_INT >= 33 &&
            ContextCompat.checkSelfPermission(act, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) {
            needed.add(Manifest.permission.POST_NOTIFICATIONS)
        }
        if (needed.isNotEmpty()) {
            ActivityCompat.requestPermissions(act, needed.toTypedArray(), 4102)
        }
    }

    fun scanQRCode(context: Context, onResult: (String) -> Unit) {
        val host: Context = activityRef?.get() ?: context
        val options = GmsBarcodeScannerOptions.Builder()
            .setBarcodeFormats(Barcode.FORMAT_QR_CODE)
            .build()
        val scanner = GmsBarcodeScanning.getClient(host, options)
        scanner.startScan()
            .addOnSuccessListener { barcode ->
                mainHandler.post { onResult(barcode.rawValue ?: "") }
            }
            .addOnCanceledListener {
                mainHandler.post { onResult("") }
            }
            .addOnFailureListener { err ->
                mainHandler.post { onResult("ERR:${err.message ?: "QR scanner unavailable"}") }
            }
    }

    fun openExternalURL(context: Context, url: String): Boolean = runCatching {
        val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        context.startActivity(intent)
        true
    }.getOrDefault(false)

    private fun resolveBuildConfigClass(context: Context): Class<*>? {
        val candidates = listOf(
            "agent.on.demand.android.BuildConfig",
            "${context.packageName}.BuildConfig"
        ).distinct()
        for (name in candidates) {
            runCatching { return Class.forName(name) }
        }
        return null
    }

    fun defaultTelegramApiId(context: Context): Int = runCatching {
        val cls = resolveBuildConfigClass(context) ?: return 0
        cls.getField("TELEGRAM_API_ID").getInt(null)
    }.getOrDefault(0)

    fun defaultTelegramApiHash(context: Context): String = runCatching {
        val cls = resolveBuildConfigClass(context) ?: return ""
        cls.getField("TELEGRAM_API_HASH").get(null) as? String ?: ""
    }.getOrDefault("")

    // MARK: - Encrypted Secret Storage (Android Keystore)

    private fun prefs(context: Context): SharedPreferences {
        securePrefs?.let { return it }
        synchronized(this) {
            securePrefs?.let { return it }
            val created = runCatching {
                val masterKey = MasterKey.Builder(context.applicationContext)
                    .setKeyScheme(MasterKey.KeyScheme.AES256_GCM)
                    .build()
                EncryptedSharedPreferences.create(
                    context.applicationContext,
                    PREFS_NAME,
                    masterKey,
                    EncryptedSharedPreferences.PrefKeyEncryptionScheme.AES256_SIV,
                    EncryptedSharedPreferences.PrefValueEncryptionScheme.AES256_GCM
                )
            }.getOrElse {
                context.applicationContext.getSharedPreferences(PREFS_NAME + "_fallback", Context.MODE_PRIVATE)
            }
            securePrefs = created
            return created
        }
    }

    fun loadSecret(context: Context, key: String): String =
        prefs(context).getString(key, "") ?: ""

    fun saveSecret(context: Context, key: String, value: String) {
        val editor = prefs(context).edit()
        if (value.isEmpty()) editor.remove(key) else editor.putString(key, value)
        editor.apply()
    }

    fun deleteSecret(context: Context, key: String) {
        prefs(context).edit().remove(key).apply()
    }

    // MARK: - Device Sensors & Actuators

    fun batterySummary(context: Context): String {
        val bm = context.getSystemService(Context.BATTERY_SERVICE) as? BatteryManager ?: return ""
        val pct = bm.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY)
        if (pct < 0 || pct > 100) return ""
        return "Battery: $pct%"
    }

    fun isWatch(context: Context): Boolean =
        context.packageManager.hasSystemFeature(PackageManager.FEATURE_WATCH)

    fun deviceModel(): String {
        val manufacturer = Build.MANUFACTURER?.trim().orEmpty()
        val model = Build.MODEL?.trim().orEmpty()
        return if (model.startsWith(manufacturer, ignoreCase = true)) model else "$manufacturer $model".trim()
    }

    fun lastKnownLocation(context: Context): String {
        val hasFine = ContextCompat.checkSelfPermission(context, Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
        val hasCoarse = ContextCompat.checkSelfPermission(context, Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED
        if (!hasFine && !hasCoarse) return ""
        val lm = context.getSystemService(Context.LOCATION_SERVICE) as? LocationManager ?: return ""
        val providers = lm.getProviders(true)
        var best: Location? = null
        for (provider in providers) {
            val loc = runCatching { lm.getLastKnownLocation(provider) }.getOrNull() ?: continue
            if (best == null || loc.accuracy < best.accuracy) best = loc
        }
        val chosen = best ?: return ""
        return "${chosen.latitude},${chosen.longitude}"
    }

    fun postNotification(context: Context, title: String, body: String, critical: Boolean): Boolean {
        val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return false
        if (!nm.areNotificationsEnabled()) return false
        val channelId = if (critical) "${CHANNEL_ALERTS}_high" else CHANNEL_ALERTS
        val importance = if (critical) NotificationManager.IMPORTANCE_HIGH else NotificationManager.IMPORTANCE_DEFAULT
        if (nm.getNotificationChannel(channelId) == null) {
            nm.createNotificationChannel(NotificationChannel(channelId, "Agent Alerts", importance))
        }
        if (nm.getNotificationChannel(channelId)?.importance == NotificationManager.IMPORTANCE_NONE) return false
        val notif = NotificationCompat.Builder(context, channelId)
            .setSmallIcon(android.R.drawable.ic_dialog_info)
            .setContentTitle(title.ifBlank { "AgentOnDemand" })
            .setContentText(body)
            .setPriority(if (critical) NotificationCompat.PRIORITY_HIGH else NotificationCompat.PRIORITY_DEFAULT)
            .setAutoCancel(true)
            .build()
        return try {
            nm.notify((System.currentTimeMillis() and 0x7FFFFFFF).toInt(), notif)
            true
        } catch (_: SecurityException) { false }
    }

    // MARK: - LAN Discovery (NsdManager for _openclaw-gw._tcp)

    fun startGatewayDiscovery(context: Context, onFound: (String, String, Boolean) -> Unit) {
        stopGatewayDiscovery()
        val manager = context.applicationContext.getSystemService(Context.NSD_SERVICE) as? NsdManager ?: return
        nsdManager = manager
        val listener = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(regType: String) {}
            override fun onServiceFound(serviceInfo: NsdServiceInfo) {
                @Suppress("DEPRECATION")
                manager.resolveService(serviceInfo, object : NsdManager.ResolveListener {
                    override fun onResolveFailed(info: NsdServiceInfo, errorCode: Int) {}
                    override fun onServiceResolved(info: NsdServiceInfo) {
                        @Suppress("DEPRECATION")
                        val host = info.host?.hostAddress ?: return
                        val port = info.port
                        if (port <= 0) return
                        val tlsBytes = info.attributes["gatewayTls"]
                        val tls = tlsBytes != null && String(tlsBytes, Charsets.UTF_8) == "1"
                        val scheme = if (tls) "wss" else "ws"
                        val url = "$scheme://$host:$port"
                        val name = info.serviceName ?: host
                        mainHandler.post { onFound(name, url, tls) }
                    }
                })
            }
            override fun onServiceLost(serviceInfo: NsdServiceInfo) {}
            override fun onDiscoveryStopped(serviceType: String) {}
            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) { stopGatewayDiscovery() }
            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {}
        }
        discoveryListener = listener
        runCatching { manager.discoverServices(SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, listener) }
    }

    fun stopGatewayDiscovery() {
        val manager = nsdManager
        val listener = discoveryListener
        discoveryListener = null
        if (manager != null && listener != null) {
            runCatching { manager.stopServiceDiscovery(listener) }
        }
    }
}
