package com.moudjane.toyotadash.core.dash

import com.moudjane.toyotadash.core.elm.ElmException
import com.moudjane.toyotadash.core.elm.ObdDriver
import com.moudjane.toyotadash.core.pid.PidDef
import com.moudjane.toyotadash.core.pid.StandardPids

/**
 * Brings the ELM327 up and finds which standard PIDs the car answers, ready for a
 * [DashPoller]. [onStep] receives user-facing progress messages. Throws [ElmException]
 * with a user-facing message when the dongle or the car does not answer.
 */
suspend fun openSession(driver: ObdDriver, onStep: (String) -> Unit = {}): List<PidDef> {
    onStep("Initialisation ELM327…")
    if (!driver.initialize()) throw ElmException("Le dongle ne répond pas (ELM327)")

    onStep("Recherche du protocole véhicule…")
    val supported = driver.discoverSupportedPids() // broadcast: also locks the protocol
    if (supported.isEmpty()) throw ElmException("La voiture ne répond pas — moteur allumé / READY ?")

    // Which ECU answers which PID. Asked one ECU at a time, PIDs can then be requested
    // directly from it: a single answer, never two ECUs' multi-frame answers interleaved
    // (headers off, those can't be told apart), and the answer size can be learnt.
    val byEcu = DIRECT_ECUS.associateWith { ecu ->
        driver.setHeader(ecu)
        driver.discoverSupportedPids()
    }
    driver.resetHeader()

    return StandardPids.ALL.mapNotNull { pid ->
        val num = pid.command.substring(2).uppercase()
        if (num !in supported) return@mapNotNull null
        pid.copy(ecu = byEcu.entries.firstOrNull { num in it.value }?.key ?: "7DF")
    }
}

/**
 * Hybrid ECU first: a PID both answer (speed, rpm, pedal…) is asked to the hybrid ECU, which
 * also serves every Toyota PID. The fast loop then never switches ECU (each ATSH costs a
 * full ~60 ms round trip with this dongle); the engine ECU is only visited for slow PIDs
 * (coolant, MAF…). Measured on the car: 7E2 answers 0104 0C 0D 11 49.
 */
private val DIRECT_ECUS = listOf("7E2", "7E0")
