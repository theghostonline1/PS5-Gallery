// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import Foundation

public enum GalleryError: LocalizedError, Equatable {
    case unreachable(String)
    case blockedByMac
    case refused(String)
    case missing
    case dropped
    case stalled
    case cancelled
    case unreadable(String)
    case noSpace(needed: Int64)
    case convert(String)
    case tooLong

    public var errorDescription: String? {
        switch self {
        case .unreachable(let host): "The PS5 at \(host) isn't answering. Check that it's on and its FTP server is running."
        case .blockedByMac: "macOS is blocking the local network. Allow PS5 Gallery in System Settings › Privacy & Security › Local Network."
        case .refused(let why): "The PS5 refused the request (\(why))."
        case .missing: "This one is no longer on the PS5."
        case .dropped: "The connection to the PS5 dropped."
        case .stalled: "The PS5 answers, but its storage doesn't. If it stays like this, restart the PS5."
        case .cancelled: "Cancelled."
        case .unreadable(let what): "Couldn't read \(what)."
        case .noSpace(let n): "Not enough free space on this Mac. About \(ByteCountFormatter.string(fromByteCount: n, countStyle: .file)) is needed."
        case .convert(let why): "Couldn't convert the video (\(why))."
        case .tooLong: "This clip is too long to fit in 10 MB. Pick another format, or a shorter clip."
        }
    }
}

/// One job's cancel switch and priority; any thread can set either. Closing the sockets is what actually unblocks a waiting read.
public final class JobToken: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false
    private var handlers: [() -> Void] = []
    private var first: Bool
    public init(urgent: Bool = false) { first = urgent }
    /// Somebody is looking at the screen waiting for this one. May change while the job runs.
    public var urgent: Bool {
        get { lock.withLock { first } }
        set { lock.withLock { first = newValue } }
    }
    public var isCancelled: Bool { lock.withLock { on } }
    public func cancel() {
        let run: [() -> Void] = lock.withLock {
            guard !on else { return [] }
            on = true
            defer { handlers = [] }
            return handlers
        }
        run.forEach { $0() }
    }
    public func onCancel(_ f: @escaping () -> Void) {
        let now: Bool = lock.withLock {
            if on { return true }
            handlers.append(f)
            return false
        }
        if now { f() }
    }
    public func check() throws { if isCancelled { throw GalleryError.cancelled } }
}

public struct FTPEntry: Equatable, Sendable {
    public let name: String
    public let isDirectory: Bool
    public let size: Int64
}

/// A blocking, read-only FTP client. It only ever sends LIST and RETR, so nothing on the console can change.
/// Use one connection from one thread at a time.
public final class FTPConnection {
    public let host: String
    public let port: UInt16
    private var control: Int32 = -1
    private var data: Int32 = -1
    private var receiving = false, aborted = false
    private let fdLock = NSLock()
    private var inbox = [UInt8]()
    private let timeout: Int32

    public init(host: String, port: UInt16, connectTimeout: Double = 5, timeout: Int32 = 20) throws {
        self.host = host
        self.port = port
        self.timeout = timeout
        control = try Self.open(host: host, port: port, connectTimeout: connectTimeout, timeout: timeout)
        do {
            guard try reply().code == 220 else { throw GalleryError.refused("no greeting") }
            var r = try command("USER anonymous")
            if r.code == 331 { r = try command("PASS ps5gallery") }
            guard r.code == 230 || r.code == 202 else { throw GalleryError.refused(r.text) }
            _ = try command("TYPE I")
        } catch {
            close()
            throw error
        }
    }

    deinit { close() }

    /// Safe from any thread: wakes up whoever is waiting on this connection.
    public func abort() {
        fdLock.withLock {
            aborted = true
            // In the middle of a file only the file is hung up on, so the console's answer to that can still be waited for.
            if data >= 0 { shutdown(data, SHUT_RDWR) }
            if control >= 0 && !receiving { shutdown(control, SHUT_RDWR) }
        }
    }

    /// Ends a transfer early. The console only notices at its next write, and until then it's still reading the file:
    /// waiting for its word keeps the next transfer from overlapping this one.
    private func leave() {
        var t = timeval(tv_sec: 0, tv_usec: 700_000)
        setsockopt(control, SOL_SOCKET, SO_RCVTIMEO, &t, socklen_t(MemoryLayout<timeval>.size))
        _ = try? readLine()
        close()
    }

    public func close() {
        fdLock.withLock {
            if data >= 0 { Darwin.close(data); data = -1 }
            if control >= 0 { Darwin.close(control); control = -1 }
        }
    }

    // MARK: Commands

    public func list(_ path: String) throws -> [FTPEntry] {
        var bytes = [UInt8]()
        try transfer("LIST \(path)", offset: 0) { bytes.append(contentsOf: $0) }
        return String(decoding: bytes, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap(Self.parse(listLine:))
    }

    public func read(_ path: String, limit: Int = 64 << 20) throws -> Data {
        var out = Data()
        try transfer("RETR \(path)", offset: 0) {
            out.append(contentsOf: $0)
            if out.count > limit { throw GalleryError.unreadable("a file that is too large") }
        }
        return out
    }

    public func retrieve(_ path: String, offset: Int64 = 0, _ chunk: (UnsafeRawBufferPointer) throws -> Void) throws {
        try transfer("RETR \(path)", offset: offset, chunk)
    }

    static func parse(listLine line: Substring) -> FTPEntry? {
        // -rw-rw-rw- 2 0 0 65536 Dec 26 23:22 name with spaces
        let f = line.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: true)
        guard f.count == 9, let kind = f[0].first, let size = Int64(f[4]) else { return nil }
        let name = String(f[8])
        guard name != ".", name != ".." else { return nil }
        return FTPEntry(name: name, isDirectory: kind == "d", size: size)
    }

