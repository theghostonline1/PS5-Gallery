// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import GalleryCore
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        ZStack {
            if model.captures.isEmpty { EmptyList() } else {
                GridView(sections: model.sections, model: model)
                    .overlay { if model.shown.isEmpty { Text("Nothing here").foregroundStyle(.secondary) } }
                    .opacity(model.viewing == nil ? 1 : 0)
                    .accessibilityHidden(model.viewing != nil)
            }
            if let c = model.viewing { ViewerView(capture: c).id(c.id) }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                if !model.captures.isEmpty, case .offline(let why) = model.phase { OfflineBar(why: why) }
                if let u = model.update {
                    Strip(text: "PS5 Gallery \(u.version) is out.") {
                        Button("Get It") { NSWorkspace.shared.open(u.page) }
                        Button("Later") { model.update = nil }
                    }
                }
            }
        }
        .overlay(alignment: .bottom) { BottomBar().padding(.bottom, 18) }
        .navigationTitle(model.viewing?.game ?? "PS5 Gallery")
        .navigationSubtitle(subtitle)
        .toolbar { tools }
        .sheet(isPresented: $model.askingAddress) { AddressSheet() }
    }

    private var subtitle: String {
        if let c = model.viewing { return c.date.formatted(date: .long, time: .shortened) }
        let n = model.shown.count
        var s = n == 1 ? "1 item" : "\(n) items"
        let picked = model.targets
        if !picked.isEmpty { s += ", \(picked.count) selected" }
        if model.phase == .loading || model.phase == .searching { s += " · updating" }
        return model.captures.isEmpty ? "" : s
    }

    @ToolbarContentBuilder private var tools: some ToolbarContent {
        @Bindable var model = model
        if model.viewing != nil {
            ToolbarItem(placement: .navigation) {
                Button { model.closeViewer() } label: { Label("Back", systemImage: "chevron.left") }.help("Back to all items")
            }
        } else {
            ToolbarItem(placement: .principal) {
                Picker("Show", selection: $model.kind) { ForEach(KindFilter.allCases, id: \.self) { Text($0.rawValue) } }
                    .pickerStyle(.segmented)
                    .disabled(model.captures.isEmpty)
            }
            ToolbarItem {
                Menu {
                    Picker("Game", selection: $model.game) {
                        Text("All games").tag(String?.none)
                        Divider()
                        ForEach(model.games, id: \.name) { Text("\($0.name) (\($0.count))").tag(String?.some($0.name)) }
                    }.pickerStyle(.inline).labelsHidden()
                } label: { Text(short(model.game ?? "All games")) }
                    .labelStyle(.titleOnly)          // a toolbar shows icons only unless told otherwise
                    .help("Show one game")
                    .disabled(model.captures.isEmpty)
            }
            ToolbarItem { SearchField(model: model, text: $model.search).frame(width: 150).disabled(model.captures.isEmpty) }
        }
        ToolbarItem {
            Menu {
                Picker("Format", selection: $model.format) {
                    ForEach(ShareFormat.allCases, id: \.self) { Text("\($0.name): \($0.meaning)").tag($0) }
                }.pickerStyle(.inline).labelsHidden()
            } label: { Text(model.format.name) }
                .labelStyle(.titleOnly)
                .help("How shared, saved and copied files are made")
        }
        ToolbarItem {
            Button { model.start(.save) } label: { Label("Save", systemImage: "square.and.arrow.down") }
                .help("Save to \(FileManager.default.displayName(atPath: model.saveFolder.path))")
                .disabled(!canStart)
        }
        ToolbarItem {
            Button { model.start(.share) } label: { Label("Share", systemImage: "square.and.arrow.up") }
                .help("Share")
                .disabled(!canStart)
                .background(ShareAnchor(model: model))
        }
    }

    private func short(_ s: String) -> String { s.count > 24 ? s.prefix(23).trimmingCharacters(in: .whitespaces) + "…" : s }

    private var canStart: Bool { !model.targets.isEmpty && (model.batch == nil || model.batch?.ready != nil) }
}

extension ShareFormat {
    var name: String { switch self { case .hdr: "HDR"; case .standard: "Standard"; case .small: "Small"; case .original: "Original" } }
    var meaning: String {
        switch self {
        case .hdr: "best on newer iPhones, Macs and TVs"
        case .standard: "plays and looks right anywhere"
        case .small: "clips under 10 MB, for Discord"
        case .original: "exactly as on the PS5"
        }
    }
}

private struct SearchField: NSViewRepresentable {
    let model: AppModel
    @Binding var text: String
    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>
        init(_ t: Binding<String>) { text = t }
        func controlTextDidChange(_ n: Notification) { if let f = n.object as? NSSearchField { text.wrappedValue = f.stringValue } }
    }
    func makeCoordinator() -> Coordinator { Coordinator($text) }
    func makeNSView(context: Context) -> NSSearchField {
        let f = NSSearchField()
        f.placeholderString = "Search"
        f.setAccessibilityLabel("Search by game")
        f.delegate = context.coordinator
        f.sendsSearchStringImmediately = true
        model.focusSearch = { [weak f] in f?.window?.makeFirstResponder(f) }
        return f
    }
    func updateNSView(_ f: NSSearchField, context: Context) {
        f.isEnabled = context.environment.isEnabled
        if f.stringValue != text { f.stringValue = text }
    }
}

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var address = ""
    var body: some View {
        @Bindable var model = model
        Form {
            LabeledContent("PS5 address") {
                HStack {
                    TextField("", text: $address, prompt: Text("192.168.0.10")).labelsHidden().onSubmit(connect)
                    Button("Connect", action: connect).disabled(PS5Address(typed: address) == nil)
                }
            }
            LabeledContent("Save to") {
                HStack {
                    Text(FileManager.default.displayName(atPath: model.saveFolder.path)).lineLimit(1).truncationMode(.middle).help(model.saveFolder.path)
                    Button("Change…", action: choose)
                }
            }
            Toggle("A folder for each game", isOn: $model.perGame)
            Toggle("Save new captures by themselves while the app is open", isOn: Binding { model.savesByItself } set: { model.saveByItself($0) })
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { address = model.address?.display ?? "" }
        .onChange(of: model.address) { _, a in address = a?.display ?? "" }
    }
    private func connect() { if let a = PS5Address(typed: address) { model.use(address: a) } }
    private func choose() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.directoryURL = model.saveFolder
        p.prompt = "Choose"
        if p.runModal() == .OK, let u = p.url { model.saveFolder = u }
    }
}

