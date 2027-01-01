// Checks Wire.swift against the shared test values, the same file the PC app is checked with.
import CryptoKit
import Foundation
let v = try! JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))) as! [String: String]
func b(_ k: String) -> Data { let s = Array(v[k]!); return Data(stride(from: 0, to: s.count, by: 2).map { UInt8(String(s[$0...$0 + 1]), radix: 16)! }) }
var bad = 0; func ok(_ n: String, _ c: Bool) { if !c { bad += 1 }; print(c ? "ok  " : "FAIL", n) }
let commit = Wire.commit(pc: b("pc_public"), rand: b("pc_random")), p = Wire.pair(commit: commit, mac: b("mac_public"), macRand: b("mac_random"), pc: b("pc_public"), pcRand: b("pc_random"))
ok("commitment, pairing hash, number", commit == b("commit") && p == b("pair_P") && Wire.number(p) == v["number"])
ok("pairing signatures", Wire.check(b("pair_sig_pc"), Wire.pairProof("pc", p), by: b("pc_public")) && Wire.check(b("pair_sig_mac"), Wire.pairProof("mac", p), by: b("mac_public")))
ok("a signature from the other role is refused", !Wire.check(b("pair_sig_mac"), Wire.pairProof("pc", p), by: b("mac_public")))
let t = Wire.connect(b("body1_side_right_1270x1360"), b("body2")); ok("connection hash", t == b("connect_T"))
var (toMac, toPC) = Wire.keys(try! .init(rawRepresentation: b("mac_one_private")), b("body1_side_right_1270x1360").subdata(in: 2..<66), t)!
let m3 = toMac.open(b("frame3").dropFirst(4)); ok("frame 3 opens", m3 == b("message3_plain"))
ok("frame 4 is identical", toPC.seal(b("message4_plain")) == b("frame4"))
ok("PC proof", Wire.check(m3!.subdata(in: 65..<129), Wire.connectProof("pc", t, pc: b("pc_public"), mac: b("mac_public")), by: b("pc_public")))
ok("Mac proof", Wire.check(b("message4_plain").dropFirst(), Wire.connectProof("mac", t, pc: b("pc_public"), mac: b("mac_public")), by: b("mac_public")))
ok("frame 3 again is refused", toMac.open(b("frame3").dropFirst(4)) == nil); ok("frame 5 opens after it", toMac.open(b("frame5_pc_counter_1").dropFirst(4)) == b("message5_plain"))
ok("a point off the curve is refused", Wire.keys(.init(), Data(repeating: 7, count: 64), t) == nil && !Wire.check(b("pair_sig_pc"), p, by: Data(count: 64)))
// sharing messages follow message 4 on the Mac -> PC side
var mac2 = Wire.keys(try! .init(rawRepresentation: b("mac_one_private")), b("body1_side_right_1270x1360").subdata(in: 2..<66), t)!.toPC
_ = mac2.seal(b("message4_plain"))
let shares = ["clip", "offer", "data", "done"]
ok("sharing frames are identical", shares.enumerated().allSatisfy { mac2.seal(b("share_\($1)_plain")) == b("share_\($1)_frame_mac_counter_\($0 + 1)") })
let offer = try? JSONSerialization.jsonObject(with: b("share_offer_plain").dropFirst()) as? [String: Any]
ok("offer reads, data and done match", (offer?["files"] as? [[String: Any]])?.first?["size"] as? Int == 5 && b("share_done_plain").dropFirst(5) == Wire.hash(b("share_data_plain").dropFirst(5)))
let names = v["name_cases"]!.split(separator: "\n", omittingEmptySubsequences: false).map { $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) }
for c in names where Wire.safeName(c[0]) != c[1] { print("  name \(c[0].debugDescription) became \(Wire.safeName(c[0]).debugDescription), not \(c[1].debugDescription)") }
ok("names made safe (\(names.count) cases)", names.allSatisfy { Wire.safeName($0[0]) == $0[1] })
let numbered = v["numbered_cases"]!.split(separator: "\n").map { $0.split(separator: "\t").map(String.init) }
ok("numbered names", numbered.allSatisfy { Wire.numbered($0[0], Int($0[1])!) == $0[2] })
print(bad == 0 ? "ALL OK" : "\(bad) FAILED"); exit(bad == 0 ? 0 : 1)
