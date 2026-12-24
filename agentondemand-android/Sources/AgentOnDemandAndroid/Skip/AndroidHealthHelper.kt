package agent.on.demand.android

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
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
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONObject
import java.time.Instant
import java.time.LocalDate
import java.time.ZoneId
import java.time.temporal.ChronoUnit

object AndroidHealthHelper {
    private fun clientOrNull(context: Context): HealthConnectClient? {
        val status = runCatching { HealthConnectClient.getSdkStatus(context) }.getOrDefault(HealthConnectClient.SDK_UNAVAILABLE)
        if (status != HealthConnectClient.SDK_AVAILABLE) return null
        return runCatching { HealthConnectClient.getOrCreate(context) }.getOrNull()
    }

    fun isAvailable(context: Context): Boolean = clientOrNull(context) != null

    // Called on the Swift worker pool. Bound waits even if a provider stops responding.
    private fun <T> readHealth(fallback: T, read: suspend () -> T): T = runCatching {
        runBlocking { withTimeoutOrNull(4_000L) { read() } ?: fallback }
    }.getOrDefault(fallback)

    fun latestHeartRateBpm(context: Context): Int {
        val hc = clientOrNull(context) ?: return -1
        return readHealth(-1) {
            val now = Instant.now()
            val req = ReadRecordsRequest(
                recordType = HeartRateRecord::class,
                timeRangeFilter = TimeRangeFilter.between(now.minus(30, ChronoUnit.MINUTES), now)
            )
            val records = hc.readRecords(req).records
            val sample = records.flatMap { it.samples }.maxByOrNull { it.time }
            sample?.beatsPerMinute?.toInt() ?: -1
        }
    }

    fun todaySteps(context: Context): Int {
        val hc = clientOrNull(context) ?: return -1
        return readHealth(-1) {
            val startOfDay = LocalDate.now().atStartOfDay(ZoneId.systemDefault()).toInstant()
            val now = Instant.now()
            val req = AggregateRequest(
                metrics = setOf(StepsRecord.COUNT_TOTAL),
                timeRangeFilter = TimeRangeFilter.between(startOfDay, now)
            )
            val total = hc.aggregate(req)[StepsRecord.COUNT_TOTAL]
            total?.toInt() ?: -1
        }
    }

    fun sleepSummary(context: Context): String {
        val hc = clientOrNull(context) ?: return ""
        return readHealth("") {
            val now = Instant.now()
            val start = LocalDate.now().minusDays(1).atStartOfDay(ZoneId.systemDefault()).toInstant()
            val duration = SleepSessionRecord.SLEEP_DURATION_TOTAL
            val result = hc.aggregate(AggregateRequest(
                metrics = setOf(duration), timeRangeFilter = TimeRangeFilter.between(start, now)
            ))
            val minutes = result[duration]?.toMinutes() ?: return@readHealth ""
            if (minutes <= 0) "" else "Sleep since yesterday at midnight: ${minutes / 60}h ${minutes % 60}m"
        }
    }

