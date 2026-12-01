package com.moudjane.toyotadash.core.trip

import com.moudjane.toyotadash.core.dash.DashValues
import kotlin.math.max
import kotlin.math.min

/**
 * One recorded drive: from the moment the dongle starts streaming to the disconnection.
 * Pure Kotlin (no I/O) so the maths are unit tested and shared with iOS.
 */

/** One point of the trip's charts, ~1 per second (fewer on long trips, see [TripAccumulator]). */
data class TripPoint(
    val t: Float,          // seconds since the start of the trip
    val speed: Float?,     // km/h
    val kw: Float?,        // hybrid battery power, + = drawn, − = regen
    val soc: Float?,       // hybrid battery %
    val rpm: Float?,       // petrol engine
    val fuelRate: Float?,  // L/h
)

/** How [TripStats.fuelUsedL] was obtained. */
enum class FuelSource { MAF, TANK, NONE }

/** Everything shown about a trip in the list and the detail view. */
data class TripStats(
    val id: Long,                 // = start time, ms since epoch
    val startMs: Long,
    val endMs: Long,
    val distanceKm: Float,
    val movingS: Float,           // time with speed ≥ 3 km/h
    val evS: Float,               // moving with the petrol engine stopped
    val evKm: Float,
    val engineS: Float,           // petrol engine running (moving or not)
    val maxSpeed: Float,
    val fuelUsedL: Float,
    val fuelSource: FuelSource,
    val fuelStartPct: Float?,
    val fuelEndPct: Float?,
    val socStart: Float?,
    val socEnd: Float?,
    val socMin: Float?,
    val socMax: Float?,
    val kwhOut: Float,            // energy drawn from the hybrid battery
    val kwhRegen: Float,          // energy put back into it (braking + engine charge)
    val maxKw: Float,
    val maxRegenKw: Float,
    val coolantMax: Float?,
    val hvTempMax: Float?,
    val ambient: Float?,
) {
    val durationS: Float get() = (endMs - startMs) / 1000f

    /** Average speed while moving (traffic lights excluded), km/h. */
    val avgSpeed: Float? get() = if (movingS >= 10f) distanceKm / (movingS / 3600f) else null

    /** L/100 km, only once the trip is long enough to mean something. */
    val consumption: Float? get() =
        if (distanceKm >= 0.5f && fuelSource != FuelSource.NONE) fuelUsedL / distanceKm * 100f else null

    /** Share of the distance driven on electricity alone, 0–100. */
    val evDistancePct: Float? get() = if (distanceKm >= 0.1f) evKm / distanceKm * 100f else null

    /** Worth keeping: a real drive, not a reconnection blip or a minute parked with the engine on. */
    val isMeaningful: Boolean get() = distanceKm >= 0.2f || durationS >= 300f
}

/** Accumulates live frames into [TripStats] and chart points. Not thread-safe. */
class TripAccumulator(val startMs: Long, private val tankLitres: Float = 36f) {

    private var lastMs = startMs
    private var lastSpeed: Float? = null
    private var hasFrame = false

    private var distance = 0f
    private var moving = 0f
    private var ev = 0f
    private var evKm = 0f
    private var engine = 0f
    private var maxSpeed = 0f
    private var mafFuel = 0f
    private var mafSeen = false
    private var fuelStart: Float? = null
    private var fuelEnd: Float? = null
    private var socStart: Float? = null
    private var socEnd: Float? = null
    private var socMin: Float? = null
    private var socMax: Float? = null
    private var kwhOut = 0f
    private var kwhRegen = 0f
    private var maxKw = 0f
    private var maxRegen = 0f
    private var coolantMax: Float? = null
    private var hvTempMax: Float? = null
    private var ambientSum = 0f
    private var ambientN = 0

    private val _points = ArrayList<TripPoint>()
    val points: List<TripPoint> get() = _points
    private var pointEvery = 1f
    private var lastPointT = -1e9f

    val lastFrameMs: Long get() = lastMs

