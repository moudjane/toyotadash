# OBD2 on the Yaris III Hybrid: what we know

Everything measured on the car (Toyota Yaris III Hybrid 100h, 2013, "Business") with a
**NORAUTO BLE ELM327** dongle (`NORAUTOBT…`) and an Android phone, plus how ToyotaDash uses it:
fuel gauge, trip history, polling strategy, and the debug workflow used to find all this.

Measurements date from December 2026. When something is an estimate or still to be
confirmed, it says so.

---

## 1. The car's ECUs

| ECU | Request header | Answers from | What it serves |
|---|---|---|---|
| Hybrid (HV) | `7E2` | `7EA` | Toyota mode `21` data (battery, MGs) **and** most standard PIDs |
| Engine | `7E0` | `7E8` | Standard PIDs (fuel trims, MAF, catalyst…) |
| Combination meter | `7C0` | `7C8` | Fuel level (mode `21`) |
| *Broadcast* | `7DF` | every ECU above that knows the PID | Standard OBD2 functional address |

Facts measured on the car:

- **Standard PID `012F` (fuel level) is not supported**: absent from the `0120` bitmask
  (`41 20 80 01 A0 01`), and `012F` returns `NO DATA`.
- **The hybrid ECU answers the dashboard PIDs** `0104 0C 0D 11 49` (load, rpm, speed, throttle,
  pedal), plus `05 0F 1F 33 42 46 4A 5B` among others. The engine ECU alone has `06 07 0E 10 3C 4C`
  (trims, timing advance, MAF, catalyst, throttle command).
  - rpm from both ECUs is close (1280 vs 1315 in one sample); "engine load" `0104` differs
    (raw `7E` vs `63`) — it only shows in the raw-data view.
- **The hybrid ECU accepts mode `21` on the `7DF` broadcast** (`2198`, `2181` answered by `7EA`;
  the engine replies `7F 21 12` = not supported). **The meter does not** (`2129` on `7DF` →
  two `7F 21 12`, nothing from `7C8`).
- **MAF (`0110`) is supported** → fuel consumption can be computed (see §4).
- **Two ECUs answer most `7DF` broadcasts, and their multi-frame answers interleave.** With
  headers off (`ATH0`), they cannot be told apart:

  ```
  00C|0:411F07453361|00D|0:411F07453365|1:3C154D42381300|1:423813462F4A51
  ```

  With `ATH1` each line carries its CAN ID (`7E8…`, `7EA…`) and the interleaving is solvable,
  but ToyotaDash avoids the problem instead: it asks each ECU directly (see §3).
- **The OBD port carries diagnostic traffic only.** Passive monitoring (`ATMA`, all receive
  filters reset, car READY) showed **no frames at all** in 2 s. On cars whose OBD port sits on
  the powertrain CAN bus this would flood; here it is silent. Passive sniffing is not an option.

---

## 2. Decoded values

### Hybrid ECU (`7E2` → `7EA`), mode `21`

| Value | Request | Formula | Status |
|---|---|---|---|
| HV pack voltage | `2181`, bytes 22-23 | u16 / 10 | verified (= sum of blocks) |
| Block voltages (×10) | `2181`, bytes 0-19 | u16 × 79.99 / 65535 | verified |
| HV current | `2198`, bytes 0-1 | (u16 − 32768) / 100, + = discharge | verified |
| Battery intake air temp | `2187`, bytes 0-1 | u16 × 255.9 / 65535 − 50 | verified |
| Battery temps TB1-3 | `2187`, bytes 2-7 | same | verified |
| MG1 / MG2 speed | `2161` / `2162`, bytes 3-4 | u16 − 32768 | verified |

Frame counts (needed for the request suffix, §3): `2181` = 4 frames, `2198` = 2 frames.

### Combination meter (`7C0` → `7C8`), mode `21`

| Value | Request | Formula | Status |
|---|---|---|---|
| **Fuel in tank** | `2129` → `61 29 A` | **A / 2 = litres** | seen: `0x16` = 11 L, `0x17` = 11.5 L |

The app shows it as a percentage of a **36 L tank** (Yaris III Hybrid, all trims; the
petrol-only Yaris III has 42 L). Resolution is 0.5 L ≈ 1.4 %.

⚠ **To confirm at the next fill-up:** the gauge should read about 100 %. If it tops out well
before the pump clicks, the scale is not A / 2.

Other `7C0` requests tried: `2101` → `7F 21 12` (not supported), `2121` → `61 21 00`.

### Standard PIDs (mode `01`)

Usual SAE formulas (see `PidConfig.kt`). Data lengths matter for grouped requests: 2 bytes for
`0C`, `10`, `1F`, `3C`, `42`; 1 byte for the others used here.

---

## 3. Polling: how to be fast with this dongle

### The measured cost

Timestamped BLE traces (write sent → notification received):

