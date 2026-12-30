// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import AppKit
import GalleryCore
import Observation
import UniformTypeIdentifiers

enum KindFilter: String, CaseIterable { case all = "All", photos = "Photos", videos = "Videos" }

struct DaySection: Identifiable, Equatable {
    let day: Date
    let items: [Capture]
    var id: Date { day }
}

/// One capture on its way from the PS5. The viewer and a share can wait for the same job.
@MainActor @Observable final class Job {
    let capture: Capture
    var fraction = 0.0
    var speed = 0.0
    var live: URL?
    @ObservationIgnored let token: JobToken
    @ObservationIgnored var users = 0
    @ObservationIgnored var watched = false          // the viewer is playing `live`
    @ObservationIgnored var task: Task<URL, Error>!
    init(_ c: Capture, urgent: Bool) { capture = c; token = JobToken(urgent: urgent) }
}

enum Purpose: Equatable { case share, save, copy, open(URL) }

@MainActor @Observable final class Batch {
    let purpose: Purpose
    let items: [Capture]
    var index = 0
    var fraction = 0.0
    var speed = 0.0
    var ready: [URL]?                                // finished while the app was in the background
    @ObservationIgnored var cancelled = false
    @ObservationIgnored var current: Job?
    @ObservationIgnored let service: NSSharingService?          // nil: the system's own share sheet
    init(_ p: Purpose, _ i: [Capture], _ s: NSSharingService?) { purpose = p; items = i; service = s }
}

struct Notice: Equatable {
    var text: String
    var isProblem = false
    var show: [URL] = []
}

@MainActor @Observable final class AppModel {
    enum Phase: Equatable { case searching, loading, online, offline(String) }

    var phase = Phase.searching
    var captures: [Capture] = [] { didSet { rebuild() } }
    var kind = KindFilter.all { didSet { rebuild() } }
    var game: String? { didSet { rebuild() } }
    var search = "" { didSet { if search != oldValue { rebuild() } } }
    private(set) var sections: [DaySection] = []
    private(set) var shown: [Capture] = []
    private(set) var games: [(name: String, count: Int)] = []
    var selection: Set<String> = []
    var viewing: Capture?
    var format: ShareFormat { didSet { UserDefaults.standard.set(format.rawValue, forKey: "shareFormat") } }
    var batch: Batch?
    var notice: Notice? { didSet { if notice != nil { fadeNotice() } } }
    var askingAddress = false
    var update: Update?
    var saveFolder: URL { didSet { UserDefaults.standard.set(saveFolder.path, forKey: "saveFolder") } }
    var perGame: Bool { didSet { UserDefaults.standard.set(perGame, forKey: "perGame") } }
    var savesByItself: Bool { autoSave != nil }
    private(set) var address: PS5Address?

    @ObservationIgnored var pasteboard = NSPasteboard.general
    @ObservationIgnored let store: Store
    @ObservationIgnored let fetcher: Fetcher
    @ObservationIgnored let gate = Gate()
    @ObservationIgnored var loader: ThumbnailLoader!
    @ObservationIgnored lazy var server = try? LiveServer(store: store)
    @ObservationIgnored var thumbnailArrived: ((Capture) -> Void)?
    @ObservationIgnored weak var shareAnchor: NSView?
    @ObservationIgnored private var jobs: [String: Job] = [:]
    @ObservationIgnored private var refreshing: Task<Void, Never>?
    @ObservationIgnored private var lastRefresh = Date.distantPast
    @ObservationIgnored private var sharer: Sharer?
    @ObservationIgnored var focusSearch: (() -> Void)?
    private var autoSave: AutoSave? { didSet { UserDefaults.standard.set(autoSave.flatMap { try? JSONEncoder().encode($0) }, forKey: "autoSave") } }
    @ObservationIgnored private var looking: Task<Void, Never>?
    @ObservationIgnored private var awake: NSObjectProtocol?
    @ObservationIgnored private var saving = false
    @ObservationIgnored private var servicesByKind: [String: [NSSharingService]] = [:]

