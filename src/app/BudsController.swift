import Foundation
import IOBluetooth
import Combine
import AppKit
import UserNotifications

/// Owns the RFCOMM link to the earbuds and exposes their state to SwiftUI.
final class BudsController: NSObject, ObservableObject {

    enum Status: Equatable {
        case disconnected
        case connecting
        case connected

        var label: String {
            switch self {
            case .disconnected: return "Not connected"
            case .connecting:   return "Connecting…"
            case .connected:    return "Connected"
            }
        }
    }

    /// The OPPO/realme proprietary control service. Shared across the family
    /// (realme / OPPO / OnePlus), which is what makes discovery worthwhile.
    static let controlServiceUUID: [UInt8] = [
        0x00, 0x00, 0x07, 0x9A, 0xD1, 0x02, 0x11, 0xE1,
        0x9B, 0x23, 0x00, 0x02, 0x5B, 0x00, 0xA5, 0xA5,
    ]
    static let controlServiceName = "oppointeraction"

    struct Discovered: Identifiable {
        let device: IOBluetoothDevice
        let channelID: BluetoothRFCOMMChannelID
        let name: String
        var id: String { device.addressString ?? name }
    }

    static func discover() -> Discovered? { discoverAll().first }

    /// Every connected paired device advertising the control service.
    ///
    /// The RFCOMM channel comes from each device's own SDP record — it is emphatically
    /// not a constant. realme Buds Air 6 Pro publish it on 15; OnePlus Nord Buds 2r on
    /// 12, which on the realme model is the TOTA firmware-flashing channel. Matching is
    /// by UUID *or* service name, because OnePlus uses the same name under a different
    /// 128-bit UUID.
    static func discoverAll() -> [Discovered] {
        guard let devices = IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice] else {
            return []
        }
        var found: [Discovered] = []
        let uuid = IOBluetoothSDPUUID(data: Data(controlServiceUUID))

