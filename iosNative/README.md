# ToyotaDash for iPhone (native)

Pure Swift version of ToyotaDash: SwiftUI with Liquid Glass, iOS 26.1+. No Kotlin, no CarPlay.
It talks to the same BLE ELM327 dongle as the Android app and ports its OBD logic
(see [../docs/OBD2.md](../docs/OBD2.md)).

| Folder | What |
|---|---|
| `ToyotaDash/OBD/` | CoreBluetooth link, ELM327 driver (actor), response parsing, PIDs, polling loop |
| `ToyotaDash/Trips/` | Trip maths, SwiftData model, recorder |
| `ToyotaDash/App/` | App entry point, `AppModel` (connection, live values, demo) |
| `ToyotaDash/UI/` | Dashboard (portrait + landscape cockpit), trips + Swift Charts, settings |
| `ToyotaDashTests/` | Swift Testing: parsing, formulas on real car frames, polling, trip maths |

## Build

Requirements: Xcode 26+ and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```bash
cd iosNative
xcodegen
open ToyotaDash.xcodeproj
```

Pick your team in *Signing & Capabilities* to run it on an iPhone. Tests: `⌘U` in Xcode.

The simulator has no Bluetooth. Launch arguments (Edit Scheme › Run › Arguments):

| Argument | Effect |
|---|---|
| `-demo` | simulated drive |
| `-fakeTrips` | replaces the history with 14 generated trips |
| `-tab trips` / `-tab settings` | opens that tab |
| `-openTrip YES` | opens the latest trip |
