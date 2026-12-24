package agent.on.demand.android

import android.Manifest
import android.app.Activity
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.ClipData
import android.content.ClipboardManager
import android.content.SharedPreferences
import android.content.pm.PackageManager
import android.content.Intent
import android.location.Geocoder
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

interface TelegramPhotoHost { fun choosePhoto(chat: Long, title: String, allowOnce: Boolean, caption: String, accepted: (String) -> Unit) }

interface HealthAccessHost { fun reviewHealthAccess() }

object AndroidDeviceBridge {
    fun copyMessage(context: Context, text: String) {
        mainHandler.post {
            val clip = ClipData.newPlainText("Message", text)
            clip.description.extras = android.os.PersistableBundle().apply {
                putBoolean("android.content.extra.IS_SENSITIVE", true)
            }
            context.getSystemService(ClipboardManager::class.java)?.setPrimaryClip(clip)
        }
    }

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

    fun choosePhoto(chat: Long, title: String, allowOnce: Boolean, caption: String, accepted: (String) -> Unit) {
        mainHandler.post { (activityRef?.get() as? TelegramPhotoHost)?.choosePhoto(chat, title, allowOnce, caption, accepted) }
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

    fun focusSummary(context: Context): String {
        val filter = runCatching { context.getSystemService(NotificationManager::class.java)?.currentInterruptionFilter }
            .getOrNull() ?: NotificationManager.INTERRUPTION_FILTER_UNKNOWN
        return describeFilter(filter)
    }

    private fun describeFilter(filter: Int): String = when (filter) {
        NotificationManager.INTERRUPTION_FILTER_ALL -> "Do Not Disturb is off."
        NotificationManager.INTERRUPTION_FILTER_PRIORITY -> "Do Not Disturb is on (priority only)."
        NotificationManager.INTERRUPTION_FILTER_ALARMS -> "Do Not Disturb is on (alarms only)."
        NotificationManager.INTERRUPTION_FILTER_NONE -> "Do Not Disturb is on (total silence)."
        else -> "Do Not Disturb status is unavailable."
    }

    fun altitudeSummary(context: Context): String {
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.ACCESS_FINE_LOCATION) != PackageManager.PERMISSION_GRANTED) {
            return "Precise location permission is required for altitude."
        }
        return describeAltitude(cachedLocations(context), android.os.SystemClock.elapsedRealtimeNanos())
    }

    private fun cachedLocations(context: Context): List<Location> = runCatching {
        val manager = context.getSystemService(LocationManager::class.java)
        if (manager == null || !manager.isLocationEnabled) return@runCatching emptyList<Location>()
        manager.getProviders(true).mapNotNull { provider ->
            runCatching { manager.getLastKnownLocation(provider) }.getOrNull()
        }
    }.getOrDefault(emptyList())

    private fun freshLocations(readings: List<Location>, now: Long): List<Location> =
        readings.filter {
            val timestamp = it.elapsedRealtimeNanos
            timestamp > 0 && timestamp <= now && now - timestamp <= 300_000_000_000L &&
                it.latitude in -90.0..90.0 && it.longitude in -180.0..180.0
        }.sortedWith(compareByDescending<Location> { it.elapsedRealtimeNanos }.thenBy {
            if (it.hasAccuracy() && it.accuracy.isFinite() && it.accuracy >= 0) it.accuracy else Float.MAX_VALUE
        })

    // Use a fresh cached fix only. Never infer sea level from an ellipsoid
    // height, or treat Location's default zero as an actual measurement.
    private fun describeAltitude(readings: List<Location>, now: Long): String {
        for (fix in freshLocations(readings, now)) {
            val timestamp = fix.elapsedRealtimeNanos
            val age = (now - timestamp) / 1_000_000_000L
            val meters: Double
            val reference: String
            val accuracy: Float?
            if (Build.VERSION.SDK_INT >= 34 && fix.hasMslAltitude() && fix.mslAltitudeMeters.isFinite()) {
                meters = fix.mslAltitudeMeters
                reference = "mean sea level"
                accuracy = if (fix.hasMslAltitudeAccuracy()) fix.mslAltitudeAccuracyMeters else null
            } else if (fix.hasAltitude() && fix.altitude.isFinite()) {
                meters = fix.altitude
                reference = "WGS84 ellipsoid"
                accuracy = if (fix.hasVerticalAccuracy()) fix.verticalAccuracyMeters else null
            } else continue
            val margin = accuracy?.takeIf { it.isFinite() && it >= 0 }?.let { " ± ${kotlin.math.ceil(it.toDouble()).toLong()} m" }.orEmpty()
            val height = java.lang.Math.round(meters)
            val feet = java.lang.Math.round(meters / 0.3048)
            return "Altitude: $height m$margin ($feet ft) relative to $reference. Location fix from $age s ago."
        }
        return "No location fix with altitude in the last five minutes."
    }

    fun lastKnownLocation(context: Context): String {
        val hasFine = ContextCompat.checkSelfPermission(context, Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
        val hasCoarse = ContextCompat.checkSelfPermission(context, Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED
        if (!hasFine && !hasCoarse) return ""
        val chosen = freshLocations(cachedLocations(context), android.os.SystemClock.elapsedRealtimeNanos()).firstOrNull() ?: return ""
        return "${chosen.latitude},${chosen.longitude}"
    }

    private fun cityLabel(city: String?, region: String?): String {
        fun clean(value: String?) = value?.trim()?.takeIf { it.length in 1..100 && it.none(Char::isISOControl) }
        val locality = clean(city) ?: return ""
        val state = clean(region)?.takeUnless { it.equals(locality, ignoreCase = true) }
        return listOfNotNull(locality, state).joinToString(", ")
    }

    // Only used for opted-in Telegram replies. Do not block the UI or send street-level coordinates.
    fun lookupCity(context: Context, lat: Double, lon: Double, result: (String) -> Unit) {
        if (Build.VERSION.SDK_INT < 33 || !Geocoder.isPresent()) { result(""); return }
        val handler = Handler(Looper.getMainLooper())
        val done = java.util.concurrent.atomic.AtomicBoolean()
        fun finish(value: String) { if (done.compareAndSet(false, true)) result(value) }
        val timeout = Runnable { finish("") }
        handler.postDelayed(timeout, 2500L)
        runCatching {
            Geocoder(context).getFromLocation(kotlin.math.round(lat * 100) / 100, kotlin.math.round(lon * 100) / 100, 1,
                object : Geocoder.GeocodeListener {
                    override fun onGeocode(addresses: MutableList<android.location.Address>) {
                        val place = addresses.firstOrNull()
                        finish(cityLabel(place?.locality, place?.adminArea))
                        handler.removeCallbacks(timeout)
                    }
                    override fun onError(errorMessage: String?) { finish(""); handler.removeCallbacks(timeout) }
                })
        }.onFailure { finish(""); handler.removeCallbacks(timeout) }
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
