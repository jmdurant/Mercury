package com.doctordurant.agentvoicequeue;

import android.app.Instrumentation;
import android.content.Context;
import android.os.Bundle;
import java.io.File;
import java.lang.reflect.Field;
import java.lang.reflect.Proxy;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;

/** Exercise the installed debug APK without credentials or a real download. */
public final class VoiceQueue extends Instrumentation {
    public void onCreate(Bundle args) { super.onCreate(args); start(); }

    private static void checkReactions(Context context) throws Exception {
        var loader = context.getClassLoader();
        var helper = loader.loadClass("agent.on.demand.android.AndroidTdlibHelper");
        Object receiver = helper.getField("INSTANCE").get(null);
        String dto = "dev.g000sha256.tdl.dto.";
        var emoji = loader.loadClass(dto + "ReactionTypeEmoji").getConstructor(String.class).newInstance("🔥");
        var sender = loader.loadClass(dto + "MessageSender");
        var senders = java.lang.reflect.Array.newInstance(sender, 0);
        var reaction = loader.loadClass(dto + "MessageReaction");
        var item = reaction.getConstructor(loader.loadClass(dto + "ReactionType"), int.class,
                boolean.class, sender, senders.getClass()).newInstance(emoji, 3, true, null, senders);
        var rows = java.lang.reflect.Array.newInstance(reaction, 1);
        java.lang.reflect.Array.set(rows, 0, item);
        var paid = java.lang.reflect.Array.newInstance(loader.loadClass(dto + "PaidReactor"), 0);
        var reactions = loader.loadClass(dto + "MessageReactions");
        var data = reactions.getConstructor(rows.getClass(), boolean.class, paid.getClass(), boolean.class)
                .newInstance(rows, false, paid, false);
        var info = loader.loadClass(dto + "MessageInteractionInfo");
        var value = info.getConstructor(int.class, int.class, loader.loadClass(dto + "MessageReplyInfo"), reactions)
                .newInstance(0, 0, null, data);
        var convert = helper.getDeclaredMethod("emojiReactions", info);
        convert.setAccessible(true);
        var result = (org.json.JSONArray) convert.invoke(receiver, value);
        var first = result.getJSONObject(0);
        if (result.length() != 1 || !"🔥".equals(first.getString("emoji")) ||
                first.getInt("count") != 3 || !first.getBoolean("chosen") ||
                ((org.json.JSONArray) convert.invoke(receiver, (Object) null)).length() != 0)
            throw new AssertionError("Incorrect Telegram reactions");
    }

    private static void checkSpoilers(Context context) throws Exception {
        var loader = context.getClassLoader();
        var bridge = loader.loadClass("agent.on.demand.android.AndroidTdlibHelper");
        var instance = bridge.getField("INSTANCE").get(null);
        String dto = "dev.g000sha256.tdl.dto.";
        var entity = loader.loadClass(dto + "TextEntity");
        var type = loader.loadClass(dto + "TextEntityType");
        var spoiler = loader.loadClass(dto + "TextEntityTypeSpoiler").getConstructor().newInstance();
        var formatted = loader.loadClass(dto + "FormattedText");
        var visible = bridge.getDeclaredMethod("visibleText", formatted);
        var hidden = bridge.getDeclaredMethod("containsSpoiler", formatted);
        visible.setAccessible(true);
        hidden.setAccessible(true);
        var search = bridge.getDeclaredMethod("searchText", loader.loadClass(dto + "MessageContent"));
        search.setAccessible(true);
        var input = loader.loadClass(dto + "MessageText").getConstructor(formatted,
                loader.loadClass(dto + "LinkPreview"), loader.loadClass(dto + "LinkPreviewOptions"));
        String text = "🙂 #focus  code";
        var empty = java.lang.reflect.Array.newInstance(entity, 0);
        var plain = formatted.getConstructor(String.class, empty.getClass()).newInstance(text, empty);
        if (!text.equals(search.invoke(instance, input.newInstance(plain, null, null))))
            throw new AssertionError("Visible search text lost");
        int[][] ranges = {{3, 6}, {0, 2}, {1, 1}, {3, Integer.MAX_VALUE}, {-1, 2}, {0, 0}};
        for (int[] range : ranges) {
            Object entities = java.lang.reflect.Array.newInstance(entity, 1);
            java.lang.reflect.Array.set(entities, 0, entity.getConstructor(int.class, int.class, type)
                    .newInstance(range[0], range[1], spoiler));
            Object message = formatted.getConstructor(String.class, entities.getClass()).newInstance(text, entities);
            if (search.invoke(instance, input.newInstance(message, null, null)) != null)
                throw new AssertionError("Hidden search text exposed");
            String expected = range[1] == 6 ? "🙂 ••••••  code" : range[0] == 0 && range[1] == 2
                    ? "•• #focus  code" : "Hidden message";
            if (!expected.equals(visible.invoke(instance, message)) || !Boolean.TRUE.equals(hidden.invoke(instance, message)))
                throw new AssertionError("Spoiler range " + range[0] + "/" + range[1]);
        }
    }