    // Use public Health Connect categories only. Titles and notes may contain private text.
    private fun workoutType(type: Int): String = when (type) {
        ExerciseSessionRecord.EXERCISE_TYPE_OTHER_WORKOUT -> "other workout"
        ExerciseSessionRecord.EXERCISE_TYPE_BADMINTON -> "badminton"
        ExerciseSessionRecord.EXERCISE_TYPE_BASEBALL -> "baseball"
        ExerciseSessionRecord.EXERCISE_TYPE_BASKETBALL -> "basketball"
        ExerciseSessionRecord.EXERCISE_TYPE_BIKING -> "biking"
        ExerciseSessionRecord.EXERCISE_TYPE_BIKING_STATIONARY -> "stationary cycling"
        ExerciseSessionRecord.EXERCISE_TYPE_BOOT_CAMP -> "boot camp"
        ExerciseSessionRecord.EXERCISE_TYPE_BOXING -> "boxing"
        ExerciseSessionRecord.EXERCISE_TYPE_CALISTHENICS -> "calisthenics"
        ExerciseSessionRecord.EXERCISE_TYPE_CRICKET -> "cricket"
        ExerciseSessionRecord.EXERCISE_TYPE_DANCING -> "dancing"
        ExerciseSessionRecord.EXERCISE_TYPE_ELLIPTICAL -> "elliptical"
        ExerciseSessionRecord.EXERCISE_TYPE_EXERCISE_CLASS -> "exercise class"
        ExerciseSessionRecord.EXERCISE_TYPE_FENCING -> "fencing"
        ExerciseSessionRecord.EXERCISE_TYPE_FOOTBALL_AMERICAN -> "American football"
        ExerciseSessionRecord.EXERCISE_TYPE_FOOTBALL_AUSTRALIAN -> "Australian football"
        ExerciseSessionRecord.EXERCISE_TYPE_FRISBEE_DISC -> "frisbee"
        ExerciseSessionRecord.EXERCISE_TYPE_GOLF -> "golf"
        ExerciseSessionRecord.EXERCISE_TYPE_GUIDED_BREATHING -> "guided breathing"
        ExerciseSessionRecord.EXERCISE_TYPE_GYMNASTICS -> "gymnastics"
        ExerciseSessionRecord.EXERCISE_TYPE_HANDBALL -> "handball"
        ExerciseSessionRecord.EXERCISE_TYPE_HIGH_INTENSITY_INTERVAL_TRAINING -> "high-intensity interval training"
        ExerciseSessionRecord.EXERCISE_TYPE_HIKING -> "hiking"
        ExerciseSessionRecord.EXERCISE_TYPE_ICE_HOCKEY -> "ice hockey"
        ExerciseSessionRecord.EXERCISE_TYPE_ICE_SKATING -> "ice skating"
        ExerciseSessionRecord.EXERCISE_TYPE_MARTIAL_ARTS -> "martial arts"
        ExerciseSessionRecord.EXERCISE_TYPE_PADDLING -> "paddling"
        ExerciseSessionRecord.EXERCISE_TYPE_PARAGLIDING -> "paragliding"
        ExerciseSessionRecord.EXERCISE_TYPE_PILATES -> "pilates"
        ExerciseSessionRecord.EXERCISE_TYPE_RACQUETBALL -> "racquetball"
        ExerciseSessionRecord.EXERCISE_TYPE_ROCK_CLIMBING -> "rock climbing"
        ExerciseSessionRecord.EXERCISE_TYPE_ROLLER_HOCKEY -> "roller hockey"
        ExerciseSessionRecord.EXERCISE_TYPE_ROWING -> "rowing"
        ExerciseSessionRecord.EXERCISE_TYPE_ROWING_MACHINE -> "rowing machine"
        ExerciseSessionRecord.EXERCISE_TYPE_RUGBY -> "rugby"
        ExerciseSessionRecord.EXERCISE_TYPE_RUNNING -> "running"
        ExerciseSessionRecord.EXERCISE_TYPE_RUNNING_TREADMILL -> "treadmill running"
        ExerciseSessionRecord.EXERCISE_TYPE_SAILING -> "sailing"
        ExerciseSessionRecord.EXERCISE_TYPE_SCUBA_DIVING -> "scuba diving"
        ExerciseSessionRecord.EXERCISE_TYPE_SKATING -> "skating"
        ExerciseSessionRecord.EXERCISE_TYPE_SKIING -> "skiing"
        ExerciseSessionRecord.EXERCISE_TYPE_SNOWBOARDING -> "snowboarding"
        ExerciseSessionRecord.EXERCISE_TYPE_SNOWSHOEING -> "snowshoeing"
        ExerciseSessionRecord.EXERCISE_TYPE_SOCCER -> "soccer"
        ExerciseSessionRecord.EXERCISE_TYPE_SOFTBALL -> "softball"
        ExerciseSessionRecord.EXERCISE_TYPE_SQUASH -> "squash"
        ExerciseSessionRecord.EXERCISE_TYPE_STAIR_CLIMBING -> "stair climbing"
        ExerciseSessionRecord.EXERCISE_TYPE_STAIR_CLIMBING_MACHINE -> "stair climbing machine"
        ExerciseSessionRecord.EXERCISE_TYPE_STRENGTH_TRAINING -> "strength training"
        ExerciseSessionRecord.EXERCISE_TYPE_STRETCHING -> "stretching"
        ExerciseSessionRecord.EXERCISE_TYPE_SURFING -> "surfing"
        ExerciseSessionRecord.EXERCISE_TYPE_SWIMMING_OPEN_WATER -> "open water swimming"
        ExerciseSessionRecord.EXERCISE_TYPE_SWIMMING_POOL -> "pool swimming"
        ExerciseSessionRecord.EXERCISE_TYPE_TABLE_TENNIS -> "table tennis"
        ExerciseSessionRecord.EXERCISE_TYPE_TENNIS -> "tennis"
        ExerciseSessionRecord.EXERCISE_TYPE_VOLLEYBALL -> "volleyball"
        ExerciseSessionRecord.EXERCISE_TYPE_WALKING -> "walking"
        ExerciseSessionRecord.EXERCISE_TYPE_WATER_POLO -> "water polo"
        ExerciseSessionRecord.EXERCISE_TYPE_WEIGHTLIFTING -> "weightlifting"
        ExerciseSessionRecord.EXERCISE_TYPE_WHEELCHAIR -> "wheelchair"
        ExerciseSessionRecord.EXERCISE_TYPE_YOGA -> "yoga"
        else -> "unknown activity"
    }

