// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
#if DRIVE
// Test builds only (swift build -Xswiftc -DDRIVE): takes commands on standard input, sends real mouse and key events to the
// window and photographs it. Never part of the app that build-app.sh makes.
import AppKit
import GalleryCore

@MainActor enum Driver {
    static func start(_ m: AppModel) {
        LocalNetwork.hostsToTry = ProcessInfo.processInfo.environment["DRIVE_HOSTS"]?.split(separator: ",").map(String.init) ?? []
        LocalNetwork.ports = [2199]
        m.pasteboard = NSPasteboard(name: .init("ps5gallery-test"))        // never the person's own clipboard
        setvbuf(stdout, nil, _IOLBF, 0)
        Thread {
            while let l = readLine() {
                let gate = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { Task { @MainActor in await run(l.split(separator: " ").map(String.init), m); gate.signal() } }
                gate.wait()
            }
        }.start()
    }

    static var window: NSWindow? { NSApp.windows.first { $0.isVisible && $0.frame.width > 400 } }

    static func run(_ a: [String], _ m: AppModel) async {
        guard let c = a.first, let w = window else { return print("no window") }
        func num(_ i: Int) -> Double { a.count > i ? Double(a[i]) ?? 0 : 0 }
        switch c {
        case "wait": try? await Task.sleep(for: .seconds(num(1)))
        case "size": w.setContentSize(.init(width: num(1), height: num(2)))
        case "dark": NSApp.appearance = NSAppearance(named: a[1] == "on" ? .darkAqua : .aqua)
        case "front": NSApp.activate(ignoringOtherApps: true); w.makeKeyAndOrderFront(nil)
        case "snap": snap(w, a[1])
        case "click":            // click x y [count] [cmd|shift], from the top left of the window
            let mods: NSEvent.ModifierFlags = a.contains("cmd") ? .command : a.contains("shift") ? .shift : []
            let p = NSPoint(x: num(1), y: w.frame.height - num(2)), n = a.count > 3 ? Int(a[3]) ?? 1 : 1
            for k in 1...n {
                for t in [NSEvent.EventType.leftMouseUp, .leftMouseDown] {       // the up waits in the queue for tracking loops
                    let e = NSEvent.mouseEvent(with: t, location: p, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: k, pressure: 1)!
                    if t == .leftMouseUp { NSApp.postEvent(e, atStart: false) } else { w.sendEvent(e) }
                }
                try? await Task.sleep(for: .milliseconds(30))
            }
        case "key":
            let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: a.contains("cmd") ? .command : a.contains("shift") ? .shift : [],
                                     timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil,
                                     characters: a.count > 2 ? a[2] : "", charactersIgnoringModifiers: a.count > 2 ? a[2] : "", isARepeat: false, keyCode: UInt16(num(1)))!
            if !a.contains("cmd") || !(NSApp.mainMenu?.performKeyEquivalent(with: e) ?? false) { NSApp.sendEvent(e) }
        case "kind": m.kind = KindFilter(rawValue: a[1])!
        case "format": m.format = ShareFormat(rawValue: a[1])!
        case "game": m.game = a.count > 1 ? a.dropFirst().joined(separator: " ") : nil
        case "openfirst": if let c = m.shown.first(where: { $0.ext == a[1] && m.store.readyFile($0, .hdr) == nil }) { m.open(c) }
        case "do": m.start(a[1] == "save" ? .save : a[1] == "copy" ? .copy : .share)
        case "search": m.search = a.dropFirst().joined(separator: " ")
        case "services": print("services", m.services(for: m.targets).map(\.menuItemTitle), "apps", m.apps(for: m.targets).map { $0.deletingPathExtension().lastPathComponent })
        case "can": let f = m.targets.compactMap { m.store.readyFile($0, m.format) }; print("can", f.count, m.services(for: m.targets).filter { $0.canPerform(withItems: f) }.map(\.menuItemTitle))
        case "pergame": m.perGame = a[1] == "on"
        case "byitself": m.saveByItself(a[1] == "on")
        case "update": m.update = Update.sample
        case "menubar": for t in ["File"] { if let f = NSApp.mainMenu?.item(withTitle: t)?.submenu { for x in [f] + f.items.compactMap(\.submenu) { x.delegate?.menuNeedsUpdate?(x); x.delegate?.menuWillOpen?(x); x.update() } }; try? await Task.sleep(for: .milliseconds(200))
            print(t, (NSApp.mainMenu?.item(withTitle: t)?.submenu?.items ?? []).map { i in i.title + (i.submenu.map { "[" + $0.items.map(\.title).joined(separator: ",") + "]" } ?? "") }) }
        case "settings": NSApp.mainMenu?.items.first?.submenu?.items.first { $0.keyEquivalent == "," }.map { _ = NSApp.sendAction($0.action!, to: $0.target, from: $0) }
        case "cancel": m.cancelBatch()
        case "address": m.askingAddress = true
        case "refresh": m.refresh()
        case "menu": print("menu:", (find(w.contentView!, Grid.self)?.owner?.menu(for: IndexPath(item: Int(num(1)), section: 0))?.items ?? []).map { i in i.title + (i.submenu.map { "[" + $0.items.map(\.title).joined(separator: ",") + "]" } ?? "") })
        case "drag":
            let g = find(w.contentView!, Grid.self)!, o = g.owner!
            print("drag:", g.selectionIndexPaths.sorted().map { type(of: o.collectionView(g, pasteboardWriterForItemAt: $0)!) })
        case "state":
            print("state phase=\(m.phase) items=\(m.captures.count) shown=\(m.shown.count) sel=\(m.shown.indices.filter { m.selection.contains(m.shown[$0].id) }) grid=\(find(w.contentView!, Grid.self)?.selectionIndexPaths.count ?? -1) viewing=\(m.viewing?.niceName ?? "-") batch=\(m.batch.map { "\($0.purpose) \(Int($0.fraction * 100))%" } ?? "-") notice=\(m.notice?.text ?? "-") windows=\(NSApp.windows.filter(\.isVisible).count) focus=\(w.firstResponder.map { "\(type(of: $0))" } ?? "-")")
        case "mem": var u = rusage_info_v4(); _ = withUnsafeMutablePointer(to: &u) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) } }; print("mem", u.ri_phys_footprint >> 20, "MB")
        case "scroll": if let g = find(w.contentView!, Grid.self) { g.scroll(NSPoint(x: 0, y: num(1))) }
        case "pick": m.selection = Set(a.dropFirst().compactMap { Int($0) }.map { m.shown[$0].id })
        case "sheet": m.share(m.targets.compactMap { m.store.readyFile($0, m.format) })
        case "clip": print("clip", (m.pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []).map(\.lastPathComponent))
        case "wins": print("active=\(NSApp.isActive)", NSApp.windows.filter { $0.isVisible || $0.isSheet }.map { "\(type(of: $0)) \(Int($0.frame.width))x\(Int($0.frame.height))" })
            for v in NSApp.windows where v.isVisible && v !== w { snap(v, a[1]) }
        case "quit": NSApp.terminate(nil)
        default: print("?", c)
        }
    }

    static func find<T: NSView>(_ v: NSView, _ t: T.Type) -> T? { v as? T ?? v.subviews.lazy.compactMap { find($0, t) }.first }

    /// An app may photograph its own windows without the screen recording permission.
    static func snap(_ w: NSWindow, _ path: String) {
        typealias F = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"),
              let i = unsafeBitCast(f, to: F.self)(.null, 8, UInt32(w.windowNumber), 1 | 8)?.takeRetainedValue() else { return print("snap failed") }
        let r = NSBitmapImageRep(cgImage: i)
        try? r.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        print("snap", path, i.width, i.height)
    }
}
#endif
