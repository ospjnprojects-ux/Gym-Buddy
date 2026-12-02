package com.gymbuddy.gymbuddy

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import android.util.Log
import android.view.View
import android.widget.RemoteViews
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import androidx.work.Data
import androidx.work.ExistingWorkPolicy
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters
import org.json.JSONObject
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.TimeUnit

/**
 * Native notifications (no plugin). A notification "spec" is the map Dart
 * sends through 'gymbuddy/notifications' show(...):
 *   id (int), channel ('reminders'|'measurements'|'goals'), title, body,
 *   actions (subset of 'start','snooze','skip'), route (tap deep link:
 *   'start'|'checkin_weight'|'checkin_photo'|'timeline'), key (dedupe key),
 *   payload (opaque string handed back to Dart).
 *
 * Taps and the Start / Skip buttons open MainActivity directly (no
 * trampoline, Android 12+ safe); Snooze is handled by [NotificationActionReceiver]
 * without opening the app. Every interaction is appended to the
 * notification-action queue that Dart drains (cold start safe).
 *
 * 0.13.3 (ADDENDUM R2): a spec with a 'style' map ({theme, emoji, cta,
 * gem_line, msg_id, category, source}) is drawn with custom RemoteViews
 * (DecoratedCustomViewStyle: collapsed + expanded layouts on a bright
 * gradient chosen by the theme); channel 'nudges' = "GymBuddy nudges"
 * (high importance, heads-up). Buttons 'go' ("Let's go" -> the start flow,
 * reported as action 'start') and 'later' ("Later" -> snooze for
 * spec.laterMin, default 120 min). If the custom view cannot be built the
 * standard notification is posted instead (emoji in the title, gem line in
 * the text, theme accent colour). No reflection: plain framework calls.
 */
object Notifier {
    const val CH_REMINDERS = "reminders"
    const val CH_MEASUREMENTS = "measurements"
    const val CH_GOALS = "goals"
    const val CH_NUDGES = "nudges"
    private const val TAG = "GymBuddyNotifier"

    const val EXTRA_ORIGIN = "gymbuddy_origin"     // 'notification' | 'widget'
    const val EXTRA_ACTION = "gymbuddy_action"     // 'tap' | 'start' | 'snooze' | 'skip'
    const val EXTRA_ROUTE = "gymbuddy_route"
    const val EXTRA_ID = "gymbuddy_notification_id"
    const val EXTRA_KEY = "gymbuddy_key"
    const val EXTRA_PAYLOAD = "gymbuddy_payload"

    const val SNOOZE_MINUTES = 30L
    const val EXTRA_MINUTES = "gymbuddy_snooze_minutes"

