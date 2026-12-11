package agent.on.demand.android

import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Base64
import dev.g000sha256.tdl.TdlClient
import dev.g000sha256.tdl.TdlResult
import dev.g000sha256.tdl.dto.AuthorizationState
import dev.g000sha256.tdl.dto.AuthorizationStateClosed
import dev.g000sha256.tdl.dto.AuthorizationStateClosing
import dev.g000sha256.tdl.dto.AuthorizationStateLoggingOut
import dev.g000sha256.tdl.dto.AuthorizationStateReady
import dev.g000sha256.tdl.dto.AuthorizationStateWaitCode
import dev.g000sha256.tdl.dto.AuthorizationStateWaitPassword
import dev.g000sha256.tdl.dto.AuthorizationStateWaitPhoneNumber
import dev.g000sha256.tdl.dto.AuthorizationStateWaitTdlibParameters
import dev.g000sha256.tdl.dto.ChatListMain
import dev.g000sha256.tdl.dto.FormattedText
import dev.g000sha256.tdl.dto.InputMessageText
import dev.g000sha256.tdl.dto.Message
import dev.g000sha256.tdl.dto.MessageAnimation
import dev.g000sha256.tdl.dto.MessageAudio
import dev.g000sha256.tdl.dto.MessageCall
import dev.g000sha256.tdl.dto.MessageContent
import dev.g000sha256.tdl.dto.MessageDocument
import dev.g000sha256.tdl.dto.MessageLocation
import dev.g000sha256.tdl.dto.MessagePhoto
import dev.g000sha256.tdl.dto.MessageSticker
import dev.g000sha256.tdl.dto.MessageText
import dev.g000sha256.tdl.dto.MessageVideo
import dev.g000sha256.tdl.dto.MessageVoiceNote
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancelChildren
import kotlinx.coroutines.launch
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.security.SecureRandom

object AndroidTdlibHelper {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    @Volatile private var appContext: Context? = null
    @Volatile private var client: TdlClient? = null
    @Volatile private var configuredApiId: Int = 0
    @Volatile private var configuredApiHash: String = ""
    @Volatile private var eventCallback: ((String, String) -> Unit)? = null
    @Volatile private var lastAuthState: String = "idle"

    fun setEventCallback(callback: (String, String) -> Unit) {
        eventCallback = callback
        emit("auth", lastAuthState)
    }

    private fun emit(kind: String, payload: String) {
        mainHandler.post { eventCallback?.invoke(kind, payload) }
    }

    fun start(context: Context, apiId: Int, apiHash: String) {
        appContext = context.applicationContext
        if (apiId > 0 && apiHash.isNotBlank()) {
            configuredApiId = apiId
            configuredApiHash = apiHash.trim()
        }
        if (configuredApiId <= 0 || configuredApiHash.isBlank()) {
            lastAuthState = "needs_credentials"
            emit("auth", lastAuthState)
            return
        }
        if (client != null) {
            emit("auth", lastAuthState)
            return
        }
        createClient()
    }

    private fun createClient() {
        val ctx = appContext ?: return
        scope.coroutineContext.cancelChildren()
        val td = TdlClient.create()
        client = td
        scope.launch {
            runCatching { td.setLogVerbosityLevel(0) }
        }
        scope.launch {
            td.authorizationStateUpdates.collect { update ->
                handleAuthState(ctx, td, update.authorizationState)
            }
        }
        scope.launch {
            td.newMessageUpdates.collect { update ->
                val obj = messageToJSON(update.message)
                emit("new_message", obj.toString())
                emit("chats_dirty", "")
            }
        }
        scope.launch {
            td.messageContentUpdates.collect { update ->
                val obj = JSONObject()
                    .put("chatId", update.chatId)
                    .put("messageId", update.messageId)
                    .put("text", describeContent(update.newContent))
                emit("message_content", obj.toString())
                emit("chats_dirty", "")
            }
        }
        scope.launch {
            td.deleteMessagesUpdates.collect { update ->
                if (!update.isPermanent) return@collect
                val ids = JSONArray()
                for (id in update.messageIds) ids.put(id)
                val obj = JSONObject()
                    .put("chatId", update.chatId)
                    .put("messageIds", ids)
                emit("delete_messages", obj.toString())
            }
        }
        scope.launch {
            td.chatLastMessageUpdates.collect { emit("chats_dirty", "") }
        }
        scope.launch {
            td.chatReadInboxUpdates.collect { emit("chats_dirty", "") }
        }
    }

