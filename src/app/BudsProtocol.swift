import Foundation

/// Wire protocol for realme Buds Air 6 Pro over RFCOMM channel 15.
/// Frame:  aa | varint(len) | flags | 00 | <sdk packet>
/// Packet: cmdId(2,LE) | transferId(1) | dataLen(2,LE) | data
enum BudsProtocol {
    static let sof: UInt8 = 0xAA

    // MARK: Commands
    static let cmdGetBattery: UInt16   = 0x0106
    static let cmdGetVersions: UInt16  = 0x0105
    static let cmdSetNoise: UInt16     = 0x0404
    static let cmdNotify: UInt16       = 0x0204
    static let cmdGetBass: UInt16      = 0x0124
    static let cmdSetBass: UInt16      = 0x041B
    static let cmdGetSwitches: UInt16  = 0x010D
    static let cmdSetSwitch: UInt16    = 0x0403
    /// Personalised noise reduction: 0x011A reports whether a profile exists.
    /// 0x0412 sets it with a one-byte action, but that enum is unknown — writing
    /// blind risks kicking off the HearID tone sequence, so it stays unused.
    static let cmdGetPersonalNC: UInt16 = 0x011A

    // MARK: Varint (7-bit, MSB = continuation)

    static func varint(_ value: Int) -> [UInt8] {
        if value == 0 { return [0] }
        var count = 0, v = value
        while v != 0 { count += 1; v >>= 7 }
        var out = [UInt8](repeating: 0, count: count)
        v = value
        for i in 0..<count {
            out[i] = (i == count - 1) ? UInt8(v & 0x7F) : UInt8((v & 0x7F) | 0x80)
            v >>= 7
        }
        return out
    }

    static func decodeVarint(_ bytes: [UInt8], at start: Int) -> (value: Int, size: Int)? {
        var value = 0, shift = 0, i = 0
        while start + i < bytes.count {
            let c = bytes[start + i]
            value |= Int(c & 0x7F) << (shift * 7)
            i += 1; shift += 1
            if c & 0x80 == 0 { return (value, i) }
        }
        return nil
    }

    // MARK: Encoding

    static func frame(cmdId: UInt16, transferId: UInt8, data: [UInt8] = []) -> [UInt8] {
        var sdk: [UInt8] = [
            UInt8(cmdId & 0xFF), UInt8((cmdId >> 8) & 0xFF),
            transferId,
            UInt8(data.count & 0xFF), UInt8((data.count >> 8) & 0xFF),
        ]
        sdk.append(contentsOf: data)
        return [sof] + varint(sdk.count + 2) + [0x00, 0x00] + sdk
    }

    // MARK: Decoding

    struct Packet {
        let cmdId: UInt16
        let transferId: UInt8
        let declaredLength: Int
        let data: [UInt8]
        var isResponse: Bool { cmdId & 0x8000 != 0 }
        var baseCmd: UInt16 { cmdId & 0x7FFF }
    }

    static func parsePacket(_ sdk: [UInt8]) -> Packet? {
        guard sdk.count >= 5 else { return nil }
        let cmd = UInt16(sdk[0]) | (UInt16(sdk[1]) << 8)
        let len = Int(sdk[3]) | (Int(sdk[4]) << 8)
        let body = Array(sdk.dropFirst(5))
        // Honour the declared length when present; some responses carry trailing bytes.
        let data = len <= body.count ? Array(body.prefix(len)) : body
        return Packet(cmdId: cmd, transferId: sdk[2], declaredLength: len, data: data)
    }

    /// Pulls every complete frame out of `buffer`, leaving any partial tail behind.
    static func drainFrames(_ buffer: inout [UInt8]) -> [Packet] {
        var packets: [Packet] = []
        while buffer.count >= 4 {
            guard buffer[0] == sof else { buffer.removeFirst(); continue }
            guard let (lenField, lenSize) = decodeVarint(buffer, at: 1) else { break }
            let total = 1 + lenSize + lenField
            guard buffer.count >= total else { break }

            let frame = Array(buffer[0..<total])
            buffer.removeFirst(total)

            let sdkStart = 1 + lenSize + 2
            guard total > sdkStart else { continue }
            if let pkt = parsePacket(Array(frame[sdkStart...])) { packets.append(pkt) }
        }
        return packets
    }
}

/// Noise-control mode. Values confirmed on hardware by listening — the constants in
/// realme Link's ItemFactory describe the long-press cycle bitmask and do NOT match these.
enum NoiseMode: UInt8, CaseIterable, Identifiable {
    case off          = 1
    case transparency = 2
    case cancellation = 4

    var id: UInt8 { rawValue }

    var title: String {
        switch self {
        case .off:          return "Off"
        case .transparency: return "Transparency"
        case .cancellation: return "Noise Cancelling"
        }
    }

    var shortTitle: String {
        switch self {
        case .off:          return "Off"
        case .transparency: return "Aware"
        case .cancellation: return "ANC"
        }
    }

    var symbol: String {
        switch self {
        case .off:          return "speaker.wave.2"
        case .transparency: return "ear"
        case .cancellation: return "waveform.slash"
        }
    }

    /// Payload for 0x0404: [deviceAction = 1 (set current mode), type = 1, value]
    var payload: [UInt8] { [0x01, 0x01, rawValue] }
}

