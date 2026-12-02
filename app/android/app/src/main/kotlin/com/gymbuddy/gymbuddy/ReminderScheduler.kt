package com.gymbuddy.gymbuddy

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.work.Data
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference

/**
 * Wakes the reminder logic: a unique periodic WorkManager tick (15 min, the
 * platform minimum) plus a unique one-time work for the next due moment.
 * No constraints (a reminder must not wait for a charger or Wi-Fi). Doze and
 * App Standby defer both to maintenance windows, so delivery precision is
 * about +-5-15 min (worse in deep Doze): good enough for "get ready" nudges,
 * which is why no exact-alarm permission is requested.
 *
 * Each tick:
 *  1. refreshes the home-screen widgets (countdowns),
 *  2. runs the Dart rules when the app enabled the headless path
 *     (setHeadless(true)): in the live UI engine when the app is open, else
 *     in a short-lived headless FlutterEngine running the Dart entrypoint
 *     'reminderTick' of package:gymbuddy/native/background_entry.dart,
 *  3. otherwise (or when Dart reports it did not handle the tick, or it
 *     fails / times out) evaluates the pre-computed 14-day schedule natively.
 */
object ReminderScheduler {
    private const val TAG = "GymBuddyScheduler"
    private const val PERIODIC = "gymbuddy-tick"
    private const val NEXT = "gymbuddy-next"
    private const val HEADLESS_TIMEOUT_S = 25L
    private const val DEFAULT_GRACE_MS = 2 * 60 * 60 * 1000L
    // 0.13.3: 4 (the motivation family raised the default daily cap; Dart already
    // applies the exact caps when it writes the schedule, this is a safety net).
    private const val NATIVE_DAILY_CAP = 4
    private const val EXPIRED = "x:"
    const val ENTRY_LIBRARY = "package:gymbuddy/native/background_entry.dart"
    const val ENTRY_FUNCTION = "reminderTick"

    /**
     * Idempotent: keeps the periodic tick's timing, re-plans the next one-time work.
     * UPDATE (not KEEP, 0.12.3): an existing periodic work keeps its period and
     * enqueue time but takes this spec, so a stale entry left by an older build
     * (other worker spec / tags) can never block the tick forever.
     */
    fun ensure(ctx: Context) {
        val periodic = PeriodicWorkRequestBuilder<ReminderWorker>(15, TimeUnit.MINUTES)
            .addTag("gymbuddy-tick")
            .build()
        WorkManager.getInstance(ctx)
            .enqueueUniquePeriodicWork(PERIODIC, ExistingPeriodicWorkPolicy.UPDATE, periodic)
        planNext(ctx, null)
    }


    /** After boot / update / timezone change: same as ensure (KEEP survives a reboot). */
    fun reschedule(ctx: Context) = ensure(ctx)

    fun cancelAll(ctx: Context) {
        val wm = WorkManager.getInstance(ctx)
        wm.cancelUniqueWork(PERIODIC)
        wm.cancelUniqueWork(NEXT)
    }

    /**
     * Plans one-time work for [atMs] (from Dart) or, when null, for the next
     * not-yet-fired entry of the stored schedule.
     */
    fun planNext(ctx: Context, atMs: Long?) {
        val now = System.currentTimeMillis()
        val target = atMs ?: nextScheduled(ctx, now)
        val wm = WorkManager.getInstance(ctx)
        // Nothing known: keep whatever is planned (an extra tick is harmless;
        // the periodic tick covers the rest). Only cancelAll() clears it.
        if (target == null || target <= 0) return
        val delay = (target - now).coerceAtLeast(0L)
        val req = OneTimeWorkRequestBuilder<ReminderWorker>()
            .setInitialDelay(delay, TimeUnit.MILLISECONDS)
            .setInputData(Data.Builder().putString("reason", "due").build())
            .addTag("gymbuddy-tick")
            .build()
        wm.enqueueUniqueWork(NEXT, ExistingWorkPolicy.REPLACE, req)
    }

    /** Asks for a prompt tick (e.g. right after a geofence arrival). */
    fun tickSoon(ctx: Context, reason: String) {
        val req = OneTimeWorkRequestBuilder<ReminderWorker>()
            .setInputData(Data.Builder().putString("reason", reason).build())
            .addTag("gymbuddy-tick")
            .build()
        WorkManager.getInstance(ctx).enqueueUniqueWork("gymbuddy-soon", ExistingWorkPolicy.REPLACE, req)
    }

    private fun scheduleArray(ctx: Context): JSONArray {
        val raw = NativeStore.getString(ctx, NativeStore.KEY_SCHEDULE) ?: return JSONArray()
        return try {
            val t = raw.trim()
            if (t.startsWith("[")) JSONArray(t) else JSONObject(t).optJSONArray("entries") ?: JSONArray()
        } catch (_: Exception) {
            JSONArray()
        }
    }

    private fun fired(ctx: Context): JSONObject = try {
        JSONObject(NativeStore.getString(ctx, NativeStore.KEY_FIRED) ?: "{}")
    } catch (_: Exception) {
        JSONObject()
    }

