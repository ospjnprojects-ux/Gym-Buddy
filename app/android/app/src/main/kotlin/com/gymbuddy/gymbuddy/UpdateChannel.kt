package com.gymbuddy.gymbuddy

import android.app.ActivityManager
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.NetworkType
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

/**
 * 0.17.0 automatic updates (ADDENDUM G1-A), channel 'gymbuddy/autoupdate'.
 *
 * - Network kind (Wi-Fi / cable / mobile data, VPN such as Tailscale judged by
 *   the network under it), free space, installer of record.
 * - Installs a verified APK (the Dart updater checks the SHA-256 first)
 *   through a PackageInstaller session asking for USER_ACTION_NOT_REQUIRED
 *   (Android 12+; Android decides). When Android still wants a tap the
 *   result receiver opens its confirmation (app on screen) or posts the
 *   notification 'Update ready, tap to install'.
 * - A periodic WorkManager check (every few hours, unmetered network,
 *   battery and storage not low) that runs the Dart updater in the open app
 *   or in a short headless engine (entry autoUpdateTick).
 *
 * Polling only, no push service. Plain framework + androidx calls, no
 * reflection of our own; the worker/receiver classes are kept by name in
 * proguard-rules.pro anyway (WorkManager and the manifest create them by name).
 */
object UpdateChannel {
    private const val TAG = "GymBuddyUpdate"
    const val CHANNEL = "gymbuddy/autoupdate"
    private const val BG_CHANNEL = "gymbuddy/autoupdate_bg"
    private const val PREFS = "gymbuddy_update"
    private const val KEY_STATUS = "status"
    private const val WORK = "gymbuddy-update-check"
    const val CH_UPDATES = "updates"
    const val NOTIF_ID = 7400
    const val ACTION_RESULT = "com.gymbuddy.gymbuddy.UPDATE_RESULT"
    const val EXTRA_BUILD = "build"
    private const val ENTRY_LIBRARY = "package:gymbuddy/auto_update/update_entry.dart"
    private const val ENTRY_FUNCTION = "autoUpdateTick"
    private const val TICK_TIMEOUT_MIN = 9L // WorkManager stops a worker after 10 min

    private val main = Handler(Looper.getMainLooper())

    fun updatesDir(ctx: Context) = File(ctx.cacheDir, "updates").apply { mkdirs() }

