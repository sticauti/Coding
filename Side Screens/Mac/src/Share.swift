import AppKit
import CryptoKit

/// Copied text, copied files and dropped files, shared with the PC over its proven channel. See "Sharing" in "Link Bytes.md".
/// Used on the main thread. Files are read and written on their own queue, so input and pictures never wait for the disk.
/// The log never holds text, file names or paths.
final class Share {
    static let piece = 262_144, ahead = 4, mostFiles = 1000, mostText = 8_000_000, spare: Int64 = 1 << 30
    private static let privateTypes: Set<String> = ["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"]
    private let io = DispatchQueue(label: "side.files", qos: .utility)
    let board: NSPasteboard, drag: NSPasteboard, downloads: URL
    private var seen: Int, timer: Timer?, pressed = 0, nextID: UInt32 = 0
    private var sending: [Key: Outgoing] = [:], getting: [Key: Incoming] = [:]
    var onChange: (() -> Void)?

    /// Copies go through this window only. Drops go through the window they happened on.
    var channel: Channel? {
        didSet {
            guard channel !== oldValue else { return }
            seen = board.changeCount   // only what is copied from now on
            timer?.invalidate(); timer = nil
            guard channel != nil else { return }
            let t = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in self?.look() }
            timer = t; RunLoop.main.add(t, forMode: .common)
        }
    }

    init(board: NSPasteboard, drag: NSPasteboard, downloads: URL) {
        self.board = board; self.drag = drag; self.downloads = downloads; seen = board.changeCount
    }

    struct Key: Hashable { let channel: ObjectIdentifier, id: UInt32 }
    private static func id(_ n: UInt32) -> Data { withUnsafeBytes(of: n.bigEndian) { Data($0) } }
    private static func id(_ d: Data) -> UInt32? { d.count >= 4 ? d.prefix(4).reduce(0) { $0 << 8 | UInt32($1) } : nil }
    private func json(_ o: Any) -> Data { (try? JSONSerialization.data(withJSONObject: o)) ?? Data() }

    /// What the menu shows while files are on their way.
    var status: String? {
        func line(_ verb: String, _ n: Int, _ done: Int64, _ all: Int64) -> String {
            "\(verb) \(n) \(n == 1 ? "file" : "files"): \(all > 0 ? Int(Double(done) / Double(all) * 100) : 100)%"
        }
        var out: [String] = []
        let s = sending.values.filter { $0.go }, g = Array(getting.values)
        if !s.isEmpty { out.append(line("Sending", s.reduce(0) { $0 + $1.files.count }, s.reduce(0) { $0 + $1.sent }, s.reduce(0) { $0 + $1.total })) }
        if !g.isEmpty { out.append(line("Receiving", g.reduce(0) { $0 + $1.files.count }, g.reduce(0) { $0 + $1.received }, g.reduce(0) { $0 + $1.total })) }
        return out.isEmpty ? nil : out.joined(separator: ", ")
    }

    // MARK: copying on the Mac

    private func look() {
        guard board.changeCount != seen else { return }
        seen = board.changeCount
        guard let c = channel else { return }
        let types = Set((board.types ?? []).map(\.rawValue))
        guard types.isDisjoint(with: Share.privateTypes) else { log("share: a private copy was not sent"); return }
        stopCopies()
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            offer(urls, drop: false, on: c)
        } else if let t = board.string(forType: .string) {
            let d = Data(t.replacingOccurrences(of: "\r\n", with: "\n").utf8)
            guard d.count <= Share.mostText else { log("share: copied text too long to send (\(d.count) bytes)"); return }
            c.send(.clip, d); log("share: sent copied text, \(d.count) bytes")
        }
    }

    /// A newer copy on either computer replaces copies still on their way.
    private func stopCopies() {
        for (k, o) in sending where !o.drop { stopSending(k, tell: true) }
        for (k, i) in getting where !i.drop { stopGetting(k, tell: true) }
    }

    // MARK: dragging out of a Mac window

    /// The PC's button went down: remember the drag board, so a drag that starts now can be told apart from an old one.
    func press() { pressed = drag.changeCount }
    /// Files dragged since the press, if any.
    func dragged() -> [URL]? {
        guard drag.changeCount != pressed, let u = drag.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !u.isEmpty else { return nil }
        pressed = drag.changeCount
        return u
    }

    // MARK: sending

    final class Outgoing {
        let id: UInt32, drop: Bool, channel: Channel, files: [(url: URL, size: Int64)], total: Int64
        var go = false, over = false, waiting = 0, sent: Int64 = 0
        // used on the file queue only
        private var index = 0, handle: FileHandle?, left: Int64 = 0, hash = SHA256()
        init(_ id: UInt32, _ drop: Bool, _ c: Channel, _ f: [(URL, Int64)]) { self.id = id; self.drop = drop; channel = c; files = f; total = f.reduce(0) { $0 + $1.1 } }
        enum Piece { case data(Data), done(Data), end, fault }
        func read() -> Piece {
            guard index < files.count else { return .end }
            if handle == nil {
                guard let h = try? FileHandle(forReadingFrom: files[index].url) else { return .fault }
                handle = h; left = files[index].size; hash = SHA256()
            }
            if left == 0 {
                // A file that grew since the offer has changed: its end wouldn't match.
                if let more = try? handle?.read(upToCount: 1), !more.isEmpty { close(); return .fault }
                close(); index += 1; return .done(Data(hash.finalize()))
            }
            guard let d = try? handle?.read(upToCount: Int(min(Int64(Share.piece), left))), !d.isEmpty else { close(); return .fault }
            left -= Int64(d.count); hash.update(data: d); return .data(d)
        }
        func close() { try? handle?.close(); handle = nil }
    }

    func offer(_ urls: [URL], drop: Bool, on c: Channel) {
        io.async {
            var files: [(URL, Int64)] = [], skipped = 0
            for u in urls.prefix(Share.mostFiles) {
                guard let v = try? u.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), v.isRegularFile == true, let n = v.fileSize else { skipped += 1; continue }
                files.append((u, Int64(n)))
            }
            DispatchQueue.main.async { [self] in
                if skipped > 0 { log("share: \(skipped) folders or unreadable items left out") }
                guard !files.isEmpty else { return }
                nextID &+= 1; if nextID == 0 { nextID = 1 }
                let o = Outgoing(nextID, drop, c, files), k = Key(channel: ObjectIdentifier(c), id: o.id)
                sending[k] = o
                c.send(.offer, json(["id": o.id, "drop": drop, "files": files.map { ["name": $0.0.lastPathComponent, "size": $0.1] }] as [String: Any]))
                log("share: offered \(files.count) files, \(o.total) bytes\(drop ? ", dropped" : "")")
            }
        }
    }

    private func answered(_ m: [String: Any], _ c: Channel) {
        guard let n = (m["id"] as? NSNumber)?.uint32Value, let go = m["go"] as? Bool else { return }
        let k = Key(channel: ObjectIdentifier(c), id: n)
        guard let o = sending[k] else { return }
        if !go { log("share: the PC \(o.go ? "stopped" : "declined") a transfer"); stopSending(k, tell: false); return }
        guard !o.go else { return }
        o.go = true; log("share: sending"); pump(k); onChange?()
    }

    /// Keeps up to four pieces on their way. Each one read from disk goes out in order, between pictures.
    private func pump(_ k: Key) {
        guard let o = sending[k], o.go, !o.over else { return }
        while o.waiting < Share.ahead {
            o.waiting += 1
            io.async {
                let p = o.read()
                DispatchQueue.main.async { [self] in
                    guard !o.over else { return }
                    switch p {
                    case .data(let d): o.channel.send(.data, Share.id(o.id) + d); o.sent += Int64(d.count)   // room again once the PC says it is written
                    case .done(let h): o.waiting -= 1; o.channel.send(.done, Share.id(o.id) + h); pump(k)
                    case .end: o.over = true; sending[k] = nil; log("share: sent \(o.files.count) files"); onChange?()
                    case .fault: log("share: a file changed or couldn't be read, transfer stopped"); stopSending(k, tell: true)
                    }
                }
            }
        }
    }

    private func stopSending(_ k: Key, tell: Bool) {
        guard let o = sending.removeValue(forKey: k) else { return }
        o.over = true; if tell { o.channel.send(.stop, Share.id(o.id)) }
        io.async { o.close() }
        onChange?()
    }

    // MARK: receiving

    final class Incoming {
        let id: UInt32, drop: Bool, channel: Channel, files: [(name: String, size: Int64)], total: Int64, folder: URL, count: Int
        var received: Int64 = 0
        // used on the file queue only
        private var index = 0, handle: FileHandle?, temp: URL?, got: Int64 = 0, hash = SHA256()
        private(set) var saved: [URL] = []
        init(_ id: UInt32, _ drop: Bool, _ c: Channel, _ f: [(String, Int64)], _ folder: URL, _ count: Int) {
            self.id = id; self.drop = drop; channel = c; files = f; total = f.reduce(0) { $0 &+ $1.1 }; self.folder = folder; self.count = count
        }
        struct Fault: Error {}
        private func open() throws {
            guard handle == nil else { return }
            guard index < files.count else { throw Fault() }
            let t = folder.appendingPathComponent(".\(UUID().uuidString).sidescreens-part")
            guard FileManager.default.createFile(atPath: t.path, contents: nil), let h = try? FileHandle(forWritingTo: t) else { throw Fault() }
            temp = t; handle = h; got = 0; hash = SHA256()
        }
        func write(_ d: Data) throws {
            try open()
            guard got + Int64(d.count) <= files[index].size else { throw Fault() }
            try handle!.write(contentsOf: d); hash.update(data: d); got += Int64(d.count)
        }
        /// True once the last file is in place.
        func done(_ h: Data) throws -> Bool {
            try open()
            guard got == files[index].size, Data(hash.finalize()) == h, let t = temp else { throw Fault() }
            try handle!.close(); handle = nil
            let name = Wire.safeName(files[index].name)
            for n in 1... {
                let to = folder.appendingPathComponent(Wire.numbered(name, n))
                do { try FileManager.default.moveItem(at: t, to: to); saved.append(to); break }   // never over an existing file
                catch { if n >= 10_000 || !FileManager.default.fileExists(atPath: to.path) { throw Fault() } }
            }
            temp = nil; index += 1
            return index == files.count
        }
        func abandon() { try? handle?.close(); handle = nil; if let t = temp { try? FileManager.default.removeItem(at: t) }; temp = nil }
    }

    private func offered(_ m: [String: Any], _ c: Channel) {
        guard let n = (m["id"] as? NSNumber)?.uint32Value else { return }
        let drop = m["drop"] as? Bool ?? false, k = Key(channel: ObjectIdentifier(c), id: n)
        // Both PC windows offer each copy; only the sharing window's is taken.
        if !drop && c !== channel { return }
        let list = (m["files"] as? [[String: Any]] ?? []).compactMap { f -> (String, Int64)? in
            guard let name = f["name"] as? String, let s = (f["size"] as? NSNumber)?.int64Value, s >= 0 else { return nil }; return (name, s)
        }
        let no = { (why: String) in log("share: declined an offer: \(why)"); c.send(.answer, self.json(["id": n, "go": false])) }
        guard getting[k] == nil, !list.isEmpty, list.count == (m["files"] as? [Any])?.count, list.count <= Share.mostFiles else { no("not a valid list"); return }
        var total: Int64 = 0
        for f in list { let (t, over) = total.addingReportingOverflow(f.1); guard !over else { no("sizes too large"); return }; total = t }
        try? FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        let free = (try? downloads.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? 0
        guard free - total >= Share.spare else { no("not enough room on this Mac"); return }
        if !drop { stopCopies() }
        getting[k] = Incoming(n, drop, c, list, downloads, board.changeCount)
        c.send(.answer, json(["id": n, "go": true]))
        log("share: receiving \(list.count) files, \(total) bytes\(drop ? ", dropped" : "")"); onChange?()
    }

    private func piece(_ kind: Channel.Kind, _ d: Data, _ c: Channel) {
        guard let n = Share.id(d) else { return }
        let k = Key(channel: ObjectIdentifier(c), id: n)
        guard let i = getting[k] else { return }   // pieces already on their way after a stop
        let rest = Data(d.dropFirst(4))
        if kind == .data { i.received += Int64(rest.count) }
        io.async {
            do {
                if kind == .data { try i.write(rest); DispatchQueue.main.async { if self.getting[k] === i { c.send(.written, Share.id(n)) } }; return }
                guard rest.count == 32 else { throw Incoming.Fault() }
                if try i.done(rest) { DispatchQueue.main.async { self.arrived(k, i) } }
            } catch {
                i.abandon()
                DispatchQueue.main.async { [self] in
                    guard getting[k] === i else { return }
                    log("share: a file didn't arrive whole, transfer stopped"); stopGetting(k, tell: true)
                }
            }
        }
    }

    private func arrived(_ k: Key, _ i: Incoming) {
        guard getting[k] === i else { return }
        getting[k] = nil; onChange?()
        log("share: received \(i.saved.count) files")
        for u in i.saved { DistributedNotificationCenter.default().post(name: .init("com.apple.DownloadFileFinished"), object: u.path) }
        // After a copy, paste puts them where you want, as long as nothing newer was copied meanwhile.
        if !i.drop && board.changeCount == i.count {
            board.clearContents(); board.writeObjects(i.saved as [NSURL]); seen = board.changeCount
        }
    }

    private func stopGetting(_ k: Key, tell: Bool) {
        guard let i = getting.removeValue(forKey: k) else { return }
        if tell { i.channel.send(.answer, json(["id": i.id, "go": false])) }
        io.async { i.abandon() }
        onChange?()
    }

    // MARK: from the PC

    func got(_ kind: Channel.Kind, _ d: Data, from c: Channel) {
        switch kind {
        case .clip:
            guard c === channel, let t = String(data: d, encoding: .utf8), t != board.string(forType: .string) else { return }
            stopCopies()
            board.clearContents(); board.setString(t, forType: .string); seen = board.changeCount
            log("share: received copied text, \(d.count) bytes")
        case .offer: if let m = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { offered(m, c) }
        case .answer: if let m = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { answered(m, c) }
        case .data, .done: piece(kind, d, c)
        case .written:
            guard let n = Share.id(d), let o = sending[Key(channel: ObjectIdentifier(c), id: n)], o.waiting > 0 else { return }
            o.waiting -= 1; pump(Key(channel: ObjectIdentifier(c), id: n))
        case .stop:
            guard let n = Share.id(d) else { return }
            let k = Key(channel: ObjectIdentifier(c), id: n)
            if getting[k] != nil { log("share: the PC stopped a transfer"); stopGetting(k, tell: false) }
        default: break
        }
    }

    /// A window closed: what went through it stops, and unfinished files are removed.
    func ended(_ c: Channel) {
        let id = ObjectIdentifier(c)
        for k in sending.keys where k.channel == id { stopSending(k, tell: false) }
        for k in getting.keys where k.channel == id { stopGetting(k, tell: false) }
        if channel === c { channel = nil }
    }
}
