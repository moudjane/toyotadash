package com.moudjane.toyotadash.data.trip

import com.moudjane.toyotadash.core.dash.DashValues
import com.moudjane.toyotadash.core.dash.DemoDrive
import com.moudjane.toyotadash.core.trip.TripAccumulator
import kotlin.random.Random

/**
 * Debug only: fills the store with plausible trips made from the demo drive, so the trips
 * screen can be designed and screenshotted without driving.
 * `adb shell am start -n com.moudjane.toyotadash/.MainActivity --ez faketrips true`
 */
object FakeTrips {
    fun generate(store: TripStore, count: Int = 14) {
        val rnd = Random(42)
        val now = System.currentTimeMillis()
        val day = 86_400_000L
        repeat(count) { i ->
            val start = now - 3_600_000L - (i * 0.8 * day).toLong() - rnd.nextLong(0, 4 * 3_600_000L)
            val durationS = 6 * 60 + rnd.nextInt(40 * 60)
            val offset = rnd.nextInt(5000)
            val pace = 1 + rnd.nextInt(3) // stretches the demo cycle: more or less stop-and-go
            val acc = TripAccumulator(start)
            for (s in 0..durationS) {
                val f = DemoDrive.frame(offset + s * pace)
                acc.add(start + s * 1000L, DashValues.from(f.standard, f.toyota, 14.1f, f.driveSelect))
            }
            store.save(acc.stats(), acc.points)
        }
    }
}