    init() {
        let env = ProcessInfo.processInfo.environment
        let home = env["PS5GALLERY_HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }        // tests keep apart from the real thing
        store = Store(caches: home?.appendingPathComponent("caches"), support: home?.appendingPathComponent("support"))
        store.clearWork()
        let tool = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/ffmpeg")
        fetcher = Fetcher(store: store, tool: env["PS5GALLERY_FFMPEG"].map { URL(fileURLWithPath: $0) } ?? tool, gate: gate)
        format = UserDefaults.standard.string(forKey: "shareFormat").flatMap(ShareFormat.init) ?? .hdr
        address = UserDefaults.standard.string(forKey: "ps5").flatMap(PS5Address.init(typed:))
        saveFolder = (env["PS5GALLERY_DOWNLOADS"] ?? UserDefaults.standard.string(forKey: "saveFolder")).map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        perGame = UserDefaults.standard.bool(forKey: "perGame")
        autoSave = UserDefaults.standard.data(forKey: "autoSave").flatMap { try? JSONDecoder().decode(AutoSave.self, from: $0) }
        loader = ThumbnailLoader(store: store, gate: gate) { [weak self] c in
            DispatchQueue.main.async { self?.thumbnailArrived?(c) }
        }
        captures = store.loadList()
        rebuild()
        let store = store
        DispatchQueue.global(qos: .utility).async { store.trim() }
        keepLooking()
        if home == nil { lookForUpdate() }
    }

    // MARK: The list

    private func rebuild() {
        let byKind = captures.filter { kind == .all || ($0.kind == .photo) == (kind == .photos) }
        games = Dictionary(grouping: byKind, by: \.game).map { ($0.key, $0.value.count) }
            .sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.localizedStandardCompare($1.0) == .orderedAscending }
        let words = Self.plain(search).split(separator: " ")
        shown = byKind.filter { c in
            guard game == nil || c.game == game else { return false }
            let name = words.isEmpty ? "" : Self.plain(c.game)
            return words.allSatisfy { name.contains($0) }
        }
        let cal = Calendar.current
        var out: [DaySection] = [], day: Date?, run: [Capture] = []
        for c in shown {
            let d = cal.startOfDay(for: c.date)
            if d != day {
                if let day { out.append(DaySection(day: day, items: run)) }
                day = d
                run = []
            }
            run.append(c)
        }
        if let day { out.append(DaySection(day: day, items: run)) }
        sections = out
        selection.formIntersection(shown.map(\.id))
    }

