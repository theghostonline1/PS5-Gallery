// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import CryptoKit
import Foundation

/// Files kept on this Mac: thumbnails, captures that are ready to share, and the last list seen.
/// Everything under `caches` can be thrown away; it is only ever a copy of what is on the PS5.
public final class Store: @unchecked Sendable {
    public let caches: URL
    public let support: URL
    public let limit: Int64
    private let fm = FileManager.default

    public init(caches: URL? = nil, support: URL? = nil, limit: Int64 = 4 << 30) {
        let name = "PS5 Gallery"
        self.caches = caches ?? fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent(name, isDirectory: true)
        self.support = support ?? fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(name, isDirectory: true)
        self.limit = limit
        for d in [thumbs, ready, work, self.support] { try? fm.createDirectory(at: d, withIntermediateDirectories: true) }
        try? fm.removeItem(at: self.caches.appendingPathComponent("ready"))              // made by 1.0, with greyish blacks
    }

    var thumbs: URL { caches.appendingPathComponent("thumbs", isDirectory: true) }
    var ready: URL { caches.appendingPathComponent("files", isDirectory: true) }
    var work: URL { caches.appendingPathComponent("work", isDirectory: true) }
    private var listFile: URL { support.appendingPathComponent("catalogue.json") }

    static func key(_ path: String) -> String {
        SHA256.hash(data: Data(path.utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: The last list

    public func saveList(_ list: [Capture]) { if let d = try? JSONEncoder().encode(list) { try? d.write(to: listFile, options: .atomic) } }
    public func loadList() -> [Capture] {
        (try? Data(contentsOf: listFile)).flatMap { try? JSONDecoder().decode([Capture].self, from: $0) } ?? []
    }

    // MARK: Thumbnails

    public func thumbnail(_ c: Capture) -> URL { thumbs.appendingPathComponent(Self.key(c.path) + ".jpg") }

    // MARK: Ready files

    /// SDR captures are the same file either way, so they are kept once.
    public static func effective(_ f: ShareFormat, _ c: Capture) -> ShareFormat { f == .hdr && !c.isHDR ? .standard : f }

    func folder(_ c: Capture, _ f: ShareFormat) -> URL {
        ready.appendingPathComponent(Self.key(c.path), isDirectory: true).appendingPathComponent(Self.effective(f, c).rawValue, isDirectory: true)
    }

    public func readyFile(_ c: Capture, _ f: ShareFormat) -> URL? {
        let dir = folder(c, f)
        guard let file = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: .skipsHiddenFiles).first else { return nil }
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: dir.path)       // last used
        return file
    }

    public static func fileExtension(_ c: Capture, _ f: ShareFormat) -> String {
        if f == .original { return c.ext }
        return c.kind == .video ? "mp4" : (c.ext == "png" ? "png" : "jpg")
    }

    /// Moves a finished file into place under its shareable name.
    func adopt(_ tmp: URL, _ c: Capture, _ f: ShareFormat) throws -> URL {
        let dir = folder(c, f)
        try? fm.removeItem(at: dir)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let dst = dir.appendingPathComponent("\(c.niceName).\(Self.fileExtension(c, f))")
        try fm.moveItem(at: tmp, to: dst)
        try? fm.setAttributes([.creationDate: c.date, .modificationDate: c.date], ofItemAtPath: dst.path)
        return dst
    }

    func newWorkFolder() throws -> URL {
        let d = work.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// Leftovers from a run that was cut short.
    public func clearWork() {
        for d in (try? fm.contentsOfDirectory(at: work, includingPropertiesForKeys: nil)) ?? [] { try? fm.removeItem(at: d) }
    }

    /// Drops the longest-unused ready files once they pass the limit. Anything used in the last hour stays:
    /// AirDrop or Mail may still be reading it.
    public func trim(now: Date = Date(), keep: TimeInterval = 3600) {
        var all: [(dir: URL, used: Date, size: Int64)] = []
        for item in (try? fm.contentsOfDirectory(at: ready, includingPropertiesForKeys: nil)) ?? [] {
            for dir in (try? fm.contentsOfDirectory(at: item, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
                let used = (try? dir.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                let size = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? [])
                    .reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
                all.append((dir, used, size))
            }
        }
        var total = all.reduce(Int64(0)) { $0 + $1.size }
        for e in all.sorted(by: { $0.used < $1.used }) where total > limit && now.timeIntervalSince(e.used) > keep {
            try? fm.removeItem(at: e.dir)
            total -= e.size
            let parent = e.dir.deletingLastPathComponent()
            if (try? fm.contentsOfDirectory(atPath: parent.path))?.isEmpty == true { try? fm.removeItem(at: parent) }
        }
    }

    /// "Name.mp4", then "Name 2.mp4": never writes over something that is already there.
    public static func free(_ url: URL) -> URL {
        let ext = url.pathExtension, stem = url.deletingPathExtension()
        var u = url, n = 2
        while FileManager.default.fileExists(atPath: u.path) {
            u = stem.deletingLastPathComponent().appendingPathComponent("\(stem.lastPathComponent) \(n).\(ext)")
            n += 1
        }
        return u
    }

    /// Copies a finished file to a folder, or to a folder of its game in there.
    public static func save(_ file: URL, _ c: Capture, to folder: URL, perGame: Bool) throws -> URL {
        let dir = perGame ? folder.appendingPathComponent(c.folderName, isDirectory: true) : folder
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let to = free(dir.appendingPathComponent(file.lastPathComponent))
        try FileManager.default.copyItem(at: file, to: to)
        return to
    }

    public var freeSpace: Int64 {
        (try? caches.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage ?? .max
    }
}
