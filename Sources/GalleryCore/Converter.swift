// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline
import Foundation

/// Runs the bundled ffmpeg. Decoding and encoding both happen on the Mac's video hardware.
struct Converter {
    let tool: URL

    struct Source: Equatable {
        var width: Int
        var height: Int
        var isHDR: Bool
    }

    /// What ffmpeg says about the first piece of a clip.
    func inspect(head: Data) throws -> Source {
        let r = Running(tool: tool, args: ["-hide_banner", "-nostdin", "-i", "pipe:0"], dir: FileManager.default.temporaryDirectory, piped: true)
        try r.start()
        _ = r.feed(head)                 // ffmpeg stops reading once it has seen the header, so a refused write is normal here
        r.endInput()
        let text = r.wait()
        guard let s = Self.parse(streamInfo: text) else { throw GalleryError.unreadable("the video") }
        return s
    }

    static func parse(streamInfo: String) -> Source? {
        guard let line = streamInfo.split(separator: "\n").first(where: { $0.contains("Video:") }),
              let r = line.range(of: #"\b\d{3,5}x\d{3,5}\b"#, options: .regularExpression) else { return nil }
        let wh = line[r].split(separator: "x").compactMap { Int($0) }
        guard wh.count == 2 else { return nil }
        return Source(width: wh[0], height: wh[1], isHDR: line.contains("smpte2084") || line.contains("arib-std-b67"))
    }

    /// The PS5 pads a 1080-line clip to 1088 lines (the codec works in blocks of 16) and the extra lines are rubbish.
    static func visibleSize(_ s: Source, _ c: Capture) -> (w: Int, h: Int) {
        func fit(_ coded: Int, _ listed: Int, _ usual: [Int]) -> Int {
            if listed > 0, coded >= listed, coded - listed < 64 { return listed }
            return usual.first { coded > $0 && coded - $0 < 64 } ?? coded
        }
        return (fit(s.width, c.width, []), fit(s.height, c.height, [1080, 2160]))
    }

    enum Input { case pipe, file(URL) }

    /// Small enough for a Discord upload without Nitro.
    static let small: Int64 = 10_000_000

    struct Plan: Equatable { var video: Int, sound: Int, width: Int, height: Int, fps: Int }

    /// Bitrate and size for a clip that has to fit. Nil when even the smallest wouldn't be worth watching.
    static func plan(duration: Double, _ w: Int, _ h: Int) -> Plan? {
        let sound = duration > 90 ? 64_000 : 96_000
        let video = Double(small) * 0.92 * 8 / max(1, duration) - Double(sound)
        guard video >= 150_000 else { return nil }
        let height = min(h, video > 4.5e6 ? 1080 : video > 1.2e6 ? 720 : video > 500e3 ? 480 : 360)
        return Plan(video: min(Int(video), 20_000_000), sound: sound, width: Int((Double(w * height) / Double(h) / 2).rounded()) * 2, height: height, fps: video > 1.8e6 ? 60 : 30)
    }

    /// Only Apple silicon's encoder can be told how good it should look. An Intel Mac's takes a bitrate.
    private static func quality(_ q: String, _ rate: String) -> [String] {
        #if arch(arm64)
        ["-q:v", q]
        #else
        ["-b:v", rate, "-maxrate", rate]
        #endif
    }

    /// `dir` is where the converter will run; it gets the colour table when one is needed.
    func arguments(_ input: Input, _ s: Source, _ c: Capture, _ format: ShareFormat, preview: Bool, plan: Plan? = nil, in dir: URL) throws -> [String] {
        let (w, h) = Self.visibleSize(s, c)
        var a = ["-hide_banner", "-loglevel", "error", "-nostdin", "-y", "-hwaccel", "videotoolbox"]
        switch input {
        case .pipe: a += ["-i", "pipe:0"]
        case .file(let u): a += ["-progress", "pipe:1", "-i", u.path]
        }
        a += ["-map", "0:v:0", "-map", "0:a:0?"]
        if plan == nil { a += ["-fps_mode", "passthrough"] }
        var filters: [String] = []
        // The clip's own header says limited range and that is what is in it, but its frames are marked as full. Believed, blacks turn grey.
        if s.isHDR { filters.append("setparams=range=tv") }
        if w != s.width || h != s.height { filters.append("crop=\(w):\(h):0:0") }
        if format != .hdr && s.isHDR {
            try Pictures.lookupTable.write(to: dir.appendingPathComponent("ps5.cube"))
            filters += ["scale=in_range=tv:in_color_matrix=bt2020nc:out_range=pc:flags=bicubic:threads=0", "format=gbrp10le", "lut3d=file=ps5.cube:interp=tetrahedral",
                        "scale=out_range=tv:out_color_matrix=bt709:flags=bicubic:threads=0", "format=yuv420p",
                        "setparams=range=tv:color_primaries=bt709:color_trc=bt709:colorspace=bt709"]
        }
        if let plan {
            if plan.fps < 60 { filters.append("fps=\(plan.fps)") }
            if plan.height < h { filters.append("scale=\(plan.width):\(plan.height):flags=lanczos") }
        }
        if !filters.isEmpty { a += ["-vf", filters.joined(separator: ",")] }
        if format == .hdr {
            a += ["-c:v", "hevc_videotoolbox", "-profile:v", s.isHDR ? "main10" : "main", "-tag:v", "hvc1"] + Self.quality("74", "36M")
        } else {
            a += ["-c:v", "h264_videotoolbox", "-profile:v", "high", "-tag:v", "avc1"]
            a += plan.map { ["-b:v", String($0.video), "-maxrate", String($0.video * 3 / 2), "-bufsize", String($0.video * 2)] } ?? Self.quality("70", "40M")
        }
        // Older Macs can't do all of this on the graphics chip.
        a += ["-allow_sw", "1", "-color_range", "tv", "-force_key_frames", "expr:gte(t,n_forced*2)", "-c:a", "aac", "-b:a", String(plan?.sound ?? 192_000)]
        a += metadata(c)
        if preview {
            a += ["-flags", "+global_header", "-f", "tee",
                  "[f=mp4:movflags=+faststart]out.mp4|[f=hls:hls_time=2:hls_playlist_type=event:hls_segment_type=fmp4:hls_flags=independent_segments+temp_file]live/index.m3u8"]
        } else {
            a += ["-movflags", "+faststart", "out.mp4"]
        }
        return a
    }

    private func metadata(_ c: Capture) -> [String] {
        ["-map_metadata", "-1", "-metadata", "title=\(c.game)", "-metadata", "creation_time=\(ISO8601DateFormatter().string(from: c.date))"]
    }

    /// Starts a conversion that is fed through its standard input.
    func startPiped(_ args: [String], in dir: URL) throws -> Running {
        let r = Running(tool: tool, args: args, dir: dir, piped: true)
        try r.start()
        return r
    }

    /// Converts a file that is already on this Mac.
    func convert(_ file: URL, _ c: Capture, _ format: ShareFormat, in dir: URL, cancel: JobToken, progress: (Double) -> Void) throws {
        let head = try FileHandle(forReadingFrom: file)
        let bytes = try head.read(upToCount: 4 << 20) ?? Data()
        try? head.close()
        // A clip with its index at the end says nothing in its first piece; the file itself does.
        let s = try (try? inspect(head: bytes)) ?? inspect(file: file)
        func run(_ plan: Plan?, _ told: (Double) -> Void) throws {
            let r = Running(tool: tool, args: try arguments(.file(file), s, c, format, preview: false, plan: plan, in: dir), dir: dir, piped: false)
            try r.start()
            cancel.onCancel { r.stop() }
            r.readProgress { us in if c.duration > 0 { told(min(1, us / 1_000_000 / c.duration)) } }
            try r.finish(cancel)
        }
        guard format == .small else { return try run(nil, progress) }
        let (w, h) = Self.visibleSize(s, c)
        guard c.duration > 0, var plan = Self.plan(duration: c.duration, w, h) else { throw GalleryError.tooLong }
        // The encoder only aims at a size. When it lands above, aim lower by as much.
        for turn in 0..<5 {
            try run(plan) { progress((Double(turn) + $0) / Double(turn + 1)) }
            let size = (try? FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent("out.mp4").path)[.size] as? Int64) ?? .max
            if size <= Self.small { return }
            plan.video = Int(Double(plan.video) * Double(Self.small) / Double(size) * 0.93)
        }
        throw GalleryError.tooLong
    }