    private static void checkStatus(Context context) throws Exception {
        Class<?> health = context.getClassLoader().loadClass("agent.on.demand.android.AndroidHealthHelper");
        Class<?> session = context.getClassLoader().loadClass("androidx.health.connect.client.records.ExerciseSessionRecord");
        var category = health.getDeclaredMethod("workoutType", int.class);
        category.setAccessible(true);
        Object helper = health.getField("INSTANCE").get(null);
        for (Field field : session.getFields()) {
            if (!field.getName().startsWith("EXERCISE_TYPE_") || field.getType() != int.class) continue;
            String label = (String)category.invoke(helper, field.getInt(null));
            if (label.isBlank() || label.equals("unknown activity")) throw new AssertionError(field.getName());
        }
        if (!"treadmill running".equals(category.invoke(helper, session.getField("EXERCISE_TYPE_RUNNING_TREADMILL").getInt(null)))
                || !"unknown activity".equals(category.invoke(helper, -1))) throw new AssertionError("Workout type");
        Class<?> bridge = context.getClassLoader().loadClass("agent.on.demand.android.AndroidDeviceBridge");
        Object instance = bridge.getField("INSTANCE").get(null);
        var filter = bridge.getDeclaredMethod("describeFilter", int.class);
        filter.setAccessible(true);
        String[] expected = {"unavailable", "is off", "priority only", "total silence", "alarms only"};
        for (int mode = 0; mode < expected.length; mode++) {
            if (!filter.invoke(instance, mode).toString().contains(expected[mode]))
                throw new AssertionError("Incorrect DND status for " + mode);
        }
        var manager = context.getSystemService(android.app.NotificationManager.class);
        Object real = bridge.getMethod("focusSummary", Context.class).invoke(instance, context);
        if (!real.equals(filter.invoke(instance, manager.getCurrentInterruptionFilter())))
            throw new AssertionError("DND does not match Android");
        if (context.checkSelfPermission(android.Manifest.permission.ACCESS_FINE_LOCATION) != android.content.pm.PackageManager.PERMISSION_GRANTED) {
            if (!bridge.getMethod("altitudeSummary", Context.class).invoke(instance, context).toString().contains("permission"))
                throw new AssertionError("Altitude without permission");
        }
        var altitude = bridge.getDeclaredMethod("describeAltitude", List.class, long.class);
        altitude.setAccessible(true);
        long now = 500_000_000_000L;
        var fix = new android.location.Location("synthetic");
        fix.setElapsedRealtimeNanos(now - 2_000_000_000L);
        var city = bridge.getDeclaredMethod("cityLabel", String.class, String.class);
        city.setAccessible(true);
        if (!city.invoke(instance, " Albany ", "NY").equals("Albany, NY")
            || !city.invoke(instance, "London", "london").equals("London")
            || !city.invoke(instance, null, "NY").equals("")
            || !city.invoke(instance, "Bad\nCity", null).equals("")) throw new AssertionError("City label");
        var fresh = bridge.getDeclaredMethod("freshLocations", List.class, long.class);
        fresh.setAccessible(true);
        var stale = new android.location.Location(fix);
        stale.setElapsedRealtimeNanos(now - 301_000_000_000L);
        stale.setAccuracy(1);
        var future = new android.location.Location(fix);
        future.setElapsedRealtimeNanos(now + 1);
        var invalid = new android.location.Location(fix);
        invalid.setLatitude(Double.NaN);
        var other = new android.location.Location(fix);
        other.setAccuracy(20);
        var newest = new android.location.Location(fix);
        newest.setElapsedRealtimeNanos(now - 1_000_000_000L);
        newest.setAccuracy(40);
        var selected = fresh.invoke(instance, java.util.Arrays.asList(fix, stale, future, invalid, other, newest), now);
        if (!selected.equals(java.util.Arrays.asList(newest, other, fix))) throw new AssertionError("Location selection");
        var list = Collections.singletonList(fix);
        if (!altitude.invoke(instance, list, now).toString().startsWith("No location")) throw new AssertionError("Absent altitude");
        fix.setAltitude(0.0);
        fix.setVerticalAccuracyMeters(3.2f);
        String zero = altitude.invoke(instance, list, now).toString();
        if (!zero.contains("0 m ± 4 m") || !zero.contains("WGS84") || !zero.contains("2 s ago")) throw new AssertionError(zero);
        if (android.os.Build.VERSION.SDK_INT >= 34) {
            fix.setMslAltitudeMeters(-12.0);
            fix.setMslAltitudeAccuracyMeters(1.0f);
            String msl = altitude.invoke(instance, list, now).toString();
            if (!msl.contains("-12 m ± 1 m") || !msl.contains("mean sea level")) throw new AssertionError(msl);
        }
        fix.setElapsedRealtimeNanos(now - 301_000_000_000L);
        if (!altitude.invoke(instance, list, now).toString().startsWith("No location")) throw new AssertionError("Stale altitude");
        fix.setElapsedRealtimeNanos(now + 1);
        if (!altitude.invoke(instance, list, now).toString().startsWith("No location")) throw new AssertionError("Future altitude");
    }

