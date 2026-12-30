// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import Foundation

public struct Capture: Identifiable, Hashable, Codable, Sendable {
    public enum Kind: String, Codable, Sendable { case photo, video }

    /// Full path on the console, e.g. /user/av_contents/photo/NPXS40087/PPSA01547/238/20261214_184155_00965031.jxr
    public let path: String
    public let kind: Kind
    public let titleID: String
    public var game: String
    public let date: Date
    public var duration: Double
    public var size: Int64
    public var width: Int
    public var height: Int

    public var id: String { path }
    public var ext: String { (path as NSString).pathExtension.lowercased() }
    /// HDR captures are .jxr and .webm; the console writes SDR ones as .jpg and .mp4.
    public var isHDR: Bool { ext == "jxr" || ext == "webm" }

    /// Where the console keeps its own small pictures, best first. SDR ones need no conversion.
    public var thumbnailPaths: [String] {
        let root = LocalNetwork.capturesRoot + "/"
        guard path.hasPrefix(root) else { return [] }
        let rel = String(path.dropFirst(root.count))
        let stem = (rel as NSString).deletingPathExtension
        switch ext {
        case "jxr": return ["\(root)thumbnails/sdr/\(stem).jpg.jpg", "\(root)thumbnails/\(rel).jxr"]
        case "webm": return ["\(root)thumbnails/sdr/\(rel).jpg", "\(root)thumbnails/\(rel).jxr"]
        default: return ["\(root)thumbnails/\(rel).jpeg", "\(root)thumbnails/\(rel).jpg"]
        }
    }

    /// What a shared file is called: "Grand Theft Auto VI 2026-12-14 18.41.55".
    public var niceName: String { "\(cleanGame) \(Self.fileStamp.string(from: date))" }

    /// A folder for this game. A leading dot would hide it.
    public var folderName: String {
        let s = String(cleanGame.drop { $0 == "." || $0 == " " })
        return s.isEmpty ? "PS5" : s
    }

    private var cleanGame: String {
        let bad = CharacterSet(charactersIn: "/:\\?%*|\"<>").union(.controlCharacters)
        let clean = game.components(separatedBy: bad).joined(separator: " ").split(separator: " ").joined(separator: " ").prefix(80)
        return clean.isEmpty ? "PS5" : String(clean)
    }

    private static let fileStamp = formatter("yyyy-MM-dd HH.mm.ss")
    static let pathStamp = formatter("yyyyMMdd_HHmmss")
    static let dbStamp = formatter("yyyy-MM-dd HH:mm:ss")

    static func formatter(_ f: String) -> DateFormatter {
        let d = DateFormatter()
        d.locale = Locale(identifier: "en_US_POSIX")
        d.dateFormat = f
        return d
    }
}