/// Marks where the share sheet should point.
private struct ShareAnchor: NSViewRepresentable {
    let model: AppModel
    func makeNSView(context: Context) -> NSView { let v = NSView(); model.shareAnchor = v; return v }
    func updateNSView(_ v: NSView, context: Context) { model.shareAnchor = v }
}

private struct EmptyList: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        VStack(spacing: 14) {
            switch model.phase {
            case .searching, .loading:
                ProgressView()
                Text(model.phase == .searching ? "Looking for your PS5…" : "Reading your captures…").font(.title3)
            case .online:
                Text("No screenshots or clips yet").font(.title2.weight(.semibold))
                Text("Press Create on your controller, then refresh.").foregroundStyle(.secondary)
                Button("Refresh") { model.refresh() }
            case .offline(let why):
                Text("Can't reach your PS5").font(.title2.weight(.semibold))
                Text(why).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 420)
                HStack {
                    Button("Enter Address…") { model.askingAddress = true }
                    Button("Try Again") { model.refresh() }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(40)
    }
}

private struct OfflineBar: View {
    @Environment(AppModel.self) private var model
    let why: String
    var body: some View {
        Strip(text: why) {
            Button("Address…") { model.askingAddress = true }
            Button("Try Again") { model.refresh() }
        }
    }
}

private struct Strip<Buttons: View>: View {
    let text: String
    @ViewBuilder let buttons: Buttons
    var body: some View {
        HStack {
            Text(text).lineLimit(2)
            Spacer()
            buttons
        }
        .font(.callout)
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }
}

private struct AddressSheet: View {
    @Environment(AppModel.self) private var model
    @State private var text = ""
    private var parsed: PS5Address? { PS5Address(typed: text) }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("PS5 address").font(.headline)
            Text("The address your PS5's FTP server shows when it starts.").foregroundStyle(.secondary)
            TextField("192.168.0.10", text: $text).textFieldStyle(.roundedBorder).onSubmit(go)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { model.askingAddress = false }.keyboardShortcut(.cancelAction)
                Button("Connect", action: go).keyboardShortcut(.defaultAction).disabled(parsed == nil)
            }
        }
        .padding(20)
        .frame(width: 360)
        .onAppear {
            text = model.address?.display ?? ""
            // An open sheet would otherwise stop Quit from working.
            DispatchQueue.main.async { NSApp.windows.forEach { $0.preventsApplicationTerminationWhenModal = false } }
        }
    }
    private func go() { if let parsed { model.use(address: parsed) } }
}

/// Progress of a share, save or copy, and short messages.
private struct BottomBar: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        Group {
            if let b = model.batch { BatchBar(batch: b) } else if let n = model.notice {
                HStack(spacing: 12) {
                    if n.isProblem { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow) }
                    Text(n.text).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    if !n.show.isEmpty { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(n.show); model.notice = nil } }
                }
                .bubble()
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.batch == nil)
        .animation(.easeOut(duration: 0.2), value: model.notice)
    }
}

private struct BatchBar: View {
    @Environment(AppModel.self) private var model
    let batch: Batch
    var body: some View {
        HStack(spacing: 14) {
            if let files = batch.ready {
                Text(files.count == 1 ? "Ready to share" : "\(files.count) items ready to share")
                Button("Share") { model.share(files, with: batch.service) }.buttonStyle(.borderedProminent)
                Button("Dismiss") { model.batch = nil }
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).lineLimit(1)
                    ProgressView(value: batch.fraction)
                    Text(detail).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                .frame(width: 300)
                Button("Cancel") { model.cancelBatch() }
            }
        }
        .bubble()
    }

    private var title: String {
        batch.items.count == 1 ? "Getting it ready" : "Getting \(batch.index + 1) of \(batch.items.count) ready"
    }

    private var detail: String {
        let done = "\(Int(batch.fraction * 100))%"
        guard batch.speed > 0 else { return done }
        let left = Double(batch.items.reduce(Int64(0)) { $0 + $1.size }) * (1 - batch.fraction) / batch.speed
        let speed = ByteCountFormatter.string(fromByteCount: Int64(batch.speed), countStyle: .file)
        let time = left < 60 ? "\(max(1, Int(left))) s" : "\(Int((left / 60).rounded(.up))) min"
        return "\(done), \(speed)/s, about \(time) left"
    }
}

private extension View {
    func bubble() -> some View {
        padding(.horizontal, 18).padding(.vertical, 12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.separator) }
            .shadow(color: .black.opacity(0.18), radius: 14, y: 5)
            .frame(maxWidth: 560)
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}
