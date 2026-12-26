import Foundation
import Observation
import simd

#if canImport(CoreBluetooth)
@preconcurrency import CoreBluetooth

/// Standard & OpenKinetic BLE GATT UUIDs enabling any compatible strap, watch, or DIY IMU band.
public enum OpenKineticBLEUUIDs {
 /// Standard Bluetooth SIG Heart Rate Service (Polar H10, Verity Sense, Garmin HRM, etc.).
    public static var heartRateService: CBUUID { CBUUID(string: "180D") }
    public static var heartRateMeasurement: CBUUID { CBUUID(string: "2A37") }

 /// OpenMotra / OpenKinetic Open BLE IMU Service Specification (128-bit custom UUID).
 /// Any ESP32 / nRF52 / Bangle.js / Movesense bridge implementing this characteristic streams directly into OpenMotra.
 /// Packet layout (28 bytes little-endian Float32 x 6 + UInt32 timestampMs):
 /// [ax, ay, az (g), gx, gy, gz (rad/s), timestamp_ms]
    public static var openKineticIMUService: CBUUID { CBUUID(string: "0000F0A0-4F50-454E-4D4F-545241494D55") }
    public static var openKineticIMUStream: CBUUID { CBUUID(string: "0000F0A1-4F50-454E-4D4F-545241494D55") }
 /// Open Polar Measurement Data (PMD) Service (Polar H10, Verity Sense, OH1) for 50–200 Hz raw IMU streaming.
    public static var polarPMDService: CBUUID { CBUUID(string: PolarPMDDecoder.pmdServiceUUIDString) }
    public static var polarPMDControlPoint: CBUUID { CBUUID(string: PolarPMDDecoder.pmdControlPointUUIDString) }
    public static var polarPMDData: CBUUID { CBUUID(string: PolarPMDDecoder.pmdDataUUIDString) }
}

/// Discovered BLE wearable summary exposed to the UI.
public struct DiscoveredBLEDevice: Identifiable, Sendable, Hashable {
    public let id: UUID
    public let name: String
    public let rssi: Int
    public let supportsHeartRate: Bool
    public let supportsOpenKineticIMU: Bool
    public let supportsPolarPMD: Bool

    public init(
        id: UUID,
        name: String,
        rssi: Int,
        supportsHeartRate: Bool,
        supportsOpenKineticIMU: Bool,
        supportsPolarPMD: Bool = false
    ) {
        self.id = id
        self.name = name
        self.rssi = rssi
        self.supportsHeartRate = supportsHeartRate
        self.supportsOpenKineticIMU = supportsOpenKineticIMU
        self.supportsPolarPMD = supportsPolarPMD
    }
}

/// Decodes standard BLE Heart Rate Measurement (0x2A37) and OpenKinetic 28-byte IMU packets.
public enum OpenKineticBLEPacketDecoder {
 /// Parses Bluetooth SIG Heart Rate Measurement characteristic payload per GATT spec.
    public static func decodeHeartRateBPM(_ data: Data) -> Double? {
        BluetoothHeartRateDecoder.decodeHeartRateWithRR(data)?.bpm
    }

 /// Parses a 28-byte OpenKinetic IMU notification packet:
 /// 6 x Float32 little-endian (ax, ay, az in g; gx, gy, gz in rad/s) + UInt32 timestampMs.
    public static func decodeOpenKineticIMU(
        _ data: Data,
        placement: SensorPlacement = .leftWrist,
        latestHeartRateBPM: Double? = nil
    ) -> NormalizedIMUFrame? {
        guard data.count >= 28 else { return nil }
        let values: [Float] = (0..<6).map { idx in
            let offset = idx * 4
            let bits = data.subdata(in: offset..<(offset + 4)).withUnsafeBytes { $0.load(as: UInt32.self) }
            return Float(bitPattern: UInt32(littleEndian: bits))
        }
        guard values.allSatisfy(\.isFinite) else { return nil }
        let tsBits = data.subdata(in: 24..<28).withUnsafeBytes { $0.load(as: UInt32.self) }
        let timestampSeconds = Double(UInt32(littleEndian: tsBits)) / 1000.0

        return NormalizedIMUFrame(
            timestamp: timestampSeconds,
            userAccel: SIMD3(Double(values[0]), Double(values[1]), Double(values[2])),
            gravity: SIMD3(0, -1, 0),
            rotationRate: SIMD3(Double(values[3]), Double(values[4]), Double(values[5])),
            attitudeQuat: nil,
            heartRateBPM: latestHeartRateBPM,
            placement: placement
        )
    }
}