| Exchange | Time |
|---|---|
| `ATSH 7E2` → `OK` (dongle only, no CAN) | **~60 ms** |
| `010D1` → `410D00` (via the car) | ~55-60 ms |
| `2181` (4 frames) without suffix | ~115 ms |
| `21814` (4 frames) with suffix | ~66 ms |
| `010C0D110449` (5 PIDs) | ~88 ms, vs 5 × ~90 ms one by one |

**~60 ms per exchange is the dongle's own latency.** The ECUs answer within a few ms, and BLE
is not the limit either: forcing `CONNECTION_PRIORITY_HIGH` (interval 45 ms → 15 ms, the
dongle then settled on 22.5 ms) gained only a few %. So the only lever is **the number of
requests**.

### What ToyotaDash does (`shared/…/core/dash/DashPoller.kt`, `core/elm/ObdDriver.kt`)

1. **Grouped standard PIDs**: up to 6 per request (`01040C0D1149`), answers split with each
   PID's known data length (`ElmResponse.extractMultiPid`). Falls back to one PID per request
   if the car ever refuses grouped requests.
2. **Learnt answer size**: the first answer to each command tells how many CAN frames it takes;
   later requests carry that count (`2198` → `21982`), so the ELM327 returns as soon as the
   answer is complete instead of waiting out its timeout for other ECUs.
   ⚠ The count is in **frames**, not messages: `21811` returns only frame 0 of 4. It is never
   used when several ECUs answered (the count would be ambiguous), and it is forgotten after
   an error.
3. **One ECU per request, hybrid first**: at connection, `openSession` asks `7E2` then `7E0`
   which PIDs each supports (`0100`, `0120`, …) and routes every PID to the first ECU that
   has it. No interleaved answers, and the size suffix always applies.
4. **Receive filter set once**: `ATCF 7C0` + `ATCM 7C0` at init accept every diagnostic answer
   (`7C0`-`7FF`), so switching ECU costs one `ATSH` instead of `ATSH` + `ATCRA`.
5. **A fast loop that never switches ECU**: every cycle reads the dashboard group and the
   battery current, both on the hybrid ECU: 2 requests, ~140 ms.
6. **Slow work spread out**: everything else becomes a task when it is due and tasks run one
   per cycle (two when a backlog builds up; all of them on the very first cycle so the dash
   fills at once). Reading them in one burst froze the needles for ~1 s every few cycles.

| Data | Pace |
|---|---|
| Speed, rpm, throttle, load, pedal (grouped) | every cycle |
| HV current `2198` | every cycle |
| HV voltage + blocks `2181` | every 3 cycles |
| MAF `0110` (engine ECU) | every 4 cycles, **only while the petrol engine runs** |
| Other standard PIDs (SoC, temperatures…) + adapter voltage | every 12 cycles |
| MG1 / MG2 `2161` / `2162` | every 12 cycles |
| Battery temperatures `2187` | every 20 cycles |
| Fuel level `7C0 2129` | every 40 cycles (~8-10 s) |

### Results

| Version | Refresh rate |
|---|---|
| Before (one PID per request, `ATSH` + `ATCRA` per switch) | 0.25-0.86 Hz |
| Grouped + suffix + per-ECU (engine first) | 2-2.8 Hz |
| Hybrid first + spread slow tasks | **3-5 Hz** (car parked, engine off) |

With the petrol engine running, the MAF reads cost one extra request every 4 cycles.

### The ceiling

- 2 requests × ~60 ms → **~7 Hz theoretical maximum** with this dongle.
- **Faster hardware is the only real lever left**: an OBDLink CX (BLE) answers in roughly
  15 ms per exchange — *estimate, not tested* — which would mean ~10-15 Hz with the same code.
- Ruled out: passive CAN sniffing (no traffic on the OBD port, §1), and BLE tuning (already done).

---

## 4. Fuel consumption

From the MAF sensor (`DashValues.fuelRateLh`):

```
fuel L/h = MAF (g/s) ÷ 14.7 (stoichiometric AFR) ÷ 740 (petrol, g/L) × 3600
```

- **0 when the engine is stopped** (rpm < 200), even if a stale MAF value is around.
- The 1NZ-FXE runs at stoichiometry nearly all the time, so this should be within a few %.
- **Fallback** when no MAF is available: the drop in tank level over the trip (0.5 L steps,
  only useful on long trips).
- ⚠ **To calibrate**: compare the L/100 km the app reports with real fill-ups over a few tanks.
  A constant gap can be fixed with a correction factor.

---

## 5. Trip history

Code: `shared/…/core/trip/Trip.kt` (maths, unit tested), `androidApp/…/data/trip/`
(recorder + storage), `androidApp/…/ui/trips/` (screen + charts).

### Recording rules (`TripRecorder`)

