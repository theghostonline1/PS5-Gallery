// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import AVKit
import GalleryCore
import SwiftUI

/// One capture, large. Its small picture shows at once and is replaced as soon as the real one is here.
struct ViewerView: View {
    @Environment(AppModel.self) private var model
    let capture: Capture
    @State private var job: Job?
    @State private var file: URL?
    @State private var problem: String?
    @State private var player: AVPlayer?
    @State private var showing = false          // the player has its first frame
    @State private var keys: Any?
    @State private var clicks: Any?

    var body: some View {
        ZStack {
            Color.black
            if let i = NSImage(contentsOf: model.store.thumbnail(capture)), capture.kind == .video ? !showing : file == nil {
                Image(nsImage: i).resizable().scaledToFit()
            }
            if capture.kind == .photo, let file { HDRPicture(file: file) }
            if let player { PlayerView(player: player, showing: $showing).opacity(showing ? 1 : 0) }
            if let problem {
                Text(problem).foregroundStyle(.white).multilineTextAlignment(.center).padding(20)
                    .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 12)).frame(maxWidth: 420)
            } else if capture.kind == .video ? !showing : file == nil { waiting }
            HStack {
                arrow(-1, "chevron.left", "Newer")
                Spacer()
                arrow(1, "chevron.right", "Older")
            }.padding(.horizontal, 14)
        }
        .overlay(alignment: .top) {
            if player != nil, let job, job.fraction < 1, file == nil {
                Text("Still arriving, \(Int(job.fraction * 100))%").font(.caption).monospacedDigit().foregroundStyle(.white)
                    .padding(.horizontal, 10).padding(.vertical, 5).background(.black.opacity(0.6), in: Capsule()).padding(.top, 12)
            }
        }
        .onAppear {
            begin()
            // Taken before anything else sees them: the player would use the arrows itself once it has been clicked.
            keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
                guard !model.askingAddress, e.modifierFlags.intersection([.command, .option, .control]).isEmpty else { return e }
                switch e.keyCode {
                case 123: model.step(-1)
                case 124: model.step(1)
                case 53: model.closeViewer()
                case 49: capture.kind == .video ? playOrPause() : model.closeViewer()
                default: return e
                }
                return nil
            }
            clicks = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { e in
                guard !model.askingAddress, let v = e.window?.contentView, e.window === model.shareAnchor?.window ?? e.window, v.frame.contains(e.locationInWindow) else { return e }
                let m = NSMenu()
                fillMenu(m, model, [capture])
                NSMenu.popUpContextMenu(m, with: e, for: v)
                return nil
            }
        }
        .onDisappear(perform: end)
        .onChange(of: job?.live) { _, l in if let l, player == nil, let u = model.server?.url(for: l) { play(u) } }
    }

    private var waiting: some View {
        VStack(spacing: 8) {
            ProgressView(value: job?.fraction ?? 0).progressViewStyle(.circular).controlSize(.large).tint(.white)
            if let job, job.fraction > 0 { Text("\(Int(job.fraction * 100))%").font(.caption).monospacedDigit().foregroundStyle(.white) }
        }
        .padding(18)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 14))
        .environment(\.colorScheme, .dark)
    }

    private func arrow(_ by: Int, _ symbol: String, _ name: String) -> some View {
        Button { model.step(by) } label: {
            Image(systemName: symbol).font(.title2.weight(.semibold)).foregroundStyle(.white)
                .frame(width: 40, height: 40).background(.black.opacity(0.45), in: Circle()).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(name)
        .opacity(model.canStep(by) ? 1 : 0)
        .disabled(!model.canStep(by))
    }

    private func begin() {
        if let f = model.store.readyFile(capture, .hdr) { arrived(f); return }
        let j = model.job(capture, .hdr, viewer: true)
        job = j
        if let l = j.live, let u = model.server?.url(for: l) { play(u) }
        Task {
            do { arrived(try await j.task.value) } catch {
                if case GalleryError.cancelled = error { return }
                problem = error.localizedDescription
                player?.pause()
                player = nil
                showing = false
            }
        }
    }

    private func arrived(_ f: URL) {
        file = f
        if capture.kind == .video, player == nil { play(f) }
    }

    private func play(_ u: URL) {
        let item = AVPlayerItem(url: u)
        item.automaticallyPreservesTimeOffsetFromLive = false
        let p = AVPlayer(playerItem: item)
        p.automaticallyWaitsToMinimizeStalling = true
        player = p
        p.play()
    }

    private func playOrPause() {
        guard let p = player else { return }
        if p.timeControlStatus != .paused { return p.pause() }
        if let i = p.currentItem, i.duration.isNumeric, p.currentTime() >= i.duration { p.seek(to: .zero) }
        p.play()
    }

    private func end() {
        if let keys { NSEvent.removeMonitor(keys) }
        keys = nil
        if let clicks { NSEvent.removeMonitor(clicks) }
        clicks = nil
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        if let job { model.release(job, viewer: true) }
        job = nil
    }
}

private struct PlayerView: NSViewRepresentable {
    let player: AVPlayer
    @Binding var showing: Bool

    final class Watch { var ready: NSKeyValueObservation? }
    func makeCoordinator() -> Watch { Watch() }
    func makeNSView(context: Context) -> AVPlayerView {
        let v = AVPlayerView()
        v.controlsStyle = .floating
        v.videoGravity = .resizeAspect
        v.allowsPictureInPicturePlayback = false
        v.player = player
        context.coordinator.ready = v.observe(\.isReadyForDisplay, options: [.initial, .new]) { v, _ in
            let ready = v.isReadyForDisplay
            DispatchQueue.main.async { if ready { showing = true } }
        }
        return v
    }
    func updateNSView(_ v: AVPlayerView, context: Context) { if v.player !== player { v.player = player } }
}

/// Lets the highlights go past white on a screen that can.
private struct HDRPicture: NSViewRepresentable {
    let file: URL
    func makeNSView(context: Context) -> NSImageView {
        let v = NSImageView()
        v.imageScaling = .scaleProportionallyUpOrDown
        v.preferredImageDynamicRange = .high
        v.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        v.setContentCompressionResistancePriority(.init(1), for: .vertical)
        v.image = NSImage(contentsOf: file)
        return v
    }
    func updateNSView(_ v: NSImageView, context: Context) {}
}
