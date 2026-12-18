package agent.on.demand.android

import android.content.Context
import java.util.Locale
import java.util.concurrent.TimeUnit
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import okhttp3.OkHttpClient
import okhttp3.Request
import org.json.JSONObject

/** Forecast requests run only after location consent and an explicit provider opt-in. */
object AndroidWeather {
    private val client = OkHttpClient.Builder().callTimeout(10, TimeUnit.SECONDS).build()
    private val lock = Mutex()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var cachedKey = ""
    private var cachedReport = ""
    private var expires = 0L

    fun forecast(context: Context, result: (String) -> Unit) {
        scope.launch {
            val summary = runCatching {
                val parts = AndroidDeviceBridge.lastKnownLocation(context).split(",")
                require(parts.size == 2)
                val key = String.format(Locale.ROOT, "lat=%.1f&lon=%.1f", parts[0].toDouble(), parts[1].toDouble())
                lock.withLock {
                    if (cachedKey == key && expires > System.currentTimeMillis()) return@withLock cachedReport
                    val request = Request.Builder()
                        .header("User-Agent", "AgentOnDemand/1.0 github.com/jmdurant/Mercury")
                        .url("https://api.met.no/weatherapi/locationforecast/2.0/compact?" + key)
                        .build()
                    client.newCall(request).execute().use { response ->
                        check(response.isSuccessful)
                        val data = JSONObject(response.body!!.string()).getJSONObject("properties")
                            .getJSONArray("timeseries").getJSONObject(0).getJSONObject("data")
                        val temp = data.getJSONObject("instant").getJSONObject("details").getDouble("air_temperature")
                        val sky = data.optJSONObject("next_1_hours")?.optJSONObject("summary")
                            ?.optString("symbol_code")?.substringBefore("_")?.replace("rainshowers", "rain showers")
                        cachedKey = key
                        cachedReport = "Forecast: $temp °C" + (sky?.let { ", " + it } ?: "") + " · MET Norway (api.met.no, CC BY 4.0)"
                        expires = response.headers.getDate("Expires")?.time ?: System.currentTimeMillis() + 1_800_000
                        cachedReport
                    }
                }
            }.getOrDefault("")
            withContext(Dispatchers.Main) { result(summary) }
        }
    }
}
