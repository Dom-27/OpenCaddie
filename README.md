# OpenCaddie

Subscription-free, standalone native iOS golf shot-tracking, GPS rangefinder, and Strokes Gained analytics app built at **$0 cost** (no paid Apple Developer account, no local Mac required, no paid APIs).

## Shot Detection Hardware Modes
1. **iPhone Microphone Mode (`AudioShotProvider`)**
   - Captures **mono 48 kHz** audio with `AVAudioSession` mode `.measurement` and options `[.mixWithOthers, .allowBluetoothA2DP]` (disables voice processing so 17–20 kHz chirps stay intact).
   - Exact Swift/`Accelerate` (`vDSP`) port of [OSSGolf/osstaglab](https://github.com/OSSGolf/osstaglab) (`ToneTracker`, `classify`, `ReadingTracker`) detecting wake tones, 6-symbol resting FSK frames, standard-club post-impact hop patterns, and putter secondary hit frames with 2–8 kHz click timing.
   - Configurable shot debounce cooldown (default `6s`).
2. **Arccos Link Gen 2 Mode (`BleLinkProvider`)**
   - `CoreBluetooth` central driver with background state restoration (`CBCentralManagerOptionRestoreIdentifierKey`).
   - Completely JSON-driven protocol config at [`Resources/link_gen2_protocol.json`](Resources/link_gen2_protocol.json) so UUIDs, write commands, and binary packet layouts can be updated in Phase 2 without rewriting BLE state machine logic.
   - Includes both an **in-app Link Gen 2 GATT Inspector & Packet Logger** and a standalone Windows script at [`tools/link_gen2_inspector.py`](tools/link_gen2_inspector.py).
3. **Manual Mode**
   - Tap to log shots, pin marks, penalties, or edit any shot's club, lie, or hole number.

## Free Data Sources (Zero API Keys)
- **Course Geometry:** OpenStreetMap via Overpass API (`golf=course`, `hole`, `tee`, `fairway`, `green`, `bunker`, `water_hazard`), cached locally as GeoJSON for full offline play.
- **Elevation / Slope:** USGS 3DEP 1m LiDAR with Open-Meteo Elevation API fallback.
- **Live Weather ("Plays Like"):** Open-Meteo Forecast API (wind, temperature, humidity, surface pressure).
- **Maps:** Apple `MapKit` hybrid satellite view (free, no key).
- **Persistence:** `SwiftData` local-first database + OSSTagLab `codebook.json` & round JSON/CSV export.

## Build & Sideload (Windows PC, Free Apple ID)
1. Push this repository to GitHub.
2. GitHub Actions (`.github/workflows/ios-build.yml`) runs on `macos-latest`:
   - Installs `XcodeGen` and generates `OpenCaddie.xcodeproj` from `project.yml`.
   - Runs `XCTest` unit tests (including 8 real OSSTagLab `.wav` fixture tests) on an available iOS Simulator.
   - Builds an unsigned `iphoneos` Release archive (`CODE_SIGNING_ALLOWED=NO`, `CODE_SIGNING_REQUIRED=NO`).
   - Packages `Payload/OpenCaddie.app` into `OpenCaddie.ipa` and uploads it as the `OpenCaddie-unsigned-ipa` artifact.
3. Download `OpenCaddie.ipa` and sideload onto your iPhone (iOS 17.0+) using **Sideloadly**, **AltStore**, or **SideStore** with a free Personal Team Apple ID.
   - No paid entitlements (Push, iCloud/CloudKit, App Groups, IAP) are enabled.

## Capturing Arccos Link Gen 2 GATT Packets (Phase 2)
### Option A — Windows Python Script
```powershell
pip install bleak
python tools/link_gen2_inspector.py --scan
python tools/link_gen2_inspector.py --address <MAC_OR_UUID> --duration 120 --out link_gen2_capture.json
```
Press the Link pin button or tap a club sensor while logging, and type labels + Enter to insert timestamped markers.

### Option B — In-App iOS Inspector
Open **Devices → Open Link Gen 2 GATT Inspector & Logger**, scan, connect, tap **Subscribe All Notify/Indicate**, press the Link pin button / tap a sensor, add markers, then tap **Generate JSON Report → Share**.

## Attribution
- Ultrasonic protocol decoder, `TagReading` state machine, and test audio fixtures in `Tests/Fixtures/osstaglab/` are adapted from [OSSGolf/osstaglab](https://github.com/OSSGolf/osstaglab) under the MIT License (see `Tests/Fixtures/osstaglab/LICENSE`).
