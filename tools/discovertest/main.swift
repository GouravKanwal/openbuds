import Foundation
import IOBluetooth

let out = "/tmp/nordproto.txt"
var log = ""
let lk = NSLock()
func p(_ s: String) { lk.lock(); log += s + "\n"; lk.unlock(); try? log.write(toFile: out, atomically: true, encoding: .utf8) }
func hex(_ b: [UInt8]) -> String { b.map { String(format: "%02x", $0) }.joined(separator: " ") }

final class D: NSObject, IOBluetoothRFCOMMChannelDelegate {
    var buf: [UInt8] = []
    func rfcommChannelData(_ c: IOBluetoothRFCOMMChannel!, data ptr: UnsafeMutableRawPointer!, length n: Int) {
        buf.append(contentsOf: Array(UnsafeRawBufferPointer(start: ptr, count: n)))
        for pkt in BudsProtocol.drainFrames(&buf) {
            var line = String(format: "  RX cmd=0x%04X len=%d data=[%@]", pkt.cmdId, pkt.declaredLength, hex(pkt.data))
            if pkt.baseCmd == BudsProtocol.cmdGetBattery || pkt.baseCmd == BudsProtocol.cmdNotify,
               let b = BatteryLevels.parse(pkt.data) {
                line += "\n     >>> L=\(b.left.map(String.init) ?? "-") R=\(b.right.map(String.init) ?? "-") case=\(b.caseLevel.map(String.init) ?? "-")"
            }
            p(line)
        }
    }
}

Thread.sleep(forTimeInterval: 0.5)
guard let found = BudsController.discover(), found.name.localizedCaseInsensitiveContains("Nord") else {
    p("Nord Buds not the discovered device — is it still connected?"); exit(1)
}
p("=== \(found.name), RFCOMM channel \(found.channelID) ===")

let d = D()
var ch: IOBluetoothRFCOMMChannel?
var opened = false
for attempt in 1...5 {
    let r = found.device.openRFCOMMChannelSync(&ch, withChannelID: found.channelID, delegate: d)
    if r == kIOReturnSuccess, ch != nil { opened = true; break }
    p(String(format: "open attempt %d -> 0x%08X", attempt, UInt32(bitPattern: r)))
    let until = Date().addingTimeInterval(2.0)
    while Date() < until { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.1)) }
}
guard opened, let chan = ch else { p("could not open channel after retries"); exit(1) }
p("channel open, MTU=\(chan.getMTU())\n")

var tid: UInt8 = 0
func send(_ label: String, _ cmd: UInt16, _ data: [UInt8] = []) {
    var f = BudsProtocol.frame(cmdId: cmd, transferId: tid, data: data); tid &+= 1
    p("TX \(label) (0x\(String(format: "%04X", cmd))): \(hex(f))")
    let n = UInt16(f.count)
    _ = f.withUnsafeMutableBytes { chan.writeSync($0.baseAddress, length: n) }
    let until = Date().addingTimeInterval(2.5)
    while Date() < until { RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.1)) }
}

send("battery",   BudsProtocol.cmdGetBattery)
send("versions",  BudsProtocol.cmdGetVersions)
send("switches",  BudsProtocol.cmdGetSwitches, FeatureSwitch.queryPayload)
send("bass",      BudsProtocol.cmdGetBass)

p("\n=== done ===")
chan.close()
exit(0)
