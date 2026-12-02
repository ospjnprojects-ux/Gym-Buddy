package com.gymbuddy.gymbuddy

import android.app.Activity
import android.app.ActivityManager
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.nfc.NfcAdapter
import android.nfc.Tag
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.provider.Settings
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File

/**
 * Tiny channels without plugins: the in-app updater (installer) and the
 * explicit, per-photo "Save to gallery" (MediaStore insert on Android 10+,
 * no storage permission). The app never writes to the gallery by itself.
 */
class MainActivity : FlutterActivity(), PermissionHost {
    private val updatesDir get() = File(cacheDir, "updates").apply { mkdirs() }

    // 0.11.0: runtime permission requests for the reminder / presence channels.
    private val permissionCallbacks = HashMap<Int, (Boolean) -> Unit>()
    private var nextPermissionCode = 7100
    override val hostActivity: Activity get() = this

    override fun requestPermissions(perms: Array<String>, done: (granted: Boolean) -> Unit) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) { done(true); return }
        val code = nextPermissionCode++
        permissionCallbacks[code] = done
        requestPermissions(perms, code)
    }

    @Deprecated("Activity API")
    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        permissionCallbacks.remove(requestCode)?.invoke(
            grantResults.isNotEmpty() && grantResults.any { it == PackageManager.PERMISSION_GRANTED }
        )
    }

    /**
     * Notification taps / buttons and widget buttons arrive as launch intents
     * (Notifier.launchIntent). They are queued for Dart (cold start safe) and
     * the extras removed so a recreated activity does not replay them.
     */
    private fun captureLaunchAction(intent: Intent?) {
        if (intent == null) return
        if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return
        val origin = intent.getStringExtra(Notifier.EXTRA_ORIGIN) ?: return
        val action = intent.getStringExtra(Notifier.EXTRA_ACTION) ?: "tap"
        val route = intent.getStringExtra(Notifier.EXTRA_ROUTE)
        val id = if (intent.hasExtra(Notifier.EXTRA_ID)) intent.getIntExtra(Notifier.EXTRA_ID, 0) else null
        intent.removeExtra(Notifier.EXTRA_ORIGIN)
        if (action == "open" && route == null) return // plain widget tap: just open the app
        // Action buttons do not auto-cancel their notification.
        if (origin == "notification" && id != null) {
            NotificationManagerCompat.from(this).cancel(id)
        }
        Notifier.recordAction(this, JSONObject().apply {
            put("origin", origin)
            put("action", action)
            route?.let { put("route", it) }
            id?.let { put("id", it) }
            intent.getStringExtra(Notifier.EXTRA_KEY)?.let { put("key", it) }
            intent.getStringExtra(Notifier.EXTRA_PAYLOAD)?.let { put("payload", it) }
        })
    }

    // NFC (0.10.0): read-only, the tag UID as lowercase hex. A tag that launched
    // the app (cold start) or arrived before Dart listened waits in pendingTag.
    private var nfcChannel: MethodChannel? = null
    private var pendingTag: String? = null
    private val mainHandler = Handler(Looper.getMainLooper())

    private fun uidOf(intent: Intent?): String? {
        if (intent == null) return null
        val a = intent.action
        if (a != NfcAdapter.ACTION_TECH_DISCOVERED && a != NfcAdapter.ACTION_TAG_DISCOVERED &&
            a != NfcAdapter.ACTION_NDEF_DISCOVERED) return null
        val id = intent.getByteArrayExtra(NfcAdapter.EXTRA_ID) ?: return null
        return hex(id)
    }

    private fun hex(b: ByteArray): String = b.joinToString("") { "%02x".format(it) }

    private fun deliverLaunchTag(uid: String) {
        pendingTag = uid
        nfcChannel?.invokeMethod("launchTag", uid, object : MethodChannel.Result {
            override fun success(r: Any?) { if (r == true) pendingTag = null }
            override fun error(c: String, m: String?, d: Any?) {}
            override fun notImplemented() {}
        })
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        DiagChannel.installHandler(this) // 0.16.0: before the engine starts
        super.onCreate(savedInstanceState)
        // Only the launching intent counts (not one replayed after a restore).
        if (savedInstanceState == null) {
            pendingTag = uidOf(intent)
            captureLaunchAction(intent)
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        val uid = uidOf(intent)
        if (uid != null) deliverLaunchTag(uid)
        captureLaunchAction(intent)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        UiEngine.detach(flutterEngine.dartExecutor.binaryMessenger)
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onStop() {
        super.onStop()
        try { NfcAdapter.getDefaultAdapter(this)?.disableReaderMode(this) } catch (_: Exception) {}
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // 0.11.0 reminders / widgets / presence (see android/NATIVE_NOTES.md).
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        NativeChannels.install(this, messenger, this)
        UiEngine.attach(messenger)
        // 0.15.0 label camera flow: on-device text recognition + product cut-out.
        LabelChannel.install(this, messenger)
        // 0.16.0 problem reports: crash file handler + device facts + memory.
        DiagChannel.install(this, messenger)
        // 0.13.0 encrypted backup: key wrapping, FLAG_SECURE, Wi-Fi / charging, notification.
        VaultChannel.install(this, messenger)
        // 0.17.0 automatic updates: network kind, PackageInstaller session, background check.
        // Sideload build only: the Google Play build ('play' flavor) never updates itself.
        if (BuildConfig.SELF_UPDATE) UpdateChannel.install(this, messenger)
        try {
            Notifier.ensureChannels(this)
            // App open: keep the ticks planned and the fences registered.
            if (NativeStore.getBool(this, NativeStore.KEY_HEADLESS) ||
                NativeStore.getString(this, NativeStore.KEY_SCHEDULE) != null
            ) ReminderScheduler.ensure(this)
            if (Presence.storedGyms(this).length() > 0) Presence.apply(this)
        } catch (_: Exception) {
        }
        nfcChannel =MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "gymbuddy/nfc").also { ch ->
            ch.setMethodCallHandler { call, result ->
                try {
                    val adapter = NfcAdapter.getDefaultAdapter(this)
                    when (call.method) {
                        "availability" -> result.success(
                            if (adapter == null) "unavailable" else if (adapter.isEnabled) "enabled" else "supported"
                        )
                        "takeLaunchTag" -> {
                            val t = pendingTag
                            pendingTag = null
                            result.success(t)
                        }
                        "startReading" -> {
                            adapter?.enableReaderMode(
                                this,
                                { tag: Tag ->
                                    val uid = hex(tag.id)
                                    mainHandler.post { ch.invokeMethod("tag", uid) }
                                },
                                NfcAdapter.FLAG_READER_NFC_A or NfcAdapter.FLAG_READER_NFC_B or
                                    NfcAdapter.FLAG_READER_NFC_F or NfcAdapter.FLAG_READER_NFC_V or
                                    NfcAdapter.FLAG_READER_SKIP_NDEF_CHECK,
                                null
                            )
                            result.success(null)
                        }
                        "stopReading" -> {
                            adapter?.disableReaderMode(this)
                            result.success(null)
                        }
                        "openSettings" -> {
                            startActivity(Intent(Settings.ACTION_NFC_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                            result.success(null)
                        }
                        else -> result.notImplemented()
                    }
                } catch (e: Exception) {
                    result.error("nfc", e.message, null)
                }
            }
        }
        // 'Delete my account' / 'Delete all data on this phone': the system clears every file,
        // database, setting and key of this app (like Settings > Apps > Clear storage) and stops it.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "gymbuddy/account")
            .setMethodCallHandler { call, result ->
                if (call.method != "clearAppData") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                try {
                    val am = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
                    result.success(am.clearApplicationUserData())
                } catch (e: Exception) {
                    result.error("account", e.message ?: "Could not clear the app data", null)
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "gymbuddy/gallery")
            .setMethodCallHandler { call, result ->
                try {
                    if (call.method != "saveImage") {
                        result.notImplemented()
                    } else if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
                        result.error("unsupported", "Saving to the gallery needs Android 10 or newer", null)
                    } else {
                        val src = File(call.argument<String>("path")!!)
                        // Only our own private files can be exported.
                        require(src.canonicalPath.startsWith(File(applicationInfo.dataDir).canonicalPath + File.separator))
                        val name = call.argument<String>("name") ?: "gymbuddy.jpg"
                        val values = ContentValues().apply {
                            put(MediaStore.Images.Media.DISPLAY_NAME, name)
                            put(MediaStore.Images.Media.MIME_TYPE, "image/jpeg")
                            put(MediaStore.Images.Media.RELATIVE_PATH, "Pictures/GymBuddy")
                            put(MediaStore.Images.Media.IS_PENDING, 1)
                        }
                        val uri = contentResolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
                            ?: throw IllegalStateException("The gallery refused the file")
                        try {
                            contentResolver.openOutputStream(uri)!!.use { out ->
                                src.inputStream().use { it.copyTo(out) }
                            }
                            val done = ContentValues().apply { put(MediaStore.Images.Media.IS_PENDING, 0) }
                            contentResolver.update(uri, done, null, null)
                        } catch (e: Exception) {
                            contentResolver.delete(uri, null, null)
                            throw e
                        }
                        result.success("Pictures/GymBuddy/$name")
                    }
                } catch (e: Exception) {
                    result.error("gallery", e.message ?: "Could not save the photo", null)
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "gymbuddy/installer")
            .setMethodCallHandler { call, result ->
                try {
                    // Google Play build ('play' flavor): no self-update path at all (Play
                    // policy); only the app-settings shortcut used by QR connect stays.
                    if (!BuildConfig.SELF_UPDATE && call.method != "openAppSettings") {
                        result.error("installer", "Updates come from Google Play", null)
                        return@setMethodCallHandler
                    }
                    when (call.method) {
                        "cacheDir" -> result.success(updatesDir.absolutePath)
                        "canInstall" -> result.success(
                            Build.VERSION.SDK_INT < Build.VERSION_CODES.O ||
                                packageManager.canRequestPackageInstalls()
                        )
                        "openInstallSettings" -> {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                startActivity(
                                    Intent(
                                        Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                        Uri.parse("package:$packageName")
                                    )
                                )
                            }
                            result.success(null)
                        }
                        // QR connect: camera permission blocked -> app details page.
                        "openAppSettings" -> {
                            startActivity(
                                Intent(
                                    Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                    Uri.parse("package:$packageName")
                                ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            )
                            result.success(null)
                        }
                        "install" -> {
                            val file = File(call.argument<String>("path")!!)
                            // Only files inside our own updates dir are installable.
                            require(file.canonicalPath.startsWith(updatesDir.canonicalPath + File.separator))
                            val uri = FileProvider.getUriForFile(this, "$packageName.updates", file)
                            startActivity(
                                Intent(Intent.ACTION_VIEW)
                                    .setDataAndType(uri, "application/vnd.android.package-archive")
                                    .addFlags(
                                        Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                            Intent.FLAG_ACTIVITY_NEW_TASK
                                    )
                            )
                            result.success(null)
                        }
                        else -> result.notImplemented()
                    }
                } catch (e: Exception) {
                    result.error("installer", e.message, null)
                }
            }
    }
}
