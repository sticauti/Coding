import CryptoKit
import Foundation

/// Proves to the PC that this is the paired Mac, and checks that the other side is the paired PC.
/// The Mac's private key lives in the Secure Enclave. The saved file is only usable by this Mac's own chip.
final class Trust {
    private let mine: SecureEnclave.P256.Signing.PrivateKey
    private let theirs: P256.Signing.PublicKey
    var publicKey: String { mine.publicKey.rawRepresentation.base64EncodedString() }

    init?(folder: URL, pcKey: String) {
        guard let raw = Data(base64Encoded: pcKey), raw.count == 64, let pc = try? P256.Signing.PublicKey(rawRepresentation: raw) else { log("the PC's public key is missing or wrong"); return nil }
        theirs = pc
        let file = folder.appendingPathComponent("mac_key")
        do {
            if FileManager.default.fileExists(atPath: file.path) {
                mine = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: Data(contentsOf: file))
            } else {
                // Usable while the screen is locked, but only after the first login, and never on another device.
                guard let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, .privateKeyUsage, nil) else { return nil }
                mine = try SecureEnclave.P256.Signing.PrivateKey(accessControl: access)
                try mine.dataRepresentation.write(to: file, options: .withoutOverwriting)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            }
        } catch { log("the Mac's key can't be used: \(error)"); return nil }
    }

    struct Hello {
        let mine: String, theirs: String, side: String, w: Int, h: Int
        func text(_ who: String) -> Data { Data("mac-side-screens/2|\(who)|\(theirs)|\(mine)|\(side)|\(w)|\(h)".utf8) }
    }
    static func nonce() -> String { var g = SystemRandomNumberGenerator(); return Data((0..<32).map { _ in UInt8.random(in: 0...255, using: &g) }).base64EncodedString() }
    static func isNonce(_ s: String) -> Bool { s.utf8.count == 44 && Data(base64Encoded: s)?.count == 32 }

    func sign(_ h: Hello) -> String? { try? mine.signature(for: h.text("mac")).rawRepresentation.base64EncodedString() }
    func check(_ sig: String, _ h: Hello) -> Bool {
        guard let d = Data(base64Encoded: sig), d.count == 64, let s = try? P256.Signing.ECDSASignature(rawRepresentation: d) else { return false }
        return theirs.isValidSignature(s, for: h.text("pc"))
    }
}

/// Asks Tailscale which device an address belongs to right now, and compares its permanent id.
func isPC(_ ip: String, node: String, then: @escaping (Bool) -> Void) {
    DispatchQueue.global(qos: .userInteractive).async {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: ["/usr/local/bin/tailscale", "/opt/homebrew/bin/tailscale", "/Applications/Tailscale.app/Contents/MacOS/Tailscale"].first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/false")
        p.arguments = ["whois", "--json", ip]
        p.standardOutput = out; p.standardError = FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        var ok = false
        if (try? p.run()) != nil {
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) { if p.isRunning { p.terminate() } }
            let d = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
            let n = (try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["Node"] as? [String: Any]
            ok = p.terminationStatus == 0 && !node.isEmpty && n?["StableID"] as? String == node
        }
        DispatchQueue.main.async { then(ok) }
    }
}
