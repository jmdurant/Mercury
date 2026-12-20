package agent.on.demand.android

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.AudioTrack
import android.media.MediaRecorder
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.NoiseSuppressor
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Base64
import androidx.core.content.ContextCompat
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import kotlin.math.sqrt

object AndroidVoiceAudioHelper {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val playbackExecutor = Executors.newSingleThreadExecutor()
    private val running = AtomicBoolean(false)
    private val generation = AtomicInteger(0)
    private val playbackGeneration = AtomicInteger(0)
    // Owned by playbackExecutor. AudioTrack.write only enqueues the samples.
    private var writtenFrames = 0L
    private var playbackFailure: (() -> Unit)? = null

    private var focus: Pair<AudioManager, AudioFocusRequest>? = null
    @Volatile private var recorder: AudioRecord? = null
    @Volatile private var aec: AcousticEchoCanceler? = null
    @Volatile private var ns: NoiseSuppressor? = null
    @Volatile private var track: AudioTrack? = null
    @Volatile private var captureThread: Thread? = null

    fun hasRecordPermission(context: Context): Boolean =
        ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED

    /**
     * Starts full-duplex PCM16 capture + playback with hardware echo cancellation.
     * Returns empty string on success, or an actionable error message on failure.
     */
    fun start(
        context: Context,
        inputSampleRate: Int,
        outputSampleRate: Int,
        onCaptured: (String, Double) -> Unit,
        onPlaybackDone: (Int) -> Unit,
        onInterrupted: (String) -> Unit
    ): String {
        stop()
        if (!hasRecordPermission(context)) {
            AndroidDeviceBridge.requestRecordAudioPermission()
            return "Allow microphone permission in Android, then tap Talk again."
        }
        val minRecBuf = AudioRecord.getMinBufferSize(
            inputSampleRate,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT
        )
        if (minRecBuf <= 0) return "Microphone format ($inputSampleRate Hz PCM16) is unavailable on this device."

        val minPlayBuf = AudioTrack.getMinBufferSize(
            outputSampleRate,
            AudioFormat.CHANNEL_OUT_MONO,
            AudioFormat.ENCODING_PCM_16BIT
        )
        if (minPlayBuf <= 0) return "Audio output format ($outputSampleRate Hz PCM16) is unavailable on this device."

        return try {
            val rec = AudioRecord(
                MediaRecorder.AudioSource.VOICE_COMMUNICATION,
                inputSampleRate,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
                maxOf(minRecBuf * 2, inputSampleRate / 5)
            )
            if (rec.state != AudioRecord.STATE_INITIALIZED) {
                rec.release()
                return "Could not initialize Android microphone capture."
            }
            recorder = rec
            if (AcousticEchoCanceler.isAvailable()) {
                aec = AcousticEchoCanceler.create(rec.audioSessionId)?.apply { enabled = true }
            }
            if (NoiseSuppressor.isAvailable()) {
                ns = NoiseSuppressor.create(rec.audioSessionId)?.apply { enabled = true }
            }

            val attrs = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_VOICE_COMMUNICATION)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                .build()
            val outFormat = AudioFormat.Builder()
                .setSampleRate(outputSampleRate)
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                .build()
            val outTrack = AudioTrack.Builder()
                .setAudioAttributes(attrs)
                .setAudioFormat(outFormat)
                .setBufferSizeInBytes(maxOf(minPlayBuf * 2, outputSampleRate / 2))
                .setTransferMode(AudioTrack.MODE_STREAM)
                .build()
            if (outTrack.state != AudioTrack.STATE_INITIALIZED) {
                outTrack.release()
                stop()
                return "Could not initialize Android voice playback."
            }

            track = outTrack
            // A short reply after a gap can sit below the default 250 ms restart
            // threshold forever. Keep the queue capacity, but let the first packet
            // start playback. Older Android releases use the effective buffer size.
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                outTrack.setStartThresholdInFrames(1)
            } else {
                outTrack.setBufferSizeInFrames(minPlayBuf / 2)
            }
            playbackExecutor.execute { writtenFrames = 0 }
            val currentGen = generation.incrementAndGet()
            fun interrupt(message: String) {
                if (generation.get() != currentGen || !running.get()) return
                stop()
                onInterrupted(message)
            }
            val manager = context.getSystemService(AudioManager::class.java)
                ?: error("Audio service unavailable")
            val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
                .setAudioAttributes(attrs)
                .setWillPauseWhenDucked(true)
                .setOnAudioFocusChangeListener({ change ->
                    if (change < 0) interrupt("Voice interrupted by another app. Tap Talk to reconnect.")
                }, mainHandler)
                .build()
            if (manager.requestAudioFocus(request) != AudioManager.AUDIOFOCUS_REQUEST_GRANTED) {
                stop()
                return "Audio is busy. Return to the app and tap Talk to retry."
            }
            focus = manager to request
            running.set(true)
            outTrack.play()
            resumeCapture = {
                val inputGen = captureGeneration.incrementAndGet()
                fun capturing() = running.get() && generation.get() == currentGen &&
                    captureGeneration.get() == inputGen
                rec.startRecording()
                check(rec.recordingState == AudioRecord.RECORDSTATE_RECORDING) { "Microphone did not start." }

                // ~40ms PCM16 frame size (e.g. 1920 bytes at 24 kHz, 1280 bytes at 16 kHz)
                val chunkBytes = (inputSampleRate / 25) * 2
                val thread = Thread({
                    val buf = ByteArray(chunkBytes)
                    while (capturing()) {
                        val read = try { rec.read(buf, 0, buf.size) } catch (_: RuntimeException) { -1 }
                        if (read <= 0) {
                            mainHandler.post { if (capturing()) interrupt("Microphone stopped. Tap Talk to reconnect.") }
                            break
                        }
                        if (read > 1) {
                            val valid = read - (read % 2)
                            val rms = computeRms(buf, valid)
                            val b64 = Base64.encodeToString(buf, 0, valid, Base64.NO_WRAP)
                            mainHandler.post {
                                if (capturing()) {
                                    onCaptured(b64, rms)
                                }
                            }
                        }
                    }
                }, "AgentVoiceCapture")
                captureThread = thread
                thread.start()
            }
            AgentVoiceService.start(context)
            resumeCapture?.invoke()
            playbackDoneCallback = onPlaybackDone
            playbackFailure = { interrupt("Audio playback stopped. Tap Talk to reconnect.") }
            ""
        } catch (e: Throwable) {
            stop()
            "Voice audio setup failed: ${e.message ?: "unknown error"}"
        }
    }

    @Volatile private var playbackDoneCallback: ((Int) -> Unit)? = null

    fun playBase64(base64: String, sequence: Int) {
        val currentGen = generation.get()
        val epoch = playbackGeneration.get()
        if (!running.get()) return
        val bytes = runCatching { Base64.decode(base64, Base64.DEFAULT) }.getOrNull() ?: return
        if (bytes.isEmpty()) return
        playbackExecutor.execute {
            if (!running.get() || generation.get() != currentGen || playbackGeneration.get() != epoch) return@execute
            val out = track ?: return@execute
            val written = runCatching { out.write(bytes, 0, bytes.size, AudioTrack.WRITE_BLOCKING) }.getOrDefault(-1)
            if (written != bytes.size) {
                mainHandler.post { if (generation.get() == currentGen && playbackGeneration.get() == epoch) playbackFailure?.invoke() }
                return@execute
            }
            writtenFrames += written / 2
            val target = writtenFrames
            val deadline = android.os.SystemClock.elapsedRealtime() + 5000L
            mainHandler.post {
                fun checkPresented() {
                    if (!running.get() || generation.get() != currentGen || playbackGeneration.get() != epoch) return
                    val presented = runCatching { out.playbackHeadPosition.toLong() and 0xffffffffL }
                        .getOrElse { playbackFailure?.invoke(); return }
                    when {
                        presented >= target -> playbackDoneCallback?.invoke(sequence)
                        android.os.SystemClock.elapsedRealtime() >= deadline -> playbackFailure?.invoke()
                        else -> mainHandler.postDelayed({ checkPresented() }, 15)
                    }
                }
                checkPresented()
            }
        }
    }

    fun clearPlayback() {
        val out = track ?: return
        playbackGeneration.incrementAndGet()
        runCatching { out.pause() }
        playbackExecutor.execute {
            runCatching {
                out.pause()
                out.flush()
                writtenFrames = 0
                if (running.get()) out.play()
            }
        }
    }

    // Keep audio output and focus alive for the reply. Invalidate posted frames
    // before stopping the recorder so even a rapid second press is isolated.
    private val captureGeneration = AtomicInteger(0)
    private var resumeCapture: (() -> Unit)? = null

    fun setCapture(enabled: Boolean): String {
        if (!running.get()) return "Voice has ended."
        return try {
            if (enabled) {
                if (captureThread == null) resumeCapture?.invoke()
            } else {
                captureGeneration.incrementAndGet()
                recorder?.stop()
                captureThread?.join(200)
                check(captureThread?.isAlive != true)
                captureThread = null
            }
            ""
        } catch (_: Exception) {
            stop()
            "Microphone interrupted. Tap Talk to reconnect."
        }
    }

    fun stop() {
        AgentVoiceService.stop()
        resumeCapture = null
        captureGeneration.incrementAndGet()
        running.set(false)
        generation.incrementAndGet()
        focus?.let { (manager, request) -> runCatching { manager.abandonAudioFocusRequest(request) } }
        focus = null
        playbackDoneCallback = null
        playbackFailure = null
        runCatching { recorder?.stop() }
        runCatching { captureThread?.join(200) }
        captureThread = null
        runCatching { aec?.release() }; aec = null
        runCatching { ns?.release() }; ns = null
        runCatching { recorder?.release() }; recorder = null
        val oldTrack = track
        track = null
        runCatching { oldTrack?.pause() } // wake a blocking write before releasing the track
        playbackExecutor.execute {
            runCatching { oldTrack?.pause() }
            runCatching { oldTrack?.flush() }
            runCatching { oldTrack?.release() }
        }
    }

    private fun computeRms(pcm: ByteArray, length: Int): Double {
        val samples = length / 2
        if (samples <= 0) return 0.0
        var sum = 0.0
        var i = 0
        while (i + 1 < length) {
            val lo = pcm[i].toInt() and 0xFF
            val hi = pcm[i + 1].toInt()
            val sample = ((hi shl 8) or lo).toShort().toDouble() / 32768.0
            sum += sample * sample
            i += 2
        }
        return sqrt(sum / samples)
    }
}
