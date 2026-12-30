// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import AppKit
import GalleryCore
import SwiftUI
import UniformTypeIdentifiers

/// The thumbnails. AppKit's collection view brings rubber-band selection, shift and arrow keys, and dragging files out.
struct GridView: NSViewRepresentable {
    let sections: [DaySection]
    let model: AppModel

    func makeCoordinator() -> Coordinator { Coordinator(model) }

    func makeNSView(context: Context) -> NSScrollView {
        let grid = Grid()
        grid.owner = context.coordinator
        grid.collectionViewLayout = Self.layout()
        grid.isSelectable = true
        grid.allowsMultipleSelection = true
        grid.allowsEmptySelection = true
        grid.backgroundColors = [.clear]
        grid.setDraggingSourceOperationMask(.copy, forLocal: false)
        grid.register(Tile.self, forItemWithIdentifier: Tile.id)
        grid.register(DayHeader.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader, withIdentifier: DayHeader.id)
        let scroll = NSScrollView()
        scroll.documentView = grid
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        context.coordinator.attach(grid)
        return scroll
    }

    func updateNSView(_ v: NSScrollView, context: Context) {
        context.coordinator.show(sections)
        context.coordinator.select(model.selection)
        context.coordinator.focus(model.viewing == nil)
    }

    private static func layout() -> NSCollectionViewLayout {
        NSCollectionViewCompositionalLayout { _, env in
            let side: CGFloat = 20, gap: CGFloat = 14
            let width = env.container.effectiveContentSize.width - side * 2
            let columns = max(2, Int((width + gap) / (230 + gap)))
            let tile = ((width - gap * CGFloat(columns - 1)) / CGFloat(columns)).rounded(.down)
            let height = (tile * 9 / 16).rounded() + Tile.captionHeight
            let item = NSCollectionLayoutItem(layoutSize: .init(widthDimension: .absolute(tile), heightDimension: .absolute(height)))
            let row = NSCollectionLayoutGroup.horizontal(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(height)),
                                                         subitem: item, count: columns)
            row.interItemSpacing = .fixed(gap)
            let s = NSCollectionLayoutSection(group: row)
            s.interGroupSpacing = 12
            s.contentInsets = .init(top: 2, leading: side, bottom: 18, trailing: side)
            s.boundarySupplementaryItems = [.init(layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(38)),
                                                  elementKind: NSCollectionView.elementKindSectionHeader, alignment: .top)]
            return s
        }
    }

    @MainActor final class Coordinator: NSObject, NSCollectionViewDelegate {
        let model: AppModel
        private weak var grid: Grid?
        private var source: NSCollectionViewDiffableDataSource<Date, String>!
        private var byID: [String: Capture] = [:]
        private var sections: [DaySection] = []
        private let images = NSCache<NSString, NSImage>()
        private var hadFocus = false

        init(_ m: AppModel) {
            model = m
            super.init()
            images.totalCostLimit = 160 << 20
        }

        func attach(_ g: Grid) {
            grid = g
            g.delegate = self
            source = .init(collectionView: g) { [weak self] g, path, id in
                let t = g.makeItem(withIdentifier: Tile.id, for: path) as! Tile
                if let self, let c = byID[id] { fill(t, c) }
                return t
            }
            source.supplementaryViewProvider = { [weak self] g, kind, path in
                let h = g.makeSupplementaryView(ofKind: kind, withIdentifier: DayHeader.id, for: path) as! DayHeader
                if let self, sections.indices.contains(path.section) { h.set(sections[path.section]) }
                return h
            }
            model.thumbnailArrived = { [weak self] c in
                guard let self, let p = source.indexPath(for: c.id), let t = self.grid?.item(at: p) as? Tile else { return }
                picture(t, c)
            }
        }

        func show(_ new: [DaySection]) {
            guard new != sections else { return }
            let first = sections.isEmpty
            sections = new
            byID = Dictionary(new.flatMap(\.items).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            var s = NSDiffableDataSourceSnapshot<Date, String>()
            for d in new { s.appendSections([d.day]); s.appendItems(d.items.map(\.id), toSection: d.day) }
            source.apply(s, animatingDifferences: !first && grid?.window != nil)
            // Headers that stay on screen keep their old count unless they are told.
            for case let h as DayHeader in grid?.visibleSupplementaryViews(ofKind: NSCollectionView.elementKindSectionHeader) ?? [] {
                if let d = h.day, let sec = new.first(where: { $0.day == d }) { h.set(sec) }
            }
        }

        func select(_ ids: Set<String>) {
            guard let g = grid else { return }
            let want = Set(ids.compactMap { source.indexPath(for: $0) })
            if want != g.selectionIndexPaths { g.selectionIndexPaths = want }
        }

        /// Gives the keyboard back to the grid when the viewer closes.
        func focus(_ on: Bool) {
            defer { hadFocus = on }
            guard on, !hadFocus, let g = grid else { return }
            DispatchQueue.main.async { [self] in
                g.window?.makeFirstResponder(g)
                // The arrows in the viewer may have led far away from where the grid was left.
                if let p = model.selection.first.flatMap({ source.indexPath(for: $0) }), let f = g.layoutAttributesForItem(at: p)?.frame,
                   !g.visibleRect.contains(f) { g.scrollToItems(at: [p], scrollPosition: .centeredVertically) }
            }
        }

        private func fill(_ t: Tile, _ c: Capture) {
            t.set(c)
            picture(t, c)
        }

        private func picture(_ t: Tile, _ c: Capture) {
            if let i = images.object(forKey: c.id as NSString) { return t.show(i, for: c.id) }
            let file = model.store.thumbnail(c)
            guard FileManager.default.fileExists(atPath: file.path) else { model.loader.want(c); return }
            DispatchQueue.global(qos: .userInitiated).async { [weak self, weak t] in
                guard let src = CGImageSourceCreateWithURL(file as CFURL, nil),
                      let cg = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) else { return }
                let i = NSImage(cgImage: cg, size: .init(width: cg.width, height: cg.height))
                DispatchQueue.main.async { self?.images.setObject(i, forKey: c.id as NSString, cost: cg.bytesPerRow * cg.height); t?.show(i, for: c.id) }
            }
        }

        // MARK: Selection and actions

        private func selectionChanged() {
            guard let g = grid else { return }
            let ids = Set(g.selectionIndexPaths.compactMap { source.itemIdentifier(for: $0) })
            if model.selection != ids { model.selection = ids }
        }
        func collectionView(_ g: NSCollectionView, didSelectItemsAt p: Set<IndexPath>) { selectionChanged() }
        func collectionView(_ g: NSCollectionView, didDeselectItemsAt p: Set<IndexPath>) { selectionChanged() }
        func collectionView(_ g: NSCollectionView, didEndDisplaying i: NSCollectionViewItem, forRepresentedObjectAt p: IndexPath) {
            if let c = (i as? Tile)?.capture { model.loader.unwant(c) }
        }

        /// Where a shift-click starts counting from.
        var anchor: String?

        func toggle(_ id: String) {
            model.selection.formSymmetricDifference([id])
            if model.selection.contains(id) { anchor = id }
        }

        /// Shift-click: everything from the last one clicked up to here.
        func extend(to c: Capture) {
            let all = model.shown
            guard let to = all.firstIndex(of: c) else { return }
            let from = all.firstIndex { $0.id == anchor } ?? to
            model.selection.formUnion(all[min(from, to)...max(from, to)].map(\.id))
            if anchor == nil { anchor = c.id }
        }
        func capture(at p: IndexPath) -> Capture? { source.itemIdentifier(for: p).flatMap { byID[$0] } }

        func openSelected() {
            if let c = model.targets.first { model.open(c) }
        }

        func menu(for p: IndexPath?) -> NSMenu? {
            guard let p, let c = capture(at: p) else { return nil }
            if !model.selection.contains(c.id) { model.selection = [c.id] }
            let items = model.targets
            let m = NSMenu()
            func add(_ t: String, _ f: @escaping () -> Void) { m.addItem(ClosureItem(t, f)) }
            add(c.kind == .video ? "Play" : "Open") { [model] in model.open(c) }
            m.addItem(.separator())
            fillMenu(m, model, items)
            return m
        }

        // MARK: Dragging out

        func collectionView(_ g: NSCollectionView, canDragItemsAt p: Set<IndexPath>, with e: NSEvent) -> Bool { true }
        func collectionView(_ g: NSCollectionView, pasteboardWriterForItemAt p: IndexPath) -> NSPasteboardWriting? {
            guard let c = capture(at: p) else { return nil }
            // A real file works everywhere. Until there is one, promise it: Finder, Mail and Messages wait for it.
            if let f = model.store.readyFile(c, model.format) { return f as NSURL }
            let kind = UTType(filenameExtension: Store.fileExtension(c, model.format)) ?? .data
            let promise = Promise(capture: c, model: model)
            let p = KeptPromiseProvider(fileType: kind.identifier, delegate: promise)
            p.keep = promise
            return p
        }
    }
}