    private static void checkUploads(Context context, Class<?> helper) throws Exception {
        Class<?> uploads = context.getClassLoader().loadClass("agent.on.demand.android.TelegramUploads");
        Object tracker = uploads.getConstructor().newInstance();
        var register = uploads.getMethod("register", long.class, long.class, File.class, boolean.class);
        var finish = uploads.getMethod("finish", long.class, long.class);
        File early = File.createTempFile("probe-", ".jpg", context.getCacheDir());
        File normal = File.createTempFile("probe-", ".ogg", context.getCacheDir());
        File immediate = File.createTempFile("probe-", ".jpg", context.getCacheDir());
        try {
            var photo = helper.getDeclaredMethod("photoContent", File.class, int.class, int.class, boolean.class, String.class);
            photo.setAccessible(true);
            Object client = helper.getField("INSTANCE").get(null);
            String caption = "  🎵 First line\nsecond line  ";
            Object once = photo.invoke(client, early, 100, 200, true, caption);
            Object plain = photo.invoke(client, immediate, 100, 200, false, "");
            var getCaption = once.getClass().getMethod("getCaption");
            var getTimer = once.getClass().getMethod("getSelfDestructType");
            Object formatted = getCaption.invoke(once);
            if (!caption.equals(formatted.getClass().getMethod("getText").invoke(formatted)) ||
                getTimer.invoke(once) == null || getCaption.invoke(plain) != null || getTimer.invoke(plain) != null)
                throw new AssertionError("changed caption or view-once setting");
            finish.invoke(tracker, 10L, 1L);
            register.invoke(tracker, 11L, 1L, normal, true);
            register.invoke(tracker, 10L, 1L, early, true);
            register.invoke(tracker, 12L, 1L, immediate, false);
            if (!normal.exists() || early.exists() || immediate.exists())
                throw new AssertionError("early completion or unrelated chat cleanup");
            finish.invoke(tracker, 11L, 1L);
            if (normal.exists()) throw new AssertionError("completed file was retained");
        } finally {
            early.delete();
            normal.delete();
            immediate.delete();
        }
    }

