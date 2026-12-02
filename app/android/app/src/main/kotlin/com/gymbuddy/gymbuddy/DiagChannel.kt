package com.gymbuddy.gymbuddy

import android.app.ActivityManager
import android.content.Context
import android.os.Build
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File

/**
 * 0.16.0 problem reports (ADDENDUM D2-A), channel 'gymbuddy/diagnostics'.
 * An uncaught JVM exception writes ONE small private file (type, message,
 * stack, thread, time) and then hands over to the previous handler, so the
 * app still dies the normal way. Dart reads and deletes it at the next start
 * and redacts it before anything is shown or sent. Plain JDK + org.json, no
 * reflection: nothing for R8 to strip.
 */
object DiagChannel {
    private const val FILE = "diag_crash.json"
    @Volatile private var installed = false

    private fun crashFile(ctx: Context) = File(ctx.filesDir, FILE)

    fun installHandler(ctx: Context) {
        if (installed) return
        installed = true
        val app = ctx.applicationContext
        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { thread, e ->
            try {
                val json = JSONObject()
                    .put("type", e.javaClass.name)
                    .put("message", (e.message ?: "").take(500))
                    .put("stack", e.stackTraceToString().take(8000))
                    .put("thread", thread.name.take(60))
                    .put("at", System.currentTimeMillis())
                crashFile(app).writeText(json.toString())
            } catch (_: Throwable) {
            }
            previous?.uncaughtException(thread, e)
        }
    }

    fun install(ctx: Context, messenger: BinaryMessenger) {
        installHandler(ctx)
        val app = ctx.applicationContext
        MethodChannel(messenger, "gymbuddy/diagnostics").setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "takeCrash" -> {
                        val f = crashFile(app)
                        if (!f.exists()) {
                            result.success(null)
                        } else {
                            val text = if (f.length() < 64 * 1024) f.readText() else ""
                            f.delete()
                            if (text.isEmpty()) {
                                result.success(null)
                            } else {
                                val j = JSONObject(text)
                                result.success(
                                    mapOf(
                                        "type" to j.optString("type"),
                                        "message" to j.optString("message"),
                                        "stack" to j.optString("stack"),
                                        "thread" to j.optString("thread"),
                                        "at" to j.optLong("at"),
                                    )
                                )
                            }
                        }
                    }
                    "device" -> result.success(
                        mapOf("android" to (Build.VERSION.RELEASE ?: ""), "model" to (Build.MODEL ?: ""))
                    )
                    "memory" -> {
                        val am = app.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
                        val mi = ActivityManager.MemoryInfo()
                        am.getMemoryInfo(mi)
                        result.success(
                            mapOf(
                                "free_mb" to (mi.availMem / (1024 * 1024)).toInt(),
                                "total_mb" to (mi.totalMem / (1024 * 1024)).toInt(),
                            )
                        )
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("diagnostics", e.javaClass.simpleName, null)
            }
        }
    }
}
