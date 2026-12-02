package com.gymbuddy.gymbuddy

import android.app.Activity
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.BatteryManager
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.view.WindowManager
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Encrypted backup (0.13.0, ADDENDUM Z), the native half. Kept small on
 * purpose so it can be reviewed in one sitting:
 *
 *  - [VaultKeys]: the master key (32 bytes made in Dart) is stored ONLY wrapped
 *    by a non-exportable AES-256-GCM key inside AndroidKeyStore (StrongBox when
 *    the phone has it). The wrapped blob lives in noBackupFilesDir, so Android
 *    cloud backup never copies it. The raw bytes are never logged or written.
 *  - FLAG_SECURE on/off for the recovery-phrase screen.
 *  - Wi-Fi / charging state for the media rules.
 *  - The low-priority ongoing "backing up (encrypted)" notification.
 *  - The phone's model name for the Devices list.
 *
 * Nothing here is loaded by reflection (plain JCA calls, no annotations, no
 * Class.forName), so it needs no R8 keep rule.
 */
object VaultKeys {
    private const val ANDROID_KEYSTORE = "AndroidKeyStore"
    private const val WRAP_ALIAS = "gymbuddy_vault_wrap_v1"
    private const val FORMAT_V1: Byte = 1
    private const val IV_LEN = 12
    private const val TAG_BITS = 128

    private fun dir(ctx: Context): File = File(ctx.noBackupFilesDir, "vault").apply { mkdirs() }

    /** Slot names come from Dart ("vault_master_<userId>"); hex-encoded for the file name (no traversal). */
    private fun file(ctx: Context, slot: String): File {
        require(slot.isNotEmpty() && slot.length <= 200) { "bad slot" }
        val name = slot.toByteArray(Charsets.UTF_8).joinToString("") { "%02x".format(it) }
        return File(dir(ctx), "$name.bin")
    }

    fun supported(): Boolean = Build.VERSION.SDK_INT >= Build.VERSION_CODES.M

    private fun wrapKey(create: Boolean): SecretKey? {
        val ks = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        (ks.getKey(WRAP_ALIAS, null) as? SecretKey)?.let { return it }
        if (!create) return null
        fun gen(strongBox: Boolean): SecretKey {
            val spec = KeyGenParameterSpec.Builder(
                WRAP_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
            )
                .setKeySize(256)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setRandomizedEncryptionRequired(true)
                .apply { if (strongBox && Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) setIsStrongBoxBacked(true) }
                .build()
            return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, ANDROID_KEYSTORE)
                .apply { init(spec) }
                .generateKey()
        }
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            try { gen(true) } catch (_: Exception) { gen(false) } // no StrongBox: TEE / software keystore
        } else gen(false)
    }

    fun write(ctx: Context, slot: String, plain: ByteArray) {
        check(supported()) { "Android 6 or newer is needed for the encrypted backup" }
        val key = wrapKey(create = true)!!
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.ENCRYPT_MODE, key) // the keystore picks a fresh random IV
        c.updateAAD(slot.toByteArray(Charsets.UTF_8)) // a blob only opens under its own slot
        val ct = c.doFinal(plain)
        val iv = c.iv
        check(iv.size == IV_LEN)
        val out = ByteArray(1 + IV_LEN + ct.size)
        out[0] = FORMAT_V1
        System.arraycopy(iv, 0, out, 1, IV_LEN)
        System.arraycopy(ct, 0, out, 1 + IV_LEN, ct.size)
        val f = file(ctx, slot)
        val tmp = File(f.parentFile, f.name + ".tmp")
        tmp.writeBytes(out)
        if (!tmp.renameTo(f)) {
            f.delete()
            check(tmp.renameTo(f)) { "could not store the key" }
        }
    }

    /** Null when nothing is stored, or when the wrapping key is gone (the blob is then useless). */
    fun read(ctx: Context, slot: String): ByteArray? {
        if (!supported()) return null
        val f = file(ctx, slot)
        if (!f.exists()) return null
        val b = f.readBytes()
        if (b.size < 1 + IV_LEN + TAG_BITS / 8 || b[0] != FORMAT_V1) throw IllegalStateException("stored key is damaged")
        val key = wrapKey(create = false) ?: return null
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(TAG_BITS, b, 1, IV_LEN))
        c.updateAAD(slot.toByteArray(Charsets.UTF_8))
        return c.doFinal(b, 1 + IV_LEN, b.size - 1 - IV_LEN)
    }

    fun delete(ctx: Context, slot: String) {
        file(ctx, slot).delete()
    }
}

