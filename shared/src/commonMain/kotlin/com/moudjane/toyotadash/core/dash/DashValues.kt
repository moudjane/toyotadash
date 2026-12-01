package com.moudjane.toyotadash.core.dash

/**
 * Everything the dashboard shows, computed from the raw readings. Null = not available
 * (PID not supported, not read yet, or unreadable).
 */
data class DashValues(
    val speed: Float?,      // km/h
    val rpm: Float?,        // engine, tr/min
    val pedal: Float?,      // %
    val coolant: Float?,    // °C
    val fuel: Float?,       // %
    val ambient: Float?,    // °C
    val volts12: Float?,    // 12 V battery, V
    val soc: Float?,        // hybrid battery state of charge, %
    val hvVolt: Float?,     // hybrid battery voltage, V
    val hvAmp: Float?,      // hybrid battery current, A (positive = discharge)
    val hvTemp: Float?,     // hottest hybrid battery sensor, °C
    val blocks: List<Float?>, // 10 block voltages, V
    val kw: Float?,         // hybrid battery power, kW (positive = drawn, negative = regen)
    val state: HybridState,
    val flows: EnergyFlows,
    val driveSelect: DriveSelect,
    val fuelRate: Float? = null,   // petrol flow, L/h (0 when the engine is off)
) {
    companion object {
        /** Stoichiometric air/fuel ratio of petrol, and petrol density (g/L). */
        private const val AFR = 14.7f
        private const val PETROL_G_PER_L = 740f

        /**
         * Petrol flow from the MAF sensor: air g/s ÷ AFR = fuel g/s → L/h. The 1NZ-FXE runs at
         * stoichiometry nearly all the time, so this is within a few % of the real burn.
         * Engine stopped (EV) = 0, even if a stale MAF value is still around.
         */
        fun fuelRateLh(rpm: Float?, mafGs: Float?): Float? = when {
            rpm != null && rpm < 200f -> 0f
            mafGs == null -> null
            else -> mafGs / AFR / PETROL_G_PER_L * 3600f
        }

        fun from(
            standard: List<PidReading>,
            toyota: List<PidReading>,
            adapterVoltage: Float? = null,
            driveSelect: DriveSelect = DriveSelect.UNKNOWN,
        ): DashValues {
            fun std(cmd: String) = standard.firstOrNull { it.id == cmd && it.isOk }?.value
            fun hv(name: String) = toyota.firstOrNull { it.name == name && it.isOk }?.value

            val rpm = std("010C")
            val speed = std("010D")
            val hvVolt = hv("HV Voltage")
            val hvAmp = hv("HV Current")
            return DashValues(
                speed = speed,
                rpm = rpm,
                pedal = std("0149") ?: std("0111"),
                coolant = std("0105"),
                fuel = std("012F") ?: hv("Fuel Level"),
                ambient = std("0146"),
                volts12 = std("0142") ?: adapterVoltage,
                soc = std("015B"),
                hvVolt = hvVolt,
                hvAmp = hvAmp,
                hvTemp = hv("HV Battery Temp"),
                blocks = (1..10).map { hv("HV Block $it") },
                kw = if (hvVolt != null && hvAmp != null) hvVolt * hvAmp / 1000f else null,
                state = HybridState.from(rpm, speed, hvAmp),
                flows = EnergyFlows.from(rpm, speed, hvAmp),
                driveSelect = driveSelect,
                fuelRate = fuelRateLh(rpm, std("0110")),
            )
        }
    }
}
