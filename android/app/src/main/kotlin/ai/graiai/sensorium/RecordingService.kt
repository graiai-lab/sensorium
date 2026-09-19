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
 * Keeps the microphone live while a recording runs and the app is not visible.
 *
 * Why: 2026-09-19, OnePlus CPH2749, no service. A conversation recording
 * backgrounded with HOME delivered exact zeros (RMS 0, 100% zero samples) for
 * the whole 4 min 50 s while bytes kept arriving and the process lived
 * (PLAN.md 16.3). Android documents it: an app capturing without a
 * foreground service or visible UI "continued running but received silence"
 * (developer.android.com/media/platform/sharing-audio-input, read whole).
 *
 * Type `microphone`, from the foreground service types page (read verbatim
 * 2026-09-19): permission FOREGROUND_SERVICE_MICROPHONE, runtime prerequisite
 * RECORD_AUDIO, and "you cannot create a microphone foreground service while
 * your app is in the background". So the app starts it from the Rec tap.
 * FOREGROUND_SERVICE_TYPE_MICROPHONE is API 30 (platform api-versions.xml).
 *
 * Separate from GenerationService: recording and generation start and stop
 * independently, and stopping one must not stop the other.
 */
class RecordingService : Service() {

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        try {
            val manager = getSystemService(NotificationManager::class.java)
            manager.createNotificationChannel(
                NotificationChannel(
                    CHANNEL_ID,
                    "Recording",
                    NotificationManager.IMPORTANCE_LOW,
                ),
            )
            val notification = NotificationCompat.Builder(this, CHANNEL_ID)
                .setContentTitle("Recording")
                .setContentText("Sensorium is recording this encounter.")
                .setSmallIcon(R.mipmap.ic_launcher)
                .setOngoing(true)
                .setPriority(NotificationCompat.PRIORITY_LOW)
                .build()
            ServiceCompat.startForeground(
                this,
                NOTIFICATION_ID,
                notification,
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
                } else {
                    0
                },
            )
            Log.i(TAG, "foreground started")
        } catch (e: Exception) {
            // Started from the background, or RECORD_AUDIO missing. The
            // recording carries on unprotected; the log says why.
            Log.e(TAG, "startForeground failed: $e")
            stopSelf()
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        Log.i(TAG, "destroyed")
        super.onDestroy()
    }

    companion object {
        private const val TAG = "RecordingService"
        private const val CHANNEL_ID = "recording"
        private const val NOTIFICATION_ID = 4102 // cannot be 0; 4101 is generation
    }
}