/** 'gymbuddy/vault' channel; installed on the UI engine only. */
object VaultChannel {
    private const val CH_BACKUP = "backup"
    private const val NOTIFICATION_ID = 7301

    fun install(activity: Activity, messenger: BinaryMessenger) {
        val app = activity.applicationContext
        MethodChannel(messenger, "gymbuddy/vault").setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "keyRead" -> result.success(VaultKeys.read(app, call.argument<String>("slot")!!))
                    "keyWrite" -> {
                        VaultKeys.write(app, call.argument<String>("slot")!!, call.argument<ByteArray>("bytes")!!)
                        result.success(null)
                    }
                    "keyDelete" -> { VaultKeys.delete(app, call.argument<String>("slot")!!); result.success(null) }
                    "keySupported" -> result.success(VaultKeys.supported())
                    "secureScreen" -> {
                        val on = call.arguments as? Boolean ?: false
                        activity.runOnUiThread {
                            if (on) activity.window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                            else activity.window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                        }
                        result.success(null)
                    }
                    "onWifi" -> result.success(onWifi(app))
                    "charging" -> result.success(charging(app))
                    "backupNotification" -> {
                        if (call.arguments as? Boolean == true) showBackup(app) else hideBackup(app)
                        result.success(null)
                    }
                    "deviceName" -> result.success(deviceName())
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                // Never put key material in the message: only the exception type.
                result.error("vault", e.javaClass.simpleName, null)
            }
        }
    }

    private fun onWifi(ctx: Context): Boolean {
        val cm = ctx.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager ?: return false
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            val caps = cm.getNetworkCapabilities(cm.activeNetwork ?: return false) ?: return false
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) || caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
        } else {
            @Suppress("DEPRECATION")
            cm.activeNetworkInfo?.let { it.isConnected && it.type == ConnectivityManager.TYPE_WIFI } ?: false
        }
    }

    private fun charging(ctx: Context): Boolean {
        val i = ctx.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED)) ?: return false
        return i.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) != 0
    }

    private fun deviceName(): String {
        val maker = Build.MANUFACTURER?.trim().orEmpty()
        val model = Build.MODEL?.trim().orEmpty()
        val name = if (model.startsWith(maker, ignoreCase = true)) model else "$maker $model".trim()
        return name.ifEmpty { "Android phone" }.replaceFirstChar { it.uppercase() }.take(60)
    }

    private fun showBackup(ctx: Context) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val nm = ctx.getSystemService(NotificationManager::class.java) ?: return
            nm.createNotificationChannel(
                NotificationChannel(CH_BACKUP, "Backup", NotificationManager.IMPORTANCE_LOW)
                    .apply {
                        description = "Shown while an encrypted backup is being sent"
                        setShowBadge(false)
                    }
            )
        }
        val open = ctx.packageManager.getLaunchIntentForPackage(ctx.packageName)
        val pi = open?.let {
            PendingIntent.getActivity(ctx, NOTIFICATION_ID, it, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        }
        val n = NotificationCompat.Builder(ctx, CH_BACKUP)
            .setSmallIcon(R.drawable.ic_stat_gymbuddy)
            .setContentTitle("GymBuddy is backing up (encrypted)")
            .setContentText("Only scrambled data is sent to your server")
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setSilent(true)
            .setProgress(0, 0, true)
            .setCategory(NotificationCompat.CATEGORY_PROGRESS)
            .apply { pi?.let { setContentIntent(it) } }
            .build()
        try {
            NotificationManagerCompat.from(ctx).notify(NOTIFICATION_ID, n)
        } catch (_: SecurityException) {
            // Notifications not allowed: the in-app indicator still shows the send.
        }
    }

    private fun hideBackup(ctx: Context) {
        NotificationManagerCompat.from(ctx).cancel(NOTIFICATION_ID)
    }
}