/// On/off features carried by 0x0403 / 0x010D as {featureType, status} pairs.
enum FeatureSwitch: UInt8, CaseIterable, Identifiable {
    /// Confirmed by toggling in realme Link and diffing the reported switch states.
    case gameMode = 6
    /// From `setHighQualitySound` in TLHeadsetConnectionImp — not yet confirmed by ear.
    case hiDefSound = 24
    /// From `set3DSoundEffect` — confirmed working.
    case spatialAudio = 27
    /// From `setControlWindNoise` — a uniquely-named call site, so high confidence.
    case windNoise = 26
    /// From `setDynamicLowSound`. Best candidate for realme Link's "volume enhancer",
    /// but the naming is ambiguous — confirm by diffing against the phone app.
    case volumeEnhancer = 29
    /// From `setDoubleConnect` — multipoint. Device list is readable via 0x0112.
    case dualConnection = 17
    /// From `setPowerSavingMode`.
    case powerSaving = 5

    var id: UInt8 { rawValue }

    var title: String {
        switch self {
        case .gameMode:       return "Game Mode"
        case .hiDefSound:     return "Hi-Def Sound"
        case .spatialAudio:   return "3D Sound Effect"
        case .windNoise:      return "Wind Noise Reduction"
        case .volumeEnhancer: return "Volume Enhancer"
        case .dualConnection: return "Dual Connection"
        case .powerSaving:    return "Power Saving"
        }
    }

    var subtitle: String {
        switch self {
        case .gameMode:       return "Low latency"
        case .hiDefSound:     return "Higher bitrate codec"
        case .spatialAudio:   return "Spatial effect"
        case .windNoise:      return "Cuts wind rumble"
        case .volumeEnhancer: return "Dynamic low sound"
        case .dualConnection: return "Two devices at once"
        case .powerSaving:    return "Extends battery life"
        }
    }

    var symbol: String {
        switch self {
        case .gameMode:       return "gamecontroller"
        case .hiDefSound:     return "waveform.badge.plus"
        case .spatialAudio:   return "rotate.3d"
        case .windNoise:      return "wind"
        case .volumeEnhancer: return "speaker.plus"
        case .dualConnection: return "link"
        case .powerSaving:    return "leaf"
        }
    }

    /// All feature types realme Link polls, used for the bulk status query.
    static let allQueried: [UInt8] = [7, 6, 4, 5, 11, 8, 17, 19, 24, 9, 26, 12, 29, 27, 54, 38]

    /// 0x010D payload: [count, type...]
    static var queryPayload: [UInt8] { [UInt8(allQueried.count)] + allQueried }

    /// 0x810D body: status, count, then (type, status) pairs.
    static func parseStates(_ data: [UInt8]) -> [UInt8: Bool]? {
        guard data.count >= 2, data[0] == 0 else { return nil }
        var states: [UInt8: Bool] = [:]
        for i in 0..<Int(data[1]) {
            let o = 2 + i * 2
            guard o + 1 < data.count else { break }
            let type = data[o]
            if type != 0 { states[type] = data[o + 1] != 0 }
        }
        return states
    }
}

/// Dynamic bass. The buds report their own range, so we never hard-code bounds.
/// Values are signed bytes — a stock reading is min −5, max +5.
struct BassSetting: Equatable {
    var min: Int
    var max: Int
    var current: Int

    /// 0x8124 body: status, min, max, current [, type]
    static func parse(_ data: [UInt8]) -> BassSetting? {
        guard data.count >= 4, data[0] == 0 else { return nil }
        return BassSetting(min: Int(Int8(bitPattern: data[1])),
                           max: Int(Int8(bitPattern: data[2])),
                           current: Int(Int8(bitPattern: data[3])))
    }

    /// 0x041B payload: [min, max, current]
    func payload(current value: Int) -> [UInt8] {
        [UInt8(bitPattern: Int8(min)),
         UInt8(bitPattern: Int8(max)),
         UInt8(bitPattern: Int8(value))]
    }
}

struct BatteryLevels: Equatable {
    var left: Int?
    var right: Int?
    var caseLevel: Int?
    var leftCharging = false
    var rightCharging = false
    var caseCharging = false

    /// Battery TLV: eventType/status, count, then (slot, value) pairs.
    /// slot 1 = left, 2 = right, 3 = case.
    ///
    /// Per `BatteryInfo`, the value byte packs two fields: the low 7 bits are the
    /// percentage and bit 7 is a charging flag. Masking matters — a charging bud at
    /// 40% arrives as 0xA8, which would read as 168% unmasked.
    ///
    /// A level of 0 means "no reading" rather than empty; the case reports 0 whenever
    /// the buds are out of it, since they can only relay its charge while docked.
    static func parse(_ body: [UInt8]) -> BatteryLevels? {
        guard body.count >= 2 else { return nil }
        let count = Int(body[1])
        var levels = BatteryLevels()
        for i in 0..<count {
            let o = 2 + i * 2
            guard o + 1 < body.count else { break }
            let raw = body[o + 1]
            let percent = Int(raw & 0x7F)
            let charging = (raw & 0x80) != 0
            let level: Int? = percent > 0 ? percent : nil
            switch body[o] {
            case 1: levels.left = level;      levels.leftCharging = charging
            case 2: levels.right = level;     levels.rightCharging = charging
            case 3: levels.caseLevel = level; levels.caseCharging = charging
            default: break
            }
        }
        return levels
    }
}
