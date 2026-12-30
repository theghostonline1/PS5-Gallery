// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import Foundation

/// Decides which captures to save by themselves: only what was taken after it was switched on, once each, and only when a file
/// has stopped growing between two looks.
public struct AutoSave: Codable, Equatable, Sendable {
    public var since: Date
    public private(set) var saved: [String] = []
    private var seen: [String: Int64] = [:]
    public init(since: Date) { self.since = since }

    /// `more` means a new one is still being written, so it is worth looking again soon.
    public mutating func ready(_ list: [Capture]) -> (now: [Capture], more: Bool) {
        let fresh = list.filter { $0.date > since && !saved.contains($0.path) }
        let steady = fresh.filter { seen[$0.path] == $0.size }
        seen = Dictionary(fresh.map { ($0.path, $0.size) }, uniquingKeysWith: { a, _ in a })
        return (steady.reversed(), steady.count < fresh.count)
    }
    public mutating func done(_ c: Capture) { saved = (saved + [c.path]).suffix(500) }
}
