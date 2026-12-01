package com.moudjane.toyotadash.data.trip

import android.content.Context
import com.moudjane.toyotadash.core.trip.FuelSource
import com.moudjane.toyotadash.core.trip.TripPoint
import com.moudjane.toyotadash.core.trip.TripStats
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/**
 * Trips on disk, in the app's private storage (`files/trips/`), as plain JSON:
 *   <id>.stats.json   — the summary (small, read for the list and the totals)
 *   <id>.points.json  — the chart points (read only when a trip is opened)
 * Files are written to a temp file then renamed, so a crash mid-write never corrupts a trip.
 */
class TripStore private constructor(context: Context) {

    private val dir = File(context.filesDir, "trips").apply { mkdirs() }

    private val _trips = MutableStateFlow<List<TripStats>>(emptyList())
    /** Every saved trip, newest first. */
    val trips: StateFlow<List<TripStats>> = _trips.asStateFlow()

    init { reload() }

    @Synchronized
    fun reload() {
        _trips.value = dir.listFiles { f -> f.name.endsWith(STATS) }.orEmpty()
            .mapNotNull { f -> runCatching { statsFromJson(JSONObject(f.readText())) }.getOrNull() }
            .sortedByDescending { it.startMs }
    }

    @Synchronized
    fun save(stats: TripStats, points: List<TripPoint>) {
        writeAtomic(File(dir, "${stats.id}$POINTS"), pointsToJson(points).toString())
        writeAtomic(File(dir, "${stats.id}$STATS"), statsToJson(stats).toString())
        _trips.value = (_trips.value.filterNot { it.id == stats.id } + stats).sortedByDescending { it.startMs }
    }

    @Synchronized
    fun delete(id: Long) {
        File(dir, "$id$STATS").delete()
        File(dir, "$id$POINTS").delete()
        _trips.value = _trips.value.filterNot { it.id == id }
    }

    fun points(id: Long): List<TripPoint> =
        runCatching { pointsFromJson(JSONArray(File(dir, "$id$POINTS").readText())) }.getOrDefault(emptyList())

    private fun writeAtomic(target: File, text: String) {
        val tmp = File(target.parentFile, target.name + ".tmp")
        tmp.writeText(text)
        if (!tmp.renameTo(target)) { target.delete(); tmp.renameTo(target) }
    }

    companion object {
        private const val STATS = ".stats.json"
        private const val POINTS = ".points.json"

        @Volatile private var instance: TripStore? = null

        fun get(context: Context): TripStore =
            instance ?: synchronized(this) {
                instance ?: TripStore(context.applicationContext).also { instance = it }
            }

        // ── JSON ────────────────────────────────────────────────────────────

        private fun JSONObject.putF(key: String, v: Float?) = put(key, v?.toDouble() ?: JSONObject.NULL)
        private fun JSONObject.f(key: String): Float? = if (isNull(key) || !has(key)) null else getDouble(key).toFloat()
        private fun JSONObject.f0(key: String): Float = f(key) ?: 0f

        fun statsToJson(s: TripStats) = JSONObject().apply {
            put("v", 1)
            put("id", s.id); put("startMs", s.startMs); put("endMs", s.endMs)
            putF("distanceKm", s.distanceKm); putF("movingS", s.movingS); putF("evS", s.evS)
            putF("evKm", s.evKm); putF("engineS", s.engineS); putF("maxSpeed", s.maxSpeed)
            putF("fuelUsedL", s.fuelUsedL); put("fuelSource", s.fuelSource.name)
            putF("fuelStartPct", s.fuelStartPct); putF("fuelEndPct", s.fuelEndPct)
            putF("socStart", s.socStart); putF("socEnd", s.socEnd); putF("socMin", s.socMin); putF("socMax", s.socMax)
            putF("kwhOut", s.kwhOut); putF("kwhRegen", s.kwhRegen); putF("maxKw", s.maxKw); putF("maxRegenKw", s.maxRegenKw)
            putF("coolantMax", s.coolantMax); putF("hvTempMax", s.hvTempMax); putF("ambient", s.ambient)
        }

        fun statsFromJson(o: JSONObject) = TripStats(
            id = o.getLong("id"), startMs = o.getLong("startMs"), endMs = o.getLong("endMs"),
            distanceKm = o.f0("distanceKm"), movingS = o.f0("movingS"), evS = o.f0("evS"),
            evKm = o.f0("evKm"), engineS = o.f0("engineS"), maxSpeed = o.f0("maxSpeed"),
            fuelUsedL = o.f0("fuelUsedL"),
            fuelSource = runCatching { FuelSource.valueOf(o.getString("fuelSource")) }.getOrDefault(FuelSource.NONE),
            fuelStartPct = o.f("fuelStartPct"), fuelEndPct = o.f("fuelEndPct"),
            socStart = o.f("socStart"), socEnd = o.f("socEnd"), socMin = o.f("socMin"), socMax = o.f("socMax"),
            kwhOut = o.f0("kwhOut"), kwhRegen = o.f0("kwhRegen"), maxKw = o.f0("maxKw"), maxRegenKw = o.f0("maxRegenKw"),
            coolantMax = o.f("coolantMax"), hvTempMax = o.f("hvTempMax"), ambient = o.f("ambient"),
        )

        /** Compact: one array per point, [t, speed, kw, soc, rpm, fuelRate], null when unknown. */
        fun pointsToJson(points: List<TripPoint>) = JSONArray().apply {
            for (p in points) put(JSONArray().apply {
                for (v in listOf(p.t, p.speed, p.kw, p.soc, p.rpm, p.fuelRate)) {
                    put(v?.let { Math.round(it * 100.0) / 100.0 } ?: JSONObject.NULL)
                }
            })
        }

        fun pointsFromJson(a: JSONArray): List<TripPoint> = (0 until a.length()).map { i ->
            val p = a.getJSONArray(i)
            fun at(k: Int): Float? = if (p.isNull(k)) null else p.getDouble(k).toFloat()
            TripPoint(at(0) ?: 0f, at(1), at(2), at(3), at(4), at(5))
        }
    }
}
