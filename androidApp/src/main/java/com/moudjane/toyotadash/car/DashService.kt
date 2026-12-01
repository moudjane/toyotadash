package com.moudjane.toyotadash.car

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.app.NotificationCompat
import com.moudjane.toyotadash.core.dash.DashPoller
import com.moudjane.toyotadash.core.dash.DashValues
import com.moudjane.toyotadash.core.dash.DriveSelect
import com.moudjane.toyotadash.core.dash.openSession
import com.moudjane.toyotadash.core.elm.ObdDriver
import com.moudjane.toyotadash.data.bluetooth.BluetoothRepository
import com.moudjane.toyotadash.data.trip.TripRecorder
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch

/**
 * Foreground service that owns a live OBD session independently of the tablet UI, so the
 * Android Auto cockpit keeps getting real data when the phone projects to the car with its
 * screen off (MainActivity may be killed in the background; this service is not).
 *
 * It connects to the last-used dongle and streams decoded frames into [DashHub]; with no known
 * dongle (or a lost link) it falls back to the stand-in demo so the cockpit still moves.
 */
class DashService : Service() {

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var job: Job? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        // If we can't become a foreground service (OEM restriction, missing permission, …),
        // never crash the app: stop quietly and let the cockpit run its demo.
        if (!tryStartForeground()) {
            DashHub.startDemoIfIdle()
            stopSelf()
            return START_NOT_STICKY
        }
        if (job == null) job = scope.launch { runSession() }
        return START_STICKY
    }

    private suspend fun runSession() {
        val repo = BluetoothRepository(applicationContext)
        val device = repo.lastDevice()
        if (device == null) {
            // No dongle paired to the phone yet: keep the cockpit alive with the demo drive.
            DashHub.startDemoIfIdle()
            return
        }
        while (currentCoroutineContext().isActive) {
            try {
                val driver = ObdDriver(repo.openTransport(device))
                try {
                    val pids = openSession(driver)
                    var volts: Float? = null
                    DashPoller(driver, pids).run { snap ->
                        volts = snap.adapterVoltage ?: volts
                        val values = DashValues.from(snap.standard, snap.toyota, volts, DriveSelect.UNKNOWN)
                        DashHub.update(values)
                        TripRecorder.frame(applicationContext, values)
                    }
                } finally {
                    TripRecorder.finish()
                    driver.close()
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                // Dongle asleep / car off / link dropped: fall back to the demo (only if no live
                // feed is active) and retry shortly.
                DashHub.startDemoIfIdle()
                delay(5_000)
            }
        }
    }

    override fun onDestroy() {
        job?.cancel()
        scope.cancel()
        super.onDestroy()
    }

    /** Becomes a foreground service; returns false (never throws) if the platform refuses. */
    private fun tryStartForeground(): Boolean = try {
        val nm = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            nm.createNotificationChannel(
                NotificationChannel(CHANNEL_ID, "Cockpit", NotificationManager.IMPORTANCE_LOW)
            )
        }
        val notif: Notification = NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle("ToyotaDash")
            .setContentText("Cockpit actif — lecture des données du véhicule")
            .setSmallIcon(android.R.drawable.ic_menu_compass)
            .setOngoing(true)
            .build()
        // The connectedDevice type requires BLUETOOTH_CONNECT to be granted (API 34+); only ask
        // for it when it is, otherwise the system throws and the process would crash.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R && hasBluetoothConnect()) {
            startForeground(NOTIF_ID, notif, ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
        } else {
            startForeground(NOTIF_ID, notif)
        }
        true
    } catch (e: Exception) {
        false
    }

    private fun hasBluetoothConnect(): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.S ||
            checkSelfPermission(android.Manifest.permission.BLUETOOTH_CONNECT) ==
                android.content.pm.PackageManager.PERMISSION_GRANTED

    companion object {
        private const val NOTIF_ID = 42
        private const val CHANNEL_ID = "dash_cockpit"

        /** Start the live-data service (best effort: the cockpit still works on demo if it can't). */
        fun start(context: Context) {
            val intent = Intent(context, DashService::class.java)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, DashService::class.java))
        }
    }
}