    /// Accents, capitals and trademark signs don't matter in a search.
    private static func plain(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil).filter { !"™®©".contains($0) }
    }

    func refreshIfStale() { if Date().timeIntervalSince(lastRefresh) > 15 { refresh() } }

    /// `quiet`: nobody asked for it, so it shows nothing and gives up at once when the console isn't there.
    func refresh(quiet: Bool = false) {
        guard refreshing == nil else { return }
        if quiet && address == nil { return }
        lastRefresh = Date()
        if !quiet { phase = address == nil ? .searching : .loading }
        let known = captures, saved = address, gate = gate
        refreshing = Task {
            defer { refreshing = nil }
            do {
                let (where_, list) = try await background { () -> (PS5Address, [Capture]) in
                    func load(_ a: PS5Address) throws -> [Capture] {
                        try gate.run(urgent: true) { try Catalogue.load(FTPConnection(host: a.host, port: a.port), known: known) }
                    }
                    if let saved {
                        do { return (saved, try load(saved)) } catch let e as GalleryError {
                            // The router may have given it another address since last time.
                            guard case .unreachable = e, !quiet, let found = LocalNetwork.findPS5(), found != saved else { throw e }
                            return (found, try load(found))
                        }
                    }
                    guard let found = LocalNetwork.findPS5() else { throw GalleryError.unreachable("") }
                    return (found, try load(found))
                }
                remember(where_)
                if list != captures { captures = list }
                let store = store
                Task.detached(priority: .utility) { store.saveList(list) }
                phase = .online
                loader.load(list, from: where_)
                saveNew()
            } catch {
                phase = .offline(explain(error))
                loader.load([], from: nil)
            }
        }
    }

    private func explain(_ e: Error) -> String {
        if case GalleryError.unreachable("") = e { return "No PS5 found on this network. Check that it's on and its FTP server is running." }
        return e.localizedDescription
    }

    func use(address a: PS5Address) {
        remember(a)
        askingAddress = false
        refreshing = nil
        refresh()
    }

    private func remember(_ a: PS5Address) {
        address = a
        UserDefaults.standard.set(a.port == 2121 ? a.host : "\(a.host):\(a.port)", forKey: "ps5")
    }

    // MARK: Viewer

    func open(_ c: Capture) { viewing = c }

    func step(_ by: Int) {
        guard let v = viewing, let i = shown.firstIndex(of: v), shown.indices.contains(i + by) else { return }
        viewing = shown[i + by]
    }

    func canStep(_ by: Int) -> Bool {
        guard let v = viewing, let i = shown.firstIndex(of: v) else { return false }
        return shown.indices.contains(i + by)
    }

    func closeViewer() {
        if let v = viewing { selection = [v.id] }
        viewing = nil
    }

    // MARK: Getting files

    /// Joins a job that is already running or starts one. Balance every call with `release`.
    func job(_ c: Capture, _ f: ShareFormat, viewer: Bool) -> Job {
        let f = Store.effective(f, c), key = c.path + "|" + f.rawValue
        if let j = jobs[key], !j.token.isCancelled {
            j.users += 1
            if viewer { j.token.urgent = true; j.watched = true }
            return j
        }
        let j = Job(c, urgent: viewer)
        j.users = 1
        j.watched = viewer
        jobs[key] = j
        // The HDR copy may already be on its way for the viewer; the standard one is then made from it, not fetched again.
        let other = (f == .standard || f == .small) && c.isHDR ? jobs[c.path + "|" + ShareFormat.hdr.rawValue]?.task : nil
        let fetcher = fetcher, token = j.token, ps5 = address ?? PS5Address(host: "", port: 2121)
        j.task = Task {
            defer { if jobs[key] === j { jobs[key] = nil } }
            _ = try? await other?.value
            let url = try await background {
                try fetcher.fetch(c, format: f, from: ps5, cancel: token,
                                  live: viewer && c.ext == "webm" ? { u in DispatchQueue.main.async { j.live = u } } : nil) { p in
                    DispatchQueue.main.async { j.fraction = p.fraction; j.speed = p.bytesPerSecond }
                }
            }
            j.fraction = 1
            let store = store
            Task.detached(priority: .utility) { store.trim() }
            // The live copy is only of use to a player; let go of it if nobody is watching any more.
            DispatchQueue.main.async { if !j.watched, let l = j.live { Fetcher.discardLive(l) } }
            return url
        }
        return j
    }

    func release(_ j: Job, viewer: Bool = false) {
        j.users -= 1
        if viewer {
            j.watched = false
            j.token.urgent = false
            if j.fraction >= 1, let l = j.live { Fetcher.discardLive(l) }
        }
        if j.users <= 0 { j.token.cancel() }
    }

    /// One file, ready to hand over (used when something is dragged out of the window).
    func file(_ c: Capture) async throws -> URL {
        let j = job(c, format, viewer: false)
        defer { release(j) }
        return try await j.task.value
    }

    // MARK: Saving new captures by themselves

    func saveByItself(_ on: Bool) {
        autoSave = on ? AutoSave(since: Date()) : nil
        keepLooking()
    }

    private func keepLooking(_ first: Double = 120) {
        looking?.cancel()
        looking = nil
        if let awake { ProcessInfo.processInfo.endActivity(awake) }
        awake = nil
        guard autoSave != nil else { return }
        // macOS would otherwise put a window nobody looks at to sleep.
        awake = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Saving new captures")
        looking = Task { [weak self] in
            var wait = first
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled, let self else { return }
                if batch == nil { refresh(quiet: true) }
                wait = 120
            }
        }
    }

    private func saveNew() {
        guard var a = autoSave, !saving else { return }
        let (now, more) = a.ready(captures)
        autoSave = a
        if more { keepLooking(15) }
        guard !now.isEmpty else { return }
        saving = true
        Task {
            defer { saving = false }
            var saved: [URL] = []
            for c in now {
                guard autoSave != nil else { break }
                do {
                    let f = try await file(c)
                    let to = saveFolder, own = perGame, dir = own ? to.appendingPathComponent(c.folderName) : to
                    if !FileManager.default.fileExists(atPath: dir.appendingPathComponent(f.lastPathComponent).path) {
                        saved.append(try await background { try Store.save(f, c, to: to, perGame: own) })
                    }
                    autoSave?.done(c)
                } catch let e as GalleryError where [.dropped, .cancelled].contains(e) { break } catch GalleryError.unreachable { break } catch {
                    notice = Notice(text: "New captures aren't being saved. \(error.localizedDescription)", isProblem: true)
                    break
                }
            }
            guard !saved.isEmpty else { return }
            notice = Notice(text: saved.count == 1 ? "Saved a new capture." : "Saved \(saved.count) new captures.", show: saved)
            if !NSApp.isActive { NSApp.dockTile.badgeLabel = String((Int(NSApp.dockTile.badgeLabel ?? "") ?? 0) + saved.count) }
        }
    }

    // MARK: A newer version

    private func lookForUpdate() {
        guard let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
              Date().timeIntervalSince1970 - UserDefaults.standard.double(forKey: "askedForUpdate") > 86400 else { return }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "askedForUpdate")
        Task { update = await Update.look(current: v) }
    }

    // MARK: What the Mac can share with

    /// Every service macOS has for these: AirDrop, Messages, Mail and whatever else is switched on in System Settings.
    /// macOS only answers for files that exist, so it is asked about empty ones of the same kind.
    func services(for items: [Capture]) -> [NSSharingService] {
        let kinds = Set(items.map { Store.fileExtension($0, format) }), key = kinds.sorted().joined(separator: " ") + (items.count > 1 ? "+" : "")
        guard !kinds.isEmpty else { return [] }
        if let s = servicesByKind[key] { return s }
        let dir = store.caches.appendingPathComponent("samples", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let files = kinds.sorted().flatMap { e in (items.count > 1 ? ["a", "b"] : ["a"]).map { dir.appendingPathComponent("\($0).\(e)") } }
        for f in files where !FileManager.default.fileExists(atPath: f.path) { try? Data().write(to: f) }
        let s = Self.shareServices(files as NSArray)
        servicesByKind[key] = s
        return s
    }
    func forgetServices() { servicesByKind = [:] }

    /// The menu macOS offers instead opens its sheet for files that are already here. These still have to come from the PS5.
    private static func shareServices(_ files: NSArray) -> [NSSharingService] {
        let ask = NSSelectorFromString("sharingServicesForItems:")
        guard NSSharingService.responds(to: ask) else { return [] }
        return NSSharingService.perform(ask, with: files)?.takeUnretainedValue() as? [NSSharingService] ?? []
    }

    func apps(for items: [Capture]) -> [URL] {
        guard let c = items.first, Set(items.map { Store.fileExtension($0, format) }).count == 1, let t = UTType(filenameExtension: Store.fileExtension(c, format)) else { return [] }
        let own = Bundle.main.bundleURL
        return NSWorkspace.shared.urlsForApplications(toOpen: t).filter { $0 != own }
    }

    // MARK: Share, save, copy

    /// What the buttons act on: the open picture, or else the selection.
    var targets: [Capture] { viewing.map { [$0] } ?? shown.filter { selection.contains($0.id) } }

    func start(_ p: Purpose, _ items: [Capture]? = nil, with service: NSSharingService? = nil) {
        let items = items ?? targets
        guard !items.isEmpty, batch == nil || batch?.ready != nil else { return }
        notice = nil
        let b = Batch(p, items, service)
        let f = format
        batch = b
        Task {
            var files: [URL] = [], got: [Capture] = [], failed: [String] = []
            let total = max(1, Double(items.reduce(Int64(0)) { $0 + $1.size }))
            var before = 0.0
            for (i, c) in items.enumerated() where !b.cancelled {
                b.index = i
                let j = job(c, f, viewer: false)
                b.current = j
                let base = before
                let tick = Task {
                    while !Task.isCancelled {
                        b.fraction = (base + j.fraction * Double(c.size)) / total
                        b.speed = j.speed
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                }
                do { files.append(try await j.task.value); got.append(c) } catch { if !b.cancelled { failed.append(error.localizedDescription) } }
                tick.cancel()
                b.current = nil
                release(j)
                before += Double(c.size)
            }
            guard !b.cancelled, batch === b else { return }
            b.fraction = 1
            batch = nil
            if let why = failed.first {
                notice = Notice(text: files.isEmpty ? why : "\(failed.count) of \(items.count) didn't come across. \(why)", isProblem: true)
            }
            guard !files.isEmpty else { return }
            switch p {
            case .save: save(files, got, quiet: !failed.isEmpty)
            case .copy: copy(files, quiet: !failed.isEmpty)
            case .open(let app):
                do { _ = try await NSWorkspace.shared.open(files, withApplicationAt: app, configuration: .init()) } catch { notice = Notice(text: error.localizedDescription, isProblem: true) }
            case .share:
                if NSApp.isActive { share(files, with: service) } else {
                    b.ready = files
                    batch = b
                    NSApp.requestUserAttention(.informationalRequest)
                }
            }
        }
    }

    func cancelBatch() {
        guard let b = batch else { return }
        b.cancelled = true
        if let j = b.current, j.users == 1 { j.token.cancel() }      // the viewer may still want it
        batch = nil
    }

    func share(_ files: [URL], with service: NSSharingService? = nil) {
        batch = nil
        if let service, service.canPerform(withItems: files) { return service.perform(withItems: files) }
        guard let view = [shareAnchor, NSApp.mainWindow?.contentView].compactMap({ $0 }).first(where: { $0.window != nil }) else { return }
        let s = Sharer(files) { [weak self] in self?.sharer = nil }
        sharer = s
        s.show(from: view)
    }

    private func save(_ files: [URL], _ from: [Capture], quiet: Bool) {
        let to = saveFolder, own = perGame, name = FileManager.default.displayName(atPath: to.path)
        Task {
            do {
                let saved = try await background { try zip(files, from).map { try Store.save($0, $1, to: to, perGame: own) } }
                if !quiet { notice = Notice(text: saved.count == 1 ? "Saved to \(name)." : "Saved \(saved.count) items to \(name).", show: saved) }
            } catch { notice = Notice(text: "Couldn't save to \(name): \(error.localizedDescription)", isProblem: true) }
        }
    }

    private func copy(_ files: [URL], quiet: Bool) {
        pasteboard.clearContents()
        pasteboard.writeObjects(files as [NSURL])
        if !quiet { notice = Notice(text: files.count == 1 ? "Copied. Paste it anywhere." : "Copied \(files.count) items. Paste them anywhere.") }
    }

    private func fadeNotice() {
        let n = notice
        Task {
            try? await Task.sleep(for: .seconds(n?.isProblem == true ? 12 : 6))
            if notice == n { notice = nil }
        }
    }
}

/// Runs blocking work on its own thread, off Swift's small shared pool.
func background<T: Sendable>(_ f: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { k in
        DispatchQueue.global(qos: .userInitiated).async { k.resume(with: Result { try f() }) }
    }
}

/// Keeps the system share sheet alive while it is open.
@MainActor final class Sharer: NSObject, NSSharingServicePickerDelegate {
    private let picker: NSSharingServicePicker
    private let done: () -> Void
    init(_ files: [URL], done: @escaping () -> Void) {
        picker = NSSharingServicePicker(items: files)
        self.done = done
        super.init()
        picker.delegate = self
    }
    func show(from v: NSView) { picker.show(relativeTo: v.bounds, of: v, preferredEdge: .minY) }
    nonisolated func sharingServicePicker(_ p: NSSharingServicePicker, didChoose service: NSSharingService?) {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.done() } }
    }
}