    fun install(ctx: Context, messenger: BinaryMessenger) {
        val app = ctx.applicationContext
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "cacheDir" -> result.success(updatesDir(app).absolutePath)
                    "network" -> result.success(network(app))
                    "freeBytes" -> result.success(updatesDir(app).usableSpace)
                    "installer" -> result.success(installerInfo(app))
                    "lastStatus" -> result.success(readStatus(app))
                    "clearStatus" -> {
                        prefs(app).edit().remove(KEY_STATUS).apply()
                        NotificationManagerCompat.from(app).cancel(NOTIF_ID)
                        result.success(null)
                    }
                    "schedule" -> {
                        schedule(app, call.argument<Boolean>("enabled") == true, call.argument<Int>("hours") ?: 6)
                        result.success(null)
                    }
                    "commit" -> {
                        val path = call.argument<String>("path") ?: throw IllegalArgumentException("no path")
                        val build = call.argument<Int>("build") ?: 0
                        val silent = call.argument<Boolean>("silent") != false
                        // Copying the APK into the session takes a moment: off the main thread.
                        Thread {
                            try {
                                commit(app, File(path), build, silent)
                                main.post { result.success(null) }
                            } catch (e: Exception) {
                                Log.w(TAG, "commit failed: ${e.javaClass.simpleName}")
                                main.post { result.error("autoupdate", e.message ?: "install could not start", null) }
                            }
                        }.start()
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("autoupdate", e.message, null)
            }
        }
    }

    // ---------------------------------------------------------------- facts

    private fun kindOf(c: NetworkCapabilities): String = when {
        c.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
        c.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "ethernet"
        c.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
        else -> "other"
    }

    /**
     * {kind, vpn, metered}. Behind a VPN (Tailscale) the kind and the metered
     * flag come from the real network under it: Tailscale over mobile data
     * is mobile data.
     */
    @Suppress("DEPRECATION")
    fun network(ctx: Context): Map<String, Any> {
        val cm = ctx.getSystemService(ConnectivityManager::class.java) ?: return mapOf("kind" to "none")
        val net = cm.activeNetwork ?: return mapOf("kind" to "none")
        val caps = cm.getNetworkCapabilities(net) ?: return mapOf("kind" to "none")
        val vpn = caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)
        if (!vpn) {
            return mapOf(
                "kind" to kindOf(caps), "vpn" to false,
                "metered" to !caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)
            )
        }
        var under: NetworkCapabilities? = null
        for (n in cm.allNetworks) {
            val c = cm.getNetworkCapabilities(n) ?: continue
            if (c.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) continue
            if (!c.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)) continue
            val k = kindOf(c)
            // Android routes over Wi-Fi / cable when one is up; mobile data otherwise.
            if (k == "wifi" || k == "ethernet") { under = c; break }
            if (under == null) under = c
        }
        val u = under ?: return mapOf("kind" to "other", "vpn" to true, "metered" to true)
        return mapOf(
            "kind" to kindOf(u), "vpn" to true,
            "metered" to !u.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)
        )
    }

    @Suppress("DEPRECATION")
    fun installerInfo(ctx: Context): Map<String, Any?> {
        val pm = ctx.packageManager
        val installer = try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                pm.getInstallSourceInfo(ctx.packageName).installingPackageName
            } else {
                pm.getInstallerPackageName(ctx.packageName)
            }
        } catch (_: Exception) {
            null
        }
        val canInstall = Build.VERSION.SDK_INT < Build.VERSION_CODES.O || pm.canRequestPackageInstalls()
        return mapOf(
            "sdk" to Build.VERSION.SDK_INT,
            "installer" to installer,
            "self" to (installer == ctx.packageName),
            "can_install" to canInstall,
        )
    }

    // ---------------------------------------------------------------- install

    private fun prefs(ctx: Context) = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    fun writeStatus(ctx: Context, status: String, build: Int, reason: String = "", message: String = "") {
        val j = JSONObject().put("status", status).put("build", build).put("reason", reason)
            .put("message", message.take(200)).put("at", System.currentTimeMillis())
        prefs(ctx).edit().putString(KEY_STATUS, j.toString()).apply()
    }

    private fun readStatus(ctx: Context): Map<String, Any?>? {
        val raw = prefs(ctx).getString(KEY_STATUS, null) ?: return null
        return try {
            val j = JSONObject(raw)
            mapOf(
                "status" to j.optString("status"), "build" to j.optInt("build"),
                "reason" to j.optString("reason"), "message" to j.optString("message"),
                "at" to j.optLong("at"),
            )
        } catch (_: Exception) {
            null
        }
    }

    /** Streams [file] into a session and commits it; the result goes to [UpdateResultReceiver]. */
    fun commit(ctx: Context, file: File, build: Int, silent: Boolean) {
        val dir = updatesDir(ctx)
        // Only files inside our own updates folder are installable.
        require(file.canonicalPath.startsWith(dir.canonicalPath + File.separator)) { "not an update file" }
        require(file.isFile && file.length() > 0) { "the download is missing" }
        val pi = ctx.packageManager.packageInstaller
        // Never a pile of sessions: drop older ones of ours.
        for (s in pi.mySessions) {
            try { pi.abandonSession(s.sessionId) } catch (_: Exception) {}
        }
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL).apply {
            setAppPackageName(ctx.packageName)
            setSize(file.length())
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) setInstallReason(PackageManager.INSTALL_REASON_USER)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                setRequireUserAction(
                    if (silent) PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED
                    else PackageInstaller.SessionParams.USER_ACTION_REQUIRED
                )
            }
        }
        val id = pi.createSession(params)
        val session = pi.openSession(id)
        try {
            session.openWrite("gymbuddy.apk", 0, file.length()).use { out ->
                file.inputStream().use { it.copyTo(out, 1 shl 16) }
                session.fsync(out)
            }
            val intent = Intent(ctx, UpdateResultReceiver::class.java)
                .setAction(ACTION_RESULT)
                .setPackage(ctx.packageName)
                .putExtra(EXTRA_BUILD, build)
            var flags = PendingIntent.FLAG_UPDATE_CURRENT
            // The installer adds the status extras: the intent must be mutable (explicit, so allowed).
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) flags = flags or PendingIntent.FLAG_MUTABLE
            val pending = PendingIntent.getBroadcast(ctx, 7401, intent, flags)
            writeStatus(ctx, "committed", build)
            session.commit(pending.intentSender)
        } catch (e: Exception) {
            try { session.abandon() } catch (_: Exception) {}
            throw e
        } finally {
            session.close()
        }
    }

    fun isForeground(ctx: Context): Boolean = try {
        val am = ctx.getSystemService(ActivityManager::class.java)
        am?.runningAppProcesses?.any {
            it.pid == Process.myPid() &&
                it.importance == ActivityManager.RunningAppProcessInfo.IMPORTANCE_FOREGROUND
        } == true
    } catch (_: Exception) {
        false
    }

    /** 'Update ready, tap to install': the tap opens Android's own confirmation. */
    fun notifyReady(ctx: Context, confirm: Intent) {
        if (!NotificationManagerCompat.from(ctx).areNotificationsEnabled()) return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            ctx.getSystemService(NotificationManager::class.java)?.createNotificationChannel(
                NotificationChannel(CH_UPDATES, "App updates", NotificationManager.IMPORTANCE_DEFAULT)
                    .apply { description = "A new Gym Buddy version is ready to install" }
            )
        }
        val tap = PendingIntent.getActivity(
            ctx, 7402, confirm.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val n = NotificationCompat.Builder(ctx, CH_UPDATES)
            .setSmallIcon(R.drawable.ic_stat_gymbuddy)
            .setContentTitle("Update ready, tap to install")
            .setContentText("A new Gym Buddy version is downloaded and checked.")
            .setContentIntent(tap)
            .setAutoCancel(true)
            .setOnlyAlertOnce(true)
            .build()
        try {
            NotificationManagerCompat.from(ctx).notify(NOTIF_ID, n)
        } catch (_: SecurityException) {
            // Notifications not allowed: the app shows 'Update ready' in Settings at the next open.
        }
    }

    // ---------------------------------------------------------------- background check

    fun schedule(ctx: Context, enabled: Boolean, hours: Int) {
        val wm = WorkManager.getInstance(ctx)
        if (!enabled) {
            wm.cancelUniqueWork(WORK)
            return
        }
        val constraints = Constraints.Builder()
            .setRequiredNetworkType(NetworkType.UNMETERED)
            .setRequiresBatteryNotLow(true)
            .setRequiresStorageNotLow(true)
            .build()
        val req = PeriodicWorkRequestBuilder<UpdateWorker>(hours.coerceIn(1, 24).toLong(), TimeUnit.HOURS)
            .setConstraints(constraints)
            .addTag(WORK)
            .build()
        wm.enqueueUniquePeriodicWork(WORK, ExistingPeriodicWorkPolicy.UPDATE, req)
    }

    /** One background look (worker thread): in the open app, else in a headless engine. */
    fun runTick(ctx: Context): String? =
        if (UiEngine.messenger() != null) runInLiveEngine() else runHeadless(ctx)

    private fun runInLiveEngine(): String? {
        val latch = CountDownLatch(1)
        val out = AtomicReference<String?>(null)
        main.post {
            val m = UiEngine.messenger()
            if (m == null) {
                latch.countDown()
                return@post
            }
            MethodChannel(m, CHANNEL).invokeMethod("tick", null, object : MethodChannel.Result {
                override fun success(r: Any?) { out.set(r as? String); latch.countDown() }
                override fun error(c: String, msg: String?, d: Any?) { latch.countDown() }
                override fun notImplemented() { latch.countDown() }
            })
        }
        latch.await(TICK_TIMEOUT_MIN, TimeUnit.MINUTES)
        return out.get()
    }

    private fun runHeadless(ctx: Context): String? {
        val app = ctx.applicationContext
        val latch = CountDownLatch(1)
        val out = AtomicReference<String?>(null)
        val engineRef = AtomicReference<FlutterEngine?>(null)
        val abandoned = AtomicBoolean(false)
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
                        install(app, messenger)
                        MethodChannel(messenger, BG_CHANNEL).setMethodCallHandler { call, result ->
                            if (call.method == "done") {
                                out.set(call.arguments as? String)
                                result.success(null)
                                latch.countDown()
                            } else {
                                result.notImplemented()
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
        latch.await(TICK_TIMEOUT_MIN, TimeUnit.MINUTES)
        val done = CountDownLatch(1)
        main.post {
            abandoned.set(true) // same thread as the loader callback: no race
            try { engineRef.getAndSet(null)?.destroy() } catch (_: Exception) {}
            done.countDown()
        }
        done.await(5, TimeUnit.SECONDS)
        return out.get()
    }
}

/** WorkManager entry for the periodic check (created by class name: kept in proguard-rules.pro). */
class UpdateWorker(ctx: Context, params: WorkerParameters) : Worker(ctx, params) {
    override fun doWork(): Result {
        // Google Play build: never scheduled; if an old schedule exists, drop it.
        if (!BuildConfig.SELF_UPDATE) {
            try { UpdateChannel.schedule(applicationContext, false, 6) } catch (_: Exception) {}
            return Result.success()
        }
        try {
            UpdateChannel.runTick(applicationContext)
        } catch (e: Exception) {
            Log.w("GymBuddyUpdate", "tick failed: ${e.javaClass.simpleName}")
        }
        return Result.success()
    }
}

/**
 * Result of an install session (not exported: only reached through our own
 * PendingIntent). Stores the outcome for Dart; on 'needs a tap' opens
 * Android's confirmation when the app is on screen, otherwise posts the
 * 'Update ready, tap to install' notification.
 */
class UpdateResultReceiver : BroadcastReceiver() {
    override fun onReceive(ctx: Context, intent: Intent) {
        if (intent.action != UpdateChannel.ACTION_RESULT) return
        val build = intent.getIntExtra(UpdateChannel.EXTRA_BUILD, 0)
        val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
        val msg = intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE) ?: ""
        when (status) {
            PackageInstaller.STATUS_PENDING_USER_ACTION -> {
                UpdateChannel.writeStatus(ctx, "needs_tap", build)
                val confirm: Intent? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableExtra(Intent.EXTRA_INTENT)
                }
                if (confirm != null) {
                    var shown = false
                    if (UpdateChannel.isForeground(ctx)) {
                        try {
                            ctx.startActivity(Intent(confirm).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                            shown = true
                        } catch (_: Exception) {
                        }
                    }
                    if (!shown) UpdateChannel.notifyReady(ctx, confirm)
                }
            }
            PackageInstaller.STATUS_SUCCESS -> {
                UpdateChannel.writeStatus(ctx, "success", build)
                NotificationManagerCompat.from(ctx).cancel(UpdateChannel.NOTIF_ID)
            }
            else -> {
                val reason = when (status) {
                    PackageInstaller.STATUS_FAILURE_CONFLICT -> "signature"
                    PackageInstaller.STATUS_FAILURE_INCOMPATIBLE -> "incompatible"
                    PackageInstaller.STATUS_FAILURE_STORAGE -> "storage"
                    PackageInstaller.STATUS_FAILURE_BLOCKED -> "blocked"
                    PackageInstaller.STATUS_FAILURE_ABORTED -> "aborted"
                    PackageInstaller.STATUS_FAILURE_INVALID -> "invalid"
                    else -> "other"
                }
                UpdateChannel.writeStatus(ctx, "failed", build, reason, msg)
            }
        }
        UiEngine.notify(UpdateChannel.CHANNEL, "status")
    }
}
