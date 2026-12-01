package com.moudjane.toyotadash.data.trip

import android.content.Context
import android.util.Log
import com.moudjane.toyotadash.core.dash.DashValues
import com.moudjane.toyotadash.core.pid.ToyotaHybridPids
import com.moudjane.toyotadash.core.trip.TripAccumulator
import com.moudjane.toyotadash.core.trip.TripStats
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch

private const val TAG = "TripRecorder"

/**
 * Records the live OBD session as a trip.
 *
 *  - The first live frame after a connection opens a trip; [finish] (disconnection, lost
 *    link) closes and saves it.
 *  - The trip in progress is also saved every [AUTOSAVE_MS], so a crash or a killed app
 *    loses at most that much.
 *  - Frames after a long silence ([NEW_TRIP_GAP_MS]: car parked, dongle asleep) start a new
 *    trip, even if [finish] was never called.
 *  - Trips too short to mean anything (a reconnection) are dropped.
 *
 * Fed by every live source (tablet dashboard, Android Auto service); never by the simulator.
 */
object TripRecorder {

    const val AUTOSAVE_MS = 30_000L
    const val NEW_TRIP_GAP_MS = 5 * 60_000L

    /** One writer at a time, in order: a late autosave must never overwrite the final save. */
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO.limitedParallelism(1))
    private val lock = Any()
    private var store: TripStore? = null
    private var acc: TripAccumulator? = null
    private var lastSaveMs = 0L

    private val _current = MutableStateFlow<TripStats?>(null)
    /** The trip being recorded, refreshed about once a second; null when none. */
    val current: StateFlow<TripStats?> = _current.asStateFlow()
    private var lastPublishMs = 0L

    fun frame(context: Context, values: DashValues, nowMs: Long = System.currentTimeMillis()) {
        synchronized(lock) {
            if (store == null) store = TripStore.get(context)
            val open = acc
            if (open != null && nowMs - open.lastFrameMs > NEW_TRIP_GAP_MS) closeLocked()
            val a = acc ?: TripAccumulator(nowMs, ToyotaHybridPids.TANK_LITRES).also {
                acc = it
                lastSaveMs = nowMs
                Log.i(TAG, "Trip started")
            }
            a.add(nowMs, values)
            if (nowMs - lastPublishMs >= 1000) {
                lastPublishMs = nowMs
                _current.value = a.stats()
            }
            if (nowMs - lastSaveMs >= AUTOSAVE_MS) {
                lastSaveMs = nowMs
                persist(a, final = false)
            }
        }
    }

    /** Closes the trip in progress (dongle disconnected or link lost). */
    fun finish() = synchronized(lock) { closeLocked() }

    private fun closeLocked() {
        val a = acc ?: return
        acc = null
        _current.value = null
        persist(a, final = true)
    }

    /** Snapshots on the caller's thread (the accumulator is not thread-safe), writes on IO. */
    private fun persist(a: TripAccumulator, final: Boolean) {
        val s = store ?: return
        val stats = a.stats()
        val points = a.points.toList()
        scope.launch {
            runCatching {
                when {
                    stats.isMeaningful -> s.save(stats, points)
                    final -> s.delete(stats.id) // a reconnection blip: drop any autosave of it
                }
            }.onFailure { Log.w(TAG, "Trip save failed", it) }
            if (final) Log.i(TAG, "Trip closed: %.2f km, %.0f s".format(stats.distanceKm, stats.durationS))
        }
    }
}
