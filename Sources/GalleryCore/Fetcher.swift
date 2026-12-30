// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import Foundation

/// Gets one capture from the PS5 and turns it into a file that can be shared. Every call blocks; run it off the main thread.
public final class Fetcher: @unchecked Sendable {
    let store: Store
    let converter: Converter
    let gate: Gate

    public init(store: Store, tool: URL, gate: Gate = Gate()) {
        signal(SIGPIPE, SIG_IGN)      // a converter that stops early must show up as a failed write, not end the app
        self.store = store
        self.gate = gate
        converter = Converter(tool: tool)
    }

    public struct Progress: Sendable {
        /// 0...1 over the whole job.
        public var fraction: Double
        public var bytesPerSecond: Double
    }

    /// `live` is called once, as soon as a clip can start playing while it is still arriving.
    public func fetch(_ c: Capture, format: ShareFormat, from ps5: PS5Address, cancel: JobToken,
                      live: ((URL) -> Void)? = nil, progress: @escaping (Progress) -> Void) throws -> URL {
        let format = Store.effective(format, c)
        if let f = store.readyFile(c, format) { return f }
        try cancel.check()
        let work = try store.newWorkFolder()
        defer {
            // A clip that is being played from its live folder is cleaned up by whoever is playing it.
            if live == nil { try? FileManager.default.removeItem(at: work) }
        }
        let out = work.appendingPathComponent("out.mp4")
        do {
            switch c.kind {
            case .photo: return try photo(c, format, ps5, work, cancel, progress)
            case .video where format == .original:
                try needSpace(c.size)
                let raw = work.appendingPathComponent("raw")
                try download(c, ps5, cancel, to: raw, progress)
                try cancel.check()
                return try store.adopt(raw, c, .original)
            case .video where format == .small:
                try needSpace(c.size * 2)
                var raw = store.readyFile(c, .original) ?? store.readyFile(c, .hdr)
                let have = raw != nil
                if raw == nil {
                    raw = work.appendingPathComponent("raw.\(c.ext)")
                    try download(c, ps5, cancel, to: raw!) { progress(Progress(fraction: $0.fraction / 2, bytesPerSecond: $0.bytesPerSecond)) }
                }
                try converter.convert(raw!, c, .small, in: work, cancel: cancel) { progress(Progress(fraction: have ? $0 : 0.5 + $0 / 2, bytesPerSecond: 0)) }
            case .video where format == .standard && c.isHDR && (store.readyFile(c, .original) ?? store.readyFile(c, .hdr)) != nil:
                try needSpace(c.size)
                try converter.convert((store.readyFile(c, .original) ?? store.readyFile(c, .hdr))!, c, .standard, in: work, cancel: cancel) {
                    progress(Progress(fraction: $0, bytesPerSecond: 0))
                }
            case .video where c.ext == "mp4": try plainVideo(c, ps5, work, cancel, progress)
            case .video: try hdrVideo(c, format, ps5, work, cancel, live, progress)
            }
            try cancel.check()
            return try store.adopt(out, c, format)
        } catch {
            if live != nil { try? FileManager.default.removeItem(at: work) }
            if cancel.isCancelled { throw GalleryError.cancelled }
            throw error
        }
    }

    /// The live folder belongs to the player once a job has finished; it lets go of it here.
    public static func discardLive(_ playlist: URL) {
        let work = playlist.deletingLastPathComponent().deletingLastPathComponent()
        guard work.deletingLastPathComponent().lastPathComponent == "work" else { return }
        try? FileManager.default.removeItem(at: work)
    }

    // MARK: Kinds

    private func photo(_ c: Capture, _ format: ShareFormat, _ ps5: PS5Address, _ work: URL, _ cancel: JobToken,
                       _ progress: @escaping (Progress) -> Void) throws -> URL {
        var data = Data()
        try download(c, ps5, cancel, progress) { data.append(contentsOf: $0) }
        let tmp = work.appendingPathComponent("photo")
        if c.ext == "jxr" && format != .original {
            try Pictures.writeJPEG(jxr: data, capture: c, format: format, to: tmp)
        } else {
            try data.write(to: tmp)
        }
        try cancel.check()
        return try store.adopt(tmp, c, format)
    }

    private func plainVideo(_ c: Capture, _ ps5: PS5Address, _ work: URL, _ cancel: JobToken, _ progress: @escaping (Progress) -> Void) throws {
        try needSpace(c.size * 2)
        let raw = work.appendingPathComponent("raw.mp4")
        try download(c, ps5, cancel, to: raw, progress)
        try converter.rewrap(raw, c, in: work, cancel: cancel)
    }

