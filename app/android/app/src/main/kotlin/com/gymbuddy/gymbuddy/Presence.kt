package com.gymbuddy.gymbuddy

import android.Manifest
import android.annotation.SuppressLint
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.util.Log
import androidx.core.content.ContextCompat
import com.google.android.gms.location.Geofence
import com.google.android.gms.location.GeofenceStatusCodes
import com.google.android.gms.location.GeofencingEvent
import com.google.android.gms.location.GeofencingRequest
import com.google.android.gms.location.LocationServices
import org.json.JSONArray
import org.json.JSONObject

/**
 * Gym presence through Play services geofencing (no GPS polling). The gym
 * list ({id, name, lat, lon, radius}) is persisted so the fences can be
 * re-registered after a reboot / app update (the system drops them then).
 * Enter/exit events land in a queue that Dart drains.
 */
object Presence {
    private const val TAG = "GymBuddyPresence"
    private const val MAX_FENCES = 90 // Play services limit is 100 per app.
    private const val MIN_RADIUS_M = 100f // smaller fences are unreliable

    fun hasFine(ctx: Context) =
        ContextCompat.checkSelfPermission(ctx, Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED

    fun hasCoarse(ctx: Context) =
        ContextCompat.checkSelfPermission(ctx, Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED

    fun hasBackground(ctx: Context) = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
        ContextCompat.checkSelfPermission(ctx, Manifest.permission.ACCESS_BACKGROUND_LOCATION) == PackageManager.PERMISSION_GRANTED
    } else hasFine(ctx) || hasCoarse(ctx) // implied before Android 10

    private fun pendingIntent(ctx: Context): PendingIntent {
        val i = Intent(ctx, GeofenceReceiver::class.java).setAction(GeofenceReceiver.ACTION)
        // Play services adds the event extras to this intent, so it MUST be
        // mutable on Android 12+ (documented exception to FLAG_IMMUTABLE). The
        // intent is explicit (our own non-exported receiver), so it cannot be
        // redirected.
        val flags = PendingIntent.FLAG_UPDATE_CURRENT or
            (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0)
        return PendingIntent.getBroadcast(ctx, 4711, i, flags)
    }

    fun storedGyms(ctx: Context): JSONArray = try {
        JSONArray(NativeStore.getString(ctx, NativeStore.KEY_GYMS) ?: "[]")
    } catch (_: Exception) {
        JSONArray()
    }

    fun gymName(ctx: Context, id: String): String? {
        val arr = storedGyms(ctx)
        for (i in 0 until arr.length()) {
            val g = arr.optJSONObject(i) ?: continue
            if (g.optString("id") == id) return g.optString("name").ifEmpty { null }
        }
        return null
    }

    /** Persists and (re)registers; result callback gets null or an error code. */
    fun register(ctx: Context, gyms: JSONArray, done: (String?) -> Unit) {
        NativeStore.putString(ctx, NativeStore.KEY_GYMS, gyms.toString())
        apply(ctx, force = true, done = done)
    }

    private const val KEY_FINGERPRINT = "presence_registered"

    /**
     * Gym list + boot count of the last successful registration. Fences
     * survive until reboot (or location being switched off, see the
     * receiver), so an app open with the same fingerprint skips the
     * re-registration (which would replay INITIAL_TRIGGER_ENTER).
     */
    private fun fingerprint(ctx: Context): String {
        val boot = try {
            android.provider.Settings.Global.getInt(ctx.contentResolver, android.provider.Settings.Global.BOOT_COUNT)
        } catch (_: Exception) {
            -1
        }
        return "$boot:${storedGyms(ctx).toString().hashCode()}"
    }

    fun forgetRegistration(ctx: Context) = NativeStore.putString(ctx, KEY_FINGERPRINT, null)

    fun clear(ctx: Context, done: (String?) -> Unit) {
        NativeStore.putString(ctx, NativeStore.KEY_GYMS, null)
        forgetRegistration(ctx)
        try {
            LocationServices.getGeofencingClient(ctx).removeGeofences(pendingIntent(ctx))
                .addOnCompleteListener { done(null) }
        } catch (e: Exception) {
            done("unavailable")
        }
    }

    /**
     * Re-registers the stored gyms. [force]: boot / app update / new list;
     * otherwise (app open) only when not registered since this boot.
     */
    @SuppressLint("MissingPermission")
    fun apply(ctx: Context, force: Boolean = false, done: (String?) -> Unit = {}) {
        val app = ctx.applicationContext
        val fp = fingerprint(app)
        if (!force && NativeStore.getString(app, KEY_FINGERPRINT) == fp) { done(null); return }
        forgetRegistration(app)
        val gyms = storedGyms(app)
        val fences = ArrayList<Geofence>()
        for (i in 0 until minOf(gyms.length(), MAX_FENCES)) {
            val g = gyms.optJSONObject(i) ?: continue
            val id = g.optString("id")
            if (id.isEmpty() || !g.has("lat") || !g.has("lon")) continue
            val radius = g.optDouble("radius", 150.0).toFloat().coerceIn(MIN_RADIUS_M, 2000f)
            fences += Geofence.Builder()
                .setRequestId(id)
                .setCircularRegion(g.optDouble("lat"), g.optDouble("lon"), radius)
                .setExpirationDuration(Geofence.NEVER_EXPIRE)
                .setTransitionTypes(Geofence.GEOFENCE_TRANSITION_ENTER or Geofence.GEOFENCE_TRANSITION_EXIT)
                // Batching up to 5 min lets the system save battery.
                .setNotificationResponsiveness(5 * 60 * 1000)
                .build()
        }
        val client = try {
            LocationServices.getGeofencingClient(app)
        } catch (e: Exception) {
            done("unavailable"); return
        }
        val pi = pendingIntent(app)
        client.removeGeofences(pi).addOnCompleteListener {
            if (fences.isEmpty()) { done(null); return@addOnCompleteListener }
            // Geofences need FINE location; they only fire in the background
            // with ACCESS_BACKGROUND_LOCATION (Android 10+).
            if (!hasFine(app)) { done("permission"); return@addOnCompleteListener }
            if (!hasBackground(app)) { done("background_permission"); return@addOnCompleteListener }
            try {
                val req = GeofencingRequest.Builder()
                    .setInitialTrigger(GeofencingRequest.INITIAL_TRIGGER_ENTER)
                    .addGeofences(fences)
                    .build()
                client.addGeofences(req, pi)
                    .addOnSuccessListener {
                        NativeStore.putString(app, KEY_FINGERPRINT, fp)
                        done(null)
                    }
                    .addOnFailureListener { e ->
                        Log.w(TAG, "addGeofences failed", e)
                        val code = (e as? com.google.android.gms.common.api.ApiException)?.statusCode
                        done(
                            when (code) {
                                GeofenceStatusCodes.GEOFENCE_NOT_AVAILABLE -> "location_off"
                                GeofenceStatusCodes.GEOFENCE_TOO_MANY_GEOFENCES -> "too_many"
                                else -> "failed"
                            }
                        )
                    }
            } catch (e: SecurityException) {
                done("permission")
            }
        }
    }
}

/** Appends geofence transitions to the presence queue (not exported). */
class GeofenceReceiver : BroadcastReceiver() {
    companion object {
        const val ACTION = "com.gymbuddy.gymbuddy.GEOFENCE"
    }