    fun add(nowMs: Long, v: DashValues) {
        // Integrate over the time since the previous frame; a long gap (link hiccup) counts
        // at most MAX_GAP_S so a frozen value is never stretched over minutes.
        val dt = if (hasFrame) ((nowMs - lastMs) / 1000f).coerceIn(0f, MAX_GAP_S) else 0f
        hasFrame = true
        lastMs = nowMs

        val speed = v.speed
        val rpm = v.rpm
        if (speed != null) {
            val prev = lastSpeed ?: speed
            val km = (prev + speed) / 2f * dt / 3600f // trapezoid
            distance += km
            val isMoving = speed >= MOVING_KMH
            val engineOff = rpm != null && rpm < ENGINE_ON_RPM
            if (isMoving) {
                moving += dt
                if (engineOff) { ev += dt; evKm += km }
            }
            maxSpeed = max(maxSpeed, speed)
            lastSpeed = speed
        }
        if (rpm != null && rpm >= ENGINE_ON_RPM) engine += dt

        v.fuelRate?.let { mafSeen = true; mafFuel += it * dt / 3600f }
        v.fuel?.let { if (fuelStart == null) fuelStart = it; fuelEnd = it }
        v.soc?.let {
            if (socStart == null) socStart = it
            socEnd = it
            socMin = min(socMin ?: it, it)
            socMax = max(socMax ?: it, it)
        }
        v.kw?.let { kw ->
            if (kw >= 0f) kwhOut += kw * dt / 3600f else kwhRegen += -kw * dt / 3600f
            maxKw = max(maxKw, kw)
            maxRegen = max(maxRegen, -kw)
        }
        v.coolant?.let { coolantMax = max(coolantMax ?: it, it) }
        v.hvTemp?.let { hvTempMax = max(hvTempMax ?: it, it) }
        v.ambient?.let { ambientSum += it; ambientN++ }

        val t = (nowMs - startMs) / 1000f
        if (t - lastPointT >= pointEvery) {
            _points += TripPoint(t, speed, v.kw, v.soc, rpm, v.fuelRate)
            lastPointT = t
            if (_points.size > MAX_POINTS) decimate()
        }
    }

    /** Long trip: keep every other point and halve the sampling rate from now on. */
    private fun decimate() {
        val kept = _points.filterIndexed { i, _ -> i % 2 == 0 }
        _points.clear()
        _points.addAll(kept)
        pointEvery *= 2f
    }

    fun stats(): TripStats {
        val tankFuel = run {
            val s = fuelStart
            val e = fuelEnd
            if (s != null && e != null) ((s - e) / 100f * tankLitres).coerceAtLeast(0f) else null
        }
        val (used, source) = when {
            mafSeen -> mafFuel to FuelSource.MAF
            tankFuel != null && tankFuel > 0f -> tankFuel to FuelSource.TANK
            else -> 0f to FuelSource.NONE
        }
        return TripStats(
            id = startMs, startMs = startMs, endMs = lastMs,
            distanceKm = distance, movingS = moving, evS = ev, evKm = evKm, engineS = engine,
            maxSpeed = maxSpeed, fuelUsedL = used, fuelSource = source,
            fuelStartPct = fuelStart, fuelEndPct = fuelEnd,
            socStart = socStart, socEnd = socEnd, socMin = socMin, socMax = socMax,
            kwhOut = kwhOut, kwhRegen = kwhRegen, maxKw = maxKw, maxRegenKw = maxRegen,
            coolantMax = coolantMax, hvTempMax = hvTempMax,
            ambient = if (ambientN > 0) ambientSum / ambientN else null,
        )
    }

    companion object {
        const val MAX_GAP_S = 5f
        const val MOVING_KMH = 3f
        const val ENGINE_ON_RPM = 200f
        const val MAX_POINTS = 3600
    }
}

/** Totals over many trips, for the overview. */
data class TripTotals(
    val count: Int,
    val distanceKm: Float,
    val durationS: Float,
    val fuelL: Float,
    val evKm: Float,
    val kwhRegen: Float,
    val fuelKm: Float,     // distance of the trips that measured fuel
) {
    /** Consumption over the trips that measured fuel only, so unmeasured km don't dilute it. */
    val consumption: Float? get() = if (fuelKm >= 1f && fuelL > 0f) fuelL / fuelKm * 100f else null
    val evPct: Float? get() = if (distanceKm >= 0.1f) evKm / distanceKm * 100f else null

    companion object {
        fun of(trips: List<TripStats>): TripTotals {
            fun sum(list: List<TripStats>, f: (TripStats) -> Float) = list.sumOf { f(it).toDouble() }.toFloat()
            val measured = trips.filter { it.fuelSource != FuelSource.NONE }
            return TripTotals(
                count = trips.size,
                distanceKm = sum(trips) { it.distanceKm },
                durationS = sum(trips) { it.durationS },
                fuelL = sum(measured) { it.fuelUsedL },
                evKm = sum(trips) { it.evKm },
                kwhRegen = sum(trips) { it.kwhRegen },
                fuelKm = sum(measured) { it.distanceKm },
            )
        }
    }
}
