package agent.on.demand.android

import android.app.AlertDialog
import android.graphics.Bitmap
import android.graphics.ImageDecoder
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.EditText
import android.view.WindowManager
import androidx.activity.result.contract.ActivityResultContracts
import androidx.appcompat.app.AppCompatActivity
import androidx.lifecycle.lifecycleScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File

/** Decode only the selected item and re-encode at chat resolution without EXIF. */
class TelegramPhotoPicker(private val host: AppCompatActivity) {
    private data class Target(val chat: Long, val title: String, val allowOnce: Boolean,
                              val caption: String, val accepted: (String) -> Unit, val session: Long)
    private var target: Target? = null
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
                if (destination.session != AndroidTdlibHelper.session ||
                    TelegramNotifications.openChat != destination.chat) {
                    AndroidTdlibHelper.emit("error", "The conversation changed. Pick the photo again.")
                    return@launch
                }
                val preview = ImageView(host).apply {
                    adjustViewBounds = true
                    maxHeight = host.resources.displayMetrics.heightPixels / 2
                    setImageBitmap(image)
                }
                val caption = EditText(host).apply {
                    hint = "Caption"
                    setText(destination.caption)
                    setSelection(text.length)
                    maxLines = 5
                }
                val content = LinearLayout(host).apply {
                    orientation = LinearLayout.VERTICAL
                    addView(preview)
                    addView(caption)
                }
                val prompt = AlertDialog.Builder(host).setTitle("Send photo to " + destination.title + "?")
                    .setView(ScrollView(host).apply { addView(content) }).setNegativeButton("Cancel", null)
                    .setPositiveButton("Send") { _, _ -> send(destination, image, false, caption.text.toString()) }
                if (destination.allowOnce) prompt.setNeutralButton("View once") { _, _ -> send(destination, image, true, caption.text.toString()) }
                val dialog = prompt.create()
                dialog.window?.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_STATE_ALWAYS_HIDDEN)
                dialog.show()
            }.onFailure { AndroidTdlibHelper.emit("error", "Could not load the selected photo.") }
        }
    }

    fun open(chat: Long, title: String, allowOnce: Boolean, caption: String, accepted: (String) -> Unit) {
        if (target != null) return
        target = Target(chat, title, allowOnce, caption, accepted, AndroidTdlibHelper.session)
        runCatching { picker.launch("image/*") }.onFailure {
            target = null
            AndroidTdlibHelper.emit("error", "No photo picker is available.")
        }
    }

    private fun send(destination: Target, image: Bitmap, once: Boolean, caption: String) {
        host.lifecycleScope.launch(Dispatchers.IO) {
            var output: File? = null
            runCatching {
                val file = File.createTempFile("photo-", ".jpg", host.cacheDir)
                output = file
                file.outputStream().use { check(image.compress(Bitmap.CompressFormat.JPEG, 88, it)) }
                AndroidTdlibHelper.sendPhoto(destination.chat, file, image.width, image.height, once,
                    caption, destination.session) { destination.accepted(destination.caption) }
            }.onFailure {
                output?.delete()
                AndroidTdlibHelper.emit("error", "Could not prepare the selected photo.")
            }
        }
    }
}
