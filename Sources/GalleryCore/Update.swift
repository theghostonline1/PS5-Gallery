// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import Foundation

public struct Update: Equatable, Sendable {
    public let version: String
    public let page: URL
    public static let sample = Update(version: "9.9", page: URL(string: "https://github.com/\(repo)")!)      // for the window test
    static let repo = "theghostonline1/PS5-Gallery"

    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<3 { let (p, q) = (i < x.count ? x[i] : 0, i < y.count ? y[i] : 0); if p != q { return p > q } }
        return false
    }

    /// Reads the version out of either of GitHub's answers.
    static func parse(_ body: String, current: String) -> Update? {
        guard let r = body.range(of: #"(?<="tag_name":"|"tag_name": "|/releases/tag/)v?\d+\.\d+(\.\d+)?(?=")"#, options: .regularExpression) else { return nil }
        let tag = String(body[r]), version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        guard isNewer(version, than: current) else { return nil }
        return Update(version: version, page: URL(string: "https://github.com/\(repo)/releases/tag/\(tag)")!)
    }

    /// The latest release if it is newer than this one. Any trouble counts as nothing new.
    public static func look(current: String) async -> Update? {
        // GitHub limits how often one address may use the first; the second has no such limit.
        for u in ["https://api.github.com/repos/\(repo)/releases/latest", "https://github.com/\(repo)/releases.atom"] {
            var q = URLRequest(url: URL(string: u)!, timeoutInterval: 10)
            q.setValue("PS5-Gallery", forHTTPHeaderField: "User-Agent")
            guard let (d, a) = try? await URLSession.shared.data(for: q), (a as? HTTPURLResponse)?.statusCode == 200 else { continue }
            return parse(String(decoding: d, as: UTF8.self), current: current)
        }
        return nil
    }
}