        for device in devices {
            guard device.isConnected(),
                  let records = device.services as? [IOBluetoothSDPServiceRecord] else { continue }

            for record in records {
                var channel: BluetoothRFCOMMChannelID = 0
                guard record.getRFCOMMChannelID(&channel) == kIOReturnSuccess else { continue }

                let matchesUUID = record.matchesUUIDArray([uuid])
                let matchesName = record.getServiceName() == controlServiceName
                guard matchesUUID || matchesName else { continue }

                found.append(Discovered(device: device,
                                        channelID: channel,
                                        name: device.name ?? "Earbuds"))
                break  // one control channel per device
            }
        }
        return found
    }

    @Published private(set) var status: Status = .disconnected
    /// Name of whichever supported device we found, shown in the panel header.
    @Published private(set) var deviceName = "Earbuds"
    /// All supported devices currently connected, for the picker.
    @Published private(set) var available: [Discovered] = []
    @Published private(set) var activeAddress: String?

    private static let preferredKey = "preferredDeviceAddress"
    @Published private(set) var battery = BatteryLevels()
    @Published private(set) var firmware: String?
    @Published private(set) var lastUpdate: Date?
    @Published private(set) var bass: BassSetting?
    @Published private(set) var switches: [UInt8: Bool] = [:]
    /// Whether the buds hold a personalised noise-reduction profile.
    @Published private(set) var personalNCProfile: Bool?

    /// Result of the most recent write, driven by the buds' acknowledgement byte.
    enum Feedback: Equatable { case applied, rejected }
    @Published private(set) var feedback: Feedback?

    /// Low-battery alerts fire once per downward crossing, not on every poll.
    private let lowBatteryThreshold = 20
    private var notifiedLow: Set<String> = []
    private var notificationsReady = false
    /// Current noise mode. The buds expose no getter for this, so it is learned from
    /// their change notifications and remembered between launches.
    @Published var mode: NoiseMode? {
        didSet {
            guard let mode, mode != oldValue else { return }
            UserDefaults.standard.set(Int(mode.rawValue), forKey: "lastNoiseMode")
        }
    }

    private var channel: IOBluetoothRFCOMMChannel?
    private var rxBuffer: [UInt8] = []
    private var transferId: UInt8 = 0
    private var pollTimer: Timer?
    private var reconnectWork: DispatchWorkItem?

    override init() {
        super.init()
        if let saved = UserDefaults.standard.object(forKey: "lastNoiseMode") as? Int,
           let m = NoiseMode(rawValue: UInt8(saved)) {
            mode = m
        }
        UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .sound]) { [weak self] granted, _ in
                DispatchQueue.main.async { self?.notificationsReady = granted }
            }
    }

    // MARK: Feedback

    private func report(_ result: Feedback) {
        feedback = result
        if result == .applied {
            NSSound(named: result == .applied ? "Tink" : "Funk")?.play()
        } else {
            NSSound(named: "Funk")?.play()
            // The buds refused the write, so pull real state back rather than lying.
            refresh()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
            guard let self, self.feedback == result else { return }
            self.feedback = nil
        }
    }

    private func checkLowBattery(_ levels: BatteryLevels) {
        let buds: [(String, Int?, Bool)] = [
            ("Left", levels.left, levels.leftCharging),
            ("Right", levels.right, levels.rightCharging),
        ]
        for (name, level, charging) in buds {
            guard let level else { continue }
            if level > lowBatteryThreshold || charging {
                notifiedLow.remove(name)   // re-arm once it recovers or goes on charge
            } else if !notifiedLow.contains(name) {
                notifiedLow.insert(name)
                notify(title: "\(name) earbud low",
                       body: "\(level)% remaining on your realme Buds Air 6 Pro.")
            }
        }
    }

    private func notify(title: String, body: String) {
        guard notificationsReady else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    // MARK: Connection

    func start() {
        guard status == .disconnected else { return }
        status = .connecting

        let preferred = UserDefaults.standard.string(forKey: Self.preferredKey)

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let candidates = Self.discoverAll()
            // Honour the user's pick when it's present; otherwise take what's there.
            let chosen = candidates.first { $0.id == preferred } ?? candidates.first

            DispatchQueue.main.async { self.available = candidates }

            guard let found = chosen else {
                DispatchQueue.main.async { self.handleDisconnect(retryIn: 8) }
                return
            }

            var chan: IOBluetoothRFCOMMChannel?
            var opened = false
            for _ in 0..<3 {
                if found.device.openRFCOMMChannelSync(&chan, withChannelID: found.channelID,
                                                      delegate: self) == kIOReturnSuccess, chan != nil {
                    opened = true
                    break
                }
                Thread.sleep(forTimeInterval: 1.5)
            }

            DispatchQueue.main.async {
                guard opened, let chan else { self.handleDisconnect(retryIn: 8); return }
                self.channel = chan
                self.deviceName = found.name
                self.activeAddress = found.id
                self.status = .connected
                self.refresh()
                self.pollTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
                    self?.refresh()
                }
            }
        }
    }

    /// Switches to another discovered device, remembering the choice.
    func select(_ address: String) {
        guard address != activeAddress else { return }
        UserDefaults.standard.set(address, forKey: Self.preferredKey)

        reconnectWork?.cancel()
        pollTimer?.invalidate(); pollTimer = nil
        channel?.close()
        channel = nil
        rxBuffer.removeAll()

        // State belongs to the old device — clear it rather than showing stale values.
        battery = BatteryLevels()
        switches = [:]
        bass = nil
        firmware = nil
        personalNCProfile = nil
        mode = nil
        lastUpdate = nil
        notifiedLow.removeAll()

        status = .disconnected
        start()
    }

    private func handleDisconnect(retryIn seconds: TimeInterval) {
        pollTimer?.invalidate(); pollTimer = nil
        channel = nil
        rxBuffer.removeAll()
        status = .disconnected

        reconnectWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.start() }
        reconnectWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    // MARK: Sending

    private func send(_ cmdId: UInt16, data: [UInt8] = []) {
        guard let channel else { return }
        var bytes = BudsProtocol.frame(cmdId: cmdId, transferId: transferId, data: data)
        transferId = transferId == 255 ? 0 : transferId + 1

        let count = UInt16(bytes.count)
        _ = bytes.withUnsafeMutableBytes { raw in
            channel.writeSync(raw.baseAddress, length: count)
        }
    }

    func refresh() {
        send(BudsProtocol.cmdGetBattery)
        if firmware == nil { send(BudsProtocol.cmdGetVersions) }
        if bass == nil { send(BudsProtocol.cmdGetBass) }
        send(BudsProtocol.cmdGetSwitches, data: FeatureSwitch.queryPayload)
        send(BudsProtocol.cmdGetPersonalNC)
    }

    func setSwitch(_ feature: FeatureSwitch, on: Bool) {
        switches[feature.rawValue] = on
        send(BudsProtocol.cmdSetSwitch, data: [feature.rawValue, on ? 1 : 0])
        // Read back shortly after so the UI reflects what the buds actually did.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            self?.send(BudsProtocol.cmdGetSwitches, data: FeatureSwitch.queryPayload)
        }
    }

    func setMode(_ newMode: NoiseMode) {
        mode = newMode
        send(BudsProtocol.cmdSetNoise, data: newMode.payload)
    }

    func setBass(_ value: Int) {
        guard var setting = bass else { return }
        let clamped = Swift.min(Swift.max(value, setting.min), setting.max)
        guard clamped != setting.current else { return }
        send(BudsProtocol.cmdSetBass, data: setting.payload(current: clamped))
        setting.current = clamped
        bass = setting
    }

    // MARK: Receiving

    private func handle(_ packet: BudsProtocol.Packet) {
        switch packet.baseCmd {

        case BudsProtocol.cmdGetBattery where packet.isResponse:
            // 0x8106 is `status, count, pairs…` — the same shape as the 0x0204 push
            // (`eventType, count, pairs…`), so it parses whole. Do NOT strip the
            // leading byte: that shifts count and every pair by one.
            guard packet.data.first == 0 else { return }
            if let levels = BatteryLevels.parse(packet.data) {
                battery = levels
                lastUpdate = Date()
                checkLowBattery(levels)
            }

        case BudsProtocol.cmdNotify:
            guard let event = packet.data.first else { return }
            switch event {
            case 1:  // battery push
                if let levels = BatteryLevels.parse(packet.data) {
                    battery = levels
                    lastUpdate = Date()
                    checkLowBattery(levels)
                }
            case 3:  // noise mode changed: 03 <count> <type> <mode>
                if packet.data.count >= 4, let m = NoiseMode(rawValue: packet.data[3]) {
                    mode = m
                }
            default:
                break
            }

        // Write acknowledgements: first data byte is 0 on success.
        case BudsProtocol.cmdSetNoise, BudsProtocol.cmdSetSwitch, BudsProtocol.cmdSetBass:
            guard packet.isResponse else { break }
            report(packet.data.first == 0 ? .applied : .rejected)

        case BudsProtocol.cmdGetSwitches where packet.isResponse:
            if let states = FeatureSwitch.parseStates(packet.data) {
                switches.merge(states) { _, new in new }
            }

        case BudsProtocol.cmdGetPersonalNC where packet.isResponse:
            if packet.data.count >= 2, packet.data[0] == 0 {
                personalNCProfile = packet.data[1] != 0
            }

        case BudsProtocol.cmdGetBass where packet.isResponse:
            if let setting = BassSetting.parse(packet.data) { bass = setting }

        case BudsProtocol.cmdGetVersions where packet.isResponse:
            // ASCII CSV: "<device>,<part>,<version>,..." — take the first dotted version.
            let text = String(decoding: packet.data.dropFirst(2), as: UTF8.self)
            firmware = text.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { $0.contains(".") }

        default:
            break
        }
    }
}

// MARK: - IOBluetoothRFCOMMChannelDelegate

extension BudsController: IOBluetoothRFCOMMChannelDelegate {

    func rfcommChannelData(_ rfcommChannel: IOBluetoothRFCOMMChannel!,
                           data dataPointer: UnsafeMutableRawPointer!,
                           length dataLength: Int) {
        let chunk = Array(UnsafeRawBufferPointer(start: dataPointer, count: dataLength))
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.rxBuffer.append(contentsOf: chunk)
            for packet in BudsProtocol.drainFrames(&self.rxBuffer) {
                self.handle(packet)
            }
        }
    }

    func rfcommChannelClosed(_ rfcommChannel: IOBluetoothRFCOMMChannel!) {
        DispatchQueue.main.async { [weak self] in self?.handleDisconnect(retryIn: 4) }
    }
}