/// CoreBluetooth manager that discovers and connects to generic BLE HR straps and OpenKinetic IMU wearables.
@MainActor
@Observable
public final class BLEWearableScanner: NSObject {
    public private(set) var state: WearableConnectionState = .disconnected
    public private(set) var discoveredDevices: [DiscoveredBLEDevice] = []
    public private(set) var connectedDevice: DiscoveredBLEDevice?
    public private(set) var liveHeartRateBPM: Double?
    public private(set) var liveRMSSDMs: Double?

    @ObservationIgnored private var centralManager: CBCentralManager?
    @ObservationIgnored private var peripheralsByID: [UUID: CBPeripheral] = [:]
    @ObservationIgnored private var activePeripheral: CBPeripheral?
    @ObservationIgnored private var activePlacement: SensorPlacement = .leftWrist
    @ObservationIgnored private var frameContinuation: AsyncStream<NormalizedIMUFrame>.Continuation?
    @ObservationIgnored private var recentRRIntervalsMs: [Double] = []
    @ObservationIgnored private var polarControlPointChar: CBCharacteristic?
    @ObservationIgnored private var polarNotifyingCharUUIDs: Set<CBUUID> = []
    @ObservationIgnored private var polarACCStartSent: Bool = false
    @ObservationIgnored private var polarGravityTracker = PolarPMDGravityTracker()

    public override init() {
        super.init()
    }

    public func makeFrameStream() -> AsyncStream<NormalizedIMUFrame> {
        AsyncStream { continuation in
            self.frameContinuation = continuation
        }
    }

    public func startScanning() {
        if centralManager == nil {
            centralManager = CBCentralManager(delegate: self, queue: .main)
        }
        guard let central = centralManager else { return }
        if central.state == .poweredOn {
            state = .scanning
            discoveredDevices.removeAll()
            central.scanForPeripherals(
                withServices: [
                    OpenKineticBLEUUIDs.heartRateService,
                    OpenKineticBLEUUIDs.openKineticIMUService,
                    OpenKineticBLEUUIDs.polarPMDService,
                ],
                options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
            )
        } else {
            state = .unavailable
        }
    }

    public func stopScanning() {
        centralManager?.stopScan()
        if connectedDevice == nil {
            state = .disconnected
        }
    }

    public func connect(to device: DiscoveredBLEDevice, placement: SensorPlacement = .leftWrist) {
        guard let peripheral = peripheralsByID[device.id], let central = centralManager else { return }
        activePlacement = placement
        activePeripheral = peripheral
        peripheral.delegate = self
        state = .connecting
        central.stopScan()
        central.connect(peripheral, options: nil)
    }

    public func disconnect() {
        if let peripheral = activePeripheral {
            if let cp = polarControlPointChar, cp.properties.contains(.writeWithoutResponse) {
                peripheral.writeValue(PolarPMDDecoder.buildStopAccelerometerCommand(), for: cp, type: .withoutResponse)
            }
            centralManager?.cancelPeripheralConnection(peripheral)
        }
        resetActiveConnectionState()
    }

    private func resetActiveConnectionState() {
        activePeripheral = nil
        polarControlPointChar = nil
        polarNotifyingCharUUIDs.removeAll()
        polarACCStartSent = false
        polarGravityTracker.reset()
        connectedDevice = nil
        liveHeartRateBPM = nil
        liveRMSSDMs = nil
        recentRRIntervalsMs.removeAll()
        state = .disconnected
    }
}

extension BLEWearableScanner: CBCentralManagerDelegate {
    nonisolated public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let cbState = central.state
        Task { @MainActor in
            if cbState == .poweredOn {
                if self.state == .unavailable || self.state == .scanning {
                    self.startScanning()
                }
            } else {
                self.state = .unavailable
            }
        }
    }

    nonisolated public func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let id = peripheral.identifier
        let name = peripheral.name ?? (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? "Unnamed BLE Wearable"
        let rssiVal = RSSI.intValue
        let services = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]) ?? []
        let hasHR = services.contains(OpenKineticBLEUUIDs.heartRateService)
        let hasIMU = services.contains(OpenKineticBLEUUIDs.openKineticIMUService)
        let hasPolarPMD = services.contains(OpenKineticBLEUUIDs.polarPMDService)
            || name.lowercased().contains("polar")

        Task { @MainActor in
            self.peripheralsByID[id] = peripheral
            let item = DiscoveredBLEDevice(
                id: id,
                name: name,
                rssi: rssiVal,
                supportsHeartRate: hasHR,
                supportsOpenKineticIMU: hasIMU,
                supportsPolarPMD: hasPolarPMD
            )
            if let existing = self.discoveredDevices.firstIndex(where: { $0.id == id }) {
                self.discoveredDevices[existing] = item
            } else {
                self.discoveredDevices.append(item)
            }
        }
    }

    nonisolated public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        let id = peripheral.identifier
        Task { @MainActor in
            self.connectedDevice = self.discoveredDevices.first(where: { $0.id == id })
            self.state = .connected
            peripheral.discoverServices([
                OpenKineticBLEUUIDs.heartRateService,
                OpenKineticBLEUUIDs.openKineticIMUService,
                OpenKineticBLEUUIDs.polarPMDService,
            ])
        }
    }

    nonisolated public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            self.resetActiveConnectionState()
        }
    }
}

