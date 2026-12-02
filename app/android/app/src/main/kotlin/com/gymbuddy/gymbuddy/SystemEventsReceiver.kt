package com.gymbuddy.gymbuddy

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * Boot, app update and clock/timezone changes (all on the implicit-broadcast
 * exemption list, so a manifest receiver works on Android 8+). Not exported:
 * these broadcasts come from the system, which may deliver to non-exported
 * receivers. Re-plans the WorkManager ticks, re-registers the geofences
 * (dropped by the system on reboot) and redraws the widgets.
 */
class SystemEventsReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val app = context.applicationContext
        when (intent.action) {
            // (Not LOCKED_BOOT_COMPLETED: our prefs live in credential storage.)
            Intent.ACTION_BOOT_COMPLETED, Intent.ACTION_MY_PACKAGE_REPLACED -> {
                val pending = goAsync()
                try {
                    Notifier.ensureChannels(app)
                    WidgetUpdater.updateAll(app)
                    if (hasReminders(app)) ReminderScheduler.reschedule(app)
                } catch (_: Exception) {
                }
                try {
                    Presence.apply(app, force = true) { pending.finish() }
                } catch (_: Exception) {
                    pending.finish()
                }
            }
            Intent.ACTION_TIMEZONE_CHANGED, Intent.ACTION_TIME_CHANGED -> {
                try {
                    WidgetUpdater.updateAll(app)
                    if (hasReminders(app)) {
                        ReminderScheduler.reschedule(app)
                        // Local times moved: let the rules re-plan now.
                        ReminderScheduler.tickSoon(app, "clock")
                    }
                } catch (_: Exception) {
                }
            }
        }
    }

    /** Only wake WorkManager when Dart turned reminders on (schedule or headless). */
    private fun hasReminders(ctx: Context) =
        NativeStore.getBool(ctx, NativeStore.KEY_HEADLESS) || NativeStore.getString(ctx, NativeStore.KEY_SCHEDULE) != null
}
