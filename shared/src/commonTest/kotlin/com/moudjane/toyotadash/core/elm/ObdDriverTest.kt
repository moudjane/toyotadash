package com.moudjane.toyotadash.core.elm

import com.moudjane.toyotadash.core.FakeElm
import kotlinx.coroutines.test.runTest
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.test.Test

class ObdDriverTest {

    @Test fun `initialize sends the init sequence`() = runTest {
        val elm = FakeElm()
        assertTrue(ObdDriver(elm).initialize())
        assertEquals(listOf("ATZ", "ATE0", "ATL0", "ATS0", "ATH0", "ATAT1", "ATSP0", "ATCF 7C0", "ATCM 7C0"), elm.sent)
    }

    @Test fun `initialize fails cleanly when the dongle is silent`() = runTest {
        assertFalse(ObdDriver(FakeElm { null }).initialize())
    }

    @Test fun `silent dongle raises ElmException`() = runTest {
        val error = runCatching { ObdDriver(FakeElm { null }).readPid("010C") }.exceptionOrNull()
        assertTrue(error is ElmException)
    }

    @Test fun `setHeader costs one command and only when it changes`() = runTest {
        val elm = FakeElm()
        val driver = ObdDriver(elm)
        driver.setHeader("7E2")
        driver.setHeader("7E2")
        driver.setHeader("7C0")
        driver.resetHeader()
        assertEquals(listOf("ATSH 7E2", "ATSH 7C0", "ATSH 7DF"), elm.sent)
    }

    @Test fun `answer size is learnt then sent with the request per ECU`() = runTest {
        val elm = FakeElm { cmd ->
            when (cmd) {
                "2181", "21814" -> "01A\n0:6181322D321C\n1:32563256324532\n2:1C325632453245\n3:3245ADEB062200"
                "010D", "010D1" -> "410D2A"
                else -> FakeElm.defaultAnswer(cmd)
            }
        }
        val driver = ObdDriver(elm)
        driver.setHeader("7E2")
        driver.readPid("2181")
        driver.readPid("2181")
        driver.setHeader("7DF")
        driver.readPid("010D")
        driver.readPid("010D")
        assertEquals(listOf("2181", "21814", "010D", "010D1"), elm.sent.filterNot { it.startsWith("AT") })
    }

    @Test fun `a learnt size is dropped when the answer fails`() = runTest {
        var fail = false
        val elm = FakeElm { cmd -> if (cmd.startsWith("010D")) (if (fail) "NO DATA" else "410D2A") else FakeElm.defaultAnswer(cmd) }
        val driver = ObdDriver(elm)
        driver.readPid("010D")
        fail = true
        assertNull(driver.readPid("010D"))
        fail = false
        driver.readPid("010D")
        assertEquals(listOf("010D", "010D1", "010D"), elm.sent)
    }

    @Test fun `supported PIDs of every ECU are merged`() = runTest {
        val elm = FakeElm { cmd ->
            when (cmd) {
                // Engine ECU: 01, 0C, 0D + next block; hybrid ECU: 05 only.
                "0100" -> "410080180001\n410008000000"
                "0120" -> "412000000000" // 0x5B would be here on the car; none for the test
                else -> FakeElm.defaultAnswer(cmd)
            }
        }
        val pids = ObdDriver(elm).discoverSupportedPids()
        assertEquals(setOf("01", "05", "0C", "0D", "20"), pids)
    }

    @Test fun `NO DATA reads as null and adapter voltage is parsed`() = runTest {
        val driver = ObdDriver(FakeElm())
        assertNull(driver.readPid("012F"))
        assertEquals(14.1f, driver.readAdapterVoltage()!!, 0.001f)
    }
}
