package agent.on.demand.android

import java.io.File

/** TDLib can finish an upload before sendMessage returns its temporary ID. */
internal class TelegramUploads {
    private val pending = mutableMapOf<Pair<Long, Long>, File>()
    private val early = linkedSetOf<Pair<Long, Long>>()

    @Synchronized fun register(chat: Long, message: Long, file: File, uploading: Boolean) {
        val key = chat to message
        if (early.remove(key) || !uploading) file.delete()
        else pending[key] = file
    }

    @Synchronized fun finish(chat: Long, message: Long) {
        val key = chat to message
        val file = pending.remove(key)
        if (file != null) file.delete()
        else {
            early.add(key)
            if (early.size > 128) early.remove(early.first())
        }
    }

    @Synchronized fun clear() {
        pending.values.forEach { it.delete() }
        pending.clear()
        early.clear()
    }
}