    private func inspect(file: URL) throws -> Source {
        let r = Running(tool: tool, args: ["-hide_banner", "-nostdin", "-i", file.path], dir: FileManager.default.temporaryDirectory, piped: false)
        try r.start()
        guard let s = Self.parse(streamInfo: r.wait()) else { throw GalleryError.unreadable("the video") }
        return s
    }

    /// Same video, new wrapper: index at the front so it starts at once when streamed, and the right date inside.
    func rewrap(_ file: URL, _ c: Capture, in dir: URL, cancel: JobToken) throws {
        let args = ["-hide_banner", "-loglevel", "error", "-nostdin", "-y", "-i", file.path, "-map", "0:v:0", "-map", "0:a:0?", "-c", "copy"]
            + metadata(c) + ["-movflags", "+faststart", "out.mp4"]
        let r = Running(tool: tool, args: args, dir: dir, piped: false)
        try r.start()
        cancel.onCancel { r.stop() }
        try r.finish(cancel)
    }

    /// Writes everything or reports that the other end has gone.
    @discardableResult
    static func write(_ bytes: some ContiguousBytes, to h: FileHandle) -> Bool {
        bytes.withUnsafeBytes { p in
            var left = p[...]
            while !left.isEmpty {
                let n = Darwin.write(h.fileDescriptor, UnsafeRawBufferPointer(rebasing: left).baseAddress, left.count)
                if n < 0 { if errno == EINTR { continue }; return false }
                left = left.dropFirst(n)
            }
            return true
        }
    }