    private fun entryKey(e: JSONObject) = e.optString("key").ifEmpty { "${e.optInt("id")}@${e.optLong("atMs")}" }

    private fun nextScheduled(ctx: Context, now: Long): Long? {
        val arr = scheduleArray(ctx)
        val f = fired(ctx)
        var best: Long? = null
        for (i in 0 until arr.length()) {
            val e = arr.optJSONObject(i) ?: continue
            val at = e.optLong("atMs", 0L)
            if (at <= now || f.has(entryKey(e)) || f.has(EXPIRED + entryKey(e))) continue
            if (best == null || at < best) best = at
        }
        return best
    }

    /**
     * Native fallback: posts every schedule entry whose time has come (and
     * is not older than its grace window), at most [NATIVE_DAILY_CAP] per
     * day, never twice (fired keys), nothing on a skipped day. Dart computes
     * quiet hours, caps and suppression when it writes the schedule; this
     * only adds the safety nets. Returns the number posted.
     */
    fun evaluateSchedule(ctx: Context, now: Long = System.currentTimeMillis()): Int {
        val arr = scheduleArray(ctx)
        if (arr.length() == 0) return 0
        val f = fired(ctx)
        val today = Notifier.today()
        if (NativeStore.getString(ctx, NativeStore.KEY_SKIP_DAY) == today) return 0
        val dayStart = java.util.Calendar.getInstance().apply {
            set(java.util.Calendar.HOUR_OF_DAY, 0); set(java.util.Calendar.MINUTE, 0)
            set(java.util.Calendar.SECOND, 0); set(java.util.Calendar.MILLISECOND, 0)
        }.timeInMillis
        var firedToday = 0
        for (k in f.keys()) if (!k.startsWith(EXPIRED) && f.optLong(k) >= dayStart) firedToday++
        var posted = 0
        val due = (0 until arr.length()).mapNotNull { arr.optJSONObject(it) }
            .filter { it.optLong("atMs", 0L) in 1..now }
            .sortedBy { it.optLong("atMs") }
        for (e in due) {
            val key = entryKey(e)
            if (f.has(key) || f.has(EXPIRED + key)) continue
            val at = e.optLong("atMs")
            val expires = e.optLong("expiresAtMs", at + DEFAULT_GRACE_MS)
            if (now > expires) {
                // Too late (phone off / deep Doze): never post stale; not counted in the cap.
                f.put(EXPIRED + key, now)
                continue
            }
            if (firedToday >= NATIVE_DAILY_CAP) break
            if (Notifier.show(ctx, e)) {
                f.put(key, now)
                firedToday++
                posted++
                NativeStore.append(ctx, NativeStore.KEY_FIRED_LOG, JSONObject().apply {
                    put("key", key); put("id", e.optInt("id")); put("atMs", now)
                    e.optString("type").ifEmpty { null }?.let { put("type", it) }
                    e.optJSONObject("style")?.optString("msg_id")?.ifEmpty { null }?.let { put("msg", it) }
                })
            }
        }
        // Forget fired keys older than 15 days.
        val cutoff = now - 15L * 24 * 60 * 60 * 1000
        val pruned = JSONObject()
        for (k in f.keys()) if (f.optLong(k) >= cutoff) pruned.put(k, f.optLong(k))
        NativeStore.putString(ctx, NativeStore.KEY_FIRED, pruned.toString())
        return posted
    }

    /**
     * Runs the Dart tick; returns Dart's answer map ({handled, posted,
     * nextDueAtMs}) or null when Dart could not run it. Called on a worker
     * thread; blocks up to [HEADLESS_TIMEOUT_S].
     */
    fun runDartTick(ctx: Context, reason: String): Map<*, *>? {
        val live = UiEngine.messenger()
        return if (live != null) runInLiveEngine(reason) else runHeadless(ctx, reason)
    }

    private fun runInLiveEngine(reason: String): Map<*, *>? {
        val latch = CountDownLatch(1)
        val out = AtomicReference<Map<*, *>?>(null)
        Handler(Looper.getMainLooper()).post {
            val m = UiEngine.messenger()
            if (m == null) {
                latch.countDown()
                return@post
            }
            MethodChannel(m, "gymbuddy/scheduler").invokeMethod("tick", mapOf("reason" to reason),
                object : MethodChannel.Result {
                    override fun success(r: Any?) { out.set(r as? Map<*, *>); latch.countDown() }
                    override fun error(c: String, msg: String?, d: Any?) { latch.countDown() }
                    override fun notImplemented() { latch.countDown() }
                })
        }
        latch.await(HEADLESS_TIMEOUT_S, TimeUnit.SECONDS)
        return out.get()
    }