- The **first live frame** after connecting opens a trip; **disconnection** or a lost link
  closes it. Fed by the tablet dashboard **and** the Android Auto service; never by demo mode.
- **Autosave every 30 s**: a crash or a killed app loses at most 30 s.
- **5 min without frames** (car parked, dongle asleep) → the next frame starts a new trip.
- Trips **under 200 m and under 5 min** are dropped (reconnection blips, idling parked).

### What is computed (`TripAccumulator`)

- Distance: speed integrated over time (trapezoid). A gap in the data counts at most 5 s.
- Moving time (≥ 3 km/h), **EV time and EV distance** (moving with the engine stopped),
  engine-on time, max speed, average speed while moving.
- Fuel used (MAF or tank, see §4) → L/100 km once the trip is ≥ 0.5 km.
- Battery: SoC start / end / min / max, kWh drawn and kWh recovered, max power and max regen.
- Max coolant and battery temperatures, average outside temperature.
- Chart points about once a second (speed, kW, SoC, rpm, fuel rate); halved in density when a
  trip exceeds 3600 points, so long trips stay small.

### Storage (`TripStore`)

Private app storage, `files/trips/`, plain JSON, written to a temp file then renamed:

- `<id>.stats.json`: the summary (read for the list and the totals)
- `<id>.points.json`: chart points `[t, speed, kw, soc, rpm, fuelRate]` (read when a trip opens)

`<id>` is the start time in ms. Inspect them on a debug build:

```bash
adb shell run-as com.moudjane.toyotadash ls files/trips
adb shell run-as com.moudjane.toyotadash cat files/trips/<id>.stats.json
```

### Screen

Opened from **TRAJETS** on the dashboard (shows "TRAJET x km" while recording) or the
**Trajets** button on the connect screen.

- **Left**: trips grouped by day, the trip in progress on top.
- **Overview**: total km, driving time, average L/100, electric share, fuel burned, energy
  recovered, average trip; km per day (14 days); consumption per trip vs average; records
  (longest, most economical, most electric — tap to open).
- **One trip**: distance, L/100 (with its source), average / max speed, % EV; time split
  (electric / petrol / stopped); charts for speed (green bands = EV), battery SoC, battery
  power (drawn / recovered), petrol flow; details table; delete (with confirmation).

---

## 6. Dev workflow on the car

### Setup that works

- The app runs on an **Android phone in the car**, reachable by **wireless ADB** from the Mac,
  connected to the BLE dongle. Install, logcat and screenshots work live while driving.
- Reinstalling restarts the app; it reconnects to the last dongle by itself.
- The head unit itself has no ADB (see the project notes).

```bash
./gradlew :androidApp:assembleDebug
adb install -r androidApp/build/outputs/apk/debug/androidApp-debug.apk
adb shell am start -n com.moudjane.toyotadash/.MainActivity
adb exec-out screencap -p > screen.png
```

### Debug launch options (debug builds)

```bash
adb shell am start -n com.moudjane.toyotadash/.MainActivity --ez demo true         # simulated drive
adb shell am start -n com.moudjane.toyotadash/.MainActivity --ez fakedongles true  # fake scan results
adb shell am start -n com.moudjane.toyotadash/.MainActivity --ez faketrips true    # 14 fake trips
adb shell am start -n com.moudjane.toyotadash/.MainActivity --ez trips true        # open the trips screen
```

Use `faketrips` on an **emulator**, not the phone: the fake trips go into the real history.

### Log tags

| Tag | What |
|---|---|
| `ObdPoll` | refresh rate, every 2 s (debug level) |
| `TripRecorder` | trip started / closed (km, duration) |
| `ObdBridge` | debug TCP bridge |
| `BluetoothGatt` | `onConnectionUpdated … interval=` → negotiated BLE interval (× 1.25 ms) |

```bash
adb logcat -s ObdPoll:D TripRecorder:I
```

### Probing the car

The dongle accepts **one connection only**: while the dashboard is connected, the debug TCP
bridge (`127.0.0.1:35000`) cannot reach it. The method used for everything in this document:

1. Add a temporary probe inside the polling loop (e.g. a list of `header → command` pairs sent
   once at cycle N, raw answer + elapsed time logged with `android.util.Log`).
2. Build, install, wait for the app to reconnect, read logcat.
3. Remove the probe.

Useful ELM327 commands: `ATH1` (show CAN IDs, untangles multi-ECU answers), `ATCRA` (reset the
receive filter), `ATMA` (passive monitor; any character stops it), `ATRV` (battery voltage seen
by the dongle).

---

## 7. Open points

- Fuel gauge scale (A / 2) to confirm at a fill-up.
- MAF-based consumption to calibrate against real fill-ups.
- Refresh rate to measure while driving with the petrol engine on.
- Drive-mode mapping (`car_driving_mode` from the head unit) still assumed.
- An OBDLink CX would be the next step for speed.
