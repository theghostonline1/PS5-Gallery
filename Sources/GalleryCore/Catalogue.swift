// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import Foundation
import SQLite3

public enum Catalogue {
    static let database = "/system_data/priv/mms/av_content.db"

    /// Reads the console's own list of captures. If that can't be used, walks the folders instead (slower, no lengths).
    public static func load(_ c: FTPConnection, known: [Capture] = [], cancel: JobToken = JobToken()) throws -> [Capture] {
        for attempt in 0..<2 {
            try cancel.check()
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.7) }      // the console may have been writing to it
            do {
                if let list = parse(database: try c.read(database)) { return list.allSatisfy { $0.size > 0 } ? list : try withSizes(c, list, cancel) }
            } catch GalleryError.missing { break } catch GalleryError.refused { break }
        }
        return try walk(c, known: known, cancel: cancel)
    }

    /// A firmware whose list has no sizes: the folders have them.
    private static func withSizes(_ c: FTPConnection, _ list: [Capture], _ cancel: JobToken) throws -> [Capture] {
        var sizes: [String: Int64] = [:]
        for d in Set(list.map { ($0.path as NSString).deletingLastPathComponent }) {
            try cancel.check()
            do { for f in try c.list(d) { sizes["\(d)/\(f.name)"] = f.size } } catch GalleryError.missing {}
        }
        return list.compactMap { c in
            guard let n = sizes[c.path], n > 0 else { return nil }
            var c = c
            c.size = n
            return c
        }
    }

    /// nil when the file isn't a sound copy of the database. Only the path is a must: firmwares differ in the rest.
    public static func parse(database data: Data) -> [Capture]? {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("ps5gallery-\(UUID().uuidString).db")
        defer { try? FileManager.default.removeItem(at: file) }
        guard (try? data.write(to: file)) != nil else { return nil }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        // immutable: it is a lone copy, so SQLite must not go looking for the console's journal files.
        guard sqlite3_open_v2("file:\(file.path)?immutable=1", &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else { return nil }

        var q: OpaquePointer?
        guard sqlite3_prepare_v2(db, "PRAGMA quick_check(1)", -1, &q, nil) == SQLITE_OK, sqlite3_step(q) == SQLITE_ROW,
              text(q, 0) == "ok" else { sqlite3_finalize(q); return nil }
        sqlite3_finalize(q)
        q = nil

        var has: Set<String> = []
        if sqlite3_prepare_v2(db, "PRAGMA table_info(tbl_PhotoVideo)", -1, &q, nil) == SQLITE_OK { while sqlite3_step(q) == SQLITE_ROW { has.insert(text(q, 1)) } }
        sqlite3_finalize(q)
        q = nil
        guard has.contains("content_path") else { return nil }
        func col(_ n: String, _ other: String = "''") -> String { has.contains(n) ? n : other }
        let length = has.contains("duration_ms") ? "duration_ms / 1000.0" : col("duration", "0")
        let sql = "SELECT content_path, \(col("appli_title_id")), \(col("title")), \(col("created_time")), \(length), \(col("size", "0")), \(col("width", "0")), \(col("height", "0")) FROM tbl_PhotoVideo"
        guard sqlite3_prepare_v2(db, sql, -1, &q, nil) == SQLITE_OK else { sqlite3_finalize(q); return nil }
        defer { sqlite3_finalize(q) }
        var out: [Capture] = []
        var step = sqlite3_step(q)
        while step == SQLITE_ROW {
            defer { step = sqlite3_step(q) }
            let raw = text(q, 0)
            guard raw.hasPrefix("/av_contents/"), let kind = kind(of: raw) else { continue }
            let id = text(q, 1)
            guard let date = Capture.dbStamp.date(from: String(text(q, 3).prefix(19))) ?? date(in: raw) else { continue }
            out.append(Capture(path: "/user" + raw, kind: kind, titleID: id, game: gameName(title: text(q, 2), titleID: id),
                               date: date, duration: sqlite3_column_double(q, 4), size: sqlite3_column_int64(q, 5),
                               width: Int(sqlite3_column_int64(q, 6)), height: Int(sqlite3_column_int64(q, 7))))
        }
        guard step == SQLITE_DONE else { return nil }
        return sorted(out)
    }

    /// The console titles a capture "<game>_<yyyymmddhhmmss>", sometimes with a trailing "*".
    static func gameName(title: String, titleID: String) -> String {
        if titleID == "NPXS40087" { return "PS5 menus" }
        var name = title
        if let r = name.range(of: #"_?\d{14}\*?$"#, options: .regularExpression) { name.removeSubrange(r) }
        name = name.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? (titleID.isEmpty ? "PS5" : titleID) : name
    }

    static func kind(of path: String) -> Capture.Kind? {
        switch (path as NSString).pathExtension.lowercased() {
        case "jxr", "jpg", "jpeg", "png": .photo
        case "webm", "mp4": .video
        default: nil
        }
    }

    static func date(in path: String) -> Date? {
        Capture.pathStamp.date(from: String((path as NSString).lastPathComponent.prefix(15)))
    }

    static func walk(_ c: FTPConnection, known: [Capture], cancel: JobToken) throws -> [Capture] {
        let old = Dictionary(known.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        var names = Dictionary(known.map { ($0.titleID, $0.game) }, uniquingKeysWith: { a, _ in a })
        var out: [Capture] = []
        // photo/<app that took it>/<game>/<number>/<file>, but the depth is not relied on.
        func visit(_ dir: String, _ depth: Int, _ id: String) throws {
            try cancel.check()
            let list: [FTPEntry]
            do { list = try c.list(dir) } catch GalleryError.missing { return }
            for e in list {
                let path = "\(dir)/\(e.name)"
                if e.isDirectory {
                    if depth < 6 { try visit(path, depth + 1, e.name.range(of: #"^[A-Z]{4}\d{5}$"#, options: .regularExpression) != nil ? e.name : id) }
                    continue
                }
                guard e.size > 0, let kind = kind(of: path), let date = date(in: path) else { continue }
                if let seen = old[path] { out.append(seen); continue }
                if names[id] == nil { names[id] = try lookUpName(c, id) }
                out.append(Capture(path: path, kind: kind, titleID: id, game: names[id] ?? id, date: date, duration: 0, size: e.size, width: 0, height: 0))
            }
        }
        for type in ["photo", "video"] { try visit("\(LocalNetwork.capturesRoot)/\(type)", 0, "") }
        return sorted(out)
    }

    private static func lookUpName(_ c: FTPConnection, _ id: String) throws -> String {
        if id == "NPXS40087" { return "PS5 menus" }
        do {
            let d = try c.read("/user/appmeta/\(id)/param.json")
            if let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let loc = j["localizedParameters"] as? [String: Any], let lang = loc["defaultLanguage"] as? String,
               let name = (loc[lang] as? [String: Any])?["titleName"] as? String { return name }
        } catch GalleryError.missing {} catch GalleryError.refused {}
        return id.isEmpty ? "PS5" : id
    }

    private static func sorted(_ l: [Capture]) -> [Capture] {
        l.sorted { $0.date != $1.date ? $0.date > $1.date : $0.path > $1.path }
    }

    private static func text(_ q: OpaquePointer?, _ i: Int32) -> String {
        sqlite3_column_text(q, i).map { String(cString: $0) } ?? ""
    }
}
