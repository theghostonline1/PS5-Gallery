// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import Foundation

/// Lets one transfer at a time through to the console: several at once are no faster over Wi-Fi.
/// Something the person is waiting to look at is urgent: longer jobs step aside for it and carry on afterwards.
public final class Gate: @unchecked Sendable {
    private let cond = NSCondition()
    private var busy = false
    private var urgentWaiting = 0

    public init() {}

    public func acquire(urgent: Bool, cancel: JobToken? = nil) throws {
        cond.lock()
        defer { cond.unlock() }
        if urgent { urgentWaiting += 1 }
        defer { if urgent { urgentWaiting -= 1 } }
        while busy || (!urgent && urgentWaiting > 0) {
            try cancel?.check()
            cond.wait(until: Date(timeIntervalSinceNow: 0.1))
        }
        try cancel?.check()
        busy = true
    }

    public func release() {
        cond.lock()
        busy = false
        cond.broadcast()
        cond.unlock()
    }

    /// True while something urgent is queued behind the current transfer.
    public var urgentIsWaiting: Bool { cond.withLock { urgentWaiting > 0 } }

    public func run<T>(urgent: Bool, cancel: JobToken? = nil, _ f: () throws -> T) throws -> T {
        try acquire(urgent: urgent, cancel: cancel)
        defer { release() }
        return try f()
    }
}
