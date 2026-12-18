package agent.on.demand.android

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.database.Cursor
import android.net.Uri
import android.provider.CalendarContract
import androidx.core.content.ContextCompat
import androidx.health.connect.client.HealthConnectClient
import androidx.health.connect.client.records.ExerciseSessionRecord
import androidx.health.connect.client.records.HeartRateRecord
import androidx.health.connect.client.records.SleepSessionRecord
import androidx.health.connect.client.records.StepsRecord
import androidx.health.connect.client.request.AggregateRequest
import androidx.health.connect.client.request.ReadRecordsRequest
import androidx.health.connect.client.time.TimeRangeFilter
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.temporal.ChronoUnit
import java.util.Date
import java.util.Locale

object AndroidHealthHelper {
    private fun clientOrNull(context: Context): HealthConnectClient? {
        val status = runCatching { HealthConnectClient.getSdkStatus(context) }.getOrDefault(HealthConnectClient.SDK_UNAVAILABLE)
        if (status != HealthConnectClient.SDK_AVAILABLE) return null
        return runCatching { HealthConnectClient.getOrCreate(context) }.getOrNull()
    }

    fun isAvailable(context: Context): Boolean = clientOrNull(context) != null

    fun latestHeartRateBpm(context: Context): Int {
        val hc = clientOrNull(context) ?: return -1
        return runCatching {
            runBlocking {
                val now = Instant.now()
                val req = ReadRecordsRequest(
                    recordType = HeartRateRecord::class,
                    timeRangeFilter = TimeRangeFilter.between(now.minus(30, ChronoUnit.MINUTES), now)
                )
                val records = hc.readRecords(req).records
                val sample = records.flatMap { it.samples }.maxByOrNull { it.time }
                sample?.beatsPerMinute?.toInt() ?: -1
            }
        }.getOrDefault(-1)
    }

    fun todaySteps(context: Context): Int {
        val hc = clientOrNull(context) ?: return -1
        return runCatching {
            runBlocking {
                val startOfDay = LocalDate.now().atStartOfDay(ZoneId.systemDefault()).toInstant()
                val now = Instant.now()
                val req = AggregateRequest(
                    metrics = setOf(StepsRecord.COUNT_TOTAL),
                    timeRangeFilter = TimeRangeFilter.between(startOfDay, now)
                )
                val total = hc.aggregate(req)[StepsRecord.COUNT_TOTAL]
                total?.toInt() ?: -1
            }
        }.getOrDefault(-1)
    }

    fun sleepSummary(context: Context): String {
        val hc = clientOrNull(context) ?: return ""
        return runCatching {
            runBlocking {
                val now = Instant.now()
                val req = ReadRecordsRequest(
                    recordType = SleepSessionRecord::class,
                    timeRangeFilter = TimeRangeFilter.between(now.minus(24, ChronoUnit.HOURS), now)
                )
                val sessions = hc.readRecords(req).records
                val totalMinutes = sessions.sumOf { ChronoUnit.MINUTES.between(it.startTime, it.endTime) }
                if (totalMinutes <= 0) "" else "Slept ${totalMinutes / 60}h ${totalMinutes % 60}m in the last 24h"
            }
        }.getOrDefault("")
    }

    fun workoutSummary(context: Context): String {
        val hc = clientOrNull(context) ?: return ""
        return runCatching {
            runBlocking {
                val now = Instant.now()
                val request = ReadRecordsRequest(
                    recordType = ExerciseSessionRecord::class,
                    timeRangeFilter = TimeRangeFilter.between(now.minus(7, ChronoUnit.DAYS), now),
                    ascendingOrder = false, pageSize = 1
                )
                val workout = hc.readRecords(request).records.firstOrNull() ?: return@runBlocking ""
                val minutes = ChronoUnit.MINUTES.between(workout.startTime, workout.endTime)
                "Last workout: $minutes minutes on " + workout.startTime.atZone(ZoneId.systemDefault()).toLocalDate()
            }
        }.getOrDefault("")
    }

    fun calendarSummary(context: Context): String {
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.READ_CALENDAR) != PackageManager.PERMISSION_GRANTED) {
            return ""
        }
        return runCatching {
            val now = System.currentTimeMillis()
            val end = now + 12L * 3600L * 1000L
            val builder: Uri.Builder = CalendarContract.Instances.CONTENT_URI.buildUpon()
            android.content.ContentUris.appendId(builder, now - 3600_000L)
            android.content.ContentUris.appendId(builder, end)
            val projection = arrayOf(
                CalendarContract.Instances.TITLE,
                CalendarContract.Instances.BEGIN,
                CalendarContract.Instances.END,
                CalendarContract.Instances.ALL_DAY
            )
            val fmt = SimpleDateFormat("h:mm a", Locale.getDefault())
            var ongoing: Pair<String, Long>? = null
            var upcoming: Pair<String, Long>? = null
            val cursor: Cursor? = context.contentResolver.query(
                builder.build(),
                projection,
                null,
                null,
                "${CalendarContract.Instances.BEGIN} ASC"
            )
            cursor?.use {
                while (it.moveToNext()) {
                    val allDay = it.getInt(3) != 0
                    if (allDay) continue
                    val title = it.getString(0) ?: "Event"
                    val begin = it.getLong(1)
                    val finish = it.getLong(2)
                    if (begin <= now && finish > now && ongoing == null) {
                        ongoing = title to finish
                    } else if (begin > now && upcoming == null) {
                        upcoming = title to begin
                    }
                }
            }
            when {
                ongoing != null -> "Busy until ${fmt.format(Date(ongoing!!.second))} - ${ongoing!!.first}"
                upcoming != null -> "Next: ${upcoming!!.first} at ${fmt.format(Date(upcoming!!.second))}"
                else -> ""
            }
        }.getOrDefault("")
    }

    fun jsonSnapshot(context: Context): String {
        val obj = JSONObject()
        val hr = latestHeartRateBpm(context)
        if (hr >= 0) obj.put("heart_rate_bpm", hr)
        val steps = todaySteps(context)
        if (steps >= 0) obj.put("steps", steps)
        val battery = AndroidDeviceBridge.batterySummary(context)
        if (battery.isNotBlank()) obj.put("battery", battery)
        val loc = AndroidDeviceBridge.lastKnownLocation(context)
        if (loc.contains(",")) {
            val parts = loc.split(",")
            val lat = parts[0].toDoubleOrNull()
            val lon = parts[1].toDoubleOrNull()
            if (lat != null && lon != null) {
                obj.put("location", JSONObject().put("lat", lat).put("lon", lon))
            }
        }
        obj.put("platform", "android")
        obj.put("timestamp", System.currentTimeMillis() / 1000L)
        return obj.toString(2)
    }
}
