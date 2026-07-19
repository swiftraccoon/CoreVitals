# CoreVitals

<img src="CoreVitals-iOS.png" width="340" align="right" alt="CoreVitals dashboard showing live heart rate, HRV, core body temperature, sensor connections, and Apple Health write count">

Continuous heart rate, HRV, and core body temperature logging into Apple Health,
from a **Polar H10** chest strap and a **greenTEG CORE** temperature sensor —
24 hours a day, unattended.

- **Per-minute samples in Apple Health**: mean heart rate, SDNN, and core body
  temperature, aggregated over wall-clock-aligned 60-second windows so they sit
  comparably next to Apple Watch data (~4,300 samples/day instead of 86,400).
- **Raw beat-to-beat series preserved** via `HKHeartbeatSeriesBuilder` (rotated
  before the 1000-beat builder cap, gaps flagged) — so RMSSD and frequency-domain
  metrics stay recomputable forever, even though HealthKit can only store SDNN.
- **Artifact-filtered HRV**: every RR interval passes a physiological gate and a
  median-of-accepted deviation gate with a self-consistency escape, so a missed
  beat can't inflate SDNN and a sprint start can't deadlock acceptance.
- **Accuracy feedback loop**: the H10's live heart rate is relayed into the CORE's
  CoreTemp Control Point (OpCode `0x13`), which improves the sensor's
  core-temperature estimate — with the sensor's result codes surfaced, never
  assumed.
- **Quality-gated writes**: temperature only reaches Health when the sensor's own
  confidence is ≥ Fair; heart rate is discarded whenever the strap reports no skin
  contact; every sample carries true device attribution and audit metadata.

## How it stays continuous

Three mechanisms, each load-bearing:

1. **AccessorySetupKit pairing** — from iOS 26, only ASK-paired apps are relaunched
   by Bluetooth state restoration after the system evicts them (Apple TN3115). The
   app never scans; it holds scoped access to exactly the two sensors you pick.
2. **A pending `connect()` that is never cancelled** — iOS fires it the moment a
   sensor returns to range, even with the app suspended.
3. **A `CBCentralManager` built synchronously at process launch** — background
   relaunches create no UI, so anything deferred to view lifecycle would never run.

Force-quitting the app (or rebooting without reopening it) stops logging — an iOS
platform rule no app can work around.

## Requirements

- iPhone on iOS 18+ (iOS 26+ for the post-eviction relaunch guarantee)
- Polar H10 (any recent firmware; wet the electrodes)
- greenTEG CORE with firmware supporting BLE spec V2.2+ (July 2024) for the
  heart-rate relay — older firmware still logs temperature, and the app tells you
  the relay was rejected
- Xcode 16+, [XcodeGen](https://github.com/yonaskolb/XcodeGen)

## Building

```bash
brew install xcodegen

# Machine-local signing (gitignored):
cat > project.local.yml << 'EOF'
targets:
  CoreVitals:
    settings:
      base:
        DEVELOPMENT_TEAM: YOUR_TEAM_ID
EOF

xcodegen generate
open CoreVitals.xcodeproj
```

All parsing, filtering, statistics, and windowing live in `CoreVitalsKit`, a
pure-Foundation package with fast tests that run on macOS — no simulator, no
hardware:

```bash
swift test                                    # 65 tests, sub-second
xcodebuild -scheme CoreVitals \
  -destination 'platform=iOS Simulator,name=iPhone 16' test
```

The app target is a thin shell holding the impure edges: CoreBluetooth,
HealthKit, AccessorySetupKit, SwiftUI.

## Operational notes

- Don't run the vendor apps (CORE, Polar Flow) alongside CoreVitals: two writers
  produce duplicate Health samples, and two clients fight over the CORE's
  external-heart-rate input. The H10 also ships allowing a single BLE connection
  (a second can be enabled in Polar Flow).
- Core temperature appears in Health a few minutes after the CORE goes on skin —
  the sensor's quality rating has to warm up to Fair first. That's the gate
  working, not a bug.
- RMSSD is displayed live but never written: HealthKit has no type for it. The
  stored beat series keeps it recomputable.

## License

[MIT](LICENSE)
