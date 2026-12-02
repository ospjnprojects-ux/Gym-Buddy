package com.gymbuddy.gymbuddy

import android.app.AlarmManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
import android.os.Bundle
import android.view.View
import android.widget.RemoteViews
import org.json.JSONArray
import org.json.JSONObject
import java.util.Calendar
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Snapshot written by Dart (WidgetSnapshot builder) through
 * 'gymbuddy/widgets' updateSnapshot(json). All keys optional; documented in
 * android/NATIVE_NOTES.md. snake_case aliases are accepted.
 */
class WidgetSnapshot(private val o: JSONObject) {
    private fun pick(obj: JSONObject?, vararg keys: String): Any? {
        if (obj == null) return null
        for (k in keys) if (obj.has(k) && !obj.isNull(k)) return obj.opt(k)
        return null
    }

    private fun int(obj: JSONObject?, def: Int, vararg keys: String) =
        (pick(obj, *keys) as? Number)?.toInt() ?: (pick(obj, *keys) as? String)?.toIntOrNull() ?: def

    private fun str(obj: JSONObject?, vararg keys: String) = pick(obj, *keys)?.toString()?.ifEmpty { null }

    val streakDays get() = int(o, 0, "streakDays", "streak_days", "streak")
    val restUsed get() = int(o, 0, "restUsed", "rest_used")
    val restBudget get() = int(o, 6, "restBudget", "rest_budget")
    private val goal get() = pick(o, "weekGoal", "week_goal") as? JSONObject
    val goalDone get() = int(goal, int(o, 0, "goalDone", "goal_done"), "done")
    val goalTarget get() = int(goal, int(o, 0, "goalTarget", "goal_target"), "target")
    val week: List<JSONObject>
        get() = (pick(o, "week", "weekDays", "week_days") as? JSONArray)?.let { a ->
            (0 until a.length()).mapNotNull { a.optJSONObject(it) }
        } ?: emptyList()
    val joinedRuns: List<Pair<Int, Int>>?
        get() = (pick(o, "joinedRuns", "joined_runs", "runs") as? JSONArray)?.let { a ->
            (0 until a.length()).mapNotNull { a.optJSONObject(it) }.map {
                int(it, 0, "from", "start") to int(it, 0, "to", "end")
            }
        }
    private val next get() = pick(o, "next", "nextGym", "next_gym") as? JSONObject
    val hasNext get() = next != null
    val nextTitle get() = str(next, "title", "name", "session") ?: "Workout"
    val nextColor get() = parseColor(str(next, "color", "colour"), ACCENT)
    val targetTime get() = str(next, "targetTime", "target_time", "target")
    val learnedTime get() = str(next, "learnedTime", "learned_time", "learned")
    val uses get() = str(next, "uses", "which") ?: if (targetTime != null) "target" else "learned"
    val nextAtMs get() = (pick(next, "atMs", "at_ms", "expectedAtMs") as? Number)?.toLong()
    val countdownText get() = str(next, "countdown", "countdownText", "countdown_text")
    val etaText get() = str(next, "eta", "etaText", "eta_text")
    val gymName get() = str(next, "gym", "gymName", "gym_name")
    private val theme get() = pick(o, "theme", "colors") as? JSONObject
    val accent get() = parseColor(str(theme, "accent", "primary"), ACCENT)

    companion object {
        const val ACCENT = 0xFF6A58FA.toInt()
        fun parseColor(s: String?, def: Int): Int = try {
            if (s == null) def else Color.parseColor(if (s.startsWith("#")) s else "#$s")
        } catch (_: Exception) {
            def
        }

        fun load(ctx: Context): WidgetSnapshot? {
            val raw = NativeStore.getString(ctx, NativeStore.KEY_SNAPSHOT) ?: return null
            return try { WidgetSnapshot(JSONObject(raw)) } catch (_: Exception) { null }
        }
    }
}

/** Draws the week row (joined-run pills in session colours) and the goal ring. */
object WeekRenderer {
    private val labels = arrayOf("M", "T", "W", "T", "F", "S", "S")

    private fun active(state: String) = state == "workout" || state == "rest" || state == "done"

