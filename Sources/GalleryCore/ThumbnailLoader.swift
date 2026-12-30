// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import Foundation

/// Fills the thumbnail folder from the console, one picture at a time: what is on screen first, then the rest.
public final class ThumbnailLoader: @unchecked Sendable {
    private let store: Store
    private let gate: Gate
    private let ready: @Sendable (Capture) -> Void
    private let cond = NSCondition()
    private var ps5: PS5Address?
    private var visible: [Capture] = []         // last one asked for is first in line
    private var rest: [Capture] = []            // newest first
    private var given: Set<String> = []         // no thumbnail to be had
    private var generation = 0

    /// `ready` is called on a background thread.
    public init(store: Store, gate: Gate, ready: @escaping @Sendable (Capture) -> Void) {
        self.store = store
        self.gate = gate
        self.ready = ready
        // A plain thread never empties its autorelease pool by itself, and every picture leaves megabytes in it.
        let t = Thread { [weak self] in while autoreleasepool(invoking: { self?.step() }) != nil {} }
        t.name = "thumbnails"
        t.qualityOfService = .userInitiated
        t.start()
    }

    /// A new list, or nil to stop asking the console.
    public func load(_ list: [Capture], from ps5: PS5Address?) {
        cond.withLock {
            self.ps5 = ps5
            generation += 1
            visible = []
            given = []
            rest = ps5 == nil ? [] : list.filter { !FileManager.default.fileExists(atPath: store.thumbnail($0).path) }
            cond.broadcast()
        }
    }

    public func want(_ c: Capture) {
        cond.withLock {
            guard ps5 != nil, !given.contains(c.path) else { return }
            visible.removeAll { $0.path == c.path }
            visible.append(c)
            cond.broadcast()
        }
    }

    public func unwant(_ c: Capture) { cond.withLock { visible.removeAll { $0.path == c.path } } }

    private var connection: FTPConnection?
    private var connectedTo = -1

    private func step() -> Void? {
        cond.lock()
        while visible.isEmpty && rest.isEmpty {
            if !cond.wait(until: Date(timeIntervalSinceNow: 5)) { connection = nil }      // nothing to do: hang up
        }
        guard let ps5 else { visible = []; rest = []; cond.unlock(); return () }
        let c = visible.popLast() ?? rest.removeFirst()
        let gen = generation
        let skip = given.contains(c.path)
        cond.unlock()
        let file = store.thumbnail(c)
        if skip || FileManager.default.fileExists(atPath: file.path) { return () }
        do {
            let raw: Data? = try gate.run(urgent: false) {
                if connection == nil || connectedTo != gen { connection = try FTPConnection(host: ps5.host, port: ps5.port); connectedTo = gen }
                for p in c.thumbnailPaths { do { return try connection!.read(p, limit: 8 << 20) } catch GalleryError.missing {} }
                return nil
            }
            guard let raw else { throw GalleryError.missing }
            try Pictures.smallJPEG(from: raw).write(to: file, options: .atomic)
            ready(c)
        } catch {
            if case .unreadable = error as? GalleryError { connection = nil }        // it may have stopped halfway
            switch error as? GalleryError {
            case .missing, .unreadable, .refused: cond.withLock { _ = given.insert(c.path) }
            default:
                // The console went away: stop rather than knock on the door for every picture. The next refresh starts again.
                connection = nil
                cond.withLock { if generation == gen { visible = []; rest = [] } }
            }
        }
        return ()
    }
}
