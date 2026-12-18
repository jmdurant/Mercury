package agent.on.demand.android

import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Base64
import dev.g000sha256.tdl.TdlClient
import dev.g000sha256.tdl.TdlResult
import dev.g000sha256.tdl.dto.AuthorizationState
import dev.g000sha256.tdl.dto.Chat
import dev.g000sha256.tdl.dto.ChatTypePrivate
import dev.g000sha256.tdl.dto.ChatTypeSecret
import dev.g000sha256.tdl.dto.ChatTypeSupergroup
import dev.g000sha256.tdl.dto.BlockListMain
import dev.g000sha256.tdl.dto.UserTypeDeleted
import dev.g000sha256.tdl.dto.UserTypeRegular
import dev.g000sha256.tdl.dto.SecretChatStateReady
import dev.g000sha256.tdl.dto.SecretChatStateClosed
import dev.g000sha256.tdl.dto.MessageSelfDestructTypeImmediately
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
import dev.g000sha256.tdl.dto.InputMessageContent
import dev.g000sha256.tdl.dto.InputMessagePhoto
import dev.g000sha256.tdl.dto.InputMessageVoiceNote
import dev.g000sha256.tdl.dto.InputFileLocal
import dev.g000sha256.tdl.dto.InputPhoto
import dev.g000sha256.tdl.dto.InputVoiceNote
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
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

    fun emit(kind: String, payload: String) {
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
            td.notificationGroupUpdates.collect { update ->
                TelegramNotifications.update(ctx, td, update)
            }
        }
        scope.launch {
            td.newMessageUpdates.collect { update ->
                // Resolve the chat before allowing any automation. Missing metadata
                // must never be interpreted as permission to act on a message.
                val msg = update.message
                val chat = td.getChat(msg.chatId)
                val automatic = chat is TdlResult.Success && chat.result.type !is ChatTypeSecret &&
                    msg.selfDestructType == null && msg.autoDeleteIn <= 0.0
                val obj = messageToJSON(msg).put("automatic", automatic)
                emit("new_message", obj.toString())
                emit("chats_dirty", "")
            }
        }
        scope.launch {
            td.messageContentUpdates.collect { update ->
                val current = td.getMessage(update.chatId, update.messageId)
                if (current is TdlResult.Success) emit("message_content", messageToJSON(current.result).toString())
                emit("chats_dirty", "")
            }
        }
        scope.launch {
            td.messageSendSucceededUpdates.collect { update ->
                finishUpload(update.message.chatId, update.oldMessageId)
                emit("sent", messageToJSON(update.message).put("oldId", update.oldMessageId).toString())
            }
        }
        scope.launch {
            td.messageSendFailedUpdates.collect { update ->
                finishUpload(update.message.chatId, update.oldMessageId)
                emit("sent", messageToJSON(update.message).put("oldId", update.oldMessageId).toString())
                emit("error", "Telegram did not deliver the message.")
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
            td.secretChatUpdates.collect { emit("chats_dirty", "") }
        }
        scope.launch {
            td.chatMessageAutoDeleteTimeUpdates.collect {
                emit("timer", it.chatId.toString() + ":" + it.messageAutoDeleteTime)
                emit("chats_dirty", "")
            }
        }
        listOf(
            td.chatLastMessageUpdates, td.chatReadInboxUpdates, td.chatTitleUpdates,
            td.chatPositionUpdates, td.chatAddedToListUpdates, td.chatRemovedFromListUpdates,
            td.chatDraftMessageUpdates, td.chatBlockListUpdates, td.userUpdates, td.supergroupUpdates
        ).forEach { updates ->
            scope.launch { updates.collect { emit("chats_dirty", "") } }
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
                TelegramMedia.reset()
                TelegramNotifications.clear(ctx)
                lastAuthState = "logging_out"
                emit("auth", lastAuthState)
            }
            is AuthorizationStateClosed -> {
                client = null
                synchronized(uploads) { uploads.values.forEach { it.delete() }; uploads.clear() }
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

    private suspend fun regularPeer(td: TdlClient, chat: Chat, me: Long?): Long? {
        val peer = (chat.type as? ChatTypePrivate)?.userId ?: return null
        if (me == null || me == peer) return null
        val user = td.getUser(peer)
        return if (user is TdlResult.Success && user.result.type is UserTypeRegular) peer else null
    }

    private suspend fun chatRow(td: TdlClient, chat: Chat, me: Long?): JSONObject {
        val secret = chat.type as? ChatTypeSecret
        val peer = (chat.type as? ChatTypePrivate)?.userId
        val user = (peer ?: secret?.userId)?.let {
            val result = td.getUser(it)
            if (result is TdlResult.Success) result.result else null
        }
        val group = (chat.type as? ChatTypeSupergroup)?.let {
            val result = td.getSupergroup(it.supergroupId)
            if (result is TdlResult.Success) result.result else null
        }
        val status = user?.verificationStatus ?: group?.verificationStatus
        val last = chat.lastMessage
        val state = if (secret != null) {
            val result = td.getSecretChat(secret.secretChatId)
            when (if (result is TdlResult.Success) result.result.state else null) {
                is SecretChatStateReady -> "ready"
                is SecretChatStateClosed -> "closed"
                else -> "pending"
            }
        } else ""
        val subtitle = when {
            secret != null -> "Secret Chat"
            last == null -> ""
            last.selfDestructType != null || last.autoDeleteIn > 0.0 -> "Disappearing message"
            else -> describeContent(last.content)
        }
        return JSONObject().put("id", chat.id).put("title", chat.title)
            .put("subtitle", subtitle).put("unread", chat.unreadCount).put("date", last?.date ?: 0)
            .put("secretState", state).put("timer", chat.messageAutoDeleteTime)
            .put("firstName", user?.firstName).put("lastName", user?.lastName)
            .put("username", (user?.usernames ?: group?.usernames)?.activeUsernames?.firstOrNull())
            .put("deleted", user?.type is UserTypeDeleted).put("blocked", chat.blockList is BlockListMain)
            .put("scam", status?.isScam == true).put("fake", status?.isFake == true)
            .put("canStartSecret", peer != null && me != null && peer != me && user?.type is UserTypeRegular)
    }

    fun createSecret(chatId: Long) {
        val td = client ?: return emit("privacy_error", "Connect to Telegram first.")
        scope.launch {
            val created = runCatching {
                val me = td.getMe()
                val src = td.getChat(chatId)
                check(me is TdlResult.Success && src is TdlResult.Success)
                val peer = requireNotNull(regularPeer(td, src.result, me.result.id))
                val res = td.createNewSecretChat(peer)
                check(res is TdlResult.Success && res.result.type is ChatTypeSecret)
                chatRow(td, res.result, me.result.id).put("source", chatId)
            }.getOrNull()
            if (td !== client) return@launch
            if (created == null) emit("privacy_error", "Telegram could not start this Secret Chat.")
            else emit("secret_created", created.toString())
        }
    }

    fun setTimer(chatId: Long, seconds: Int) {
        val td = client ?: return emit("privacy_error", "Connect to Telegram first.")
        scope.launch {
            val ok = runCatching { td.setChatMessageAutoDeleteTime(chatId, seconds) is TdlResult.Success }.getOrDefault(false)
            if (td !== client) return@launch
            if (ok) emit("timer_saved", chatId.toString() + ":" + seconds)
            else emit("privacy_error", "Telegram did not change the timer. Check your chat permissions.")
        }
    }

    fun loadChats(limit: Int, onResult: (String) -> Unit) {
        val td = client
        if (td == null) {
            mainHandler.post { onResult("[]") }
            return
        }
        scope.launch {
            val arr = JSONArray()
            val me = td.getMe()
            val myId = if (me is TdlResult.Success) me.result.id else null
            val chatsRes = td.getChats(ChatListMain(), limit)
            if (chatsRes is TdlResult.Success) {
                for (chatId in chatsRes.result.chatIds) {
                    val chatRes = td.getChat(chatId)
                    if (chatRes !is TdlResult.Success) continue
                    val chat = chatRes.result
                    if (chat.positions.none { it.list is ChatListMain && it.order != 0L }) continue
                    arr.put(chatRow(td, chat, myId))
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

    private val uploads = mutableMapOf<Pair<Long, Long>, File>()

    private fun finishUpload(chat: Long, temporary: Long) {
        synchronized(uploads) { uploads.remove(chat to temporary) }?.delete()
    }

    fun sendText(chatId: Long, text: String) {
        if (text.isBlank()) return
        send(chatId, InputMessageText(FormattedText(text.trim(), emptyArray()), null, true))
    }

    internal fun sendVoice(chatId: Long, file: File, duration: Int, once: Boolean) {
        val voice = InputVoiceNote(InputFileLocal(file.path), duration, byteArrayOf())
        send(chatId, InputMessageVoiceNote(voice, null, if (once) MessageSelfDestructTypeImmediately() else null), file)
    }

    fun sendPhoto(chatId: Long, file: File, width: Int, height: Int, once: Boolean) {
        val photo = InputPhoto(InputFileLocal(file.path), null, null, intArrayOf(), width, height)
        send(chatId, InputMessagePhoto(photo, null, false, if (once) MessageSelfDestructTypeImmediately() else null, false), file)
    }

    private fun send(chat: Long, content: InputMessageContent, staged: File? = null) {
        val td = client
        if (td == null || lastAuthState != "ready") {
            staged?.delete()
            emit("error", "Connect to Telegram before sending.")
            return
        }
        scope.launch {
            val result = td.sendMessage(chat, null, null, null, null, content)
            if (result is TdlResult.Success && staged != null && result.result.sendingState != null) {
                synchronized(uploads) { uploads[chat to result.result.id] = staged }
            } else {
                staged?.delete()
                if (result is TdlResult.Failure) emit("error", result.message)
            }
        }
    }

    internal suspend fun filePath(id: Int): String = withContext(Dispatchers.IO) {
        val td = client ?: return@withContext ""
        val result = td.downloadFile(id, 16, 0L, 0L, true)
        if (result !is TdlResult.Success || td !== client || !result.result.local.isDownloadingCompleted) ""
        else result.result.local.path
    }

    fun fetchFile(id: Int, callback: (String) -> Unit) {
        scope.launch {
            val path = runCatching {
                withTimeoutOrNull(20_000L) { filePath(id) }
                    ?.takeIf { it.isNotBlank() }
                    ?.let { File(it) }
                    ?.takeIf { it.isFile && it.canRead() && it.length() > 0 }
                    ?.absolutePath
            }.getOrNull()
            mainHandler.post { callback(path.orEmpty()) }
        }
    }

    fun listened(chat: Long, message: Long) {
        val td = client ?: return
        scope.launch { td.openMessageContent(chat, message) }
    }

    fun openChat(chatId: Long) {
        TelegramNotifications.openChat = chatId
        val td = client ?: return
        scope.launch { runCatching { td.openChat(chatId) } }
    }

    fun closeChat(chatId: Long) {
        if (TelegramNotifications.openChat == chatId) TelegramNotifications.openChat = null
        val td = client ?: return
        scope.launch { runCatching { td.closeChat(chatId) } }
    }

    internal suspend fun notificationAction(chat: Long, message: Long, reply: String?): Boolean {
        val td = client ?: return false
        if (lastAuthState != "ready") return false
        if (reply != null) {
            if (reply.isBlank()) return false
            val text = InputMessageText(FormattedText(reply.trim(), emptyArray()), null, false)
            if (td.sendMessage(chat, null, null, null, null, text) !is TdlResult.Success) return false
        }
        return td.viewMessages(chat, longArrayOf(message), null, true) is TdlResult.Success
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
        .put("failed", m.sendingState is dev.g000sha256.tdl.dto.MessageSendingStateFailed)
        .put("kind", if (m.content is MessageText) "text" else "other")
        .apply {
            if (m.selfDestructType != null && m.content !is MessageText) {
                put("kind", "other")
                put("text", "Disappearing message")
                return@apply
            }
            when (val content = m.content) {
                is MessageVoiceNote -> {
                    put("kind", "voice")
                    put("fileId", content.voiceNote.voice.id)
                    put("duration", content.voiceNote.duration)
                    put("text", content.caption.text)
                }
                is MessagePhoto -> if (!content.hasSpoiler && !content.isSecret) {
                    val sizes = content.photo.sizes.filter { it.width > 0 && it.height > 0 }
                    val size = sizes.filter { maxOf(it.width, it.height) <= 1280 }.maxByOrNull { it.width }
                        ?: sizes.minByOrNull { it.width }
                    if (size != null) {
                        put("kind", "photo")
                        put("fileId", size.photo.id)
                        put("text", content.caption.text)
                    }
                }
                else -> Unit
            }
        }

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
