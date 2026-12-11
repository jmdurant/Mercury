package agent.on.demand.android

import android.os.Handler
import android.os.Looper
import android.util.Base64
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import okio.ByteString
import okio.ByteString.Companion.toByteString
import org.json.JSONArray
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.TimeUnit

object AndroidWebSocketHelper {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val client = OkHttpClient.Builder()
        .pingInterval(20, TimeUnit.SECONDS)
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(0, TimeUnit.MILLISECONDS)
        .build()

    private val sockets = ConcurrentHashMap<String, WebSocket>()
    @Volatile
    private var eventCallback: ((String, String, String) -> Unit)? = null

    fun setEventCallback(callback: (String, String, String) -> Unit) {
        eventCallback = callback
    }

    private fun emit(id: String, kind: String, payload: String) {
        mainHandler.post {
            eventCallback?.invoke(id, kind, payload)
        }
    }

    fun connect(id: String, url: String, headersJSON: String) {
        close(id)
        val builder = try {
            Request.Builder().url(url)
        } catch (e: Throwable) {
            emit(id, "close", e.message ?: "Invalid URL")
            return
        }
        if (headersJSON.isNotBlank()) {
            runCatching {
                val arr = JSONArray(headersJSON)
                for (i in 0 until arr.length()) {
                    val pair = arr.getJSONArray(i)
                    if (pair.length() == 2) {
                        builder.addHeader(pair.getString(0), pair.getString(1))
                    }
                }
            }
        }
        lateinit var wsRef: WebSocket
        wsRef = client.newWebSocket(builder.build(), object : WebSocketListener() {
            override fun onOpen(webSocket: WebSocket, response: Response) {
                if (sockets[id] !== webSocket) return
                emit(id, "open", "")
            }

            override fun onMessage(webSocket: WebSocket, text: String) {
                if (sockets[id] !== webSocket) return
                emit(id, "text", text)
            }

            override fun onMessage(webSocket: WebSocket, bytes: ByteString) {
                if (sockets[id] !== webSocket) return
                val b64 = Base64.encodeToString(bytes.toByteArray(), Base64.NO_WRAP)
                emit(id, "binary", b64)
            }

            override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
                webSocket.close(1000, null)
            }

            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                if (sockets.remove(id, webSocket)) {
                    emit(id, "close", reason.ifBlank { "closed ($code)" })
                }
            }

            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                if (sockets.remove(id, webSocket)) {
                    val code = response?.code
                    val msg = t.message ?: (if (code != null) "HTTP $code" else "connection failed")
                    emit(id, "close", msg)
                }
            }
        })
        sockets[id] = wsRef
    }

    fun sendText(id: String, text: String) {
        sockets[id]?.send(text)
    }

    fun sendBinaryBase64(id: String, base64: String) {
        val bytes = runCatching { Base64.decode(base64, Base64.DEFAULT) }.getOrNull() ?: return
        sockets[id]?.send(bytes.toByteString())
    }

    fun close(id: String) {
        val existing = sockets.remove(id) ?: return
        existing.close(1000, "client close")
    }
}