    /** [wPx] x [hPx] bitmap; neutral colours so it reads on light and dark. */
    fun weekRow(snap: WidgetSnapshot?, wPx: Int, hPx: Int, density: Float): Bitmap {
        val w = wPx.coerceIn(200, 1000)
        val h = hPx.coerceIn(60, 400)
        val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        val c = Canvas(bmp)
        val days = snap?.week ?: emptyList()
        val n = 7
        val slot = w / n.toFloat()
        val labelSize = 11f * density
        val dotR = min(slot * 0.36f, (h - labelSize * 1.8f) / 2f)
        val cy = h - dotR - 2f * density
        val text = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = 0xCCFFFFFF.toInt(); textSize = labelSize; textAlign = Paint.Align.CENTER
            typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
        }
        val fill = Paint(Paint.ANTI_ALIAS_FLAG)
        val ring = Paint(Paint.ANTI_ALIAS_FLAG).apply { style = Paint.Style.STROKE; strokeWidth = 2f * density }

        fun stateAt(i: Int) = days.getOrNull(i)?.optString("state", "none") ?: "none"
        fun colorAt(i: Int) = WidgetSnapshot.parseColor(
            days.getOrNull(i)?.optString("color")?.ifEmpty { null }
                ?: days.getOrNull(i)?.optString("colour")?.ifEmpty { null },
            if (stateAt(i) == "rest") 0xFF7FB2FF.toInt() else WidgetSnapshot.ACCENT,
        )

        // Joined runs: explicit from Dart, else maximal stretches of active days.
        val runs = snap?.joinedRuns ?: run {
            val r = ArrayList<Pair<Int, Int>>()
            var i = 0
            while (i < n) {
                if (active(stateAt(i))) {
                    var j = i
                    while (j + 1 < n && active(stateAt(j + 1))) j++
                    if (j > i) r += i to j
                    i = j + 1
                } else i++
            }
            r
        }
        // Pill bodies behind the dots: a bar from the first to the last day.
        for ((a, b) in runs) {
            val from = a.coerceIn(0, n - 1); val to = b.coerceIn(0, n - 1)
            if (to <= from) continue
            val left = slot * from + slot / 2f - dotR
            val right = slot * to + slot / 2f + dotR
            fill.shader = android.graphics.LinearGradient(
                left, 0f, right, 0f, colorAt(from), colorAt(to), android.graphics.Shader.TileMode.CLAMP
            )
            fill.alpha = 150
            c.drawRoundRect(RectF(left, cy - dotR, right, cy + dotR), dotR, dotR, fill)
            fill.shader = null
            fill.alpha = 255
        }
        val todayIdx = (Calendar.getInstance().get(Calendar.DAY_OF_WEEK) + 5) % 7 // Monday = 0
        for (i in 0 until n) {
            val cx = slot * i + slot / 2f
            val lbl = days.getOrNull(i)?.optString("label")?.ifEmpty { null } ?: labels[i]
            c.drawText(lbl, cx, labelSize, text)
            val st = stateAt(i)
            val isToday = st == "today" || days.getOrNull(i)?.optBoolean("today") == true ||
                (days.isEmpty() && i == todayIdx)
            when (st) {
                "workout", "done" -> {
                    fill.color = colorAt(i)
                    c.drawCircle(cx, cy, dotR * 0.82f, fill)
                }
                "rest" -> {
                    fill.color = colorAt(i)
                    fill.alpha = 200
                    c.drawCircle(cx, cy, dotR * 0.6f, fill)
                    fill.alpha = 255
                }
                "missed" -> {
                    ring.color = 0x66FFFFFF
                    c.drawCircle(cx, cy, dotR * 0.55f, ring)
                    c.drawLine(cx - dotR * 0.3f, cy + dotR * 0.3f, cx + dotR * 0.3f, cy - dotR * 0.3f, ring)
                }
                else -> {
                    fill.color = 0x33FFFFFF
                    c.drawCircle(cx, cy, dotR * 0.5f, fill)
                }
            }
            if (isToday) {
                ring.color = Color.WHITE
                c.drawCircle(cx, cy, dotR * 0.95f, ring)
            }
        }
        return bmp
    }

    fun goalRing(done: Int, target: Int, sizePx: Int, density: Float): Bitmap {
        val s = sizePx.coerceIn(48, 300)
        val bmp = Bitmap.createBitmap(s, s, Bitmap.Config.ARGB_8888)
        val c = Canvas(bmp)
        val stroke = 5f * density
        val r = RectF(stroke, stroke, s - stroke, s - stroke)
        val p = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE; strokeWidth = stroke; strokeCap = Paint.Cap.ROUND
        }
        p.color = 0x40FFFFFF
        c.drawArc(r, 0f, 360f, false, p)
        if (target > 0) {
            p.color = if (done >= target) 0xFF7CF2B0.toInt() else Color.WHITE
            c.drawArc(r, -90f, 360f * min(1f, done / target.toFloat()), false, p)
        }
        val t = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.WHITE; textAlign = Paint.Align.CENTER
            textSize = s * 0.30f; typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
        }
        val label = if (target > 0) "$done/$target" else "$done"
        c.drawText(label, s / 2f, s / 2f - (t.descent() + t.ascent()) / 2f, t)
        return bmp
    }
}