    public void onStart() {
        Bundle output = new Bundle();
        List<String> events = new ArrayList<>();
        List<String> responses = new ArrayList<>();
        runOnMainSync(() -> {
            try {
                Context context = getTargetContext();
                Class<?> media = context.getClassLoader().loadClass("agent.on.demand.android.TelegramMedia");
                Object instance = media.getField("INSTANCE").get(null);
                Class<?> helper = context.getClassLoader().loadClass("agent.on.demand.android.AndroidTdlibHelper");
                var eligible = helper.getDeclaredMethod("eligibleForAutomation", org.json.JSONObject.class);
                eligible.setAccessible(true);
                Object receiver = helper.getField("INSTANCE").get(null);
                var chat = new org.json.JSONObject();
                if ((boolean) eligible.invoke(receiver, chat)) throw new AssertionError("Unknown chat allowed");
                chat.put("resolved", true);
                if (!(boolean) eligible.invoke(receiver, chat)) throw new AssertionError("Regular chat rejected");
                for (String flag : new String[]{"blocked", "scam", "fake", "deleted", "secretState"}) {
                    chat.put(flag, true);
                    if ((boolean) eligible.invoke(receiver, chat)) throw new AssertionError("Allowed " + flag);
                    chat.remove(flag);
                }
                checkSpoilers(context);
                checkReactions(context);
                checkStatus(context);
                checkUploads(context, helper);
                Field callback = helper.getDeclaredField("eventCallback");
                callback.setAccessible(true);
                Object unit = context.getClassLoader().loadClass("kotlin.Unit").getField("INSTANCE").get(null);
                callback.set(null, Proxy.newProxyInstance(context.getClassLoader(), new Class<?>[]{callback.getType()},
                    (proxy, method, args) -> {
                        if (method.getName().equals("invoke")) events.add(args[0] + ":" + args[1]);
                        return unit;
                    }));
                var client = helper.getDeclaredField("client");
                client.setAccessible(true);
                if (client.get(receiver) != null) throw new AssertionError("Use a fresh, disconnected emulator");
                var resultType = context.getClassLoader().loadClass("kotlin.jvm.functions.Function1");
                var result = Proxy.newProxyInstance(context.getClassLoader(), new Class<?>[]{resultType},
                    (proxy, method, args) -> {
                        if (method.getName().equals("invoke")) responses.add(String.valueOf(args[0]));
                        return unit;
                    });
                var target = helper.getDeclaredMethod("replyTarget", long.class);
                target.setAccessible(true);
                long replyId = 9876543210123L;
                var actual = target.invoke(receiver, replyId);
                if (target.invoke(receiver, 0L) != null ||
                    (long) actual.getClass().getMethod("getMessageId").invoke(actual) != replyId ||
                    actual.getClass().getMethod("getQuote").invoke(actual) != null) {
                    throw new AssertionError("Incorrect reply target");
                }
                var send = helper.getMethod("sendText", long.class, String.class, long.class, resultType);
                send.invoke(receiver, 0L, " ", 0L, result);
                send.invoke(receiver, 0L, "offline", replyId, result);
                var history = helper.getMethod("loadHistory", long.class, long.class, int.class, resultType);
                history.invoke(receiver, 22L, replyId, 40, result);
                var search = helper.getMethod("searchMessages", long.class, String.class, String.class, resultType);
                search.invoke(receiver, 22L, "test", "", result);
                var react = helper.getMethod("reactions", long.class, long.class, String.class, boolean.class, resultType);
                react.invoke(receiver, 22L, replyId, "🔥", true, result);
                var match = helper.getDeclaredMethod("matchesDeletionTarget", long.class, long.class, long.class);
                match.setAccessible(true);
                var session = helper.getDeclaredField("session");
                session.setAccessible(true);
                long owner = session.getLong(receiver);
                var notifications = context.getClassLoader().loadClass("agent.on.demand.android.TelegramNotifications");
                var openChat = notifications.getDeclaredField("openChat");
                openChat.setAccessible(true);
                Object previous = openChat.get(null);
                try {
                    openChat.set(null, 22L);
                    if (!(boolean)match.invoke(receiver, owner, 22L, replyId) ||
                        (boolean)match.invoke(receiver, owner - 1, 22L, replyId) ||
                        (boolean)match.invoke(receiver, owner, 23L, replyId) ||
                        (boolean)match.invoke(receiver, owner, 22L, 0L)) {
                        throw new AssertionError("Deletion crossed session, chat or message boundaries");
                    }
                } finally {
                    openChat.set(null, previous);
                }
                var deletion = helper.getMethod("deletion", long.class, long.class, long.class, String.class, resultType);
                deletion.invoke(receiver, 22L, replyId, -1L, "permissions", result);
                deletion.invoke(receiver, 22L, replyId, -1L, "everyone", result);
                Field current = media.getDeclaredField("current");
                current.setAccessible(true);
                Field queue = media.getDeclaredField("queue");
                queue.setAccessible(true);
                List<?> pending = (List<?>)queue.get(instance);
                var note = current.getType().getDeclaredConstructor(long.class, long.class, int.class);
                note.setAccessible(true);
                var play = media.getMethod("play", Context.class, long.class, long.class, int.class, boolean.class);
                var remove = media.getMethod("removeDeleted", Context.class, long.class, java.util.Set.class);
                Object first = note.newInstance(10L, 1L, 1);
                current.set(instance, first);
                play.invoke(instance, context, 10L, 2L, 2, true);
                play.invoke(instance, context, 11L, 2L, 3, true);
                play.invoke(instance, context, 11L, 2L, 3, true);
                play.invoke(instance, context, 10L, 3L, 4, true);
                if (pending.size() != 3) throw new AssertionError("duplicate or missing note");
                remove.invoke(instance, context, 10L, Collections.singleton(2L));
                if (pending.size() != 2 || current.get(instance) != first ||
                    !pending.get(0).equals(note.newInstance(11L, 2L, 3)) ||
                    !pending.get(1).equals(note.newInstance(10L, 3L, 4))) {
                    throw new AssertionError("unrelated note deleted or reordered");
                }
                remove.invoke(instance, context, 10L, Collections.singleton(1L));
                if (!note.newInstance(11L, 2L, 3).equals(current.get(instance)) || pending.size() != 1)
                    throw new AssertionError("did not advance after active deletion");
                media.getMethod("stopPlaying").invoke(instance);
                if (!pending.isEmpty() || current.get(instance) != null)
                    throw new AssertionError("cancel left playback pending");
                output.putString("result", "PASS Telegram spoiler masking and ranges, city labels, location freshness, workout categories, DND, altitude, Telegram automation eligibility, reply targets, reaction counts and selection, search masking, stale deletion rejection, offline search and history failure, rejected text sends, photo captions, view-once, upload cleanup, deletion, chat isolation, ordering, deduplication, loading and cancellation");
            } catch (Throwable error) {
                output.putString("error", android.util.Log.getStackTraceString(error));
            }
        });
        waitForIdleSync();
        if (!output.containsKey("error") && !responses.equals(java.util.Arrays.asList("false", "false", "", "", "", "", ""))) {
            output.putString("error", "blank/offline Telegram send and history callbacks: " + responses);
        }
        if (!output.containsKey("error") && !events.equals(java.util.Arrays.asList("error:Connect to Telegram before sending.", "playing:", "loading_note:11:2", "playing:"))) {
            output.putString("error", "unexpected send or playback events: " + events);
        }
        finish(output.containsKey("error") ? 1 : 0, output);
    }
}
