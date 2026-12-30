// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import Foundation

public struct PS5Address: Codable, Equatable, Sendable {
    public var host: String
    public var port: UInt16
    public init(host: String, port: UInt16) { self.host = host; self.port = port }

    /// Accepts "192.168.0.10", "192.168.0.10:2121" and "ftp://192.168.0.10:2121/".
    public init?(typed: String) {
        var s = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = s.range(of: "://") { s = String(s[r.upperBound...]) }
        s = String(s.prefix { $0 != "/" })
        let parts = s.split(separator: ":", omittingEmptySubsequences: false)
        guard let h = parts.first, !h.isEmpty, parts.count <= 2, !h.contains(" ") else { return nil }
        var port: UInt16 = 2121
        if parts.count == 2 {
            guard let p = UInt16(parts[1]), p > 0 else { return nil }
            port = p
        }
        self.init(host: String(h), port: port)
    }

    public var display: String { port == 2121 ? host : "\(host):\(port)" }
}

public enum LocalNetwork {
    public static let capturesRoot = "/user/av_contents"
    /// ftpsrv, etaHEN's own server, zftpd, and a server on the standard port.
    public nonisolated(unsafe) static var ports: [UInt16] = [2121, 1337, 2122, 21]
    /// Tests look at this Mac instead of the network.
    public nonisolated(unsafe) static var hostsToTry: [String]?

    /// Looks through the Mac's own /24 for a machine that answers FTP and has the PS5's captures folder.
    public static func findPS5(cancel: JobToken = JobToken()) -> PS5Address? {
        for port in ports {
            for ip in openHosts(hostsToTry ?? candidates(), port: port, seconds: 1.2) where !cancel.isCancelled {
                if isPS5(ip, port) { return PS5Address(host: ip, port: port) }
            }
        }
        return nil
    }

    static func isPS5(_ host: String, _ port: UInt16) -> Bool {
        guard let c = try? FTPConnection(host: host, port: port, connectTimeout: 2, timeout: 5),
              let names = try? c.list(capturesRoot).map(\.name) else { return false }
        return names.contains("photo") || names.contains("video")
    }

    static func interfaces() -> [(ip: UInt32, name: String)] {
        var out: [(UInt32, String)] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var p = list
        while let i = p {
            defer { p = i.pointee.ifa_next }
            let name = String(cString: i.pointee.ifa_name)
            guard name.hasPrefix("en"), i.pointee.ifa_flags & UInt32(IFF_UP) != 0,
                  let a = i.pointee.ifa_addr, a.pointee.sa_family == UInt8(AF_INET) else { continue }
            let ip = a.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            if ip >> 16 != 0xA9FE { out.append((ip, name)) }      // skip self-assigned 169.254 addresses
        }
        return out
    }

    static func candidates() -> [String] {
        interfaces().flatMap { me in
            (1...254).map { (me.ip & 0xFFFF_FF00) | UInt32($0) }.filter { $0 != me.ip }.map(text)
        }
    }

    static func text(_ ip: UInt32) -> String { "\(ip >> 24).\(ip >> 16 & 255).\(ip >> 8 & 255).\(ip & 255)" }

    /// True when not even the router can be reached although the Mac has an address: macOS is refusing on the app's behalf.
    static func isBlocked(except host: String) -> Bool {
        guard let me = interfaces().first?.ip else { return false }
        let router = text(me & 0xFFFF_FF00 | 1)
        guard router != host else { return false }
        return probe([router], port: 53, seconds: 1).first.map { $0.code == EHOSTUNREACH || $0.code == EPERM } ?? false
    }

    static func openHosts(_ hosts: [String], port: UInt16, seconds: Double) -> [String] {
        probe(hosts, port: port, seconds: seconds).filter { $0.code == 0 }.map(\.host)
    }

    /// Tries every host at once and reports each one's connect result.
    static func probe(_ hosts: [String], port: UInt16, seconds: Double) -> [(host: String, code: Int32)] {
        var pending: [(host: String, fd: Int32)] = []
        var done: [(String, Int32)] = []
        for h in hosts {
            var a = sockaddr_in()
            a.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            a.sin_family = sa_family_t(AF_INET)
            a.sin_port = port.bigEndian
            guard inet_pton(AF_INET, h, &a.sin_addr) == 1 else { continue }
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { continue }
            _ = fcntl(fd, F_SETFL, O_NONBLOCK)
            let r = withUnsafePointer(to: &a) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            if r != 0 && errno == EINPROGRESS { pending.append((h, fd)); continue }
            done.append((h, r == 0 ? 0 : errno))
            close(fd)
        }
        let end = Date().addingTimeInterval(seconds)
        while !pending.isEmpty, case let left = end.timeIntervalSinceNow, left > 0 {
            var p = pending.map { pollfd(fd: $0.fd, events: Int16(POLLOUT), revents: 0) }
            guard poll(&p, nfds_t(p.count), Int32(left * 1000) + 1) > 0 else { break }
            for i in p.indices.reversed() where p[i].revents != 0 {
                var err: Int32 = 0
                var n = socklen_t(4)
                getsockopt(p[i].fd, SOL_SOCKET, SO_ERROR, &err, &n)
                done.append((pending[i].host, err))
                close(pending.remove(at: i).fd)
            }
        }
        pending.forEach { close($0.fd) }
        return done
    }
}
