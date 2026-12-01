package com.moudjane.toyotadash.core.trip

import com.moudjane.toyotadash.core.dash.DashValues
import com.moudjane.toyotadash.core.dash.DriveSelect
import com.moudjane.toyotadash.core.dash.EnergyFlows
import com.moudjane.toyotadash.core.dash.HybridState
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue

class TripAccumulatorTest {

    private fun frame(
        speed: Float? = null, rpm: Float? = null, kw: Float? = null, soc: Float? = null,
        fuel: Float? = null, maf: Float? = null,
    ) = DashValues(
        speed = speed, rpm = rpm, pedal = null, coolant = null, fuel = fuel, ambient = null,
        volts12 = null, soc = soc, hvVolt = null, hvAmp = null, hvTemp = null,
        blocks = emptyList(), kw = kw, state = HybridState.READY, flows = EnergyFlows(),
        driveSelect = DriveSelect.UNKNOWN, fuelRate = DashValues.fuelRateLh(rpm, maf),
    )

    /** Feeds one frame per second for [seconds]. */
    private fun TripAccumulator.drive(fromS: Int, seconds: Int, f: DashValues) {
        for (s in fromS until fromS + seconds) add(s * 1000L, f)
    }

    @Test fun `distance integrates speed and EV share counts engine-off moving time`() {
        val acc = TripAccumulator(0L)
        acc.drive(0, 1801, frame(speed = 60f, rpm = 2000f))   // 30 min at 60 → 30 km
        acc.drive(1801, 600, frame(speed = 36f, rpm = 0f))    // 10 min EV at 36 → 6 km
        val s = acc.stats()
        assertEquals(36f, s.distanceKm, 0.05f)
        assertEquals(6f, s.evKm, 0.05f)
        assertEquals(16.7f, s.evDistancePct!!, 0.2f)
        assertEquals(54f, s.avgSpeed!!, 0.2f)
        assertEquals(60f, s.maxSpeed)
    }

    @Test fun `fuel from MAF and zero with the engine off`() {
        val acc = TripAccumulator(0L)
        // 14.7 × 740 / 3600 g/s of air = exactly 1 L/h of petrol.
        val maf = 14.7f * 740f / 3600f
        acc.drive(0, 3601, frame(speed = 50f, rpm = 1500f, maf = maf))
        acc.drive(3601, 600, frame(speed = 20f, rpm = 0f, maf = maf)) // stale MAF, engine off
        val s = acc.stats()
        assertEquals(FuelSource.MAF, s.fuelSource)
        assertEquals(1f, s.fuelUsedL, 0.01f)
        assertEquals(1f / s.distanceKm * 100f, s.consumption!!, 0.01f)
    }

    @Test fun `tank level is the fallback when there is no MAF`() {
        val acc = TripAccumulator(0L, tankLitres = 36f)
        acc.drive(0, 600, frame(speed = 80f, fuel = 50f))
        acc.add(600_000L, frame(speed = 80f, fuel = 45f))
        val s = acc.stats()
        assertEquals(FuelSource.TANK, s.fuelSource)
        assertEquals(1.8f, s.fuelUsedL, 0.01f)
    }

    @Test fun `battery energy is split into drawn and recovered`() {
        val acc = TripAccumulator(0L)
        acc.drive(0, 3601, frame(kw = 2f, soc = 60f))
        acc.drive(3601, 1800, frame(kw = -4f, soc = 55f))
        val s = acc.stats()
        assertEquals(2f, s.kwhOut, 0.01f)
        assertEquals(2f, s.kwhRegen, 0.01f)
        assertEquals(60f, s.socStart)
        assertEquals(55f, s.socEnd)
        assertEquals(4f, s.maxRegenKw)
    }

    @Test fun `a link gap is not integrated beyond a few seconds`() {
        val acc = TripAccumulator(0L)
        acc.add(0L, frame(speed = 100f))
        acc.add(600_000L, frame(speed = 100f)) // 10 min of silence
        assertEquals(100f * 5f / 3600f, acc.stats().distanceKm, 0.001f)
    }

    @Test fun `long trips keep a bounded number of chart points`() {
        val acc = TripAccumulator(0L)
        acc.drive(0, 4 * 3600, frame(speed = 50f))
        assertTrue(acc.points.size <= TripAccumulator.MAX_POINTS)
        assertTrue(acc.points.size > TripAccumulator.MAX_POINTS / 3)
    }

    @Test fun `short reconnections are not meaningful`() {
        val acc = TripAccumulator(0L)
        acc.drive(0, 20, frame(speed = 0f))
        assertFalse(acc.stats().isMeaningful)
        assertNull(acc.stats().consumption)
    }

    @Test fun `totals compute consumption over measured trips only`() {
        fun trip(km: Float, fuel: Float, src: FuelSource) = TripAccumulator(0L).stats().copy(
            distanceKm = km, fuelUsedL = fuel, fuelSource = src,
        )
        val t = TripTotals.of(listOf(trip(100f, 4f, FuelSource.MAF), trip(50f, 0f, FuelSource.NONE)))
        assertEquals(150f, t.distanceKm)
        assertEquals(4f, t.consumption!!, 0.001f)
    }
}
