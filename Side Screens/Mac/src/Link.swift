import CryptoKit
import Foundation
import Network
import SystemConfiguration

/// This Mac's lasting key. It is made in the Secure Enclave and can't leave it; the saved file only works on this Mac's own chip.
final class Identity {
    private let key: SecureEnclave.P256.Signing.PrivateKey
    var publicKey: Data { key.publicKey.rawRepresentation }

    init?(file: URL, create: Bool) {
        do {
            if FileManager.default.fileExists(atPath: file.path) { key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: Data(contentsOf: file)); return }
            // Usable while the screen is locked, but only after the first login, and never on another device.
            guard create, let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, .privateKeyUsage, nil) else { return nil }
            key = try SecureEnclave.P256.Signing.PrivateKey(accessControl: access)
            try saveprivate(key.dataRepresentation, file)
        } catch { log("this Mac's key can't be used: \(error)"); return nil }
    }
    func sign(_ d: Data) -> Data? { try? key.signature(for: d).rawRepresentation }
}

func saveprivate(_ d: Data, _ file: URL) throws {
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try d.write(to: file, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
}

/// Reads one frame and refuses its length before reading the rest.
private func readFrame(_ c: NWConnection, allowed: @escaping (Int) -> Bool, _ then: @escaping (Data?) -> Void) {
    c.receive(minimumIncompleteLength: 4, maximumLength: 4) { d, _, _, _ in
        guard let d, d.count == 4 else { then(nil); return }
        let n = Int(d.reduce(UInt32(0)) { $0 << 8 | UInt32($1) })
        guard allowed(n) else { then(nil); return }
        c.receive(minimumIncompleteLength: n, maximumLength: n) { d, _, _, _ in then(d?.count == n ? Data(d!) : nil) }
    }
}

/// A proven, encrypted connection to the paired PC. Used on the main thread.
final class Channel {
    enum Kind: UInt8 { case picture = 0x10, state = 0x11, input = 0x12, ping = 0x13, pong = 0x14, clip = 0x15, offer = 0x16, answer = 0x17, data = 0x18, done = 0x19, stop = 0x1A, written = 0x1B }
    private let c: NWConnection
    private var out: Wire.Box, `in`: Wire.Box
    private var over = false, heard = Date(), timer: Timer?
    private let patience = Double(setting("silence") ?? "") ?? 15   // seconds
    var onMessage: ((Kind, Data) -> Void)?, onEnd: (() -> Void)?

    fileprivate init(_ c: NWConnection, out: Wire.Box, in i: Wire.Box) { self.c = c; self.out = out; self.in = i }

    func start() {
        c.stateUpdateHandler = { [weak self] st in switch st { case .failed, .cancelled: self?.end(); default: break } }
        read()
        // Someone in the middle could hold messages back. If the PC stays silent, let go of everything.
        let t = Timer(timeInterval: 4, repeats: true) { [weak self] _ in
            guard let self else { return }
            if Date().timeIntervalSince(self.heard) > self.patience { log("the PC went silent"); self.end() } else { self.send(.ping, Data()) }
        }
        timer = t; RunLoop.main.add(t, forMode: .common); send(.ping, Data())
    }
    func send(_ kind: Kind, _ d: Data, done: (() -> Void)? = nil) {
        var m = Data(capacity: d.count + 1); m.append(kind.rawValue); m.append(d)
        guard !over, let f = out.seal(m) else { return }
        c.send(content: f, completion: .contentProcessed { _ in done?() })
    }
    private func read() {
        readFrame(c, allowed: { (17...8_388_608).contains($0) }) { [weak self] body in
            guard let self, !self.over else { return }
            guard let body, let m = self.in.open(body), let kind = Kind(rawValue: m[m.startIndex]) else { self.end(); return }
            self.heard = Date()
            let rest = Data(m.dropFirst())
            if kind == .ping { self.send(.pong, rest.prefix(64)) } else { self.onMessage?(kind, rest) }
            self.read()
        }
    }
    func end() { guard !over else { return }; over = true; timer?.invalidate(); c.cancel(); onEnd?(); onEnd = nil; onMessage = nil }
}

/// Finds, pairs and connects the PC on the home network. Listens only when a PC is paired or the pairing window is open.
final class Link {
    enum Pairing: Equatable { case waiting, number(String), done, closed(String) }
    struct Request { let side: Int, width: Int, height: Int }

    var onPairing: ((Pairing) -> Void)?
    var onViewer: ((Channel, Request) -> Void)?
    var onNewPair: (() -> Void)?   // whoever was connected before must go
    private let keyFile: URL, pairedFile: URL, idFile: URL, port: UInt16, local: Bool   // local: tests on this Mac only
    private var me: Identity?, paired: Data?, listener: NWListener?
    private var unproven: [ObjectIdentifier: (NWConnection, String)] = [:]
    private var opened = 0, tries = 0, open = false, busy: ObjectIdentifier?, offered: Data?   // pairing
    var isPaired: Bool { paired != nil && me != nil }
    /// A PC was paired, but this Mac's key no longer works.
    var lost: Bool { paired != nil && me == nil }

    init(folder: URL, port: UInt16, local: Bool) {
        keyFile = folder.appendingPathComponent("mac_key"); pairedFile = folder.appendingPathComponent("paired_pc"); idFile = folder.appendingPathComponent("link_id")
        self.port = port; self.local = local
        me = Identity(file: keyFile, create: false)
        if let d = try? Data(contentsOf: pairedFile), (try? P256.Signing.PublicKey(rawRepresentation: d)) != nil { paired = d }
        refresh()
    }

    // MARK: finding

    private lazy var id: String = {
        if let s = try? String(contentsOf: idFile, encoding: .utf8), s.count == 32, s.allSatisfy(\.isHexDigit) { return s }
        let s = Wire.random().prefix(16).map { String(format: "%02x", $0) }.joined()
        try? saveprivate(Data(s.utf8), idFile); return s
    }()
    /// The Mac's own name is only shown while its pairing window is open.
    private var service: NWListener.Service {
        let name = open ? (SCDynamicStoreCopyComputerName(nil, nil) as String? ?? "Mac") : id
        return .init(name: name, type: "_macwindow._tcp", txtRecord: NWTXTRecord(["v": "1", "id": id]))
    }

    private func refresh() {
        guard isPaired || open else { listener?.cancel(); listener = nil; return }
        if let listener { listener.service = service; return }
        let tcp = NWProtocolTCP.Options(); tcp.noDelay = true; tcp.enableKeepalive = true; tcp.keepaliveIdle = 5; tcp.keepaliveInterval = 2; tcp.keepaliveCount = 3
        let p = NWParameters(tls: nil, tcp: tcp); p.allowLocalEndpointReuse = true
        (p.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
        if local { p.requiredInterfaceType = .loopback }
        guard let l = try? NWListener(using: p, on: NWEndpoint.Port(rawValue: port)!) else { again(); return }
        if !local { l.service = service }
        l.newConnectionHandler = { [weak self] in self?.arrived($0) }
        l.stateUpdateHandler = { [weak self, weak l] st in
            if case .ready = st { log("listening for the PC on port \(self?.port ?? 0)") }
            if case .failed(let e) = st, let self, let l, l === self.listener { log("listening failed: \(e)"); l.cancel(); self.listener = nil; self.again() }
        }
        listener = l; l.start(queue: .main)
    }
    private func again() { DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.refresh() } }

    /// Home networks only: private and link-local addresses.
    static func isHome(_ a: [UInt8]) -> Bool {
        a.count == 4 && (a[0] == 10 || a[0] == 172 && (16...31).contains(a[1]) || a[0] == 192 && a[1] == 168 || a[0] == 169 && a[1] == 254)
    }

    private func arrived(_ c: NWConnection) {
        guard case .hostPort(.ipv4(let a), _) = c.endpoint, local || Link.isHome([UInt8](a.rawValue)) else { log("refused: not from the home network"); c.cancel(); return }
        let key = ObjectIdentifier(c), from = a.rawValue.map { String($0) }.joined(separator: ".")
        guard unproven.count < 4, unproven.values.filter({ $0.1 == from }).count < 2 else { log("refused: too many connections at once"); c.cancel(); return }
        unproven[key] = (c, from)
        c.stateUpdateHandler = { [weak self] st in switch st { case .failed, .cancelled: self?.drop(c, "it left"); default: break } }
        c.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.drop(c, "no proof within 5 seconds") }
        readFrame(c, allowed: { $0 == 34 || $0 == 103 }) { [weak self] d in
            guard let self, self.waiting(c) else { return }
            guard let d, d[1] == Wire.version else { self.drop(c, "bad first message"); return }
            switch (d[0], d.count) {
            case (0x20, 34): self.pair(c, d)
            case (0x10, 103): self.connect(c, d)
            default: self.drop(c, "bad first message")
            }
        }
    }
    private func waiting(_ c: NWConnection) -> Bool { unproven[ObjectIdentifier(c)] != nil }
    /// Closes without telling the other side why. The reason is only in this Mac's log.
    private func drop(_ c: NWConnection, _ why: String) {
        guard unproven.removeValue(forKey: ObjectIdentifier(c)) != nil else { return }
        log("refused a connection: \(why)"); c.stateUpdateHandler = nil; c.cancel()
        if busy == ObjectIdentifier(c) { busy = nil; failed() }
    }
    private func send(_ c: NWConnection, _ body: Data) { c.send(content: Wire.length(body.count) + body, completion: .idempotent) }

    // MARK: connecting

    private func connect(_ c: NWConnection, _ one: Data) {
        guard let me, let paired else { drop(c, "no PC is paired"); return }
        let side = Int(one[98]), w = Int(one[99]) << 8 | Int(one[100]), h = Int(one[101]) << 8 | Int(one[102])
        guard side < 2, (480...2560).contains(w), (480...2160).contains(h) else { drop(c, "wrong side or size"); return }
        let once = P256.KeyAgreement.PrivateKey(), two = Data([0x11, Wire.version]) + once.publicKey.rawRepresentation + Wire.random(), t = Wire.connect(one, two)
        guard var (toMac, toPC) = Wire.keys(once, one.subdata(in: 2..<66), t) else { drop(c, "bad one-time key"); return }
        send(c, two)
        readFrame(c, allowed: { $0 == 145 }) { [weak self] d in
            guard let self, self.waiting(c) else { return }
            guard let d, let m = toMac.open(d), m.count == 129, m[0] == 0x01 else { self.drop(c, "the proof couldn't be opened"); return }
            // Look at the pairing again: it may have been forgotten a moment ago.
            guard self.paired == paired, m.subdata(in: 1..<65) == paired else { self.drop(c, "this PC isn't paired"); return }
            guard Wire.check(m.subdata(in: 65..<129), Wire.connectProof("pc", t, pc: paired, mac: me.publicKey), by: paired) else { self.drop(c, "wrong signature"); return }
            guard let sig = me.sign(Wire.connectProof("mac", t, pc: paired, mac: me.publicKey)), let f = toPC.seal(Data([0x02]) + sig) else { self.drop(c, "this Mac couldn't sign"); return }
            self.unproven[ObjectIdentifier(c)] = nil
            c.send(content: f, completion: .idempotent)
            self.onViewer?(Channel(c, out: toPC, in: toMac), Request(side: side, width: w, height: h))
        }
    }

    // MARK: pairing

    func openPairing() {
        if me == nil {
            // A key that no longer works is kept aside, never deleted.
            if FileManager.default.fileExists(atPath: keyFile.path) {
                try? FileManager.default.moveItem(at: keyFile, to: keyFile.deletingLastPathComponent().appendingPathComponent("mac_key unusable \(Int(Date().timeIntervalSince1970))"))
            }
            me = Identity(file: keyFile, create: true)
        }
        guard me != nil else { onPairing?(.closed("This Mac couldn't make its key.")); return }
        tries = 0; open = true; busy = nil; offered = nil; refresh()
        onPairing?(.waiting)
        close(after: 120, "Two minutes have passed.")
    }
    private func close(after s: Double, _ why: String) {
        opened += 1; let n = opened
        DispatchQueue.main.asyncAfter(deadline: .now() + s) { [weak self] in if self?.opened == n { log("pairing closed: time is up"); self?.closePairing(why) } }
    }
    func closePairing(_ why: String) {
        guard open else { return }
        open = false; opened += 1; busy = nil; offered = nil; refresh(); onPairing?(.closed(why))
    }
    private func failed() {
        guard open else { return }
        tries += 1; offered = nil
        if tries >= 3 { closePairing("Three tries didn't work. Another device on your network may be in the way.") } else { onPairing?(.waiting) }
    }

    private func pair(_ c: NWConnection, _ one: Data) {
        guard open, busy == nil, offered == nil, let me else { drop(c, "pairing isn't open"); return }
        busy = ObjectIdentifier(c)
        let commit = one.subdata(in: 2..<34), rand = Wire.random()
        send(c, Data([0x21, Wire.version]) + me.publicKey + rand)
        readFrame(c, allowed: { $0 == 161 }) { [weak self] d in
            guard let self, self.waiting(c) else { return }
            guard self.open, self.busy == ObjectIdentifier(c), let d, d[0] == 0x22 else { self.drop(c, "bad pairing message"); return }
            let pc = d.subdata(in: 1..<65), pcRand = d.subdata(in: 65..<97)
            guard Wire.commit(pc: pc, rand: pcRand) == commit else { self.drop(c, "the PC changed its values"); return }
            let p = Wire.pair(commit: commit, mac: me.publicKey, macRand: rand, pc: pc, pcRand: pcRand)
            guard Wire.check(d.subdata(in: 97..<161), Wire.pairProof("pc", p), by: pc), let sig = me.sign(Wire.pairProof("mac", p)) else { self.drop(c, "wrong pairing signature"); return }
            self.unproven[ObjectIdentifier(c)] = nil; self.busy = nil; self.offered = pc
            c.stateUpdateHandler = nil
            c.send(content: Wire.length(65) + Data([0x23]) + sig, contentContext: .finalMessage, isComplete: true, completion: .idempotent)
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { c.cancel() }
            // One monitor may show only one computer at a time, so leave time to switch over and compare.
            self.close(after: 300, "Five minutes have passed.")
            log("pairing: waiting for the person to compare the number"); self.onPairing?(.number(Wire.number(p)))
        }
    }
    /// The person compared the number on both screens.
    func answer(_ same: Bool) {
        guard open, let pc = offered else { return }
        guard same else { failed(); return }
        do { try saveprivate(pc, pairedFile) } catch { closePairing("The pairing couldn't be saved."); return }
        paired = pc; open = false; opened += 1; offered = nil; refresh(); log("paired with a PC"); onNewPair?(); onPairing?(.done)
    }
    func forget() {
        try? Data().write(to: pairedFile)   // empty first, so it is useless even if it can't be removed
        try? FileManager.default.removeItem(at: pairedFile)
        paired = nil; refresh(); log(FileManager.default.fileExists(atPath: pairedFile.path) ? "the pairing file could NOT be removed" : "pairing forgotten"); onNewPair?()
    }
}
