// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import AppKit
import GalleryCore
import SwiftUI

@main struct GalleryApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("PS5 Gallery", id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 720, minHeight: 480)
                .onAppear {
                    delegate.model = model
                    #if DRIVE
                    Driver.start(model)
                    #endif
                    model.refresh()
                }
        }
        .defaultSize(width: 1180, height: 780)
        .commands {
            CommandGroup(replacing: .newItem) {
                let items = model.targets
                Menu("Share") {
                    ForEach(model.services(for: items), id: \.menuItemTitle) { s in
                        Button { model.start(.share, items, with: s) } label: { Label { Text(s.menuItemTitle) } icon: { Image(nsImage: s.image) } }
                    }
                    Divider()
                    Button("More…") { model.start(.share, items) }.keyboardShortcut("s", modifiers: [.command, .shift])
                }.disabled(items.isEmpty)
                Menu("Open With") {
                    ForEach(model.apps(for: items), id: \.self) { a in Button(FileManager.default.displayName(atPath: a.path)) { model.start(.open(a), items) } }
                }.disabled(items.isEmpty)
                Button("Save to \(FileManager.default.displayName(atPath: model.saveFolder.path))") { model.start(.save) }.keyboardShortcut("s").disabled(items.isEmpty)
                Divider()
                Button("Refresh") { model.refresh() }.keyboardShortcut("r")
                Button("PS5 Address…") { model.askingAddress = true }
            }
            CommandGroup(replacing: .pasteboard) {
                Button("Copy") {
                    if NSApp.keyWindow?.firstResponder is NSText { NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil) } else { model.start(.copy) }
                }.keyboardShortcut("c")
                Button("Paste") { NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil) }.keyboardShortcut("v")
                Button("Find") { model.closeViewer(); DispatchQueue.main.async { model.focusSearch?() } }.keyboardShortcut("f")
                Button("Select All") { NSApp.sendAction(#selector(NSResponder.selectAll(_:)), to: nil, from: nil) }.keyboardShortcut("a")
            }
        }
        Settings { SettingsView().environment(model) }
    }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: AppModel?

    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSWindow.allowsAutomaticWindowTabbing = false
    }
    func applicationDidBecomeActive(_ n: Notification) {
        NSApp.dockTile.badgeLabel = nil
        model?.forgetServices()                // one may have been switched on or off in System Settings
        model?.refreshIfStale()
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ a: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ n: Notification) { model?.store.clearWork() }
}
