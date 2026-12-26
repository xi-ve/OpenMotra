<div align="center">

<img src="Apps/OpenMotraIOS/Assets.xcassets/AppIcon.appiconset/AppIcon.png" width="96" height="96" alt="OpenMotra App Icon" />

# OpenMotra

**Automatic strength tracking & rep counting for iPhone, Apple Watch, and Bluetooth wearables.**

*100% on-device. No account. No cloud. No subscription. GPLv3 open source.*

![iOS 17+](https://img.shields.io/badge/iOS-17%2B-0D1014?style=flat-square&logo=apple)
![watchOS 10+](https://img.shields.io/badge/watchOS-10%2B-0D1014?style=flat-square&logo=apple)
![License: GPLv3](https://img.shields.io/badge/License-GPLv3-F0B43C?style=flat-square)
![100% Offline](https://img.shields.io/badge/Privacy-100%25%20On--Device-34D399?style=flat-square)

</div>

---

WHOOP acquired Motra and is shutting down the standalone app on March 31, 2027. I built OpenMotra as an open-source effort to keep what worked well about Motra while extending it and changing the parts I didn't enjoy.

## iPhone Preview

<table>
  <tr>
    <td align="center" width="33%">
      <img src="docs/screenshots/ios_workout.png" alt="Workout Hub" /><br />
      <sub><b>Workout</b>: ready split hero, weekly streak &amp; templates</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/screenshots/ios_active_workout.png" alt="Active Workout" /><br />
      <sub><b>Active Workout</b>: previous sets, smart weights &amp; countdown rest</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/screenshots/ios_feed.png" alt="Workout History" /><br />
      <sub><b>History</b>: session cards &amp; worked muscle maps</sub>
    </td>
  </tr>
  <tr>
    <td align="center" width="33%">
      <img src="docs/screenshots/ios_trends.png" alt="Trends & 6-Axis Radar" /><br />
      <sub><b>Trends</b>: 6-axis muscle balance, ranges &amp; 1RM stats</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/screenshots/ios_recovery.png" alt="Muscle Recovery Map" /><br />
      <sub><b>Recovery</b>: interactive body map &amp; manual override</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/screenshots/ios_exercise_detail.png" alt="Exercise Library & Anatomy" /><br />
      <sub><b>Exercise Library</b>: 701 exercises, anatomy &amp; PRs</sub>
    </td>
  </tr>
</table>

## Apple Watch Preview

Runs standalone on your wrist: track full workouts without touching your phone, and stay live-synced whenever your iPhone is nearby.

<table>
  <tr>
    <td align="center" width="16%">
      <img src="docs/screenshots/watch_home.png" alt="Watch Weekly Overview" /><br />
      <sub><b>Weekly</b></sub>
    </td>
    <td align="center" width="16%">
      <img src="docs/screenshots/watch_detecting.png" alt="Watch Auto-Detecting" /><br />
      <sub><b>Detecting</b></sub>
    </td>
    <td align="center" width="16%">
      <img src="docs/screenshots/watch_logged.png" alt="Watch Set Logged" /><br />
      <sub><b>Auto-Logged</b></sub>
    </td>
    <td align="center" width="16%">
      <img src="docs/screenshots/watch_rest.png" alt="Watch Rest Timer" /><br />
      <sub><b>Rest Timer</b></sub>
    </td>
    <td align="center" width="16%">
      <img src="docs/screenshots/watch_metrics.png" alt="Watch Live Heart Rate Zones" /><br />
      <sub><b>HR Zones</b></sub>
    </td>
    <td align="center" width="16%">
      <img src="docs/screenshots/watch_effort.png" alt="Watch Perceived Effort" /><br />
      <sub><b>Add Effort</b></sub>
    </td>
  </tr>
</table>

---

## What It Does

- **Hands-Free Rep & Exercise Detection:** Uses bundled on-device motion models plus signal processing on Apple Watch to detect sets, identify exercises, and count reps automatically, adapting locally to your own form as you confirm or adjust sets.
- **Standalone Apple Watch App & Action Button:** Start or stop workouts with a single press using the Apple Watch Ultra Action Button (or iPhone Action Button via Shortcuts/App Intents), pause/resume with Action + Side Button, scroll weight and reps with the Digital Crown, track live heart rate zones, and stay live-synced with your iPhone.
- **Muscle Recovery & Body Maps:** Tracks per-muscle readiness from your recent training (and optional Apple Health sleep, HRV, and resting heart rate), with 1-tap manual override whenever a muscle feels fresher or more sore than estimated.
- **Offline Workout Generator & Smart Weights:** Builds Push, Pull, Legs, Upper, or Full Body sessions around your gym's actual equipment and recovered muscles, and suggests progressive working loads from your recent sets.
- **701-Exercise Library, Custom Accent & Gym Builder:** Browse and filter by muscle or equipment, pick your accent color across iPhone and Apple Watch in Settings, create custom exercises, configure multiple gyms (bar weight, available machines, weight increments), and calculate barbell plates visually.
- **Trends & Personal Records:** Track total volume, 6-axis muscle balance (`Reps`, `Sets`, `Volume`), weekly streaks, rest time charts, estimated 1RM progression, and bar-speed velocity metrics.
- **Apple Health & Open Wearables:** Two-way Apple Health sync (workouts, calories, heart rate, body metrics), Bluetooth heart rate & Polar straps, optional AirPods/pocket motion assist, and an [open BLE IMU spec](Adapters/ble-imu-spec/README.md) for DIY wearables.
- **You Own Your Data:** Import existing workout history from **Motra** (`.xlsx` / `.csv`), **Hevy**, or **Strong**, and export lossless **XLSX**, **CSV**, or **JSON** backups at any time.

## Migrating from Motra & Action Button

- **Import Motra History:** Export your workouts in Motra (`Settings > Export Workout Data`), then open OpenMotra and import the `.xlsx` or `.csv` file under **Profile & Settings > Local Data & Backup > Import Workout Data**.
- **Apple Watch Ultra Action Button:** Go to **Watch Settings > Action Button > Action: Workout > App: OpenMotra** to start and stop workouts with one press (press **Action + Side Button** to pause or resume).
- **iPhone Action Button:** Go to **iOS Settings > Action Button > Shortcut > OpenMotra > Start / Stop Workout**.

---

## Getting Started

### Requirements
- A Mac with **Xcode 16+** and **[XcodeGen](https://github.com/yonaskolb/XcodeGen)** (`brew install xcodegen`)

### Build & Run on Your iPhone and Apple Watch

1. **Clone the repository**
   ```bash
   git clone https://github.com/xi-ve/OpenMotra.git
   cd OpenMotra
   ```

2. **Set up your local Apple signing config** *(kept private and gitignored)*
   ```bash
   cp Config/LocalSigning.xcconfig.example Config/LocalSigning.xcconfig
   ```
   Open `Config/LocalSigning.xcconfig` and fill in your Apple Developer Team ID and bundle identifiers.

3. **Generate the Xcode project and open it**
   ```bash
   xcodegen generate
   open OpenMotra.xcodeproj
   ```
   Select the **`OpenMotraIOS`** scheme to build and install both the iPhone app and embedded Apple Watch app together.

<details>
<summary><b>Project Layout, Tests &amp; ML Pipeline</b></summary>

```text
OpenMotra/
├── Apps/OpenMotraIOS/         # iPhone app (SwiftUI, iOS 17+)
├── Apps/OpenMotraWatch/       # Apple Watch app (SwiftUI, watchOS 10+)
├── Apps/SharedResources/      # Bundled on-device CoreML motion models
├── Packages/OpenMotraKit/     # Shared Swift logic (motion engine, domain, wearables)
├── Adapters/ble-imu-spec/     # Open Bluetooth IMU protocol spec
├── Config/                    # Default signing config & local override template
├── Tests/Fixtures/            # Sample workout CSV & open-licensed IMU test traces
└── ml-pipeline/               # Optional PyTorch training scripts & 3D wrist IMU simulator
```

- **Run Swift tests (macOS, no device needed):**
  ```bash
  cd Packages/OpenMotraKit && swift test
  ```
- **Run the optional 3D biomechanical IMU simulator:**
  ```bash
  cd ml-pipeline && uv sync
  .venv/bin/python -m biomech_sim.server --host 127.0.0.1 --port 8765
  ```
  All bundled motion models are trained exclusively on openly licensed datasets (see [ml-pipeline/datasets/LICENSES.md](ml-pipeline/datasets/LICENSES.md)).

</details>

---

## License

Released under the **GNU General Public License v3.0**. See [LICENSE](LICENSE).