/** Builds and pushes RemoteViews for all three widgets. */
object WidgetUpdater {
    fun updateAll(ctx: Context) {
        val mgr = AppWidgetManager.getInstance(ctx) ?: return
        for (cls in listOf(StreakWidget::class.java, WeekWidget::class.java, NextGymWidget::class.java)) {
            val ids = mgr.getAppWidgetIds(ComponentName(ctx, cls))
            for (id in ids) update(ctx, mgr, id, cls)
        }
        FoodWidgets.updateAll(ctx) // 0.17.0 'GymBuddy food' (own data key)
        scheduleMidnight(ctx)
    }

    fun update(ctx: Context, mgr: AppWidgetManager, id: Int, cls: Class<*>) {
        if (cls == FoodWidget::class.java) {
            try { mgr.updateAppWidget(id, FoodWidgets.views(ctx, mgr.getAppWidgetOptions(id))) } catch (_: Exception) {}
            return
        }
        val snap = WidgetSnapshot.load(ctx)
        val views = when (cls) {
            StreakWidget::class.java -> streak(ctx, snap)
            WeekWidget::class.java -> week(ctx, snap, mgr.getAppWidgetOptions(id))
            else -> nextGym(ctx, snap)
        }
        try { mgr.updateAppWidget(id, views) } catch (_: Exception) {}
    }

    private fun openApp(ctx: Context, route: String?, code: Int): PendingIntent = PendingIntent.getActivity(
        ctx, code,
        Notifier.launchIntent(ctx, "widget", if (route == null) "open" else "tap", route, null, null, null),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
    )

    private fun streak(ctx: Context, s: WidgetSnapshot?): RemoteViews {
        val v = RemoteViews(ctx.packageName, R.layout.widget_streak)
        v.setOnClickPendingIntent(R.id.widget_root, openApp(ctx, null, 9001))
        if (s == null) {
            v.setTextViewText(R.id.streak_days, "-")
            v.setTextViewText(R.id.streak_label, ctx.getString(R.string.widget_open_app))
            v.setTextViewText(R.id.frost_text, "")
            return v
        }
        v.setTextViewText(R.id.streak_days, s.streakDays.toString())
        v.setTextViewText(R.id.streak_label, "day streak")
        v.setTextViewText(R.id.frost_text, "${s.restUsed}/${s.restBudget}")
        return v
    }

