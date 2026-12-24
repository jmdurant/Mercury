package agent.on.demand.android

import android.content.Context
import dev.g000sha256.tdl.dto.CallbackQueryPayloadData
import dev.g000sha256.tdl.dto.InlineKeyboardButton
import dev.g000sha256.tdl.dto.InlineKeyboardButtonTypeCallback
import dev.g000sha256.tdl.dto.InlineKeyboardButtonTypeUrl
import dev.g000sha256.tdl.dto.ReplyMarkupInlineKeyboard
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
import dev.g000sha256.tdl.dto.TextEntityTypeSpoiler
import dev.g000sha256.tdl.dto.TextEntityTypePre
import dev.g000sha256.tdl.dto.TextEntityTypePreCode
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
import dev.g000sha256.tdl.dto.MessageInteractionInfo
import dev.g000sha256.tdl.dto.ReactionTypeEmoji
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
    @Volatile var session = 0L
        private set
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
        session++
        val owner = session
        client = td
        fun emitMessage(kind: String, payload: String) {
            mainHandler.post {
                if (td === client && session == owner) eventCallback?.invoke(kind, payload)
            }
        }
        scope.launch {
            runCatching { td.setLogVerbosityLevel(0) }
        }
        scope.launch {
            td.authorizationStateUpdates.collect { update ->
                handleAuthState(ctx, td, update.authorizationState)
            }
        }
        scope.launch {
            td.connectionStateUpdates.collect { update ->
                val state = when (update.state) {
                    is dev.g000sha256.tdl.dto.ConnectionStateReady -> "ready"
                    is dev.g000sha256.tdl.dto.ConnectionStateConnecting -> "connecting"
                    is dev.g000sha256.tdl.dto.ConnectionStateConnectingToProxy -> "connectingToProxy"
                    is dev.g000sha256.tdl.dto.ConnectionStateWaitingForNetwork -> "waitingForNetwork"
                    is dev.g000sha256.tdl.dto.ConnectionStateUpdating -> "updating"
                    else -> "unknown"
                }
                emit("connection", state)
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
                val automatic = if (!msg.isOutgoing && msg.selfDestructType == null && msg.autoDeleteIn <= 0.0 &&
                    when (val content = msg.content) {
                        is MessageText -> !content.text.containsSpoiler()
                        is MessageVoiceNote -> !content.caption.containsSpoiler()
                        else -> false
                    }) {
                    val chat = td.getChat(msg.chatId)
                    chat is TdlResult.Success && chat.result.type !is ChatTypeSecret &&
                        eligibleForAutomation(chatRow(td, chat.result, null))
                } else false
                if (td !== client) return@collect
                val obj = messageToJSON(msg).put("automatic", automatic)
                emitMessage("new_message", obj.toString())
                emit("chats_dirty", "")
            }
        }
        scope.launch {
            td.messageInteractionInfoUpdates.collect { update ->
                if (client !== td || TelegramNotifications.openChat != update.chatId) return@collect
                emitMessage("reactions", JSONObject().put("chat", update.chatId).put("message", update.messageId)
                    .put("values", emojiReactions(update.interactionInfo)).toString())
            }
        }
        scope.launch {
            td.messageEditedUpdates.collect { update ->
                if (TelegramNotifications.openChat != update.chatId) return@collect
                val current = td.getMessage(update.chatId, update.messageId)
                if (current is TdlResult.Success && td === client) {
                    emitMessage("message_content", messageToJSON(current.result).toString())
                }
            }
        }
        scope.launch {
            td.messageContentUpdates.collect { update ->
                val current = td.getMessage(update.chatId, update.messageId)
                if (current is TdlResult.Success) emitMessage("message_content", messageToJSON(current.result).toString())
                emit("chats_dirty", "")
            }
        }
        scope.launch {
            td.messageSendSucceededUpdates.collect { update ->
                if (client !== td) return@collect
                uploads.finish(update.message.chatId, update.oldMessageId)
                emitMessage("sent", messageToJSON(update.message).put("oldId", update.oldMessageId).toString())
            }
        }
        scope.launch {
            td.messageSendFailedUpdates.collect { update ->
                if (client !== td) return@collect
                uploads.finish(update.message.chatId, update.oldMessageId)
                emitMessage("sent", messageToJSON(update.message).put("oldId", update.oldMessageId).toString())
                emit("error", "Telegram did not deliver the message.")
            }
        }
        scope.launch {
            td.deleteMessagesUpdates.collect { update ->
                if (update.fromCache && !update.isPermanent) return@collect
                val deleted = update.messageIds.toSet()
                mainHandler.post {
                    if (td === client) appContext?.let { TelegramMedia.removeDeleted(it, update.chatId, deleted) }
                }
                val ids = JSONArray()
                for (id in update.messageIds) ids.put(id)
                val obj = JSONObject()
                    .put("chatId", update.chatId)
                    .put("messageIds", ids)
                emitMessage("delete_messages", obj.toString())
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
                uploads.clear()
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

    // The inbox is paged. Always check live TDLib metadata, including chats
    // outside the current page, before dispatching a command or autoplay.
    private fun eligibleForAutomation(row: JSONObject): Boolean =
        row.optBoolean("resolved") && row.optString("secretState").isEmpty() &&
            !row.optBoolean("blocked") && !row.optBoolean("deleted") &&
            !row.optBoolean("scam") && !row.optBoolean("fake")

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
            .put("resolved", (peer == null || user != null) && (chat.type !is ChatTypeSupergroup || group != null))
            .put("secretState", state).put("timer", chat.messageAutoDeleteTime)
            .put("firstName", user?.firstName).put("lastName", user?.lastName)
            .put("username", (user?.usernames ?: group?.usernames)?.activeUsernames?.firstOrNull())
            .put("deleted", user?.type is UserTypeDeleted).put("blocked", chat.blockList is BlockListMain)
            .put("scam", status?.isScam == true).put("fake", status?.isFake == true)
            .put("canSendPhotos", chat.permissions.canSendPhotos)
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

    private fun emojiReactions(info: MessageInteractionInfo?): JSONArray {
        val values = JSONArray()
        for (item in info?.reactions?.reactions.orEmpty()) {
            val symbol = (item.type as? ReactionTypeEmoji)?.emoji ?: continue
            values.put(JSONObject().put("emoji", symbol).put("count", item.totalCount).put("chosen", item.isChosen))
        }
        return values
    }

    private fun matchesDeletionTarget(expected: Long, chat: Long, message: Long): Boolean =
        expected == session && chat != 0L && message != 0L && TelegramNotifications.openChat == chat

    fun deletion(chat: Long, message: Long, expected: Long, action: String, callback: (String) -> Unit) {
        val td = client
        fun current() = td === client && lastAuthState == "ready" &&
            matchesDeletionTarget(expected, chat, message)
        if (td == null || !current()) {
            mainHandler.post { callback("") }
            return
        }
        var payload = ""
        scope.launch {
            try {
                val result = td.getMessageProperties(chat, message)
                if (result !is TdlResult.Success || !current()) return@launch
                val rights = result.result
                if (action == "permissions") {
                    payload = JSONObject().put("onlyMe", rights.canBeDeletedOnlyForSelf)
                        .put("everyone", rights.canBeDeletedForAllUsers).toString()
                    return@launch
                }
                val revoke = when (action) {
                    "everyone" -> if (rights.canBeDeletedForAllUsers) true else return@launch
                    "local" -> if (rights.canBeDeletedOnlyForSelf) false else return@launch
                    else -> return@launch
                }
                if (current() && td.deleteMessages(chat, longArrayOf(message), revoke) is TdlResult.Success) {
                    payload = "ok"
                }
            } catch (error: Exception) {
                if (error is kotlinx.coroutines.CancellationException) throw error
            }
        }.invokeOnCompletion { mainHandler.post { callback(if (current()) payload else "") } }
    }

    fun reactions(chat: Long, message: Long, emoji: String, remove: Boolean, callback: (String) -> Unit) {
        val td = client
        val expected = session
        fun current() = td === client && lastAuthState == "ready" && expected == session &&
            TelegramNotifications.openChat == chat
        if (td == null || !current() || message == 0L) {
            mainHandler.post { callback("") }
            return
        }
        var payload = ""
        scope.launch {
            try {
                if (emoji.isEmpty()) {
                    val row = td.getMessage(chat, message)
                    if (row !is TdlResult.Success || !current() || row.result.sendingState != null ||
                        row.result.chatId != chat || row.result.id != message) return@launch
                    val response = td.getMessageAvailableReactions(chat, message, 4)
                    if (response !is TdlResult.Success) return@launch
                    val set = response.result
                    val allowed = JSONArray()
                    for (item in set.topReactions + set.recentReactions + set.popularReactions) {
                        val symbol = (item.type as? ReactionTypeEmoji)?.emoji ?: continue
                        if (!item.needsPremium) allowed.put(symbol)
                    }
                    payload = JSONObject().put("current", emojiReactions(row.result.interactionInfo))
                        .put("allowed", allowed).toString()
                } else {
                    if (!current()) return@launch
                    val type = ReactionTypeEmoji(emoji)
                    val response = if (remove) td.removeMessageReaction(chat, message, type)
                                    else td.addMessageReaction(chat, message, type, false, false)
                    if (response is TdlResult.Success) payload = "ok"
                }
            } catch (error: Exception) {
                if (error is kotlinx.coroutines.CancellationException) throw error
            }
        }.invokeOnCompletion { mainHandler.post { callback(if (current()) payload else "") } }
    }

    private fun searchText(content: MessageContent): String? {
        val field = when (content) {
            is MessageText -> content.text
            is MessagePhoto -> if (content.isSecret || content.hasSpoiler) return null else content.caption
            is MessageVideo -> if (content.isSecret || content.hasSpoiler) return null else content.caption
            is MessageAnimation -> if (content.isSecret || content.hasSpoiler) return null else content.caption
            is MessageVoiceNote -> content.caption
            is MessageDocument -> content.caption
            is MessageAudio -> content.caption
            else -> return null
        }
        return field.text.takeUnless { it.isBlank() || field.containsSpoiler() }
    }

    fun searchMessages(chat: Long, query: String, cursor: String, callback: (String) -> Unit) {
        val td = client
        val expected = session
        if (td == null || lastAuthState != "ready" || chat == 0L || query.isBlank()) {
            mainHandler.post { callback("") }
            return
        }
        fun current() = client === td && expected == session && TelegramNotifications.openChat == chat
        var payload = ""
        scope.launch {
            try {
                val info = td.getChat(chat)
                if (info !is TdlResult.Success || !current()) return@launch
                val messages: List<Message>
                val next: String
                if (info.result.type is ChatTypeSecret) {
                    val response = td.searchSecretMessages(chat, query, cursor, 30, null)
                    if (response !is TdlResult.Success) return@launch
                    messages = response.result.messages.filterNotNull()
                    next = response.result.nextOffset
                } else {
                    val response = td.searchChatMessages(chat, null, query, null,
                        if (cursor.isEmpty()) 0L else cursor.toLong(), 0, 30, null)
                    if (response !is TdlResult.Success) return@launch
                    messages = response.result.messages.filterNotNull()
                    next = response.result.nextFromMessageId.takeIf { it != 0L }?.toString().orEmpty()
                }
                val hits = JSONArray()
                val names = mutableMapOf<Long, String>()
                for (m in messages) {
                    if (!current()) return@launch
                    if (m.chatId != chat || m.selfDestructType != null || m.autoDeleteIn > 0.0) continue
                    val value = searchText(m.content) ?: continue
                    val user = (m.senderId as? dev.g000sha256.tdl.dto.MessageSenderUser)?.userId
                    val sender = if (m.isOutgoing) "You" else if (user == null) info.result.title else
                        names.getOrPut(user) {
                            val profile = td.getUser(user)
                            if (profile is TdlResult.Success)
                                (profile.result.firstName + " " + profile.result.lastName).trim()
                            else "Message"
                        }
                    val end = value.offsetByCodePoints(0, minOf(240, value.codePointCount(0, value.length)))
                    hits.put(JSONObject().put("id", m.id).put("chat", chat).put("date", m.date)
                        .put("sender", sender).put("preview", value.substring(0, end)))
                }
                payload = JSONObject().put("hits", hits).put("next", next).toString()
            } catch (error: Exception) {
                if (error is kotlinx.coroutines.CancellationException) throw error
            }
        }.invokeOnCompletion { mainHandler.post { callback(if (current()) payload else "") } }
    }

    fun loadHistory(chatId: Long, before: Long, limit: Int, onResult: (String) -> Unit) {
        val td = client
        val expected = session
        if (td == null || lastAuthState != "ready") {
            mainHandler.post { onResult("") }
            return
        }
        // Empty string signals a failed request. An empty JSON array is a real end of history.
        var payload = ""
        scope.launch {
            try {
                val response = td.getChatHistory(chatId, before, 0, limit, false)
                if (response is TdlResult.Success) {
                    val array = JSONArray()
                    for (message in response.result.messages.filterNotNull()) {
                        array.put(messageToJSON(message))
                    }
                    payload = array.toString()
                }
            } catch (error: Exception) {
                if (error is kotlinx.coroutines.CancellationException) throw error
            }
        }.invokeOnCompletion {
            mainHandler.post {
                onResult(if (client === td && session == expected && lastAuthState == "ready") payload else "")
            }
        }
    }

    private val uploads = TelegramUploads()

    private fun replyTarget(id: Long) = if (id == 0L) null else
        dev.g000sha256.tdl.dto.InputMessageReplyToMessage(id, null, 0, "")

    fun sendText(chatId: Long, text: String, replyId: Long, completed: (Boolean) -> Unit) {
        if (text.isBlank()) {
            mainHandler.post { completed(false) }
            return
        }
        send(chatId, InputMessageText(FormattedText(text.trim(), emptyArray()), null, true), replyId = replyId, completed = completed)
    }

    internal fun sendVoice(chatId: Long, file: File, duration: Int, once: Boolean) {
        val voice = InputVoiceNote(InputFileLocal(file.path), duration, byteArrayOf())
        send(chatId, InputMessageVoiceNote(voice, null, if (once) MessageSelfDestructTypeImmediately() else null), file)
    }

    private fun photoContent(file: File, width: Int, height: Int, once: Boolean, caption: String): InputMessagePhoto {
        val photo = InputPhoto(InputFileLocal(file.path), null, null, intArrayOf(), width, height)
        val text = caption.takeIf { it.isNotEmpty() }?.let { FormattedText(it, emptyArray()) }
        return InputMessagePhoto(photo, text, false, if (once) MessageSelfDestructTypeImmediately() else null, false)
    }

    fun sendPhoto(chatId: Long, file: File, width: Int, height: Int, once: Boolean,
                  caption: String, expectedSession: Long, accepted: (String) -> Unit) {
        if (session != expectedSession || TelegramNotifications.openChat != chatId) {
            file.delete()
            emit("error", "The conversation changed. Pick the photo again.")
            return
        }
        send(chatId, photoContent(file, width, height, once, caption), file, expectedSession) { ok -> if (ok) accepted(caption) }
    }

    private fun send(chat: Long, content: InputMessageContent, staged: File? = null,
                     expectedSession: Long = session, replyId: Long = 0L, completed: ((Boolean) -> Unit)? = null) {
        val td = client
        if (td == null || lastAuthState != "ready" || session != expectedSession) {
            staged?.delete()
            emit("error", "Connect to Telegram before sending.")
            mainHandler.post { completed?.invoke(false) }
            return
        }
        var accepted = false
        scope.launch {
            val result = try {
                td.sendMessage(chat, null, replyTarget(replyId), null, null, content)
            } catch (error: Exception) {
                staged?.delete()
                if (error is kotlinx.coroutines.CancellationException) throw error
                emit("error", "Telegram could not send the message.")
                return@launch
            }
            if (client !== td || lastAuthState != "ready") {
                staged?.delete()
                return@launch
            }
            if (result !is TdlResult.Success || result.result.sendingState is dev.g000sha256.tdl.dto.MessageSendingStateFailed) {
                staged?.delete()
                emit("error", if (result is TdlResult.Failure) result.message else "Telegram rejected the message.")
                return@launch
            }
            if (staged != null) uploads.register(chat, result.result.id, staged, result.result.sendingState != null)
            accepted = true
        }.invokeOnCompletion {
            // Release the composer even on cancellation. A stale session cannot clear a new draft.
            if (completed != null) mainHandler.post {
                completed(accepted && client === td && session == expectedSession)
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

    // Keep callback bytes in TDLib. Compare the displayed button with the latest
    // markup before dispatch so an edit cannot silently change a tap's meaning.
    private fun buttonKey(button: InlineKeyboardButton): String? {
        val data = when (val action = button.type) {
            is InlineKeyboardButtonTypeCallback -> "callback:" + Base64.encodeToString(action.data, Base64.NO_WRAP)
            is InlineKeyboardButtonTypeUrl -> {
                val url = android.net.Uri.parse(action.url)
                if (url.scheme?.lowercase() !in setOf("http", "https") || url.host.isNullOrBlank() ||
                    url.userInfo != null) return null
                "url:" + action.url
            }
            else -> return null
        }
        return Base64.encodeToString(java.security.MessageDigest.getInstance("SHA-256")
            .digest((data + "\u0000" + button.text).toByteArray()), Base64.NO_WRAP)
    }

    private fun buttons(markup: ReplyMarkupInlineKeyboard): JSONArray {
        val result = JSONArray()
        markup.rows.forEachIndexed { r, row ->
            val items = JSONArray()
            row.forEachIndexed { c, button ->
                val key = buttonKey(button)
                if (key != null && button.text.isNotBlank()) {
                    items.put(JSONObject().put("row", r).put("column", c)
                        .put("label", button.text).put("key", key))
                }
            }
            if (items.length() > 0) result.put(items)
        }
        return result
    }

    fun tapButton(chat: Long, message: Long, row: Int, column: Int, key: String) {
        val td = client ?: return
        val context = appContext ?: return
        fun active() = client === td && TelegramNotifications.openChat == chat && TelegramNotifications.foreground
        fun notice(text: String) {
            mainHandler.post {
                if (active() && text.isNotBlank()) android.widget.Toast.makeText(context, text, android.widget.Toast.LENGTH_LONG).show()
            }
        }
        if (!active()) return
        scope.launch {
            try {
                val result = td.getMessage(chat, message)
                if (!active()) return@launch
                if (result !is TdlResult.Success) return@launch notice("Message unavailable")
                val current = result.result
                val markup = current.replyMarkup as? ReplyMarkupInlineKeyboard
                val button = markup?.rows?.getOrNull(row)?.getOrNull(column)
                if (current.selfDestructType != null || button == null || buttonKey(button) != key) {
                    emit("message_content", messageToJSON(current).toString())
                    return@launch notice("The buttons changed. Choose again.")
                }
                when (val action = button.type) {
                    is InlineKeyboardButtonTypeCallback -> {
                        val answer = td.getCallbackQueryAnswer(chat, message, CallbackQueryPayloadData(action.data))
                        notice(if (answer is TdlResult.Success) answer.result.text else "Bot did not respond")
                    }
                    is InlineKeyboardButtonTypeUrl -> mainHandler.post {
                        if (active() && !AndroidDeviceBridge.openExternalURL(context, action.url)) notice("Cannot open this link")
                    }
                    else -> Unit
                }
            } catch (_: Exception) { notice("Could not use this button") }
        }
    }

    private fun FormattedText.containsSpoiler() = entities.any { it.type is TextEntityTypeSpoiler }

    // Mask before sending anything to Swift, including chat previews and clipboard data.
    // Kotlin and Telegram both count UTF-16 units, so subsequent code ranges stay aligned.
    private fun FormattedText.visibleText(): String {
        if (!containsSpoiler()) return text
        val masked = text.toCharArray()
        for (entity in entities) {
            if (entity.type !is TextEntityTypeSpoiler) continue
            val start = entity.offset
            if (start < 0 || start > text.length || entity.length <= 0 ||
                entity.length > text.length - start) return "Hidden message"
            val end = start + entity.length
            if (text[start].isLowSurrogate() || text[end - 1].isHighSurrogate()) return "Hidden message"
            masked.fill('•', start, end)
        }
        return masked.concatToString()
    }

    private fun JSONObject.putFormatted(value: FormattedText) {
        put("text", value.visibleText())
        val blocks = JSONArray()
        for (entity in value.entities) {
            val language = when (val type = entity.type) {
                is TextEntityTypePreCode -> type.language
                is TextEntityTypePre -> ""
                else -> continue
            }
            blocks.put(JSONObject().put("offset", entity.offset).put("length", entity.length).put("language", language))
        }
        if (blocks.length() > 0) put("blocks", blocks)
    }

    private fun messageToJSON(m: Message): JSONObject = JSONObject()
        .put("id", m.id)
        .put("chatId", m.chatId)
        .put("deletionSession", session)
        .put("text", describeContent(m.content))
        .put("date", m.date)
        .put("isOutgoing", m.isOutgoing)
        .put("reactions", emojiReactions(m.interactionInfo))
        .put("canReply", m.id != 0L && m.sendingState == null && m.selfDestructType == null)
        .put("failed", m.sendingState is dev.g000sha256.tdl.dto.MessageSendingStateFailed)
        .put("kind", if (m.content is MessageText) "text" else "other")
        .apply {
            (m.replyTo as? dev.g000sha256.tdl.dto.MessageReplyToMessage)?.let { ref ->
                put("replyToID", if (ref.chatId == m.chatId) ref.messageId else 0L)
            }
            put("canCopy", m.canBeSaved && m.selfDestructType == null && m.autoDeleteIn <= 0.0 &&
                (m.content is MessageText || m.content is MessageVoiceNote || m.content is MessagePhoto))
            if (m.selfDestructType == null) {
                (m.replyMarkup as? ReplyMarkupInlineKeyboard)?.let { put("buttonRows", buttons(it)) }
            }
            if (m.selfDestructType != null && m.content !is MessageText) {
                put("kind", "other")
                put("text", "Disappearing message")
                return@apply
            }
            when (val content = m.content) {
                is MessageText -> putFormatted(content.text)
                is MessageVoiceNote -> {
                    put("kind", "voice")
                    put("fileId", content.voiceNote.voice.id)
                    put("duration", content.voiceNote.duration)
                    putFormatted(content.caption)
                }
                is MessagePhoto -> if (!content.isSecret) {
                    put("mediaSpoiler", content.hasSpoiler)
                    val sizes = content.photo.sizes.filter { it.width > 0 && it.height > 0 }
                    val size = sizes.filter { maxOf(it.width, it.height) <= 1280 }.maxByOrNull { it.width }
                        ?: sizes.minByOrNull { it.width }
                    if (size != null) {
                        put("kind", "photo")
                        put("fileId", size.photo.id)
                        putFormatted(content.caption)
                    }
                }
                else -> Unit
            }
        }

    private fun describeContent(content: MessageContent): String = when (content) {
        is MessageText -> content.text.visibleText()
        is MessagePhoto -> if (content.isSecret) "Disappearing media" else content.caption.visibleText().ifBlank { "📷 Photo" }
        is MessageVoiceNote -> content.caption.visibleText().ifBlank { "🎤 Voice message" }
        is MessageVideo -> content.caption.visibleText().ifBlank { "📹 Video" }
        is MessageAnimation -> content.caption.visibleText().ifBlank { "🎞️ GIF" }
        is MessageAudio -> content.caption.visibleText().ifBlank { "🎵 Audio" }
        is MessageDocument -> content.caption.visibleText().ifBlank { "📎 Document" }
        is MessageSticker -> content.sticker.emoji.ifBlank { "Sticker" }
        is MessageLocation -> "📍 Location"
        is MessageCall -> if (content.isVideo) "📹 Video call" else "📞 Call"
        else -> content.javaClass.simpleName
    }
}