    private suspend fun handleAuthState(ctx: Context, td: TdlClient, state: AuthorizationState) {
        when (state) {
            is AuthorizationStateWaitTdlibParameters -> {
                lastAuthState = "connecting"
                emit("auth", lastAuthState)
                val dbDir = File(ctx.filesDir, "tdlib").apply { mkdirs() }
                val filesDir = File(ctx.cacheDir, "tdlib_files").apply { mkdirs() }
                val res = td.setTdlibParameters(
                    useTestDc = false,
                    databaseDirectory = dbDir.absolutePath,
                    filesDirectory = filesDir.absolutePath,
                    databaseEncryptionKey = getOrCreateDbKey(ctx),
                    useFileDatabase = true,
                    useChatInfoDatabase = true,
                    useMessageDatabase = true,
                    useSecretChats = true,
                    apiId = configuredApiId,
                    apiHash = configuredApiHash,
                    systemLanguageCode = "en-US",
                    deviceModel = AndroidDeviceBridge.deviceModel().ifBlank { "Android" },
                    systemVersion = "Android ${Build.VERSION.RELEASE}",
                    applicationVersion = "1.0.0"
                )
                if (res is TdlResult.Failure) {
                    emit("error", "TDLib init failed: ${res.message}")
                }
            }
            is AuthorizationStateWaitPhoneNumber -> {
                lastAuthState = "wait_phone"
                emit("auth", lastAuthState)
            }
            is AuthorizationStateWaitCode -> {
                lastAuthState = "wait_code"
                emit("auth", lastAuthState)
            }
            is AuthorizationStateWaitPassword -> {
                lastAuthState = "wait_password"
                emit("auth", lastAuthState)
            }
            is AuthorizationStateReady -> {
                lastAuthState = "ready"
                emit("auth", lastAuthState)
                emit("chats_dirty", "")
            }
            is AuthorizationStateLoggingOut, is AuthorizationStateClosing -> {
                lastAuthState = "logging_out"
                emit("auth", lastAuthState)
            }
            is AuthorizationStateClosed -> {
                client = null
                runCatching { File(ctx.filesDir, "tdlib").deleteRecursively() }
                lastAuthState = "closed"
                emit("auth", lastAuthState)
                if (configuredApiId > 0 && configuredApiHash.isNotBlank()) {
                    createClient()
                }
            }
            else -> {
                lastAuthState = state.javaClass.simpleName
                emit("auth", lastAuthState)
            }
        }
    }

    private fun getOrCreateDbKey(ctx: Context): ByteArray {
        val existing = AndroidDeviceBridge.loadSecret(ctx, "tdlibDbKey")
        if (existing.isNotBlank()) {
            val decoded = runCatching { Base64.decode(existing, Base64.DEFAULT) }.getOrNull()
            if (decoded != null && decoded.size == 32) return decoded
        }
        val key = ByteArray(32)
        SecureRandom().nextBytes(key)
        AndroidDeviceBridge.saveSecret(ctx, "tdlibDbKey", Base64.encodeToString(key, Base64.NO_WRAP))
        return key
    }

    // MARK: - Auth Actions

    fun submitPhone(phone: String) {
        val td = client ?: return
        scope.launch {
            val res = td.setAuthenticationPhoneNumber(phone.trim(), null)
            if (res is TdlResult.Failure) emit("error", res.message)
        }
    }

    fun submitCode(code: String) {
        val td = client ?: return
        scope.launch {
            val res = td.checkAuthenticationCode(code.trim())
            if (res is TdlResult.Failure) emit("error", res.message)
        }
    }

    fun submitPassword(password: String) {
        val td = client ?: return
        scope.launch {
            val res = td.checkAuthenticationPassword(password)
            if (res is TdlResult.Failure) emit("error", res.message)
        }
    }

    fun logOut() {
        val td = client ?: return
        scope.launch {
            val res = td.logOut()
            if (res is TdlResult.Failure) emit("error", res.message)
        }
    }

