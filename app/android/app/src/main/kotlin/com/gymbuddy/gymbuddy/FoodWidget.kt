package com.gymbuddy.gymbuddy

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
import android.os.Bundle
import android.widget.RemoteViews
import org.json.JSONObject
import kotlin.math.roundToInt

/**
 * 0.17.0 (ADDENDUM G1-C) 'GymBuddy food' home-screen widget (4x2): today's
 * kcal, protein / carbs / fat mini bars and a camera button that opens the
 * app's scan flow. Data: a JSON object Dart writes through 'gymbuddy/widgets'
 * updateFood(json) into its own NativeStore key (documented in
 * lib/native/native_widgets.dart). No Flutter engine runs for the widget.
 *
 * Battery: drawn on the same triggers as the other widgets (updatePeriodMillis
 * 30 min, the midnight alarm, the reminder tick, app writes). A stored date
 * other than today is drawn as an empty day, so no wake-up is needed at midnight.
 */
class FoodData(private val o: JSONObject) {
    private fun dbl(k: String): Double? =
        if (o.has(k) && !o.isNull(k)) (o.opt(k) as? Number)?.toDouble() else null

    val date: String? get() = o.optString("date").ifEmpty { null }
    val kcal: Int get() = dbl("kcal")?.roundToInt() ?: 0
    val goal: Int get() = dbl("goal")?.roundToInt() ?: 0
    val protein get() = dbl("protein")
    val carbs get() = dbl("carbs")
    val fat get() = dbl("fat")
    val count: Int get() = dbl("count")?.toInt() ?: 0
    private val shares get() = o.optJSONObject("shares")
    fun share(k: String): Double? =
        shares?.let { if (it.has(k) && !it.isNull(k)) (it.opt(k) as? Number)?.toDouble() else null }

    companion object {
        const val KEY = "food_widget"

        fun load(ctx: Context): FoodData? {
            val raw = NativeStore.getString(ctx, KEY) ?: return null
            return try {
                val o = JSONObject(raw)
                if (o.length() == 0) null else FoodData(o)
            } catch (_: Exception) {
                null
            }
        }
    }
}

object FoodWidgets {
    private const val CODE_OPEN = 9010
    private const val CODE_SCAN = 9011

    fun updateAll(ctx: Context) {
        val mgr = AppWidgetManager.getInstance(ctx) ?: return
        for (id in mgr.getAppWidgetIds(ComponentName(ctx, FoodWidget::class.java))) {
            try { mgr.updateAppWidget(id, views(ctx, mgr.getAppWidgetOptions(id))) } catch (_: Exception) {}
        }
    }

    private fun launch(ctx: Context, action: String, code: Int): PendingIntent = PendingIntent.getActivity(
        ctx, code,
        Notifier.launchIntent(ctx, "widget", action, null, null, null, null),
        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
    )

    private fun fmt(v: Double): String = if (v >= 10) v.roundToInt().toString()
        else String.format(java.util.Locale.US, "%.1f", v).removeSuffix(".0")