    private fun week(ctx: Context, s: WidgetSnapshot?, opts: Bundle?): RemoteViews {
        val v = RemoteViews(ctx.packageName, R.layout.widget_week)
        v.setOnClickPendingIntent(R.id.widget_root, openApp(ctx, "timeline", 9002))
        val d = ctx.resources.displayMetrics.density
        // Launcher sizes in dp: portrait uses min width / max height.
        val wDp = opts?.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH)?.takeIf { it > 0 } ?: 250
        val rowW = ((wDp - 32 - 64) * d).roundToInt() // padding + ring column
        v.setImageViewBitmap(R.id.week_row, WeekRenderer.weekRow(s, rowW, (52 * d).roundToInt(), d))
        val done = s?.goalDone ?: 0
        val target = s?.goalTarget ?: 0
        v.setImageViewBitmap(R.id.goal_ring, WeekRenderer.goalRing(done, target, (52 * d).roundToInt(), d))
        v.setTextViewText(
            R.id.week_subtitle,
            when {
                s == null -> ctx.getString(R.string.widget_open_app)
                target > 0 -> "$done of $target workouts"
                else -> "$done workouts"
            }
        )
        v.setTextViewText(R.id.week_streak, if (s != null && s.streakDays > 0) "${s.streakDays}-day streak" else "")
        return v
    }

    private fun nextGym(ctx: Context, s: WidgetSnapshot?): RemoteViews {
        val v = RemoteViews(ctx.packageName, R.layout.widget_next_gym)
        v.setOnClickPendingIntent(R.id.widget_root, openApp(ctx, null, 9003))
        v.setOnClickPendingIntent(R.id.start_button, openApp(ctx, "start", 9004))
        if (s == null || !s.hasNext) {
            v.setTextViewText(R.id.next_title, if (s == null) ctx.getString(R.string.widget_open_app) else "No gym time yet")
            v.setTextViewText(R.id.next_time, "--:--")
            v.setTextViewText(R.id.next_time_kind, "")
            v.setTextViewText(R.id.next_other, "")
            v.setTextViewText(R.id.next_countdown, "")
            v.setViewVisibility(R.id.next_eta, View.GONE)
            return v
        }
        v.setTextViewText(R.id.next_title, s.nextTitle)
        v.setInt(R.id.next_dot, "setColorFilter", s.nextColor)
        val usesTarget = s.uses == "target" && s.targetTime != null
        v.setTextViewText(R.id.next_time, (if (usesTarget) s.targetTime else s.learnedTime ?: s.targetTime) ?: "--:--")
        v.setTextViewText(R.id.next_time_kind, if (usesTarget) "target" else "usual time")
        v.setTextViewText(
            R.id.next_other,
            when {
                usesTarget && s.learnedTime != null -> "usually ${s.learnedTime}"
                !usesTarget && s.targetTime != null -> "target ${s.targetTime}"
                else -> s.gymName ?: ""
            }
        )
        v.setTextViewText(R.id.next_countdown, countdown(s.nextAtMs) ?: s.countdownText ?: "")
        val eta = s.etaText
        v.setViewVisibility(R.id.next_eta, if (eta == null) View.GONE else View.VISIBLE)
        v.setTextViewText(R.id.next_eta, eta ?: "")
        return v
    }

    /** Fresh countdown from the epoch (the Dart text may be up to 30 min old). */
    fun countdown(atMs: Long?, now: Long = System.currentTimeMillis()): String? {
        if (atMs == null || atMs <= 0) return null
        val mins = ((atMs - now) / 60000.0).roundToInt()
        return when {
            mins < -90 -> null
            mins <= 0 -> "now"
            mins < 60 -> "in $mins min"
            mins < 24 * 60 -> "in ${mins / 60} h" + if (mins % 60 != 0) " ${mins % 60} min" else ""
            else -> null
        }
    }

    /** Non-wakeup alarm at the next local midnight (delivered when the screen is on). */
    fun scheduleMidnight(ctx: Context) {
        val am = ctx.getSystemService(AlarmManager::class.java) ?: return
        val cal = Calendar.getInstance().apply {
            add(Calendar.DAY_OF_YEAR, 1)
            set(Calendar.HOUR_OF_DAY, 0); set(Calendar.MINUTE, 0)
            set(Calendar.SECOND, 5); set(Calendar.MILLISECOND, 0)
        }
        val pi = PendingIntent.getBroadcast(
            ctx, 9100,
            Intent(ctx, WidgetRefreshReceiver::class.java).setAction(WidgetRefreshReceiver.ACTION_MIDNIGHT),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        am.set(AlarmManager.RTC, cal.timeInMillis, pi)
    }
}

abstract class GymWidgetProvider : AppWidgetProvider() {
    override fun onUpdate(context: Context, mgr: AppWidgetManager, ids: IntArray) {
        for (id in ids) WidgetUpdater.update(context, mgr, id, javaClass)
        WidgetUpdater.scheduleMidnight(context)
    }

    override fun onAppWidgetOptionsChanged(context: Context, mgr: AppWidgetManager, id: Int, newOptions: Bundle) {
        WidgetUpdater.update(context, mgr, id, javaClass)
    }
}

class StreakWidget : GymWidgetProvider()
class WeekWidget : GymWidgetProvider()
class NextGymWidget : GymWidgetProvider()

/** Midnight alarm (not exported): redraws every widget for the new day. */
class WidgetRefreshReceiver : BroadcastReceiver() {
    companion object {
        const val ACTION_MIDNIGHT = "com.gymbuddy.gymbuddy.WIDGET_MIDNIGHT"
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == ACTION_MIDNIGHT) WidgetUpdater.updateAll(context)
    }
}