    private func download(_ c: Capture, _ ps5: PS5Address, _ cancel: JobToken, to file: URL, _ progress: @escaping (Progress) -> Void) throws {
        FileManager.default.createFile(atPath: file.path, contents: nil)
        let h = try FileHandle(forWritingTo: file)
        defer { try? h.close() }
        try download(c, ps5, cancel, progress) { guard Converter.write($0, to: h) else { throw GalleryError.noSpace(needed: c.size * 2) } }
    }

    private func hdrVideo(_ c: Capture, _ format: ShareFormat, _ ps5: PS5Address, _ work: URL, _ cancel: JobToken,
                          _ live: ((URL) -> Void)?, _ progress: @escaping (Progress) -> Void) throws {
        try needSpace(c.size * (live == nil ? 1 : 2))
        let playlist = work.appendingPathComponent("live/index.m3u8")
        try FileManager.default.createDirectory(at: playlist.deletingLastPathComponent(), withIntermediateDirectories: true)

        var head = Data()
        var job: Converter.Running?
        var told = false
        func start() throws {
            let source = try converter.inspect(head: head)
            let r = try converter.startPiped(try converter.arguments(.pipe, source, c, format, preview: live != nil, in: work), in: work)
            cancel.onCancel { r.stop() }
            job = r
            _ = r.feed(head)
            head = Data()
        }
        do {
            try download(c, ps5, cancel, progress) { chunk in
                if let job {
                    // A refused write means ffmpeg stopped; finish() below says why.
                    guard job.feed(chunk) else { throw GalleryError.convert("stopped early") }
                } else {
                    head.append(contentsOf: chunk)
                    if head.count >= 2 << 20 { try start() }
                }
                if !told, let live, FileManager.default.fileExists(atPath: playlist.path) { told = true; live(playlist) }
            }
        } catch {
            job?.endInput()
            if case GalleryError.convert = error, let job { try job.finish(cancel) }
            job?.stop()
            throw error
        }
        if job == nil { try start() }
        job?.endInput()
        try job?.finish(cancel)
        if !told, let live, FileManager.default.fileExists(atPath: playlist.path) { live(playlist) }
    }

    // MARK: Moving bytes

    /// Hands over the file in order. If the connection drops it reconnects and carries on from the same byte.
    /// It also steps aside in the same way when something urgent is waiting.
    func download(_ c: Capture, _ ps5: PS5Address, _ cancel: JobToken, _ progress: @escaping (Progress) -> Void,
                  _ sink: (UnsafeRawBufferPointer) throws -> Void) throws {
        struct StepAside: Error {}
        var got: Int64 = 0
        var tries = 0
        var busy: TimeInterval = 0                               // time spent actually receiving
        var lastTold = Date.distantPast
        while true {
            try cancel.check()
            let before = got
            do {
                try gate.acquire(urgent: cancel.urgent, cancel: cancel)
                defer { gate.release() }
                let began = Date()
                defer { busy += Date().timeIntervalSince(began) }
                let ftp = try FTPConnection(host: ps5.host, port: ps5.port)
                cancel.onCancel { [weak ftp] in ftp?.abort() }
                defer { ftp.close() }
                try ftp.retrieve(c.path, offset: got) { chunk in
                    try cancel.check()
                    try sink(chunk)
                    got += Int64(chunk.count)
                    if !cancel.urgent && gate.urgentIsWaiting && got < c.size { throw StepAside() }
                    let now = Date()
                    if now.timeIntervalSince(lastTold) > 0.1 {
                        lastTold = now
                        let speed = Double(got) / max(0.2, busy + now.timeIntervalSince(began))
                        progress(Progress(fraction: c.size > 0 ? min(0.99, Double(got) / Double(c.size)) : 0, bytesPerSecond: speed))
                    }
                }
                if got >= c.size { return }
                throw GalleryError.dropped                      // ended early without saying so
            } catch is StepAside {
                continue
            } catch let e as GalleryError {
                if cancel.isCancelled { throw GalleryError.cancelled }
                switch e {
                case .dropped, .unreachable: break
                default: throw e
                }
                tries = got > before ? 1 : tries + 1
                if tries > 3 { throw e }
                Thread.sleep(forTimeInterval: Double(tries) * 0.5)
            }
        }
    }

    private func needSpace(_ bytes: Int64) throws {
        let need = bytes + (1 << 30)
        guard store.freeSpace > need else { throw GalleryError.noSpace(needed: need) }
    }
}
