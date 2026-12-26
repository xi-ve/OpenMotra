# OpenKinetic BLE IMU GATT Specification (v1.0)

OpenMotra is **hardware-agnostic**. Any wearable (Polar/Garmin HR straps, Movesense sensors, Bangle.js, PineTime, or an $8 DIY ESP32/nRF52 wrist or barbell sensor) can stream real-time motion and heart rate directly into OpenMotra without proprietary hardware lock-in.

## 1. Standard Heart Rate (Works Out of the Box)
- **Service UUID:** `0x180D` (Bluetooth SIG Heart Rate Service)
- **Characteristic UUID:** `0x2A37` (Heart Rate Measurement, Notify)
- Supported by Polar H10, Polar Verity Sense, Garmin HRM-Pro/Dual, Wahoo TICKR, Coospo, and most BLE HR straps.

## 2. OpenKinetic Real-Time IMU Stream Service
- **Service UUID:** `0000F0A0-4F50-454E-4D4F-545241494D55` (`OPENMOTRAIMU`)
- **Characteristic UUID:** `0000F0A1-4F50-454E-4D4F-545241494D55` (Notify, target 25–50 Hz)

### 28-Byte Binary Packet Layout (Little-Endian)
| Byte Offset | Type | Field | Units |
|---|---|---|---|
| `0..3` | `float32` | `ax` (linear user accel X) | `g` |
| `4..7` | `float32` | `ay` (linear user accel Y) | `g` |
| `8..11` | `float32` | `az` (linear user accel Z) | `g` |
| `12..15` | `float32` | `gx` (angular rate X) | `rad/s` |
| `16..19` | `float32` | `gy` (angular rate Y) | `rad/s` |
| `20..23` | `float32` | `gz` (angular rate Z) | `rad/s` |
| `24..27` | `uint32` | `timestamp_ms` (monotonic clock) | `ms` |

Decoded natively in `Packages/OpenMotraKit/Sources/WearableBridge/BLEWearableAdapter.swift` (`OpenKineticBLEPacketDecoder.decodeOpenKineticIMU`).