    fun ensureChannels(ctx: Context) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = ctx.getSystemService(NotificationManager::class.java) ?: return
        nm.createNotificationChannel(
            NotificationChannel(CH_REMINDERS, "Reminders", NotificationManager.IMPORTANCE_DEFAULT)
                .apply { description = "Get ready, time to go, and at-the-gym nudges" }
        )
        nm.createNotificationChannel(
            NotificationChannel(CH_MEASUREMENTS, "Measurements", NotificationManager.IMPORTANCE_DEFAULT)
                .apply { description = "Weigh-in and progress photo check-ins" }
        )
        nm.createNotificationChannel(
            NotificationChannel(CH_GOALS, "Goals", NotificationManager.IMPORTANCE_DEFAULT)
                .apply { description = "Weekly goal and streak at risk" }
        )
        nm.createNotificationChannel(
            NotificationChannel(CH_NUDGES, "GymBuddy nudges", NotificationManager.IMPORTANCE_HIGH)
                .apply { description = "Colourful motivation: morning message, workout and streak nudges, milestones" }
        )
    }

    /** Background drawable and accent colour of a nudge theme. */
    private fun themeRes(theme: String?): Pair<Int, Int> = when (theme) {
        "pink" -> R.drawable.nudge_bg_pink to R.color.nudge_pink_accent
        "orange" -> R.drawable.nudge_bg_orange to R.color.nudge_orange_accent
        "green" -> R.drawable.nudge_bg_green to R.color.nudge_green_accent
        "sunrise" -> R.drawable.nudge_bg_sunrise to R.color.nudge_sunrise_accent
        else -> R.drawable.nudge_bg_brand to R.color.nudge_brand_accent
    }

    private fun nudgeViews(ctx: Context, layout: Int, bg: Int, title: String, body: String, style: JSONObject, expanded: Boolean): RemoteViews {
        val v = RemoteViews(ctx.packageName, layout)
        v.setInt(R.id.nudge_root, "setBackgroundResource", bg)
        v.setTextViewText(R.id.nudge_emoji, style.optString("emoji").ifEmpty { "\uD83D\uDCAA" })
        v.setTextViewText(R.id.nudge_title, title)
        v.setTextViewText(R.id.nudge_body, body)
        if (expanded) {
            val gem = style.optString("gem_line")
            if (gem.isNotEmpty()) {
                v.setTextViewText(R.id.nudge_gem, "\uD83D\uDC8E $gem")
                v.setViewVisibility(R.id.nudge_gem, View.VISIBLE)
            }
            val src = style.optString("source")
            if (src.isNotEmpty()) {
                v.setTextViewText(R.id.nudge_source, src)
                v.setViewVisibility(R.id.nudge_source, View.VISIBLE)
            }
        }
        return v
    }

    fun enabled(ctx: Context): Boolean = NotificationManagerCompat.from(ctx).areNotificationsEnabled()

    /** Posts [spec]; returns false when notifications are blocked. */
    fun show(ctx: Context, spec: JSONObject): Boolean {
        ensureChannels(ctx)
        if (!enabled(ctx)) return false
        val id = spec.optInt("id", (spec.optString("key").hashCode() and 0x7fffffff))
        val channel = spec.optString("channel", CH_REMINDERS).let {
            if (it == CH_MEASUREMENTS || it == CH_GOALS || it == CH_NUDGES) it else CH_REMINDERS
        }
        val style = spec.optJSONObject("style")
        val title = spec.optString("title", "Gym Buddy")
        val body = spec.optString("body", "")
        val route = spec.optString("route").ifEmpty { null }
        val key = spec.optString("key").ifEmpty { null }
        val payload = spec.optString("payload").ifEmpty { null }

        val b = if (style != null) {
            try {
                nudgeBuilder(ctx, channel, title, body, style)
            } catch (e: Exception) {
                Log.w(TAG, "custom nudge view failed, standard notification instead", e)
                null
            }
        } else null
        val builder = b ?: standardBuilder(ctx, channel, title, body, style)
        builder.setContentIntent(activityIntent(ctx, id, "tap", route, key, payload))
        val posted = postWithActions(ctx, builder, id, spec, key, payload)
        if (!posted && b != null) {
            // A custom view the system refused: once more, plain.
            val plain = standardBuilder(ctx, channel, title, body, style)
            plain.setContentIntent(activityIntent(ctx, id, "tap", route, key, payload))
            return postWithActions(ctx, plain, id, spec, key, payload)
        }
        return posted
    }

    private fun nudgeBuilder(ctx: Context, channel: String, title: String, body: String, style: JSONObject): NotificationCompat.Builder {
        val (bg, accent) = themeRes(style.optString("theme"))
        val collapsed = nudgeViews(ctx, R.layout.notif_nudge_collapsed, bg, title, body, style, false)
        val expanded = nudgeViews(ctx, R.layout.notif_nudge_expanded, bg, title, body, style, true)
        val gem = style.optString("gem_line")
        return NotificationCompat.Builder(ctx, channel)
            .setSmallIcon(R.drawable.ic_stat_gymbuddy)
            .setColor(ContextCompat.getColor(ctx, accent))
            // Text for the lock screen / accessibility / launchers that ignore custom views.
            .setContentTitle(title)
            .setContentText(if (gem.isEmpty()) body else "$body  $gem")
            .setStyle(NotificationCompat.DecoratedCustomViewStyle())
            .setCustomContentView(collapsed)
            .setCustomBigContentView(expanded)
            .setCustomHeadsUpContentView(collapsed)
            .setAutoCancel(true)
            .setOnlyAlertOnce(true)
            .setCategory(NotificationCompat.CATEGORY_REMINDER)
            .setPriority(if (channel == CH_NUDGES) NotificationCompat.PRIORITY_HIGH else NotificationCompat.PRIORITY_DEFAULT)
    }

    private fun standardBuilder(ctx: Context, channel: String, title0: String, body0: String, style: JSONObject?): NotificationCompat.Builder {
        val emoji = style?.optString("emoji").orEmpty()
        val gem = style?.optString("gem_line").orEmpty()
        val title = if (emoji.isEmpty()) title0 else "$emoji $title0"
        val body = if (gem.isEmpty()) body0 else "$body0\n\uD83D\uDC8E $gem"
        val accent = if (style == null) 0xFF6A58FA.toInt() else ContextCompat.getColor(ctx, themeRes(style.optString("theme")).second)
        return NotificationCompat.Builder(ctx, channel)
            .setSmallIcon(R.drawable.ic_stat_gymbuddy)
            .setColor(accent)
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setAutoCancel(true)
            .setOnlyAlertOnce(true)
            .setCategory(NotificationCompat.CATEGORY_REMINDER)
            .setPriority(if (channel == CH_NUDGES) NotificationCompat.PRIORITY_HIGH else NotificationCompat.PRIORITY_DEFAULT)
    }

    private fun postWithActions(
        ctx: Context, b: NotificationCompat.Builder, id: Int, spec: JSONObject, key: String?, payload: String?,
    ): Boolean {
        val route = spec.optString("route").ifEmpty { null }

        val actions = spec.optJSONArray("actions")
        if (actions != null) {
            for (i in 0 until actions.length()) {
                when (actions.optString(i)) {
                    "start" -> b.addAction(0, "Start workout", activityIntent(ctx, id, "start", "start", key, payload))
                    "skip" -> b.addAction(0, "Skip today", activityIntent(ctx, id, "skip", route, key, payload))
                    "snooze" -> b.addAction(0, "Snooze 30 min", snoozeIntent(ctx, id, spec, SNOOZE_MINUTES, "snooze"))
                    "go" -> b.addAction(0, "Let's go", activityIntent(ctx, id, "start", "start", key, payload))
                    "later" -> b.addAction(0, "Later", snoozeIntent(ctx, id, spec, spec.optLong("laterMin", 120L), "later"))
                }
            }
        }
        try {
            NotificationManagerCompat.from(ctx).notify(id, b.build())
        } catch (_: SecurityException) {
            return false // POST_NOTIFICATIONS revoked between the check and notify.
        } catch (e: RuntimeException) {
            // e.g. a custom view the system could not accept: the caller retries plain.
            Log.w(TAG, "notify failed", e)
            return false
        }
        return true
    }

    fun cancel(ctx: Context, id: Int) {
        NotificationManagerCompat.from(ctx).cancel(id)
        WorkManager.getInstance(ctx).cancelUniqueWork("gymbuddy-snooze-$id")
        NativeStore.putString(ctx, NativeStore.KEY_SNOOZED + id, null)
    }

    fun cancelAll(ctx: Context) {
        NotificationManagerCompat.from(ctx).cancelAll()
        WorkManager.getInstance(ctx).cancelAllWorkByTag("gymbuddy-snooze")
    }

    /** Launch intent for MainActivity carrying a deep link / action. */
    fun launchIntent(
        ctx: Context, origin: String, action: String, route: String?,
        id: Int?, key: String?, payload: String?,
    ): Intent = Intent(ctx, MainActivity::class.java).apply {
        // Extras are not part of PendingIntent identity: a distinct action per
        // origin/action/id keeps two PendingIntents from sharing (and
        // overwriting) each other's extras. No intent data: Flutter deep
        // linking would read it as a route.
        this.action = "com.gymbuddy.gymbuddy.OPEN.$origin.$action.${id ?: 0}.${route ?: "-"}"
        // Existing task: CLEAR_TOP + SINGLE_TOP delivers onNewIntent to the running activity.
        flags =Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP
        putExtra(EXTRA_ORIGIN, origin)
        putExtra(EXTRA_ACTION, action)
        route?.let { putExtra(EXTRA_ROUTE, it) }
        id?.let { putExtra(EXTRA_ID, it) }
        key?.let { putExtra(EXTRA_KEY, it) }
        payload?.let { putExtra(EXTRA_PAYLOAD, it) }
    }

    private fun activityIntent(
        ctx: Context, id: Int, action: String, route: String?, key: String?, payload: String?,
    ): PendingIntent = PendingIntent.getActivity(
        ctx,
        requestCode(id, action),
        launchIntent(ctx, "notification", action, route, id, key, payload),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
    )

    private fun snoozeIntent(ctx: Context, id: Int, spec: JSONObject, minutes: Long, kind: String): PendingIntent {
        val i = Intent(ctx, NotificationActionReceiver::class.java).apply {
            action = NotificationActionReceiver.ACTION_SNOOZE
            putExtra(EXTRA_ID, id)
            putExtra("spec", spec.toString())
            putExtra(EXTRA_MINUTES, minutes.coerceIn(1L, 24 * 60L))
        }
        return PendingIntent.getBroadcast(
            ctx, requestCode(id, kind), i,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    // Distinct request codes so the PendingIntents of different buttons /
    // notifications never replace each other's extras.
    private fun requestCode(id: Int, action: String) = id * 8 + when (action) {
        "tap" -> 0; "start" -> 1; "skip" -> 2; "snooze" -> 3; "later" -> 5; else -> 4
    }

    /** Records an interaction for Dart and pokes the live UI engine. */
    fun recordAction(ctx: Context, item: JSONObject) {
        item.put("atMs", System.currentTimeMillis())
        NativeStore.append(ctx, NativeStore.KEY_ACTIONS, item)
        if (item.optString("action") == "skip") {
            NativeStore.putString(ctx, NativeStore.KEY_SKIP_DAY, today())
        }
        UiEngine.notify("gymbuddy/notifications", "actionsAvailable")
    }

    fun today(): String = SimpleDateFormat("yyyy-MM-dd", Locale.US).format(Date())
}

/** Snooze / Later button: hides the notification and re-posts it 30 (Later: 120) minutes later. */
class NotificationActionReceiver : BroadcastReceiver() {
    companion object {
        const val ACTION_SNOOZE = "com.gymbuddy.gymbuddy.SNOOZE"
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != ACTION_SNOOZE) return
        val id = intent.getIntExtra(Notifier.EXTRA_ID, -1)
        if (id < 0) return
        val spec = intent.getStringExtra("spec") ?: return
        NotificationManagerCompat.from(context).cancel(id)
        NativeStore.putString(context, NativeStore.KEY_SNOOZED + id, spec)
        val minutes = intent.getLongExtra(Notifier.EXTRA_MINUTES, Notifier.SNOOZE_MINUTES)
        val req = OneTimeWorkRequestBuilder<SnoozeWorker>()
            .setInitialDelay(minutes, TimeUnit.MINUTES)
            .setInputData(Data.Builder().putInt("id", id).build())
            .addTag("gymbuddy-snooze")
            .build()
        WorkManager.getInstance(context)
            .enqueueUniqueWork("gymbuddy-snooze-$id", ExistingWorkPolicy.REPLACE, req)
        val s = try { JSONObject(spec) } catch (_: Exception) { JSONObject() }
        Notifier.recordAction(context, JSONObject().apply {
            put("origin", "notification")
            put("action", "snooze")
            put("snoozeMin", minutes)
            put("id", id)
            s.optString("key").ifEmpty { null }?.let { put("key", it) }
            s.optString("route").ifEmpty { null }?.let { put("route", it) }
            s.optString("payload").ifEmpty { null }?.let { put("payload", it) }
        })
    }
}

/** Re-posts a snoozed notification unless the day was skipped meanwhile. */
class SnoozeWorker(ctx: Context, params: WorkerParameters) : Worker(ctx, params) {
    override fun doWork(): Result {
        val id = inputData.getInt("id", -1)
        val raw = NativeStore.getString(applicationContext, NativeStore.KEY_SNOOZED + id) ?: return Result.success()
        NativeStore.putString(applicationContext, NativeStore.KEY_SNOOZED + id, null)
        if (NativeStore.getString(applicationContext, NativeStore.KEY_SKIP_DAY) == Notifier.today()) {
            return Result.success()
        }
        try {
            val spec = JSONObject(raw)
            // A snoozed reminder may be snoozed once more but stays quiet.
            Notifier.show(applicationContext, spec)
        } catch (_: Exception) {
        }
        return Result.success()
    }
}
