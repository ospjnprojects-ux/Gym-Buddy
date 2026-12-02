package com.gymbuddy.gymbuddy

import android.Manifest
import android.app.Activity
import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import androidx.core.content.ContextCompat
import com.google.android.gms.common.ConnectionResult
import com.google.android.gms.common.GoogleApiAvailability
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject

/** The activity side of runtime-permission requests (null in a headless engine). */
interface PermissionHost {
    val hostActivity: Activity
    fun requestPermissions(perms: Array<String>, done: (granted: Boolean) -> Unit)
}

/** The UI engine's messenger while MainActivity is attached (for pokes from receivers/workers). */
object UiEngine {
    @Volatile private var current: BinaryMessenger? = null
    private val main = Handler(Looper.getMainLooper())

    fun attach(m: BinaryMessenger) { current = m }
    fun detach(m: BinaryMessenger) { if (current === m) current = null }
    fun messenger(): BinaryMessenger? = current

    /** Fire-and-forget call into Dart on the main thread; ignored when the app is closed. */
    fun notify(channel: String, method: String, args: Any? = null) {
        main.post {
            val m = current ?: return@post
            try { MethodChannel(m, channel).invokeMethod(method, args) } catch (_: Exception) {}
        }
    }
}

/**
 * MethodChannel handlers for 'gymbuddy/widgets', 'gymbuddy/notifications',
 * 'gymbuddy/scheduler' and 'gymbuddy/presence'. Installed on the UI engine
 * (with a [PermissionHost]) and on the headless reminder engine (without).
 */
