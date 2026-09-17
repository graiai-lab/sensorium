package ai.graiai.sensorium

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.util.Log
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat

/**
 * Holds the process in the foreground while a note generates.
 *
 * Why: 2026-09-17, OnePlus CPH2749. The app was backgrounded mid-generation at
 * 09:35:45 and killed at 09:39:13 (`am_kill ... o-kill(79) ... with abnormal
 * memory java process`). The work itself runs in the Flutter engine and its
 * native threads; this service does none of it. It exists so the system counts
 * the process as doing user-visible work.
 *
 * Type `dataSync`: Android's foreground service types page lists "Local file
 * processing" under it (read 2026-09-17). Pattern follows the "Launch a
 * foreground service" page, read whole the same day: start with
 * `startForegroundService`, then `ServiceCompat.startForeground` from
 * `onStartCommand` with a notification of `PRIORITY_LOW` or higher.
 *
 * Whether this lifts the OxygenOS kill is the experiment (PLAN.md 16.1), not
 * a settled fact.
 */
class GenerationService : Service() {

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        try {
            val manager = getSystemService(NotificationManager::class.java)
            manager.createNotificationChannel(
                NotificationChannel(
                    CHANNEL_ID,
                    "Note generation",
                    NotificationManager.IMPORTANCE_LOW,
                ),
            )
            val notification = NotificationCompat.Builder(this, CHANNEL_ID)
                .setContentTitle("Generating note")
                .setContentText("Sensorium is writing the note on this device.")
                .setSmallIcon(R.mipmap.ic_launcher)
                .setOngoing(true)
                .setPriority(NotificationCompat.PRIORITY_LOW)
                .build()
            ServiceCompat.startForeground(
                this,
                NOTIFICATION_ID,
                notification,
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
                } else {
                    0
                },
            )
            Log.i(TAG, "foreground started")
        } catch (e: Exception) {
            // ForegroundServiceStartNotAllowedException (started from the
            // background) or a missing type permission. Generation carries
            // on unprotected; the log says why.
            Log.e(TAG, "startForeground failed: $e")
            stopSelf()
        }
        return START_NOT_STICKY
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        // dataSync is limited to 6 h in 24 h; the system calls this when it
        // runs out and expects the service to stop.
        Log.w(TAG, "onTimeout type=$fgsType")
        stopSelf()
    }

    override fun onDestroy() {
        Log.i(TAG, "destroyed")
        super.onDestroy()
    }

    companion object {
        private const val TAG = "GenerationService"
        private const val CHANNEL_ID = "note_generation"
        private const val NOTIFICATION_ID = 4101 // cannot be 0
    }
}