    final class Running: @unchecked Sendable {
        let process = Process()
        private let input: Pipe?
        private let out = Pipe(), err = Pipe()
        private var errors = Data()
        private let read = DispatchSemaphore(value: 0)
        private let ended = DispatchSemaphore(value: 0)

        init(tool: URL, args: [String], dir: URL, piped: Bool) {
            input = piped ? Pipe() : nil
            process.executableURL = tool
            process.arguments = args
            process.currentDirectoryURL = dir
            if let input {
                process.standardInput = input
                _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            } else {
                process.standardInput = FileHandle.nullDevice
            }
            process.standardOutput = out
            process.standardError = err
        }

        func start() throws {
            // Process.waitUntilExit() relies on the calling thread's run loop and can wait for ever on a worker thread.
            process.terminationHandler = { [ended] _ in ended.signal() }
            do { try process.run() } catch { throw GalleryError.convert("the converter didn't start") }
            Thread { [self] in errors = err.fileHandleForReading.readDataToEndOfFile(); read.signal() }.start()
        }

        /// Waits for the end and returns what ffmpeg had to say.
        func wait() -> String {
            read.wait()
            ended.wait()
            return String(decoding: errors, as: UTF8.self)
        }

        func feed(_ b: some ContiguousBytes) -> Bool {
            guard let input else { return false }
            return Converter.write(b, to: input.fileHandleForWriting)
        }

        /// Nobody wants what it was making, so it needn't finish it neatly.
        func stop() { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }

        func endInput() { try? input?.fileHandleForWriting.close() }

        func readProgress(_ f: (Double) -> Void) {
            var tail = ""
            while case let d = out.fileHandleForReading.availableData, !d.isEmpty {
                tail += String(decoding: d, as: UTF8.self)
                let lines = tail.components(separatedBy: "\n")
                tail = lines.last ?? ""
                if let l = lines.dropLast().last(where: { $0.hasPrefix("out_time_us=") }), let us = Double(l.dropFirst(12)) { f(us) }
            }
        }

        func finish(_ cancel: JobToken) throws {
            let said = wait()
            try cancel.check()
            guard process.terminationStatus == 0 else {
                let why = said.split(separator: "\n").last.map(String.init) ?? "code \(process.terminationStatus)"
                throw GalleryError.convert(why)
            }
        }
    }
}
