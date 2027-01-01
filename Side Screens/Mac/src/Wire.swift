import CryptoKit
import Foundation

/// The exact bytes both computers agree on. See "Link Bytes.md". No network and no files here, so it can be checked on its own.
enum Wire {
    static let version: UInt8 = 1
    static func text(_ s: String) -> Data { Data(s.utf8) }
    static func hash(_ parts: Data...) -> Data { var h = SHA256(); parts.forEach { h.update(data: $0) }; return Data(h.finalize()) }
    static func random() -> Data { var g = SystemRandomNumberGenerator(); return Data((0..<32).map { _ in UInt8.random(in: 0...255, using: &g) }) }
    static func length(_ n: Int) -> Data { withUnsafeBytes(of: UInt32(n).bigEndian) { Data($0) } }

    static func commit(pc: Data, rand: Data) -> Data { hash(text("macwindow/1 commit"), pc, rand) }
    static func pair(commit: Data, mac: Data, macRand: Data, pc: Data, pcRand: Data) -> Data { hash(text("macwindow/1 pair"), commit, mac, macRand, pc, pcRand) }
    static func number(_ p: Data) -> String {
        String(format: "%06llu", hash(text("macwindow/1 number"), p).prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } % 1_000_000)
    }
    static func connect(_ one: Data, _ two: Data) -> Data { hash(text("macwindow/1 connect"), one, two) }

    /// What each side signs. The role is part of it, so nobody can send a signature back to its maker.
    static func pairProof(_ who: String, _ p: Data) -> Data { text("macwindow/1 pair \(who)") + p }
    static func connectProof(_ who: String, _ t: Data, pc: Data, mac: Data) -> Data { text("macwindow/1 connect \(who)") + t + pc + mac }
    static func check(_ sig: Data, _ message: Data, by key: Data) -> Bool {
        guard let k = try? P256.Signing.PublicKey(rawRepresentation: key), let s = try? P256.Signing.ECDSASignature(rawRepresentation: sig) else { return false }
        return k.isValidSignature(s, for: message)
    }

    static func keys(_ mine: P256.KeyAgreement.PrivateKey, _ theirs: Data, _ t: Data) -> (toMac: Box, toPC: Box)? {
        guard let k = try? P256.KeyAgreement.PublicKey(rawRepresentation: theirs), let z = try? mine.sharedSecretFromKeyAgreement(with: k) else { return nil }
        let all = z.hkdfDerivedSymmetricKey(using: SHA256.self, salt: t, sharedInfo: text("macwindow/1 keys"), outputByteCount: 64).withUnsafeBytes { Data($0) }
        return (Box(all.prefix(32)), Box(all.suffix(32)))
    }

    /// A received file name, made safe the same way on both computers ("Sharing" in "Link Bytes.md").
    static func safeName(_ name: String) -> String {
        let all = name.unicodeScalars
        var s = String(all.lastIndex { $0 == "/" || $0 == "\\" }.map { all[all.index(after: $0)...] } ?? all[...])
        let hidden: [ClosedRange<UInt32>] = [0...0x1f, 0x7f...0x9f, 0x200b...0x200f, 0x202a...0x202e, 0x2060...0x2069, 0xfeff...0xfeff]
        var u = String.UnicodeScalarView()
        for c in s.unicodeScalars where !hidden.contains(where: { $0.contains(c.value) }) { u.append("<>:\"|?*".unicodeScalars.contains(c) ? "_" : c) }
        s = String(u)
        while s.unicodeScalars.first == " " { s.unicodeScalars.removeFirst() }
        while let l = s.unicodeScalars.last, l == " " || l == "." { s.unicodeScalars.removeLast() }
        if s.isEmpty { s = "file" }
        let stem = String(s.unicodeScalars.prefix { $0 != "." }).uppercased(), st = Array(stem.unicodeScalars)
        if ["CON", "PRN", "AUX", "NUL"].contains(stem) || (st.count == 4 && ["COM", "LPT"].contains(String(String.UnicodeScalarView(st.prefix(3)))) && ("1"..."9").contains(st[3])) { s = "_" + s }
        if s.utf8.count > 200 {
            func cut(_ t: String, _ n: Int) -> String { var o = String.UnicodeScalarView(); for c in t.unicodeScalars { if String(o).utf8.count + String(c).utf8.count > n { break }; o.append(c) }; return String(o) }
            if let dot = s.unicodeScalars.lastIndex(of: "."), dot != s.unicodeScalars.startIndex, String(s.unicodeScalars[dot...]).utf8.count <= 20 {
                let ext = String(s.unicodeScalars[dot...]); s = cut(String(s.unicodeScalars[..<dot]), 200 - ext.utf8.count) + ext
            } else { s = cut(s, 200) }
        }
        return s
    }
    /// The name for the n-th file of that name in a folder: "clip.mov", "clip (2).mov", ...
    static func numbered(_ name: String, _ n: Int) -> String {
        guard n > 1 else { return name }
        if let dot = name.unicodeScalars.lastIndex(of: "."), dot != name.unicodeScalars.startIndex {
            return String(name.unicodeScalars[..<dot]) + " (\(n))" + String(name.unicodeScalars[dot...])
        }
        return name + " (\(n))"
    }

    /// One direction of the encrypted link. Each message has its own number, so a repeat, a gap or a changed byte can't be opened.
    struct Box {
        private let key: SymmetricKey
        private var count: UInt64 = 0
        init<D: DataProtocol>(_ k: D) { key = SymmetricKey(data: Data(k)) }
        private func nonce() -> AES.GCM.Nonce { try! AES.GCM.Nonce(data: Data(count: 4) + withUnsafeBytes(of: count.bigEndian) { Data($0) }) }

        /// The whole frame, length included.
        mutating func seal(_ m: Data) -> Data? {
            let l = length(m.count + 16)
            guard count < .max, let b = try? AES.GCM.seal(m, using: key, nonce: nonce(), authenticating: l) else { return nil }
            count += 1
            var out = Data(capacity: m.count + 20); out.append(l); out.append(b.ciphertext); out.append(b.tag); return out
        }
        mutating func open(_ body: Data) -> Data? {
            guard count < .max, body.count > 16, let b = try? AES.GCM.SealedBox(nonce: nonce(), ciphertext: body.dropLast(16), tag: body.suffix(16)),
                  let m = try? AES.GCM.open(b, using: key, authenticating: length(body.count)) else { return nil }
            count += 1; return m
        }
    }
}
