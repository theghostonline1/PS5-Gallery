// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import Foundation
import Network

/// Serves the pieces of a clip that is still arriving to the player in this same app. Listens on this Mac only.
public final class LiveServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "live-server")
    private let root: URL
    private let secret = UUID().uuidString

    public init(store: Store) throws {
        root = store.work.standardizedFileURL
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        listener = try NWListener(using: p)
        listener.newConnectionHandler = { [weak self] c in
            guard let self else { return c.cancel() }
            c.start(queue: queue)
            next(c, Data())
        }
        let up = DispatchSemaphore(value: 0)
        listener.stateUpdateHandler = { s in
            switch s {
            case .ready, .failed, .cancelled: up.signal()
            default: break
            }
        }
        listener.start(queue: queue)
        guard up.wait(timeout: .now() + 3) == .success, listener.port != nil else { throw GalleryError.convert("no local player port") }
    }

    deinit { listener.cancel() }

    public func url(for playlist: URL) -> URL? {
        guard let port = listener.port?.rawValue else { return nil }
        let p = playlist.standardizedFileURL.path
        guard p.hasPrefix(root.path + "/") else { return nil }
        return URL(string: "http://127.0.0.1:\(port)/\(secret)/\(p.dropFirst(root.path.count + 1))")
    }

    private func next(_ c: NWConnection, _ had: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] d, _, end, err in
            guard let self, err == nil else { return c.cancel() }
            var buf = had
            if let d { buf.append(d) }
            guard let stop = buf.range(of: Data("\r\n\r\n".utf8)) else {
                return end || buf.count > 65536 ? c.cancel() : next(c, buf)
            }
            let request = String(decoding: buf[..<stop.lowerBound], as: UTF8.self)
            c.send(content: answer(request), completion: .contentProcessed { [weak self] e in
                if e != nil || end { c.cancel() } else { self?.next(c, Data(buf[stop.upperBound...])) }
            })
        }
    }

    func answer(_ request: String) -> Data {
        let lines = request.components(separatedBy: "\r\n")
        let first = lines[0].split(separator: " ")
        guard first.count >= 2, first[0] == "GET" || first[0] == "HEAD" else { return head("405 Method Not Allowed", 0) }
        let parts = first[1].prefix { $0 != "?" }.split(separator: "/").map(String.init)
        guard parts.first == secret, !parts.contains(".."), parts.count > 1,
              let body = try? Data(contentsOf: root.appendingPathComponent(parts.dropFirst().joined(separator: "/")), options: .mappedIfSafe)
        else { return head("404 Not Found", 0) }
        let isList = parts.last!.hasSuffix(".m3u8")
        let type = isList ? "application/vnd.apple.mpegurl" : "video/mp4"
        if isList {
            // Without this a player joins a list that is still growing at its newest end instead of at the beginning.
            let text = String(decoding: body, as: UTF8.self).replacingOccurrences(of: "#EXTM3U\n", with: "#EXTM3U\n#EXT-X-START:TIME-OFFSET=0,PRECISE=YES\n")
            return head("200 OK", text.utf8.count, type) + (first[0] == "HEAD" ? Data() : Data(text.utf8))
        }
        var part = body[...], status = "200 OK", extra = ""
        if let r = lines.first(where: { $0.lowercased().hasPrefix("range: bytes=") })?.dropFirst(13).split(separator: "-", omittingEmptySubsequences: false),
           r.count == 2, let from = Int(r[0]), from < body.count {
            let to = min(Int(r[1]) ?? body.count - 1, body.count - 1)
            if to >= from {
                part = body[from...to]
                status = "206 Partial Content"
                extra = "Content-Range: bytes \(from)-\(to)/\(body.count)\r\n"
            }
        }
        return head(status, part.count, type, extra) + (first[0] == "HEAD" ? Data() : Data(part))
    }

    private func head(_ status: String, _ n: Int, _ type: String = "text/plain", _ extra: String = "") -> Data {
        Data("HTTP/1.1 \(status)\r\nContent-Type: \(type)\r\nContent-Length: \(n)\r\nAccept-Ranges: bytes\r\nCache-Control: no-store\r\n\(extra)\r\n".utf8)
    }
}