    override fun onReceive(context: Context, intent: Intent) {
        val ev = GeofencingEvent.fromIntent(intent) ?: return
        if (ev.hasError()) {
            // GEOFENCE_NOT_AVAILABLE: location turned off; the system dropped
            // the fences, so the next app open / boot re-registers them.
            Presence.forgetRegistration(context)
            return
        }
        val type = when (ev.geofenceTransition) {
            Geofence.GEOFENCE_TRANSITION_ENTER -> "enter"
            Geofence.GEOFENCE_TRANSITION_EXIT -> "exit"
            else -> return
        }
        val at = ev.triggeringLocation?.time?.takeIf { it > 0 } ?: System.currentTimeMillis()
        for (f in ev.triggeringGeofences ?: emptyList()) {
            NativeStore.append(context, NativeStore.KEY_EVENTS, JSONObject().apply {
                put("gymId", f.requestId)
                put("type", type)
                put("atMs", at)
            })
        }
        UiEngine.notify("gymbuddy/presence", "eventsAvailable")
        // Let the rules react to an arrival ('You are at the gym: start?').
        if (type == "enter") {
            val gym = ev.triggeringGeofences?.firstOrNull()?.requestId
            ReminderScheduler.tickSoon(context, if (gym != null) "arrival:$gym" else "arrival")
        }
    }
}
