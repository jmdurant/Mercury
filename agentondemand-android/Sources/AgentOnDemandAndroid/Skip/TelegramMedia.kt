package agent.on.demand.android

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaPlayer
import android.media.MediaRecorder
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import kotlinx.coroutines.*
import java.io.File

/** A single local audio session. Voice notes never use the live agent transport. */
object TelegramMedia {
    private val main = Handler(Looper.getMainLooper())
    // Dispatch downloads on the next main-loop turn. An immediate failure
    // must not advance the queue before the current Job has been assigned.
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private data class Recording(val recorder: MediaRecorder, val chat: Long, val file: File, val start: Long)
    private data class Note(val chat: Long, val message: Long, val file: Int)
    private var recording: Recording? = null
    private var player: MediaPlayer? = null
    private var current: Note? = null
    private var download: Job? = null
    private var focus: Pair<AudioManager, AudioFocusRequest>? = null
    private val queue = ArrayDeque<Note>()

    fun startRecording(context: Context, chat: Long): String {
        if (!AndroidVoiceAudioHelper.hasRecordPermission(context)) {
            AndroidDeviceBridge.requestRecordAudioPermission()
            return "Allow microphone access, then tap Record again."
        }
        if (recording != null) return "A recording is already in progress."
        stopPlaying()
        var recorder: MediaRecorder? = null
        var file: File? = null
        return try {
            file = File.createTempFile("note-", ".ogg", context.cacheDir)
            @Suppress("DEPRECATION")
            val rec = if (android.os.Build.VERSION.SDK_INT >= 31) MediaRecorder(context) else MediaRecorder()
            recorder = rec
            rec.setAudioSource(MediaRecorder.AudioSource.MIC)
            rec.setOutputFormat(MediaRecorder.OutputFormat.OGG)
            rec.setAudioEncoder(MediaRecorder.AudioEncoder.OPUS)
            rec.setAudioSamplingRate(48000)
            rec.setAudioChannels(1)
            rec.setAudioEncodingBitRate(32000)
            rec.setOutputFile(file)
            rec.setOnErrorListener { _, _, _ ->
                main.post {
                    if (recording?.recorder === rec) {
                        finishRecording(false)
                        AndroidTdlibHelper.emit("record_error", "Recording interrupted. Please try again.")
                    }
                }
            }
            rec.prepare()
            rec.start()
            recording = Recording(rec, chat, file, SystemClock.elapsedRealtime())
            ""
        } catch (_: Exception) {
            runCatching { recorder?.release() }
            file?.delete()
            "Could not start voice recording."
        }
    }

    fun finishRecording(send: Boolean, once: Boolean = false) {
        val note = recording ?: return
        recording = null
        val length = SystemClock.elapsedRealtime() - note.start
        val stopped = runCatching { note.recorder.stop() }.isSuccess
        runCatching { note.recorder.release() }
        if (!send || !stopped || length < 450L || note.file.length() == 0L) {
            note.file.delete()
            if (send) AndroidTdlibHelper.emit("error", "No voice note sent. Record a longer message.")
            return
        }
        AndroidTdlibHelper.sendVoice(note.chat, note.file, ((length + 500) / 1000).toInt().coerceAtLeast(1), once)
    }

    fun play(context: Context, chat: Long, message: Long, file: Int, automatic: Boolean) {
        if (recording != null) return
        val next = Note(chat, message, file)
        if (!automatic) stopPlaying()
        if (next == current || next in queue || queue.size >= 20) return
        queue.addLast(next)
        if (current == null) playNext(context)
    }

    private fun playNext(context: Context) {
        val note = queue.removeFirstOrNull() ?: return
        current = note
        val key = note.chat.toString() + ":" + note.message
        AndroidTdlibHelper.emit("loading_note", key)
        download = scope.launch {
            try {
                val path = withTimeoutOrNull(20_000L) { AndroidTdlibHelper.filePath(note.file) }.orEmpty()
                if (current !== note) return@launch
                check(path.isNotBlank())
                val attributes = AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build()
                val manager = context.getSystemService(AudioManager::class.java)
                val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
                    .setAudioAttributes(attributes)
                    .setOnAudioFocusChangeListener({ if (it < 0 && current === note) stopPlaying() }, main)
                    .build()
                check(manager.requestAudioFocus(request) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED)
                focus = manager to request
                val audio = MediaPlayer()
                player = audio
                audio.setAudioAttributes(attributes)
                audio.setDataSource(path)
                audio.setOnPreparedListener {
                    if (current === note) {
                        runCatching { it.start() }
                            .onSuccess {
                                AndroidTdlibHelper.emit("playing", key)
                                AndroidTdlibHelper.listened(note.chat, note.message)
                            }
                            .onFailure { complete(context, note, true) }
                    }
                }
                audio.setOnCompletionListener { complete(context, note, false) }
                audio.setOnErrorListener { _, _, _ -> complete(context, note, true); true }
                audio.prepareAsync()
            } catch (e: CancellationException) {
                throw e
            } catch (_: Exception) { complete(context, note, true) }
        }
    }

    private fun complete(context: Context, note: Note, failed: Boolean) {
        if (current !== note) return
        releasePlayer()
        if (failed) AndroidTdlibHelper.emit("error", "Could not play this voice note. Tap Play to retry.")
        playNext(context)
    }

    private fun releasePlayer() {
        current = null
        player?.release()
        player = null
        focus?.let { (manager, request) -> manager.abandonAudioFocusRequest(request) }
        focus = null
        AndroidTdlibHelper.emit("playing", "")
    }

    // Autoplay can queue notes from chats other than the visible one.
    // Remove only the affected messages and keep the remaining order.
    fun removeDeleted(context: Context, chat: Long, deleted: Set<Long>) {
        queue.removeAll { it.chat == chat && it.message in deleted }
        val active = current ?: return
        if (active.chat != chat || active.message !in deleted) return
        download?.cancel()
        download = null
        releasePlayer()
        playNext(context)
    }

    fun stopPlaying() {
        queue.clear()
        download?.cancel()
        download = null
        if (current != null) releasePlayer()
    }

    fun reset() {
        main.post {
            finishRecording(false)
            stopPlaying()
        }
    }
}