/// Everything that can be done with captures, for a right-click in the grid and in the viewer.
@MainActor func fillMenu(_ m: NSMenu, _ model: AppModel, _ items: [Capture]) {
    let n = items.count, busy = model.batch != nil && model.batch?.ready == nil
    m.autoenablesItems = false
    func add(_ to: NSMenu, _ title: String, _ image: NSImage? = nil, _ f: @escaping () -> Void) {
        let i = ClosureItem(title, f)
        i.isEnabled = !busy
        if let image { let small = image.copy() as! NSImage; small.size = .init(width: 16, height: 16); i.image = small }
        to.addItem(i)
    }
    func sub(_ title: String) -> NSMenu {
        let i = NSMenuItem(title: title, action: nil, keyEquivalent: ""), s = NSMenu()
        s.autoenablesItems = false
        i.submenu = s
        i.isEnabled = !busy
        m.addItem(i)
        return s
    }
    let share = sub(n > 1 ? "Share \(n) Items" : "Share")
    for s in model.services(for: items) { add(share, s.menuItemTitle, s.image) { model.start(.share, items, with: s) } }
    if !share.items.isEmpty { share.addItem(.separator()) }
    add(share, "More…") { model.start(.share, items) }
    let apps = model.apps(for: items)
    if !apps.isEmpty {
        let open = sub("Open With")
        for a in apps { add(open, FileManager.default.displayName(atPath: a.path), NSWorkspace.shared.icon(forFile: a.path)) { model.start(.open(a), items) } }
    }
    add(m, "Copy") { model.start(.copy, items) }
    add(m, "Save to \(FileManager.default.displayName(atPath: model.saveFolder.path))") { model.start(.save, items) }
}