    private fun runHeadless(ctx: Context, reason: String): Map<*, *>? {
        val app = ctx.applicationContext
        val main = Handler(Looper.getMainLooper())
        val latch = CountDownLatch(1)
        val out = AtomicReference<Map<*, *>?>(null)
        val engineRef = AtomicReference<FlutterEngine?>(null)
        // Set on the main thread once the worker stopped waiting: a late
        // loader callback must not start an engine nobody destroys.
        val abandoned = java.util.concurrent.atomic.AtomicBoolean(false)
        main.post {
            try {
                val loader = FlutterInjector.instance().flutterLoader()
                loader.startInitialization(app)
                loader.ensureInitializationCompleteAsync(app, null, main) {
                    if (abandoned.get()) return@ensureInitializationCompleteAsync
                    try {
                        val engine = FlutterEngine(app) // registers the app's plugins
                        engineRef.set(engine)
                        val messenger = engine.dartExecutor.binaryMessenger
                        NativeChannels.install(app, messenger, null)
                        MethodChannel(messenger, "gymbuddy/background").setMethodCallHandler { call, result ->
                            when (call.method) {
                                "reason" -> result.success(reason)
                                "tickDone" -> {
                                    out.set(call.arguments as? Map<*, *>)
                                    result.success(null)
                                    latch.countDown()
                                }
                                else -> result.notImplemented()
                            }
                        }
                        engine.dartExecutor.executeDartEntrypoint(
                            DartExecutor.DartEntrypoint(loader.findAppBundlePath(), ENTRY_LIBRARY, ENTRY_FUNCTION)
                        )
                    } catch (e: Exception) {
                        Log.w(TAG, "headless engine failed", e)
                        latch.countDown()
                    }
                }
            } catch (e: Exception) {
                Log.w(TAG, "flutter loader failed", e)
                latch.countDown()
            }
        }
        latch.await(HEADLESS_TIMEOUT_S, TimeUnit.SECONDS)
        val done = CountDownLatch(1)
        main.post {
            abandoned.set(true) // same thread as the loader callback: no race
            try { engineRef.getAndSet(null)?.destroy() } catch (_: Exception) {}
            done.countDown()
        }
        done.await(5, TimeUnit.SECONDS)
        return out.get()
    }

    /** One full tick (worker thread). */
    fun tick(ctx: Context, reason: String) {
        NativeStore.putLong(ctx, NativeStore.KEY_LAST_TICK, System.currentTimeMillis())
        try { WidgetUpdater.updateAll(ctx) } catch (e: Exception) { Log.w(TAG, "widgets", e) }
        var handled = false
        var next: Long? = null
        if (NativeStore.getBool(ctx, NativeStore.KEY_HEADLESS)) {
            val r = try { runDartTick(ctx, reason) } catch (e: Exception) { null }
            handled = r?.get("handled") == true
            next = (r?.get("nextDueAtMs") as? Number)?.toLong()
        }
        if (!handled) {
            evaluateSchedule(ctx)
            if (reason.startsWith("arrival:")) evaluateArrival(ctx, reason.removePrefix("arrival:"))
        }
        planNext(ctx, next)
    }

    /**
     * Native fallback for the AT THE GYM prompt: the schedule object may
     * carry an "arrival" template {title, body ('{gym}' is replaced),
     * channel, actions, route, suppressDays: ['yyyy-MM-dd']} that Dart keeps
     * current (suppressed when a workout is done/running or the day is
     * marked). Once per gym per day.
     */
    fun evaluateArrival(ctx: Context, gymId: String): Boolean {
        val raw = NativeStore.getString(ctx, NativeStore.KEY_SCHEDULE)?.trim() ?: return false
        if (!raw.startsWith("{")) return false
        val tpl = try { JSONObject(raw).optJSONObject("arrival") } catch (_: Exception) { null } ?: return false
        if (!tpl.optBoolean("enabled", true)) return false
        val today = Notifier.today()
        if (NativeStore.getString(ctx, NativeStore.KEY_SKIP_DAY) == today) return false
        val suppressed = tpl.optJSONArray("suppressDays")
        if (suppressed != null) for (i in 0 until suppressed.length()) if (suppressed.optString(i) == today) return false
        val key = "arrival:$gymId:$today"
        val f = fired(ctx)
        if (f.has(key)) return false
        val gym = Presence.gymName(ctx, gymId) ?: "the gym"
        val spec = JSONObject(tpl.toString()).apply {
            put("title", tpl.optString("title", "At the gym").replace("{gym}", gym))
            put("body", tpl.optString("body", "You are at {gym}: start your workout?").replace("{gym}", gym))
            put("key", key)
            if (!has("id")) put("id", 7000 + (gymId.hashCode() and 0xfff))
            if (!has("actions")) put("actions", JSONArray().put("start"))
            if (!has("route")) put("route", "start")
        }
        if (!Notifier.show(ctx, spec)) return false
        val now = System.currentTimeMillis()
        f.put(key, now)
        NativeStore.putString(ctx, NativeStore.KEY_FIRED, f.toString())
        NativeStore.append(ctx, NativeStore.KEY_FIRED_LOG, JSONObject().apply {
            put("key", key); put("id", spec.optInt("id")); put("atMs", now); put("type", "at_gym")
        })
        return true
    }
}

class ReminderWorker(ctx: Context, params: WorkerParameters) : Worker(ctx, params) {
    override fun doWork(): Result {
        ReminderScheduler.tick(applicationContext, inputData.getString("reason") ?: "periodic")
        return Result.success()
    }
}
