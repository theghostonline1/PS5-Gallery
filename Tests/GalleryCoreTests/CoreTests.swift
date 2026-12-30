// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import AVFoundation
import ImageIO
import SQLite3
import XCTest
@testable import GalleryCore

/// These run against tools/fake_ps5.py serving the made-up captures of tools/make_standin.mjs.
/// PS5_ROOT = the folder to serve. Without it only the tests that need no files run.
final class CoreTests: XCTestCase {
    static let root = ProcessInfo.processInfo.environment["PS5_ROOT"]
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let tool = repo.appendingPathComponent("Helpers/ffmpeg")
    var servers: [Process] = []
    var dir: URL!
    var store: Store!
    final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var s = ""
        func add(_ d: Data) { lock.withLock { s += String(decoding: d, as: UTF8.self) } }
        var text: String { lock.withLock { s } }
    }
    let log = Log()

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("gallerytest-\(UUID().uuidString)")
        dir = URL(fileURLWithPath: "/private" + dir.path)      // the spelling the file system hands back
        store = Store(caches: dir.appendingPathComponent("c"), support: dir.appendingPathComponent("s"))
    }

    override func tearDown() {
        XCTAssertFalse(log.text.contains("CONCURRENT"), "two transfers at once")
        XCTAssertFalse(log.text.contains("WRITE"), log.text)
        servers.forEach { $0.terminate(); $0.waitUntilExit() }
        servers = []
        try? FileManager.default.removeItem(at: dir)
    }

    func serve(_ extra: [String] = []) throws -> PS5Address {
        guard let root = Self.root else { throw XCTSkip("PS5_ROOT not set") }
        let port = UInt16.random(in: 20000...50000)
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["python3", "-I", Self.repo.appendingPathComponent("tools/fake_ps5.py").path, root, "--port", "\(port)"] + extra
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        try p.run()
        servers.append(p)
        _ = out.fileHandleForReading.availableData       // "ready"
        out.fileHandleForReading.readabilityHandler = { [log] h in log.add(h.availableData) }
        return PS5Address(host: "127.0.0.1", port: port)
    }

    func list(_ a: PS5Address) throws -> [Capture] { try Catalogue.load(FTPConnection(host: a.host, port: a.port)) }

    /// The shortest capture of a kind that the stand-in really has.
    func pick(_ a: PS5Address, _ ext: String) throws -> Capture {
        let have = try list(a).filter { $0.ext == ext && FileManager.default.fileExists(atPath: Self.root! + $0.path) }
        return try XCTUnwrap(have.min { $0.size < $1.size }, "no .\(ext) in the stand-in")
    }

    // MARK: No files needed

    func testAddressTyping() {
        XCTAssertEqual(PS5Address(typed: " ftp://192.168.0.5:1337/ "), PS5Address(host: "192.168.0.5", port: 1337))
        XCTAssertEqual(PS5Address(typed: "192.168.0.5"), PS5Address(host: "192.168.0.5", port: 2121))
        for bad in ["", "  ", "1.2.3.4:x", "1.2.3.4:0", "1:2:3", "my ps5"] { XCTAssertNil(PS5Address(typed: bad), bad) }
    }

    func testGameNames() {
        XCTAssertEqual(Catalogue.gameName(title: "Grand Theft Auto VI_20261207171356*", titleID: "PPSA01547"), "Grand Theft Auto VI")
        XCTAssertEqual(Catalogue.gameName(title: "20261118053224", titleID: "NPXS40087"), "PS5 menus")
        XCTAssertEqual(Catalogue.gameName(title: "Rocket League®_20261121222118", titleID: "CUSA01433"), "Rocket League®")
        XCTAssertEqual(Catalogue.gameName(title: "", titleID: "PPSA1"), "PPSA1")
    }

    func testListLines() {
        let e = FTPConnection.parse(listLine: "-rwxrwxrwx 1 0 0 412619 Dec 23 16:58 my icon 0.png")
        XCTAssertEqual(e, FTPEntry(name: "my icon 0.png", isDirectory: false, size: 412619))
        XCTAssertNil(FTPConnection.parse(listLine: "drwxr-xr-x 2 0 0 65536 Nov 18 04:15 ."))
        XCTAssertNil(FTPConnection.parse(listLine: "garbage"))
    }

    func capture(_ path: String, game: String = "G", w: Int = 1920, h: Int = 1080, size: Int64 = 1) -> Capture {
        Capture(path: path, kind: Catalogue.kind(of: path)!, titleID: "PPSA1", game: game, date: Date(timeIntervalSince1970: 1_797_000_000),
                duration: 1, size: size, width: w, height: h)
    }

    func testNiceNameIsSafe() {
        let n = capture("/user/av_contents/photo/a/b/c/x.jxr", game: "../Ratchet & Clank: Rift/Apart\n").niceName
        XCTAssertFalse(n.contains("/") || n.contains(":") || n.contains("\n"), n)
        XCTAssertTrue(n.contains("Ratchet & Clank Rift Apart"), n)
    }

    func testVisibleSize() {
        let c = capture("/user/av_contents/video/a/b/c/x.webm")
        let s = { Converter.visibleSize(.init(width: $0, height: $1, isHDR: true), $2) }
        XCTAssert(s(1920, 1088, c) == (1920, 1080))
        XCTAssert(s(3840, 2176, capture(c.path, w: 3840, h: 2160)) == (3840, 2160))
        XCTAssert(s(1920, 1088, capture(c.path, w: 0, h: 0)) == (1920, 1080))
        XCTAssert(s(1280, 720, capture(c.path, w: 0, h: 0)) == (1280, 720))
    }

    func testRubbishIsRefused() {
        XCTAssertThrowsError(try Pictures.decodeJXR(Data()))
        XCTAssertThrowsError(try Pictures.decodeJXR(Data(repeating: 7, count: 5000)))
        XCTAssertThrowsError(try Pictures.decodeJXR(Data([0x49, 0x49, 0xBC, 1]) + Data(repeating: 0xFF, count: 5000)))
        XCTAssertNil(Catalogue.parse(database: Data(repeating: 1, count: 9000)))
    }

    func testTrimKeepsRecent() throws {
        let small = Store(caches: dir.appendingPathComponent("t"), support: dir.appendingPathComponent("t2"), limit: 1500)
        var files: [URL] = []
        for i in 0..<3 {
            let c = capture("/user/av_contents/photo/a/b/c/\(i).jpg")
            let tmp = dir.appendingPathComponent("f\(i)")
            try Data(count: 1000).write(to: tmp)
            files.append(try small.adopt(tmp, c, .hdr))
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: Double(i - 10) * 3600)],
                                                  ofItemAtPath: files[i].deletingLastPathComponent().path)
        }
        small.trim(keep: 100 * 3600)
        XCTAssertEqual(files.map { FileManager.default.fileExists(atPath: $0.path) }, [true, true, true])
        small.trim()
        XCTAssertEqual(files.map { FileManager.default.fileExists(atPath: $0.path) }, [false, false, true])
    }

    func testFolderNames() {
        XCTAssertEqual(capture("/user/av_contents/photo/a/b/c/x.jxr", game: "...hidden").folderName, "hidden")
        XCTAssertEqual(capture("/user/av_contents/photo/a/b/c/x.jxr", game: "..").folderName, "PS5")
    }

    func testWhatFitsIn10MB() {
        XCTAssertEqual(Converter.plan(duration: 15, 1920, 1080)?.height, 1080)
        XCTAssertEqual(Converter.plan(duration: 60, 1920, 1080).map { [$0.width, $0.height, $0.fps] }, [854, 480, 30])
        XCTAssertNil(Converter.plan(duration: 900, 1920, 1080))
    }

    func testNewCapturesOnceTheyStopGrowing() {
        var a = AutoSave(since: Date(timeIntervalSince1970: 1_796_999_999)), later = AutoSave(since: Date(timeIntervalSince1970: 1_797_000_001))
        let small = capture("/user/av_contents/video/a/b/c/x.webm", size: 5), whole = capture(small.path, size: 9)
        XCTAssertTrue(a.ready([small]) == ([], true))
        XCTAssertTrue(a.ready([whole]) == ([], true))
        XCTAssertTrue(a.ready([whole]) == ([whole], false))
        a.done(whole)
        XCTAssertTrue(a.ready([whole]) == ([], false))
        XCTAssertTrue(later.ready([whole]) == ([], false))
    }

    func testNewerVersion() {
        XCTAssertEqual(Update.parse(#"{"tag_name":"v1.10.0","x":1}"#, current: "1.9.2")?.version, "1.10.0")
        XCTAssertEqual(Update.parse(#"<link href="https://github.com/a/b/releases/tag/v2.0"/>"#, current: "1.9.2")?.version, "2.0")
        for s in [#"{"tag_name":"v1.9.2"}"#, #"{"tag_name":"nightly"}"#, "", "<html>"] { XCTAssertNil(Update.parse(s, current: "1.9.2"), s) }
    }

    /// Firmwares differ in what else they note down.
    func testListOfAnotherFirmware() throws {
        let f = dir.appendingPathComponent("s/x.db")
        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(f.path, &db), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(db, """
            CREATE TABLE tbl_PhotoVideo (content_path TEXT, title TEXT, duration INTEGER, extra BLOB);
            INSERT INTO tbl_PhotoVideo VALUES ('/av_contents/video/NPXS40087/PPSA00001/1ab/20260102_030405_00000001.webm', 'Some Game_20260102030405', 12, NULL);
            INSERT INTO tbl_PhotoVideo VALUES ('/av_contents/photo/NPXS40087/PPSA00001/1ab/nonsense.jxr', '', 0, NULL);
            """, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)
        let l = try XCTUnwrap(Catalogue.parse(database: Data(contentsOf: f)))
        XCTAssertEqual(l.map(\.game), ["Some Game"])
        XCTAssertEqual(l.map(\.duration), [12])
        XCTAssertEqual(l.first?.date, Capture.pathStamp.date(from: "20260102_030405"))
    }

    // MARK: Against the stand-in

    func testClipUnder10MB() async throws {
        let a = try serve()
        let cap = try pick(a, "webm")
        let url = try Fetcher(store: store, tool: Self.tool).fetch(cap, format: .small, from: a, cancel: JobToken()) { _ in }
        try await check(url, cap, codec: kCMVideoCodecType_H264, hdr: false)
        XCTAssertLessThanOrEqual(try XCTUnwrap(url.resourceValues(forKeys: [.fileSizeKey]).fileSize), 10_000_000)
    }

    func testClipAsItIsOnTheConsole() throws {
        let a = try serve(["--cut", "1000000"])
        let cap = try pick(a, "webm")
        let url = try Fetcher(store: store, tool: Self.tool).fetch(cap, format: .original, from: a, cancel: JobToken()) { _ in }
        XCTAssertEqual(url.pathExtension, "webm")
        XCTAssertEqual(try Data(contentsOf: url), try Data(contentsOf: URL(fileURLWithPath: Self.root! + cap.path)))
    }

    func testDatabaseList() throws {
        let l = try list(serve())
        XCTAssertEqual(l.count, 19)
        XCTAssertEqual(l.map(\.date), l.map(\.date).sorted(by: >))
        XCTAssertEqual(Set(l.map(\.id)).count, l.count)
        XCTAssertTrue(l.allSatisfy { $0.size > 0 && !$0.game.isEmpty && $0.game.range(of: #"\d{14}"#, options: .regularExpression) == nil })
        XCTAssertTrue(l.filter { $0.kind == .video }.allSatisfy { $0.duration > 0 })
    }

    func testWalkWhenTheDatabaseIsRefused() throws {
        let known = try list(serve())
        let a = try serve(["--refuse-db"])
        let c = try FTPConnection(host: a.host, port: a.port)
        let fresh = try Catalogue.load(c)
        XCTAssertEqual(fresh.count, 19)
        XCTAssertTrue(fresh.allSatisfy { $0.size > 0 })
        let named = try Catalogue.load(c, known: known)
        XCTAssertEqual(named.map(\.path), fresh.map(\.path))
        XCTAssertTrue(named.contains { $0.game == "Skyward Isles" })
    }

    func testEveryThumbnail() throws {
        let a = try serve()
        let c = try FTPConnection(host: a.host, port: a.port)
        var bad: [String] = []
        for cap in try list(a) {
            var ok = false
            for p in cap.thumbnailPaths where !ok {
                do {
                    let j = try Pictures.smallJPEG(from: c.read(p))
                    let s = try XCTUnwrap(CGImageSourceCreateWithData(j as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
                    ok = s.width <= 600 && s.width > 300
                } catch GalleryError.missing {}
            }
            if !ok { bad.append(cap.path) }
        }
        XCTAssertEqual(bad, [])
    }

    func testPhotoBothWays() throws {
        let a = try serve()
        let cap = try pick(a, "jxr")
        let f = Fetcher(store: store, tool: Self.tool)
        for format in ShareFormat.allCases {
            let url = try f.fetch(cap, format: format, from: a, cancel: JobToken()) { _ in }
            if format == .original { XCTAssertEqual(try Data(contentsOf: url), try Data(contentsOf: URL(fileURLWithPath: Self.root! + cap.path))); continue }
            let src = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
            let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as! [CFString: Any]
            XCTAssertEqual(props[kCGImagePropertyPixelWidth] as? Int, cap.width)
            XCTAssertEqual((props[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifDateTimeOriginal] as? String,
                           Pictures.exifStamp.string(from: cap.date))
            if format == .standard {
                XCTAssertNil(CGImageSourceCopyAuxiliaryDataInfoAtIndex(src, 0, kCGImageAuxiliaryDataTypeISOGainMap))
                XCTAssertEqual(CGImageSourceCreateImageAtIndex(src, 0, nil)?.colorSpace?.name, CGColorSpace.sRGB)
            }
        }
        XCTAssertNotNil(store.readyFile(cap, .hdr))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.work.path), [])
    }

    /// Some HDR screenshots are bright enough to need a gain map; at least one of these must get one.
    func testGainMap() throws {
        let a = try serve()
        let f = Fetcher(store: store, tool: Self.tool)
        let some = try list(a).filter { $0.ext == "jxr" }.sorted { $0.size > $1.size }.prefix(3)
        let maps = try some.filter {
            let u = try f.fetch($0, format: .hdr, from: a, cancel: JobToken()) { _ in }
            return CGImageSourceCopyAuxiliaryDataInfoAtIndex(CGImageSourceCreateWithURL(u as CFURL, nil)!, 0, kCGImageAuxiliaryDataTypeISOGainMap) != nil
        }
        XCTAssertEqual(maps.count, 3)
    }

    func check(_ url: URL, _ cap: Capture, codec: FourCharCode, hdr: Bool) async throws {
        let asset = AVURLAsset(url: url)
        let track = try await XCTUnwrapAsync(asset.loadTracks(withMediaType: .video).first)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        let (size, formats, playable, length) = (try await track.load(.naturalSize), try await track.load(.formatDescriptions),
                                                 try await asset.load(.isPlayable), try await asset.load(.duration).seconds)
        XCTAssertTrue(playable)
        XCTAssertEqual(audio.count, 1)
        XCTAssertEqual(size, CGSize(width: cap.width, height: cap.height))
        XCTAssertEqual(length, cap.duration, accuracy: 0.3)
        XCTAssertEqual(CMFormatDescriptionGetMediaSubType(formats[0]), codec)
        let tf = CMFormatDescriptionGetExtension(formats[0], extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
        XCTAssertEqual(tf, (hdr ? kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ : kCMFormatDescriptionTransferFunction_ITU_R_709_2) as String)
        XCTAssertFalse(CMFormatDescriptionGetExtension(formats[0], extensionKey: kCMFormatDescriptionExtension_FullRangeVideo) as? Bool ?? false, "blacks would be grey")
        let made = try await asset.load(.creationDate)?.load(.dateValue)
        XCTAssertEqual(made?.timeIntervalSince1970 ?? 0, cap.date.timeIntervalSince1970, accuracy: 1)
    }

    func XCTUnwrapAsync<T>(_ v: T?) async throws -> T { try XCTUnwrap(v) }

    func testHDRClipWithADropOnTheWay() async throws {
        let a = try serve(["--cut", "1000000", "--cuts", "2"])
        let cap = try pick(a, "webm")
        let f = Fetcher(store: store, tool: Self.tool)
        var last = 0.0, live: URL?
        let url = try f.fetch(cap, format: .hdr, from: a, cancel: JobToken(), live: { live = $0 }) { last = $0.fraction }
        try await check(url, cap, codec: kCMVideoCodecType_HEVC, hdr: true)
        XCTAssertGreaterThan(last, 0.5)
        let list = try String(contentsOf: XCTUnwrap(live), encoding: .utf8)
        XCTAssertTrue(list.contains("#EXT-X-ENDLIST") && list.contains("EVENT"), list)
        Fetcher.discardLive(live!)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.work.path), [])
        // The other format now comes from the copy on this Mac, with the console gone.
        servers.forEach { $0.terminate() }
        let std = try f.fetch(cap, format: .standard, from: a, cancel: JobToken()) { _ in }
        try await check(std, cap, codec: kCMVideoCodecType_H264, hdr: false)
    }

    func testStandardClipStraightFromTheConsole() async throws {
        let a = try serve()
        let cap = try pick(a, "webm")
        let url = try Fetcher(store: store, tool: Self.tool).fetch(cap, format: .standard, from: a, cancel: JobToken()) { _ in }
        try await check(url, cap, codec: kCMVideoCodecType_H264, hdr: false)
        XCTAssertNil(store.readyFile(cap, .hdr))
    }

    func testPlainClip() async throws {
        let a = try serve(["--cut", "500000"])
        let cap = try pick(a, "mp4")
        let url = try Fetcher(store: store, tool: Self.tool).fetch(cap, format: .hdr, from: a, cancel: JobToken()) { _ in }
        try await check(url, cap, codec: kCMVideoCodecType_H264, hdr: false)
        XCTAssertEqual(store.readyFile(cap, .standard), url)
    }

    func testCancelIsQuickAndLeavesNothing() throws {
        let a = try serve(["--rate", "800000"])
        let cap = try pick(a, "webm")
        let token = JobToken()
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) { token.cancel() }
        let t = Date()
        XCTAssertThrowsError(try Fetcher(store: store, tool: Self.tool).fetch(cap, format: .hdr, from: a, cancel: token, live: { _ in }) { _ in }) {
            XCTAssertEqual($0 as? GalleryError, .cancelled)
        }
        XCTAssertLessThan(Date().timeIntervalSince(t), 3)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: store.work.path), [])
        XCTAssertNil(store.readyFile(cap, .hdr))
    }

    func testGoneFromTheConsole() throws {
        let a = try serve()
        XCTAssertThrowsError(try Fetcher(store: store, tool: Self.tool)
            .fetch(capture("/user/av_contents/photo/a/b/c/gone.jxr"), format: .hdr, from: a, cancel: JobToken()) { _ in }) {
            XCTAssertEqual($0 as? GalleryError, .missing)
        }
    }

    /// A long share is under way, somebody opens a photo: the photo comes at once, the share still ends up whole.
    func testUrgentGoesFirst() async throws {
        let a = try serve(["--rate", "2500000", "--log"])
        let clip = try XCTUnwrap(list(a).filter { $0.ext == "webm" }.max { $0.size < $1.size }), photo = try pick(a, "jxr")
        let f = Fetcher(store: store, tool: Self.tool)
        async let slow = Task.detached { try f.fetch(clip, format: .hdr, from: a, cancel: JobToken()) { _ in } }.value
        try await Task.sleep(for: .seconds(1.2))
        _ = try f.fetch(photo, format: .hdr, from: a, cancel: JobToken(urgent: true)) { _ in }
        try await check(slow, clip, codec: kCMVideoCodecType_HEVC, hdr: true)
        // As the console sees it: the clip, then the photo in the middle of it, then the rest of the clip.
        let asked = log.text.split(separator: "\n").filter { $0.hasPrefix("RETR") && !$0.contains(".db") }.map(String.init)
        XCTAssertEqual(asked.count, 3, log.text)
        guard asked.count == 3 else { return }
        XCTAssertTrue(asked[0].contains(clip.path) && asked[0].hasSuffix(" 0"))
        XCTAssertTrue(asked[1].contains(photo.path))
        XCTAssertTrue(asked[2].contains(clip.path) && !asked[2].hasSuffix(" 0"))
    }

    func testThumbnailLoader() throws {
        let a = try serve()
        let l = try list(a), want = l[l.count - 1]
        let got = Log(), all = expectation(description: "all")
        all.expectedFulfillmentCount = l.count
        let loader = ThumbnailLoader(store: store, gate: Gate()) { got.add(Data(($0.path + "\n").utf8)); all.fulfill() }
        loader.load(l, from: a)
        loader.want(want)
        wait(for: [all], timeout: 30)
        let order = got.text.split(separator: "\n").map(String.init)
        XCTAssertLessThan(try XCTUnwrap(order.firstIndex(of: want.path)), 3)
        XCTAssertTrue(l.allSatisfy { FileManager.default.fileExists(atPath: store.thumbnail($0).path) })
    }

    func testLiveServer() async throws {
        let s = try LiveServer(store: store)
        let d = store.work.appendingPathComponent("x/live")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        try Data("0123456789".utf8).write(to: d.appendingPathComponent("a.m4s"))
        let u = try XCTUnwrap(s.url(for: d.appendingPathComponent("a.m4s")))
        let whole = try await URLSession.shared.data(from: u)
        XCTAssertEqual(String(decoding: whole.0, as: UTF8.self), "0123456789")
        var r = URLRequest(url: u)
        r.setValue("bytes=2-4", forHTTPHeaderField: "Range")
        let some = try await URLSession.shared.data(for: r)
        XCTAssertEqual(String(decoding: some.0, as: UTF8.self), "234")
        XCTAssertEqual((some.1 as? HTTPURLResponse)?.statusCode, 206)
        let port = try XCTUnwrap(u.port)
        for bad in ["/x/live/a.m4s", "/../../../etc/passwd", "/"] {
            let res = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)\(bad)")!).1 as? HTTPURLResponse
            XCTAssertEqual(res?.statusCode, 404, bad)
        }
        XCTAssertNil(s.url(for: URL(fileURLWithPath: "/etc/passwd")))
    }

    func testStorageStuck() throws {
        let a = try serve(["--stall"])
        let c = try FTPConnection(host: a.host, port: a.port, timeout: 2)
        XCTAssertThrowsError(try Catalogue.load(c)) { XCTAssertEqual($0 as? GalleryError, .stalled) }
        XCTAssertEqual(log.text.components(separatedBy: "STALLED").count, 2, "it must not keep asking")
    }

    func testFindsThePS5() throws {
        let a = try serve()
        LocalNetwork.ports = [9, a.port]
        LocalNetwork.hostsToTry = ["127.0.0.1"]
        XCTAssertEqual(LocalNetwork.findPS5(), a)
        LocalNetwork.ports = [9]
        XCTAssertNil(LocalNetwork.findPS5())
        XCTAssertEqual(LocalNetwork.candidates().count % 253, 0)
    }

    func testNobodyHome() throws {
        let t = Date()
        XCTAssertThrowsError(try FTPConnection(host: "127.0.0.1", port: 9)) { XCTAssertEqual($0 as? GalleryError, .unreachable("127.0.0.1")) }
        XCTAssertLessThan(Date().timeIntervalSince(t), 6)
    }
}
