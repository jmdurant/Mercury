package agent.on.demand.android

import android.app.AlertDialog
import android.graphics.Bitmap
import android.graphics.ImageDecoder
import android.widget.ImageView
import androidx.activity.result.contract.ActivityResultContracts
import androidx.appcompat.app.AppCompatActivity
import androidx.lifecycle.lifecycleScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File

/** Decode only the selected item and re-encode at chat resolution without EXIF. */
class TelegramPhotoPicker(private val host: AppCompatActivity) {
    private var target: Triple<Long, String, Boolean>? = null
    private val picker = host.registerForActivityResult(ActivityResultContracts.GetContent()) { uri ->
        val destination = target
        target = null
        if (uri != null && destination != null) host.lifecycleScope.launch {
            runCatching {
                val image = withContext(Dispatchers.IO) {
                    val source = ImageDecoder.createSource(host.contentResolver, uri)
                    ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
                        val w = info.size.width
                        val h = info.size.height
                        val scale = (1600.0 / maxOf(w, h)).coerceAtMost(1.0)
                        decoder.setTargetSize(maxOf(1, (w * scale).toInt()), maxOf(1, (h * scale).toInt()))
                        decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
                    }
                }
                val preview = ImageView(host).apply {
                    adjustViewBounds = true
                    maxHeight = host.resources.displayMetrics.heightPixels / 2
                    setImageBitmap(image)
                }
                val prompt = AlertDialog.Builder(host).setTitle("Send photo to " + destination.second + "?")
                    .setView(preview).setNegativeButton("Cancel", null)
                    .setPositiveButton("Send") { _, _ -> send(destination.first, image, false) }
                if (destination.third) prompt.setNeutralButton("View once") { _, _ -> send(destination.first, image, true) }
                prompt.show()
            }.onFailure { AndroidTdlibHelper.emit("error", "Could not load the selected photo.") }
        }
    }

    fun open(chat: Long, title: String, allowOnce: Boolean) {
        target = Triple(chat, title, allowOnce)
        runCatching { picker.launch("image/*") }.onFailure {
            target = null
            AndroidTdlibHelper.emit("error", "No photo picker is available.")
        }
    }

    private fun send(chat: Long, image: Bitmap, once: Boolean) {
        host.lifecycleScope.launch(Dispatchers.IO) {
            var output: File? = null
            runCatching {
                val file = File.createTempFile("photo-", ".jpg", host.cacheDir)
                output = file
                file.outputStream().use { check(image.compress(Bitmap.CompressFormat.JPEG, 88, it)) }
                AndroidTdlibHelper.sendPhoto(chat, file, image.width, image.height, once)
            }.onFailure {
                output?.delete()
                AndroidTdlibHelper.emit("error", "Could not prepare the selected photo.")
            }
        }
    }
}