extension BLEWearableScanner: CBPeripheralDelegate {
    nonisolated public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let services = peripheral.services else { return }
        for service in services {
            if service.uuid == OpenKineticBLEUUIDs.heartRateService {
                peripheral.discoverCharacteristics([OpenKineticBLEUUIDs.heartRateMeasurement], for: service)
            } else if service.uuid == OpenKineticBLEUUIDs.openKineticIMUService {
                peripheral.discoverCharacteristics([OpenKineticBLEUUIDs.openKineticIMUStream], for: service)
            } else if service.uuid == OpenKineticBLEUUIDs.polarPMDService {
                peripheral.discoverCharacteristics(
                    [OpenKineticBLEUUIDs.polarPMDControlPoint, OpenKineticBLEUUIDs.polarPMDData],
                    for: service
                )
            }
        }
    }

    nonisolated public func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        guard let chars = service.characteristics else { return }
        for char in chars {
            if char.uuid == OpenKineticBLEUUIDs.heartRateMeasurement
                || char.uuid == OpenKineticBLEUUIDs.openKineticIMUStream
                || char.uuid == OpenKineticBLEUUIDs.polarPMDData
                || char.uuid == OpenKineticBLEUUIDs.polarPMDControlPoint {
                peripheral.setNotifyValue(true, for: char)
            }
            if char.uuid == OpenKineticBLEUUIDs.polarPMDControlPoint {
                Task { @MainActor in
                    self.polarControlPointChar = char
                }
            }
        }
        Task { @MainActor in
            self.state = .streaming
        }
    }

    nonisolated public func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard error == nil, characteristic.isNotifying else { return }
        let uuid = characteristic.uuid
        Task { @MainActor in
            guard self.activePeripheral?.identifier == peripheral.identifier else { return }
            if uuid == OpenKineticBLEUUIDs.polarPMDControlPoint || uuid == OpenKineticBLEUUIDs.polarPMDData {
                self.polarNotifyingCharUUIDs.insert(uuid)
                if !self.polarACCStartSent,
                   self.polarNotifyingCharUUIDs.contains(OpenKineticBLEUUIDs.polarPMDControlPoint),
                   self.polarNotifyingCharUUIDs.contains(OpenKineticBLEUUIDs.polarPMDData),
                   let cp = self.polarControlPointChar {
                    self.polarACCStartSent = true
                    let startCmd = PolarPMDDecoder.buildStartAccelerometerCommand(sampleRateHz: 50, resolutionBits: 16, rangeG: 8)
                    peripheral.writeValue(startCmd, for: cp, type: .withResponse)
                }
            }
        }
    }

    nonisolated public func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard let data = characteristic.value else { return }
        let uuid = characteristic.uuid
        Task { @MainActor in
            if uuid == OpenKineticBLEUUIDs.heartRateMeasurement {
                if let packet = BluetoothHeartRateDecoder.decodeHeartRateWithRR(data) {
                    self.liveHeartRateBPM = packet.bpm
                    if !packet.rrIntervalsMs.isEmpty {
                        self.recentRRIntervalsMs.append(contentsOf: packet.rrIntervalsMs)
                        if self.recentRRIntervalsMs.count > 64 {
                            self.recentRRIntervalsMs.removeFirst(self.recentRRIntervalsMs.count - 64)
                        }
                        self.liveRMSSDMs = BluetoothHeartRateDecoder.computeRMSSD(rrIntervalsMs: self.recentRRIntervalsMs)
                    }
                }
            } else if uuid == OpenKineticBLEUUIDs.openKineticIMUStream {
                if let frame = OpenKineticBLEPacketDecoder.decodeOpenKineticIMU(
                    data,
                    placement: self.activePlacement,
                    latestHeartRateBPM: self.liveHeartRateBPM
                ) {
                    self.frameContinuation?.yield(frame)
                }
            } else if uuid == OpenKineticBLEUUIDs.polarPMDData {
                let frames = PolarPMDDecoder.decodeAccelerometerData(
                    data,
                    sampleRateHz: 50.0,
                    placement: self.activePlacement == .leftWrist ? .chest : self.activePlacement,
                    latestHeartRateBPM: self.liveHeartRateBPM,
                    gravityTracker: &self.polarGravityTracker
                )
                for frame in frames {
                    self.frameContinuation?.yield(frame)
                }
            }
        }
    }
}
#endif
