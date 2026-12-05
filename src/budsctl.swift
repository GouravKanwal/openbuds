import Foundation
import IOBluetooth

// realme Buds Air 6 Pro control-channel prober.
// Read-only: sends 0x01xx "get" polls and dumps every decoded response.

let outPath = ProcessInfo.processInfo.environment["BUDSCTL_OUT"]
    ?? "/tmp/budsctl-result.txt"
// Set BUDSCTL_ADDR to your own device, e.g. "aa-bb-cc-dd-ee-ff".
let addr = ProcessInfo.processInfo.environment["BUDSCTL_ADDR"] ?? ""
let channelID: BluetoothRFCOMMChannelID = 15

let lock = NSLock()
var log = ""
func p(_ s: String) {
    lock.lock(); log += s + "\n"; lock.unlock()
    try? log.write(toFile: outPath, atomically: true, encoding: .utf8)
}
func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined(separator: " ") }

// MARK: - Framing

/// 7-bit varint, MSB = continuation (mirrors OPPOv1Wrapper.o()).
func varint(_ value: Int) -> [UInt8] {
    if value == 0 { return [0] }
    var n = 0, v = value
    while v != 0 { n += 1; v >>= 7 }
    var out = [UInt8](repeating: 0, count: n)
    v = value
    for i in 0..<n {
        out[i] = (i == n - 1) ? UInt8(v & 0x7F) : UInt8((v & 0x7F) | 0x80)
        v >>= 7
    }
    return out
}

func decodeVarint(_ b: [UInt8], _ start: Int) -> (value: Int, size: Int)? {
    var value = 0, shift = 0, i = 0
    while start + i < b.count {
        let c = b[start + i]
        value |= Int(c & 0x7F) << (shift * 7)
        i += 1; shift += 1
        if c & 0x80 == 0 { return (value, i) }
    }
    return nil
}

var transferId: UInt8 = 0
func nextTransferId() -> UInt8 {
    let t = transferId
    transferId = transferId == 255 ? 0 : transferId + 1
    return t
}

/// SDK packet: cmdId(2,LE) | transferId(1) | dataLen(2,LE) | data
/// Frame:      aa | varint(len) | flags | 00 | <sdk packet>
func buildFrame(cmdId: UInt16, data: [UInt8] = []) -> [UInt8] {
    var sdk: [UInt8] = []
    sdk.append(UInt8(cmdId & 0xFF))
    sdk.append(UInt8((cmdId >> 8) & 0xFF))
    sdk.append(nextTransferId())
    sdk.append(UInt8(data.count & 0xFF))
    sdk.append(UInt8((data.count >> 8) & 0xFF))
    sdk.append(contentsOf: data)

    let lenField = sdk.count + 2          // + flags byte + zero byte
    return [0xAA] + varint(lenField) + [0x00, 0x00] + sdk
}

struct SDKPacket {
    let cmdId: UInt16
    let transferId: UInt8
    let dataLen: Int
    let data: [UInt8]
    var isResponse: Bool { cmdId & 0x8000 != 0 }
    var baseCmd: UInt16 { cmdId & 0x7FFF }
}

func parseSDK(_ b: [UInt8]) -> SDKPacket? {
    guard b.count >= 5 else { return nil }
    let cmd = UInt16(b[0]) | (UInt16(b[1]) << 8)
    let len = Int(b[3]) | (Int(b[4]) << 8)
    return SDKPacket(cmdId: cmd, transferId: b[2], dataLen: len,
                     data: Array(b.dropFirst(5)))
}

func describe(_ pkt: SDKPacket) -> String {
    var s = String(format: "cmd=0x%04X", pkt.cmdId)
    if pkt.isResponse { s += String(format: " (response to 0x%04X)", pkt.baseCmd) }
    s += " tid=\(pkt.transferId) len=\(pkt.dataLen) data=[\(hex(pkt.data))]"

    // Unsolicited notification push: eventType, count, (id, value) * count
    if pkt.baseCmd == 0x0204, pkt.data.count >= 2 {
        let event = pkt.data[0], count = Int(pkt.data[1])
        if event == 1 {
            var parts: [String] = []
            let names = [1: "left", 2: "right", 3: "case"]
            for i in 0..<count {
                let o = 2 + i * 2
                guard o + 1 < pkt.data.count else { break }
                let slot = Int(pkt.data[o])
                parts.append("\(names[slot] ?? "slot\(slot)")=\(pkt.data[o + 1])%")
            }
            s += "\n      >>> BATTERY: " + parts.joined(separator: "  ")
        } else {
            s += "\n      >>> notification eventType=\(event) count=\(count)"
        }
    }
    return s
}

