package com.gymbuddy.gymbuddy

import android.content.Context
import android.content.SharedPreferences
import org.json.JSONArray
import org.json.JSONObject

/**
 * One private SharedPreferences file ("gymbuddy_native") shared by the
 * widgets, notifications, scheduler and presence code. It is separate from
 * the shared_preferences plugin file so Dart and Kotlin never fight over keys.
 *
 * Queues (notification actions, geofence events, natively fired reminders)
 * are JSON arrays; every append/drain takes [lock] and uses commit() so a
 * receiver and a Dart drain in the same process cannot lose an entry.
 */
object NativeStore {
    private const val FILE = "gymbuddy_native"
    private val lock = Any()

    const val KEY_SNAPSHOT = "widget_snapshot"
    const val KEY_SCHEDULE = "reminder_schedule"
    const val KEY_FIRED = "reminder_fired"          // {key: atMs} natively posted
    const val KEY_FIRED_LOG = "reminder_fired_log"  // queue for Dart's sent-log
    const val KEY_ACTIONS = "notification_actions"  // queue
    const val KEY_EVENTS = "presence_events"        // queue
    const val KEY_GYMS = "presence_gyms"
    const val KEY_HEADLESS = "scheduler_headless"
    const val KEY_SKIP_DAY = "skip_day"
    const val KEY_SNOOZED = "snoozed_"              // + notification id
    const val KEY_NOTIF_ASKED = "notif_permission_asked"
    const val KEY_LOC_ASKED = "location_permission_asked"
    const val KEY_BG_LOC_ASKED = "bg_location_permission_asked"
    const val KEY_LAST_TICK = "last_tick_ms"

    private const val QUEUE_CAP = 500

    fun prefs(ctx: Context): SharedPreferences =
        ctx.applicationContext.getSharedPreferences(FILE, Context.MODE_PRIVATE)

    fun getString(ctx: Context, key: String): String? = prefs(ctx).getString(key, null)

    fun putString(ctx: Context, key: String, value: String?) {
        synchronized(lock) {
            val e = prefs(ctx).edit()
            if (value == null) e.remove(key) else e.putString(key, value)
            e.commit()
        }
    }

    fun getBool(ctx: Context, key: String) = prefs(ctx).getBoolean(key, false)

    fun putBool(ctx: Context, key: String, v: Boolean) {
        synchronized(lock) { prefs(ctx).edit().putBoolean(key, v).commit() }
    }

    fun getLong(ctx: Context, key: String) = prefs(ctx).getLong(key, 0L)

    fun putLong(ctx: Context, key: String, v: Long) {
        synchronized(lock) { prefs(ctx).edit().putLong(key, v).commit() }
    }

    fun append(ctx: Context, key: String, item: JSONObject) {
        synchronized(lock) {
            val arr = readArray(ctx, key)
            arr.put(item)
            // Oldest entries go first when a queue is never drained.
            val trimmed = if (arr.length() > QUEUE_CAP) {
                JSONArray().also { t ->
                    for (i in arr.length() - QUEUE_CAP until arr.length()) t.put(arr.get(i))
                }
            } else arr
            prefs(ctx).edit().putString(key, trimmed.toString()).commit()
        }
    }

    /** Returns every queued item (oldest first) and empties the queue. */
    fun drain(ctx: Context, key: String): List<Map<String, Any?>> {
        synchronized(lock) {
            val arr = readArray(ctx, key)
            prefs(ctx).edit().remove(key).commit()
            return (0 until arr.length()).mapNotNull { arr.optJSONObject(it)?.let(::toMap) }
        }
    }

    fun peekCount(ctx: Context, key: String): Int = synchronized(lock) { readArray(ctx, key).length() }

    private fun readArray(ctx: Context, key: String): JSONArray = try {
        JSONArray(prefs(ctx).getString(key, null) ?: "[]")
    } catch (_: Exception) {
        JSONArray()
    }

    fun toMap(o: JSONObject): Map<String, Any?> {
        val m = LinkedHashMap<String, Any?>()
        for (k in o.keys()) m[k] = unwrap(o.opt(k))
        return m
    }

    private fun unwrap(v: Any?): Any? = when (v) {
        null, JSONObject.NULL -> null
        is JSONObject -> toMap(v)
        is JSONArray -> (0 until v.length()).map { unwrap(v.opt(it)) }
        else -> v
    }

    /** Map/List from a MethodChannel argument to JSON (for persisting). */
    fun toJson(v: Any?): Any? = when (v) {
        null -> JSONObject.NULL
        is Map<*, *> -> JSONObject().also { o -> v.forEach { (k, x) -> o.put(k.toString(), toJson(x)) } }
        is List<*> -> JSONArray().also { a -> v.forEach { a.put(toJson(it)) } }
        else -> v
    }
}