/// The provider holds its delegate weakly; this keeps the two together until the drop is finished.
private final class KeptPromiseProvider: NSFilePromiseProvider { var keep: AnyObject? }

private final class Promise: NSObject, NSFilePromiseProviderDelegate, @unchecked Sendable {
    let capture: Capture
    let model: AppModel
    private let name: String
    private static let queue = OperationQueue()
    @MainActor init(capture: Capture, model: AppModel) {
        self.capture = capture
        self.model = model
        name = "\(capture.niceName).\(Store.fileExtension(capture, model.format))"
    }

    func filePromiseProvider(_ p: NSFilePromiseProvider, fileNameForType t: String) -> String { name }
    func operationQueue(for p: NSFilePromiseProvider) -> OperationQueue { Self.queue }
    func filePromiseProvider(_ p: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler done: @escaping (Error?) -> Void) {
        nonisolated(unsafe) let done = done
        Task { @MainActor [capture, model] in
            do { try FileManager.default.copyItem(at: try await model.file(capture), to: url); done(nil) } catch {
                model.notice = Notice(text: error.localizedDescription, isProblem: true)
                done(error)
            }
        }
    }
}

private final class ClosureItem: NSMenuItem {
    private let f: () -> Void
    init(_ t: String, _ f: @escaping () -> Void) {
        self.f = f
        super.init(title: t, action: #selector(run), keyEquivalent: "")
        target = self
    }
    @available(*, unavailable) required init(coder: NSCoder) { fatalError() }
    @objc private func run() { f() }
}

final class Grid: NSCollectionView {
    weak var owner: GridView.Coordinator?

    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }

    override func mouseDown(with e: NSEvent) {
        let p = indexPathForItem(at: convert(e.locationInWindow, from: nil))
        if e.modifierFlags.contains(.shift), let p, let c = owner?.capture(at: p) {
            window?.makeFirstResponder(self)
            owner?.extend(to: c)
            return
        }
        if let p, let c = owner?.capture(at: p), let t = item(at: p)?.view as? TileView, t.isOnCheck(t.convert(e.locationInWindow, from: nil)) {
            window?.makeFirstResponder(self)
            owner?.toggle(c.id)
            return
        }
        super.mouseDown(with: e)
        guard let p, let c = owner?.capture(at: p) else { return }
        owner?.anchor = c.id
        if e.clickCount == 2 { owner?.model.open(c) }
    }

    override func keyDown(with e: NSEvent) {
        switch e.keyCode {
        case 36, 49, 76: owner?.openSelected()          // return, space, enter
        case 53: owner?.model.selection = []            // escape
        default: super.keyDown(with: e)
        }
    }

    override func menu(for e: NSEvent) -> NSMenu? { owner?.menu(for: indexPathForItem(at: convert(e.locationInWindow, from: nil))) }
}

final class DayHeader: NSView, NSCollectionViewElement {
    static let id = NSUserInterfaceItemIdentifier("day")
    private let label = NSTextField(labelWithString: "")
    private(set) var day: Date?

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([label.leadingAnchor.constraint(equalTo: leadingAnchor),
                                     label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor),
                                     label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8)])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func set(_ s: DaySection) {
        day = s.day
        let cal = Calendar.current
        let name = cal.isDateInToday(s.day) ? "Today" : cal.isDateInYesterday(s.day) ? "Yesterday"
            : s.day.formatted(cal.isDate(s.day, equalTo: .now, toGranularity: .year)
                ? .dateTime.weekday(.wide).day().month(.wide) : .dateTime.day().month(.wide).year())
        let t = NSMutableAttributedString(string: name, attributes: [.font: NSFont.systemFont(ofSize: 15, weight: .semibold), .foregroundColor: NSColor.labelColor])
        t.append(NSAttributedString(string: "  \(s.items.count)", attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.secondaryLabelColor]))
        label.attributedStringValue = t
    }
}

final class Tile: NSCollectionViewItem {
    static let id = NSUserInterfaceItemIdentifier("tile")
    static let captionHeight: CGFloat = 40
    private(set) var capture: Capture?
    private var tile: TileView { view as! TileView }

    override func loadView() { view = TileView() }

    func set(_ c: Capture) {
        capture = c
        tile.picture.contents = nil
        tile.name.stringValue = c.game
        tile.time.stringValue = c.date.formatted(date: .omitted, time: .shortened)
        let s = Int(c.duration.rounded())
        tile.length.stringValue = c.kind == .photo ? "" : s == 0 ? "Video" : s >= 3600
            ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
        tile.badge.isHidden = c.kind == .photo
        tile.setAccessibilityLabel("\(c.kind == .video ? "Video" : "Photo"), \(c.game), \(c.date.formatted())")
        tile.needsLayout = true
        mark()
    }