    fun workoutSummary(context: Context): String {
        val hc = clientOrNull(context) ?: return ""
        return readHealth("") {
            val now = Instant.now()
            val request = ReadRecordsRequest(
                recordType = ExerciseSessionRecord::class,
                timeRangeFilter = TimeRangeFilter.between(now.minus(7, ChronoUnit.DAYS), now),
                ascendingOrder = false, pageSize = 1
            )
            val workout = hc.readRecords(request).records.firstOrNull() ?: return@readHealth ""
            val minutes = ChronoUnit.MINUTES.between(workout.startTime, workout.endTime)
            "Last workout: ${workoutType(workout.exerciseType)}, $minutes minutes on " + workout.startTime.atZone(ZoneId.systemDefault()).toLocalDate()
        }
    }

    fun calendarSummary(context: Context): String {
        if (ContextCompat.checkSelfPermission(context, Manifest.permission.READ_CALENDAR) != PackageManager.PERMISSION_GRANTED) {
            return "denied"
        }
        return try {
            val now = System.currentTimeMillis()
            val end = now + 8L * 3600_000L
            val builder: Uri.Builder = CalendarContract.Instances.CONTENT_URI.buildUpon()
            android.content.ContentUris.appendId(builder, now)
            android.content.ContentUris.appendId(builder, end)
            val projection = arrayOf(
                CalendarContract.Instances.TITLE, CalendarContract.Instances.BEGIN,
                CalendarContract.Instances.END, CalendarContract.Instances.ALL_DAY,
                CalendarContract.Instances.STATUS, CalendarContract.Instances.SELF_ATTENDEE_STATUS,
                CalendarContract.Instances.AVAILABILITY
            )
            val meetings = org.json.JSONArray()
            val cursor = context.contentResolver.query(builder.build(), projection, null, null, null)
                ?: return "unavailable"
            cursor.use {
                while (it.moveToNext()) {
                    if (it.getInt(3) != 0 || it.getInt(4) == CalendarContract.Events.STATUS_CANCELED ||
                        it.getInt(5) == CalendarContract.Attendees.ATTENDEE_STATUS_DECLINED ||
                        it.getInt(6) == CalendarContract.Events.AVAILABILITY_FREE) continue
                    val start = it.getLong(1)
                    val finish = it.getLong(2)
                    if (start >= end || finish <= now || finish <= start) continue
                    meetings.put(JSONObject().put("start", start).put("end", finish)
                        .put("title", if (start > now) it.getString(0).orEmpty() else ""))
                }
            }
            JSONObject().put("now", now).put("zone", ZoneId.systemDefault().id)
                .put("meetings", meetings).toString()
        } catch (_: SecurityException) {
            "denied"
        } catch (_: Exception) {
            "unavailable"
        }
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