object NativeChannels {
    fun install(ctx: Context, messenger: BinaryMessenger, host: PermissionHost?) {
        val app = ctx.applicationContext
        MethodChannel(messenger, "gymbuddy/widgets").setMethodCallHandler { call, result ->
            guard(result, "widgets") {
                when (call.method) {
                    "updateSnapshot" -> {
                        val json = call.arguments as? String ?: throw IllegalArgumentException("json string expected")
                        JSONObject(json) // validate
                        NativeStore.putString(app, NativeStore.KEY_SNAPSHOT, json)
                        WidgetUpdater.updateAll(app)
                        result.success(null)
                    }
                    "refresh" -> { WidgetUpdater.updateAll(app); result.success(null) }
                    // 0.17.0 food widget: its own key, redraws only the food widgets.
                    "updateFood" -> {
                        val json = call.arguments as? String ?: throw IllegalArgumentException("json string expected")
                        JSONObject(json) // validate
                        NativeStore.putString(app, FoodData.KEY, json)
                        FoodWidgets.updateAll(app)
                        result.success(null)
                    }
                    "installed" -> {
                        val mgr = AppWidgetManager.getInstance(app)
                        fun n(c: Class<*>) = mgr.getAppWidgetIds(ComponentName(app, c)).size
                        result.success(mapOf(
                            "streak" to n(StreakWidget::class.java),
                            "week" to n(WeekWidget::class.java),
                            "next" to n(NextGymWidget::class.java),
                            "food" to n(FoodWidget::class.java),
                        ))
                    }
                    "requestPin" -> {
                        val cls = when (call.arguments as? String) {
                            "streak" -> StreakWidget::class.java
                            "week" -> WeekWidget::class.java
                            "food" -> FoodWidget::class.java
                            else -> NextGymWidget::class.java
                        }
                        val mgr = AppWidgetManager.getInstance(app)
                        val ok = Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                            mgr.isRequestPinAppWidgetSupported &&
                            mgr.requestPinAppWidget(ComponentName(app, cls), null, null)
                        result.success(ok)
                    }
                    else -> result.notImplemented()
                }
            }
        }

        MethodChannel(messenger, "gymbuddy/notifications").setMethodCallHandler { call, result ->
            guard(result, "notifications") {
                when (call.method) {
                    "permissionStatus" -> result.success(notificationStatus(app, host))
                    "requestPermission" -> {
                        if (Build.VERSION.SDK_INT < 33 || Notifier.enabled(app) || host == null) {
                            result.success(notificationStatus(app, host))
                        } else {
                            NativeStore.putBool(app, NativeStore.KEY_NOTIF_ASKED, true)
                            host.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS)) {
                                result.success(notificationStatus(app, host))
                            }
                        }
                    }
                    "openSettings" -> {
                        val i = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                                .putExtra(Settings.EXTRA_APP_PACKAGE, app.packageName)
                        } else appDetails(app)
                        app.startActivity(i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                        result.success(null)
                    }
                    "show" -> {
                        val spec = NativeStore.toJson(call.arguments) as? JSONObject
                            ?: throw IllegalArgumentException("map expected")
                        result.success(Notifier.show(app, spec))
                    }
                    "cancel" -> { Notifier.cancel(app, (call.arguments as Number).toInt()); result.success(null) }
                    "cancelAll" -> { Notifier.cancelAll(app); result.success(null) }
                    "takePendingActions" -> result.success(NativeStore.drain(app, NativeStore.KEY_ACTIONS))
                    else -> result.notImplemented()
                }
            }
        }

        MethodChannel(messenger, "gymbuddy/scheduler").setMethodCallHandler { call, result ->
            guard(result, "scheduler") {
                when (call.method) {
                    "ensure" -> { ReminderScheduler.ensure(app); result.success(null) }
                    "updateSchedule" -> {
                        val json = call.arguments as? String ?: throw IllegalArgumentException("json string expected")
                        val t = json.trim()
                        if (t.startsWith("[")) JSONArray(t) else JSONObject(t) // validate
                        NativeStore.putString(app, NativeStore.KEY_SCHEDULE, json)
                        ReminderScheduler.ensure(app)
                        result.success(null)
                    }
                    "setHeadless" -> {
                        NativeStore.putBool(app, NativeStore.KEY_HEADLESS, call.arguments == true)
                        result.success(null)
                    }
                    "planNext" -> {
                        ReminderScheduler.planNext(app, (call.arguments as? Number)?.toLong())
                        result.success(null)
                    }
                    "tickSoon" -> {
                        ReminderScheduler.tickSoon(app, call.arguments as? String ?: "app")
                        result.success(null)
                    }
                    "drainFired" -> result.success(NativeStore.drain(app, NativeStore.KEY_FIRED_LOG))
                    "clearSkipDay" -> {
                        NativeStore.putString(app, NativeStore.KEY_SKIP_DAY, null)
                        result.success(null)
                    }
                    "cancelAll" -> {
                        ReminderScheduler.cancelAll(app)
                        NativeStore.putString(app, NativeStore.KEY_SCHEDULE, null)
                        NativeStore.putBool(app, NativeStore.KEY_HEADLESS, false)
                        result.success(null)
                    }
                    "status" -> result.success(mapOf(
                        "lastTickMs" to NativeStore.getLong(app, NativeStore.KEY_LAST_TICK),
                        "headless" to NativeStore.getBool(app, NativeStore.KEY_HEADLESS),
                        "hasSchedule" to (NativeStore.getString(app, NativeStore.KEY_SCHEDULE) != null),
                        "skipDay" to NativeStore.getString(app, NativeStore.KEY_SKIP_DAY),
                    ))
                    else -> result.notImplemented()
                }
            }
        }

        MethodChannel(messenger, "gymbuddy/presence").setMethodCallHandler { call, result ->
            guard(result, "presence") {
                when (call.method) {
                    "available" -> result.success(
                        GoogleApiAvailability.getInstance().isGooglePlayServicesAvailable(app) == ConnectionResult.SUCCESS
                    )
                    "registerGyms" -> {
                        val arr = NativeStore.toJson(call.arguments) as? JSONArray
                            ?: throw IllegalArgumentException("list expected")
                        Presence.register(app, arr) { err -> result.success(err) }
                    }
                    "clear" -> Presence.clear(app) { result.success(null) }
                    "reapply" -> Presence.apply(app, force = true) { err -> result.success(err) }
                    "drainEvents" -> result.success(NativeStore.drain(app, NativeStore.KEY_EVENTS))
                    "locationStatus" -> result.success(locationStatus(app, host))
                    "requestForeground" -> {
                        if (Presence.hasFine(app) || host == null) {
                            result.success(locationStatus(app, host))
                        } else {
                            NativeStore.putBool(app, NativeStore.KEY_LOC_ASKED, true)
                            host.requestPermissions(arrayOf(
                                Manifest.permission.ACCESS_FINE_LOCATION, Manifest.permission.ACCESS_COARSE_LOCATION,
                            )) { result.success(locationStatus(app, host)) }
                        }
                    }
                    // 'Allow all the time'. Android 10: the permission dialog
                    // offers it. Android 11+: requesting it opens the app's
                    // location permission page (the system never shows a
                    // dialog). Foreground must be granted first. When the
                    // system refuses to ask again: the app details page.
                    "requestBackground" -> {
                        when {
                            Build.VERSION.SDK_INT < Build.VERSION_CODES.Q || Presence.hasBackground(app) ->
                                result.success(locationStatus(app, host))
                            !Presence.hasFine(app) && !Presence.hasCoarse(app) ->
                                result.error("foreground_first", "Allow location while using the app first", null)
                            host == null -> result.success(locationStatus(app, host))
                            permState(app, host, Manifest.permission.ACCESS_BACKGROUND_LOCATION, NativeStore.KEY_BG_LOC_ASKED) == "blocked" -> {
                                app.startActivity(appDetails(app).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                                result.success(locationStatus(app, host))
                            }
                            else -> {
                                NativeStore.putBool(app, NativeStore.KEY_BG_LOC_ASKED, true)
                                host.requestPermissions(arrayOf(Manifest.permission.ACCESS_BACKGROUND_LOCATION)) {
                                    if (Presence.hasBackground(app)) Presence.apply(app, force = true)
                                    result.success(locationStatus(app, host))
                                }
                            }
                        }
                    }
                    "openAppSettings" -> {
                        app.startActivity(appDetails(app).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    private inline fun guard(result: MethodChannel.Result, code: String, body: () -> Unit) {
        try {
            body()
        } catch (e: Exception) {
            result.error(code, e.message ?: e.javaClass.simpleName, null)
        }
    }

    private fun appDetails(ctx: Context) =
        Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${ctx.packageName}"))

    private fun granted(ctx: Context, perm: String) =
        ContextCompat.checkSelfPermission(ctx, perm) == PackageManager.PERMISSION_GRANTED

    /**
     * 'granted' | 'denied' (can still ask) | 'blocked' (asked before and the
     * system will not show the dialog again: send the user to settings).
     */
    private fun permState(ctx: Context, host: PermissionHost?, perm: String, askedKey: String): String {
        if (granted(ctx, perm)) return "granted"
        if (host == null || !NativeStore.getBool(ctx, askedKey)) return "denied"
        return if (host.hostActivity.shouldShowRequestPermissionRationale(perm)) "denied" else "blocked"
    }

    fun notificationStatus(ctx: Context, host: PermissionHost?): String {
        if (Build.VERSION.SDK_INT < 33) return if (Notifier.enabled(ctx)) "granted" else "blocked"
        val s = permState(ctx, host, Manifest.permission.POST_NOTIFICATIONS, NativeStore.KEY_NOTIF_ASKED)
        // Granted but switched off in system settings.
        return if (s == "granted" && !Notifier.enabled(ctx)) "blocked" else s
    }

    fun locationStatus(ctx: Context, host: PermissionHost?): Map<String, Any?> {
        val fg = if (Presence.hasFine(ctx) || Presence.hasCoarse(ctx)) "granted"
        else permState(ctx, host, Manifest.permission.ACCESS_FINE_LOCATION, NativeStore.KEY_LOC_ASKED)
        val bg = when {
            Build.VERSION.SDK_INT < Build.VERSION_CODES.Q -> if (fg == "granted") "granted" else "denied"
            else -> permState(ctx, host, Manifest.permission.ACCESS_BACKGROUND_LOCATION, NativeStore.KEY_BG_LOC_ASKED)
        }
        val label: String? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            try { ctx.packageManager.backgroundPermissionOptionLabel.toString() } catch (_: Exception) { null }
        } else null
        return mapOf(
            "foreground" to fg,
            "precise" to Presence.hasFine(ctx),
            "background" to bg,
            "sdk" to Build.VERSION.SDK_INT,
            // Android 11+: background is granted on a settings page, not a dialog.
            "backgroundViaSettings" to (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R),
            "backgroundOptionLabel" to (label ?: "Allow all the time"),
        )
    }
}