    fun views(ctx: Context, opts: Bundle?): RemoteViews {
        val v = RemoteViews(ctx.packageName, R.layout.widget_food)
        // Plain tap: just open the app. Camera: the scan flow (widget action 'food_scan').
        v.setOnClickPendingIntent(R.id.widget_root, launch(ctx, "open", CODE_OPEN))
        v.setOnClickPendingIntent(R.id.food_camera, launch(ctx, "food_scan", CODE_SCAN))
        val d = ctx.resources.displayMetrics.density
        val wDp = opts?.getInt(AppWidgetManager.OPTION_APPWIDGET_MIN_WIDTH)?.takeIf { it > 0 } ?: 250
        val barsW = ((wDp - 24 - 64) * d).roundToInt()
        val data = FoodData.load(ctx)
        val today = data != null && data.date == Notifier.today()
        if (data == null) {
            v.setTextViewText(R.id.food_kcal, "-")
            v.setTextViewText(R.id.food_sub, ctx.getString(R.string.widget_open_app))
            v.setImageViewBitmap(R.id.food_bars, FoodRenderer.bars(null, barsW, (46 * d).roundToInt(), d))
            return v
        }
        val kcal = if (today) data.kcal else 0
        v.setTextViewText(R.id.food_kcal, kcal.toString())
        val goal = data.goal
        v.setTextViewText(
            R.id.food_sub,
            when {
                goal > 0 && kcal <= goal -> "${goal - kcal} left of $goal"
                goal > 0 -> "${kcal - goal} over $goal"
                !today || data.count == 0 -> "Nothing logged yet today"
                data.count == 1 -> "1 food today"
                else -> "${data.count} foods today"
            }
        )
        v.setImageViewBitmap(R.id.food_bars, FoodRenderer.bars(if (today) data else null, barsW, (46 * d).roundToInt(), d))
        v.setContentDescription(
            R.id.food_bars,
            if (!today) "No food logged yet today"
            else "Protein ${data.protein?.let { fmt(it) + " grams" } ?: "not recorded"}, " +
                "carbs ${data.carbs?.let { fmt(it) + " grams" } ?: "not recorded"}, " +
                "fat ${data.fat?.let { fmt(it) + " grams" } ?: "not recorded"}"
        )
        return v
    }
}

/** Three mini bars (P / C / F): length = share of energy (4 / 4 / 9 kcal per g). */
object FoodRenderer {
    private val names = arrayOf("P", "C", "F")
    private val keys = arrayOf("protein", "carbs", "fat")
    private val colors = intArrayOf(0xFFFFFFFF.toInt(), 0xFFFFC86B.toInt(), 0xFF7CF2B0.toInt())

    fun bars(data: FoodData?, wPx: Int, hPx: Int, density: Float): Bitmap {
        val w = wPx.coerceIn(160, 1000)
        val h = hPx.coerceIn(36, 300)
        val bmp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        val c = Canvas(bmp)
        val rowH = h / 3f
        val text = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = 0xE6FFFFFF.toInt(); textSize = 11f * density
            typeface = Typeface.create(Typeface.DEFAULT, Typeface.BOLD)
        }
        val value = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = 0xD9FFFFFF.toInt(); textSize = 11f * density; textAlign = Paint.Align.RIGHT
        }
        val track = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = 0x33FFFFFF }
        val fill = Paint(Paint.ANTI_ALIAS_FLAG)
        val labelW = 16f * density
        val valueW = 46f * density
        val barH = (rowH * 0.42f).coerceAtMost(7f * density)
        for (i in 0 until 3) {
            val cy = rowH * i + rowH / 2f
            val baseline = cy - (text.descent() + text.ascent()) / 2f
            c.drawText(names[i], 0f, baseline, text)
            val grams = when (i) { 0 -> data?.protein; 1 -> data?.carbs; else -> data?.fat }
            val label = grams?.let {
                (if (it >= 10) it.roundToInt().toString() else String.format(java.util.Locale.US, "%.1f", it).removeSuffix(".0")) + " g"
            } ?: "-"
            c.drawText(label, w.toFloat(), baseline, value)
            val left = labelW
            val right = w - valueW
            if (right <= left) continue
            val r = RectF(left, cy - barH / 2f, right, cy + barH / 2f)
            c.drawRoundRect(r, barH / 2f, barH / 2f, track)
            val share = (data?.share(keys[i]) ?: 0.0).coerceIn(0.0, 100.0) / 100.0
            if (share > 0) {
                fill.color = colors[i]
                val fr = RectF(left, r.top, left + ((right - left) * share).toFloat().coerceAtLeast(barH), r.bottom)
                c.drawRoundRect(fr, barH / 2f, barH / 2f, fill)
            }
        }
        return bmp
    }
}

class FoodWidget : GymWidgetProvider()