    // MARK: Plumbing

    private func transfer(_ cmd: String, offset: Int64, _ chunk: (UnsafeRawBufferPointer) throws -> Void) throws {
        let pasv = try command("PASV")
        guard pasv.code == 227, let dataPort = Self.passivePort(pasv.text) else { throw GalleryError.refused(pasv.text) }
        // The address in the reply is ignored on purpose: it is the same machine we are already talking to.
        let fd = try Self.open(host: host, port: dataPort, connectTimeout: 5, timeout: timeout)
        fdLock.withLock { data = fd }
        func closeData() { fdLock.withLock { if data >= 0 { Darwin.close(data); data = -1 } } }
        defer { closeData() }

        if offset > 0 {
            let r = try command("REST \(offset)")
            guard r.code == 350 else { throw GalleryError.refused(r.text) }
        }
        let start = try command(cmd)
        if start.code == 550 { throw GalleryError.missing }
        guard start.code == 150 || start.code == 125 || start.code == 226 else { throw GalleryError.refused(start.text) }

        let size = 1 << 18
        let buf = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer { buf.deallocate() }
        fdLock.withLock { receiving = true }
        do {
            while true {
                let n = recv(fd, buf, size, 0)
                if n == 0 { break }
                if n < 0 {
                    if errno == EINTR { continue }
                    throw GalleryError.dropped
                }
                try chunk(UnsafeRawBufferPointer(start: buf, count: n))
            }
            if fdLock.withLock({ receiving = false; return aborted }) { throw GalleryError.dropped }
        } catch {
            fdLock.withLock { receiving = false }
            closeData()
            leave()
            throw error
        }
        closeData()
        if start.code != 226 {
            let end = try reply()
            guard end.code == 226 || end.code == 250 else { throw GalleryError.dropped }
        }
    }

    private static func passivePort(_ text: String) -> UInt16? {
        guard let a = text.firstIndex(of: "("), let b = text[a...].firstIndex(of: ")") else { return nil }
        let n = text[text.index(after: a)..<b].split(separator: ",").compactMap { UInt16($0.trimmingCharacters(in: .whitespaces)) }
        guard n.count == 6, n[4] < 256, n[5] < 256 else { return nil }
        return n[4] << 8 | n[5]
    }

    private func command(_ line: String) throws -> (code: Int, text: String) {
        guard !line.contains(where: \.isNewline) else { throw GalleryError.refused("bad name") }
        var bytes = Array((line + "\r\n").utf8)[...]
        while !bytes.isEmpty {
            let n = bytes.withUnsafeBytes { send(control, $0.baseAddress, $0.count, 0) }
            if n <= 0 { if n < 0 && errno == EINTR { continue }; throw GalleryError.dropped }
            bytes = bytes.dropFirst(n)
        }
        return try reply()
    }

    private func reply() throws -> (code: Int, text: String) {
        while true {
            let line = try readLine()
            // "211-Features" starts a longer answer; the line that ends it has a space after the code.
            if line.count >= 3, let code = Int(line.prefix(3)), line.dropFirst(3).first != "-" {
                return (code, String(line.dropFirst(4)))
            }
        }
    }

    private func readLine() throws -> String {
        while true {
            if let nl = inbox.firstIndex(of: 10) {
                let line = String(decoding: inbox[..<nl], as: UTF8.self).trimmingCharacters(in: .controlCharacters)
                inbox.removeSubrange(...nl)
                return line
            }
            var tmp = [UInt8](repeating: 0, count: 4096)
            let n = recv(control, &tmp, tmp.count, 0)
            if n < 0 && errno == EINTR { continue }
            // Connected, but no answer to a request: asking again would only leave another request stuck on the console.
            if n < 0 && errno == EAGAIN { throw GalleryError.stalled }
            guard n > 0, inbox.count < 1 << 16 else { throw GalleryError.dropped }
            inbox.append(contentsOf: tmp[..<n])
        }
    }

    private static func open(host: String, port: UInt16, connectTimeout: Double, timeout: Int32) throws -> Int32 {
        var hints = addrinfo(ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_STREAM, ai_protocol: 0,
                             ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
        var info: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &info) == 0, let ai = info else { throw GalleryError.unreachable(host) }
        defer { freeaddrinfo(info) }
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw GalleryError.unreachable(host) }
        let code = connectWait(fd, ai.pointee.ai_addr, ai.pointee.ai_addrlen, connectTimeout)
        guard code == 0 else {
            Darwin.close(fd)
            // This is what a declined "find devices on your local network" prompt looks like from inside the app.
            throw code == EHOSTUNREACH || code == EPERM ? blockedOrDown(host) : GalleryError.unreachable(host)
        }
        var one: Int32 = 1, rcv: Int32 = 4 << 20
        var tv = timeval(tv_sec: Int(timeout), tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, 4)
        setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &rcv, 4)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        return fd
    }

    /// "No route" comes from a switched-off PS5 as well as from the macOS privacy block. The router tells them apart.
    private static func blockedOrDown(_ host: String) -> GalleryError {
        LocalNetwork.isBlocked(except: host) ? .blockedByMac : .unreachable(host)
    }

    static func connectWait(_ fd: Int32, _ addr: UnsafePointer<sockaddr>, _ len: socklen_t, _ seconds: Double) -> Int32 {
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        defer { _ = fcntl(fd, F_SETFL, flags) }
        if connect(fd, addr, len) == 0 { return 0 }
        guard errno == EINPROGRESS else { return errno }
        var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&p, 1, Int32(seconds * 1000)) > 0 else { return ETIMEDOUT }
        var err: Int32 = 0
        var n = socklen_t(4)
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &n)
        return err
    }
}