    func show(_ i: NSImage, for id: String) {
        guard capture?.id == id else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tile.picture.contents = i
        CATransaction.commit()
    }

    override var isSelected: Bool { didSet { mark() } }
    override var highlightState: NSCollectionViewItem.HighlightState { didSet { mark() } }
    private func mark() { tile.selected = highlightState == .forSelection || (isSelected && highlightState != .forDeselection) }
    override func prepareForReuse() { super.prepareForReuse(); capture = nil; tile.picture.contents = nil }
}

final class TileView: NSView {
    let picture = CALayer(), frameLayer = CALayer()
    let name = NSTextField(labelWithString: ""), time = NSTextField(labelWithString: ""), length = NSTextField(labelWithString: "")
    let badge = NSView(), check = NSImageView()
    private let canvas = NSView()
    private var hovering = false { didSet { update() } }
    var selected = false { didSet { if selected != oldValue { update() } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        canvas.wantsLayer = true
        canvas.layer?.addSublayer(picture)
        canvas.layer?.addSublayer(frameLayer)
        picture.contentsGravity = .resizeAspectFill
        picture.masksToBounds = true
        picture.cornerRadius = 8
        picture.cornerCurve = .continuous
        frameLayer.cornerRadius = 11
        frameLayer.cornerCurve = .continuous
        addSubview(canvas)
        name.font = .systemFont(ofSize: 12, weight: .medium)
        name.lineBreakMode = .byTruncatingTail
        time.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        time.textColor = .secondaryLabelColor
        badge.wantsLayer = true
        badge.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.65).cgColor
        badge.layer?.cornerRadius = 5
        length.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        length.textColor = .white
        badge.addSubview(length)
        [name, time, badge, check].forEach(addSubview)
        update()
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    /// The corner that adds a tile to the selection or takes it out without holding a key.
    func isOnCheck(_ p: NSPoint) -> Bool { CGRect(x: 0, y: 0, width: 36, height: 36).contains(p) }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let h = bounds.height - Tile.captionHeight
        canvas.frame = CGRect(x: 0, y: 0, width: bounds.width, height: h)
        picture.frame = canvas.bounds
        frameLayer.frame = canvas.bounds.insetBy(dx: -3, dy: -3)
        name.frame = CGRect(x: 0, y: h + 5, width: bounds.width, height: 16)
        time.frame = CGRect(x: 0, y: h + 21, width: bounds.width, height: 15)
        length.sizeToFit()
        let w = length.frame.width + 10
        badge.frame = CGRect(x: bounds.width - w - 7, y: h - 18 - 7, width: w, height: 18)
        length.setFrameOrigin(CGPoint(x: 5, y: (18 - length.frame.height) / 2))
        check.frame = CGRect(x: 5, y: 5, width: 26, height: 26)
        CATransaction.commit()
    }

    override func updateLayer() { update() }
    override var wantsUpdateLayer: Bool { true }

    private func update() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            picture.backgroundColor = NSColor.quaternaryLabelColor.cgColor
            frameLayer.borderColor = NSColor.controlAccentColor.cgColor
        }
        frameLayer.borderWidth = selected ? 3 : 0
        CATransaction.commit()
        check.isHidden = !(selected || hovering)
        let look = NSImage.SymbolConfiguration(pointSize: 18, weight: .semibold)
            .applying(.init(paletteColors: selected ? [.white, .controlAccentColor] : [.white, .black.withAlphaComponent(0.35)]))
        check.image = NSImage(systemSymbolName: selected ? "checkmark.circle.fill" : "circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(selected ? look : look.applying(.init(paletteColors: [.white.withAlphaComponent(0.75)])))
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with e: NSEvent) { hovering = true }
    override func mouseExited(with e: NSEvent) { hovering = false }
}
