// SPDX-License-Identifier: MPL-2.0
package com.local.wican.wican_auto_key.tiles

import android.app.ActivityManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import com.local.wican.wican_auto_key.MainActivity

/**
 * Quick Settings tiles for Lock / Unlock / Panic.
 *
 * A tile never talks to the car itself. It presses the walk-up guard's own
 * notification button: the same broadcast flutter_foreground_task's
 * notification actions send ([ACTION_BUTTON_PRESSED] + [EXTRA_BUTTON_ID]),
 * handled by ProximityBleTaskHandler.onNotificationButtonPressed in Dart. So
 * the car is picked by the same rules as the notification buttons
 * (MultiVehicleProximityRouter.resolveButtonTarget), scripts go through the
 * guard's one serial queue, and the BLE link is released ~250 ms after.
 * test/quick_tiles_test.dart checks these strings against the plugin source
 * and the Dart button ids.
 *
 * - The guard is not running: the tile opens the app instead.
 * - Unlock asks for the phone to be unlocked first ([unlockAndRun]); Lock and
 *   Panic work from the lock screen.
 * - Panic needs a second tap within [CONFIRM_WINDOW_MS] (a tile has no
 *   hold-to-confirm, and the shade is easy to brush).
 */
abstract class CarActionTileService : TileService() {
    companion object {
        /** flutter_foreground_task 11.x ForegroundService.ACTION_NOTIFICATION_BUTTON_PRESSED */
        const val ACTION_BUTTON_PRESSED = "onNotificationButtonPressed"

        /** flutter_foreground_task 11.x ForegroundService.INTENT_DATA_NAME */
        const val EXTRA_BUTTON_ID = "intentData"

        /** The walk-up guard's service (flutter_foreground_task). */
        const val GUARD_SERVICE_CLASS = "com.pravera.flutter_foreground_task.service.ForegroundService"

        const val CONFIRM_WINDOW_MS = 4000L
        const val FEEDBACK_MS = 5000L
    }

    /** Button id handled in Dart (kTileBtn* in proximity_foreground_service.dart). */
    protected abstract val buttonId: String
    protected abstract val idleSubtitle: String
    protected open val needsDeviceUnlock: Boolean = false
    protected open val confirmPrompt: String? = null

    private val handler = Handler(Looper.getMainLooper())
    private var armedUntil = 0L
    private var feedback: String? = null
    private val clearFeedback = Runnable {
        feedback = null
        armedUntil = 0L
        render()
    }

    /** getRunningServices still lists the caller's own services on Android 8+. */
    @Suppress("DEPRECATION")
    private fun guardRunning(): Boolean {
        val am = getSystemService(Context.ACTIVITY_SERVICE) as? ActivityManager ?: return false
        return am.getRunningServices(Int.MAX_VALUE).any {
            it.service.className == GUARD_SERVICE_CLASS && it.service.packageName == packageName && it.started
        }
    }

    override fun onStartListening() {
        super.onStartListening()
        render()
    }

    override fun onStopListening() {
        handler.removeCallbacks(clearFeedback)
        feedback = null
        armedUntil = 0L
        super.onStopListening()
    }

    override fun onClick() {
        super.onClick()
        if (!guardRunning()) {
            openApp()
            return
        }
        if (needsDeviceUnlock && isLocked) {
            unlockAndRun { press() }
        } else {
            press()
        }
    }

    private fun press() {
        val prompt = confirmPrompt
        val now = SystemClock.elapsedRealtime()
        if (prompt != null && now > armedUntil) {
            armedUntil = now + CONFIRM_WINDOW_MS
            show(prompt, CONFIRM_WINDOW_MS)
            return
        }
        armedUntil = 0L
        sendBroadcast(
            Intent(ACTION_BUTTON_PRESSED)
                .setPackage(packageName)
                .putExtra(EXTRA_BUTTON_ID, buttonId)
        )
        show("Sent. Result in the Auto-Key notification", FEEDBACK_MS)
    }

    private fun show(text: String, forMs: Long) {
        feedback = text
        render()
        handler.removeCallbacks(clearFeedback)
        handler.postDelayed(clearFeedback, forMs)
    }

    private fun render() {
        val tile = qsTile ?: return
        val running = guardRunning()
        tile.state = if (armedUntil > SystemClock.elapsedRealtime()) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            tile.subtitle = when {
                feedback != null -> feedback
                running -> idleSubtitle
                else -> "Walk-up guard off: opens the app"
            }
        }
        tile.updateTile()
    }

    private fun openApp() {
        val intent = Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startActivityAndCollapse(
                PendingIntent.getActivity(this, 0, intent, PendingIntent.FLAG_IMMUTABLE)
            )
        } else {
            @Suppress("DEPRECATION")
            startActivityAndCollapse(intent)
        }
    }
}

class LockTileService : CarActionTileService() {
    override val buttonId = "tile_lock"
    override val idleSubtitle = "Last unlocked car"
}

class UnlockTileService : CarActionTileService() {
    override val buttonId = "tile_unlock"
    override val idleSubtitle = "Car in range"
    override val needsDeviceUnlock = true
}

class PanicTileService : CarActionTileService() {
    override val buttonId = "tile_panic"
    override val idleSubtitle = "Tap twice"
    override val confirmPrompt = "Tap again to sound the panic alarm"
}