    // MARK: - Chats & Messages

    fun loadChats(limit: Int, onResult: (String) -> Unit) {
        val td = client
        if (td == null) {
            mainHandler.post { onResult("[]") }
            return
        }
        scope.launch {
            val arr = JSONArray()
            val chatsRes = td.getChats(ChatListMain(), limit)
            if (chatsRes is TdlResult.Success) {
                for (chatId in chatsRes.result.chatIds) {
                    val chatRes = td.getChat(chatId)
                    if (chatRes is TdlResult.Success) {
                        val chat = chatRes.result
                        val lastMsg = chat.lastMessage
                        val subtitle = lastMsg?.let { describeContent(it.content) } ?: ""
                        val item = JSONObject()
                            .put("id", chat.id)
                            .put("title", chat.title)
                            .put("subtitle", subtitle)
                            .put("unread", chat.unreadCount)
                            .put("date", lastMsg?.date ?: 0)
                        arr.put(item)
                    }
                }
            }
            mainHandler.post { onResult(arr.toString()) }
        }
    }

    fun loadHistory(chatId: Long, limit: Int, onResult: (String) -> Unit) {
        val td = client
        if (td == null) {
            mainHandler.post { onResult("[]") }
            return
        }
        scope.launch {
            val collected = mutableListOf<Message>()
            var fromMessageId = 0L
            for (i in 0 until 8) {
                val res = td.getChatHistory(chatId, fromMessageId, 0, limit, false)
                if (res !is TdlResult.Success) break
                val batch = res.result.messages.filterNotNull()
                if (batch.isEmpty()) break
                collected.addAll(batch)
                val oldest = batch.last().id
                if (collected.size >= limit || oldest == 0L) break
                fromMessageId = oldest
            }
            val arr = JSONArray()
            for (m in collected.reversed()) {
                arr.put(messageToJSON(m))
            }
            mainHandler.post { onResult(arr.toString()) }
        }
    }

    fun sendText(chatId: Long, text: String) {
        val td = client ?: return
        val trimmed = text.trim()
        if (trimmed.isEmpty()) return
        scope.launch {
            val content = InputMessageText(
                text = FormattedText(text = trimmed, entities = emptyArray()),
                linkPreviewOptions = null,
                clearDraft = true
            )
            val res = td.sendMessage(
                chatId = chatId,
                topicId = null,
                replyTo = null,
                options = null,
                replyMarkup = null,
                inputMessageContent = content
            )
            if (res is TdlResult.Failure) emit("error", res.message)
        }
    }

    fun openChat(chatId: Long) {
        val td = client ?: return
        scope.launch { runCatching { td.openChat(chatId) } }
    }

    fun closeChat(chatId: Long) {
        val td = client ?: return
        scope.launch { runCatching { td.closeChat(chatId) } }
    }

    fun markRead(chatId: Long, messageId: Long) {
        val td = client ?: return
        if (messageId <= 0L) return
        scope.launch {
            runCatching { td.viewMessages(chatId, longArrayOf(messageId), null, true) }
        }
    }

    private fun messageToJSON(m: Message): JSONObject = JSONObject()
        .put("id", m.id)
        .put("chatId", m.chatId)
        .put("text", describeContent(m.content))
        .put("date", m.date)
        .put("isOutgoing", m.isOutgoing)

    private fun describeContent(content: MessageContent): String = when (content) {
        is MessageText -> content.text.text
        is MessagePhoto -> content.caption.text.ifBlank { "📷 Photo" }
        is MessageVoiceNote -> content.caption.text.ifBlank { "🎤 Voice message" }
        is MessageVideo -> content.caption.text.ifBlank { "📹 Video" }
        is MessageAnimation -> content.caption.text.ifBlank { "🎞️ GIF" }
        is MessageAudio -> content.caption.text.ifBlank { "🎵 Audio" }
        is MessageDocument -> content.caption.text.ifBlank { "📎 Document" }
        is MessageSticker -> content.sticker.emoji.ifBlank { "Sticker" }
        is MessageLocation -> "📍 Location"
        is MessageCall -> if (content.isVideo) "📹 Video call" else "📞 Call"
        else -> content.javaClass.simpleName
    }
}