// MARK: - Channel

final class Delegate: NSObject, IOBluetoothRFCOMMChannelDelegate {
    var rx: [UInt8] = []

    func rfcommChannelData(_ ch: IOBluetoothRFCOMMChannel!,
                           data ptr: UnsafeMutableRawPointer!, length n: Int) {
        rx.append(contentsOf: Array(UnsafeRawBufferPointer(start: ptr, count: n)))
        drain()
    }

    func drain() {
        while rx.count >= 4 {
            guard rx[0] == 0xAA else { rx.removeFirst(); continue }
            guard let (lenField, lenSize) = decodeVarint(rx, 1) else { return }
            let total = 1 + lenSize + lenField
            guard rx.count >= total else { return }

            let frame = Array(rx[0..<total])
            rx.removeFirst(total)

            let sdkStart = 1 + lenSize + 2
            guard total > sdkStart else { continue }
            let sdkBytes = Array(frame[sdkStart...])
            p("  RX frame: \(hex(frame))")
            if let pkt = parseSDK(sdkBytes) { p("      \(describe(pkt))") }
        }
    }

    func rfcommChannelClosed(_ ch: IOBluetoothRFCOMMChannel!) { p("!! channel closed by remote") }
}

// MARK: - Main

p("=== budsctl: opening RFCOMM \(channelID) on \(addr) ===")
guard let dev = IOBluetoothDevice(addressString: addr) else { p("ERROR: no device"); exit(1) }

p("device: \(dev.name ?? "?") connected=\(dev.isConnected())")

let delegate = Delegate()
var chanOpt: IOBluetoothRFCOMMChannel?
var opened = false
for attempt in 1...4 {
    let r = dev.openRFCOMMChannelSync(&chanOpt, withChannelID: channelID, delegate: delegate)
    if r == kIOReturnSuccess, chanOpt != nil { opened = true; break }
    p(String(format: "open attempt %d failed: IOReturn=0x%08X", attempt, UInt32(bitPattern: r)))
    let until = Date().addingTimeInterval(2.0)
    while Date() < until { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.1)) }
}
guard opened, let chan = chanOpt else {
    p("ERROR: could not open channel after retries"); exit(1)
}
p("channel open, MTU=\(chan.getMTU())")

func send(_ label: String, cmdId: UInt16, data: [UInt8] = []) {
    var frame = buildFrame(cmdId: cmdId, data: data)
    p(String(format: "\nTX %@ (0x%04X): %@", label, cmdId, hex(frame)))
    let n = UInt16(frame.count)
    let r = frame.withUnsafeMutableBytes { raw in
        chan.writeSync(raw.baseAddress, length: n)
    }
    if r != kIOReturnSuccess { p("   write failed: \(r)") }
    let gap = Double(ProcessInfo.processInfo.environment["BUDSCTL_GAP"] ?? "") ?? 2.5
    let until = Date().addingTimeInterval(gap)
    while Date() < until { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.1)) }
}

// Commands come from BUDSCTL_CMDS as "cmdHex:dataHex,cmdHex:dataHex".
// e.g. "0106:,012A:01"  -> poll battery, then poll ANC level with param 01
func parseHexBytes(_ s: String) -> [UInt8] {
    var out: [UInt8] = []
    var it = Array(s.replacingOccurrences(of: " ", with: ""))
    var i = 0
    while i + 1 < it.count {
        if let b = UInt8(String([it[i], it[i + 1]]), radix: 16) { out.append(b) }
        i += 2
    }
    return out
}

// Optional lead-in so a listener can get ready before the first change.
if let lead = Double(ProcessInfo.processInfo.environment["BUDSCTL_LEADIN"] ?? "") {
    p("--- lead-in \(lead)s ---")
    let until = Date().addingTimeInterval(lead)
    while Date() < until { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.2)) }
}

let script = ProcessInfo.processInfo.environment["BUDSCTL_CMDS"] ?? "0106:"
for entry in script.split(separator: ",") {
    let parts = entry.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
    guard let cmd = UInt16(parts[0].trimmingCharacters(in: .whitespaces), radix: 16) else { continue }
    let data = parts.count > 1 ? parseHexBytes(String(parts[1])) : []
    send(String(format: "cmd 0x%04X", cmd), cmdId: cmd, data: data)
}

p("\n--- idle listen 8s ---")
let until = Date().addingTimeInterval(8)
while Date() < until { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.2)) }

p("\n=== done ===")
chan.close()
exit(0)
