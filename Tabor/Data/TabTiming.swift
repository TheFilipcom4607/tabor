import Foundation
import QuartzCore

/// How long each tab switch actually takes from tap to the rendered frame, even when it stays
/// under `HangLog`'s 80 ms threshold. Debug builds append one line per switch to
/// `Library/Caches/tab-timing.log`.
@MainActor
enum TabTiming {
    #if DEBUG
    private static let writer = DispatchQueue(label: "tabor.tab-timing", qos: .utility)

    private struct Run: Sendable {
        let id: Int
        let started: CFTimeInterval
        let from: String
        let to: String
        let first: Bool
        var switchedMs: Int?
        var commitMs: Int?
        var frameMs: Int?
        var steps: [String] = []
    }

    private static var nextId = 0
    private static var active: Run?
    private static var link: CADisplayLink?
    private static var proxy: DisplayProxy?
    private static var flushTask: Task<Void, Never>?

    private final class DisplayProxy: NSObject {
        var onFrame: (() -> Void)?
        @objc func tick() { onFrame?() }
    }
    #endif

    /// Called right when a tab button is tapped.
    static func begin(from: AppTab, to: AppTab, first: Bool) {
        #if DEBUG
        flush()
        nextId += 1
        active = Run(id: nextId, started: CACurrentMediaTime(), from: from.rawValue, to: to.rawValue, first: first)
        #endif
    }

    /// Called right before `selection = tab` mutates the active tab.
    static func switched() {
        #if DEBUG
        guard var run = active, run.switchedMs == nil else { return }
        let id = run.id
        run.switchedMs = ms(since: run.started)
        active = run

        // Next main-thread turn after SwiftUI's update pass finishes.
        DispatchQueue.main.async {
            guard var current = active, current.id == id else { return }
            current.commitMs = ms(since: current.started)
            active = current
            watchNextFrame(for: id)
        }
        #endif
    }

    /// Records a timed sub-step inside the current tab switch (e.g. "huntRecompute", 14 ms).
    static func step(_ name: String, since start: CFTimeInterval) {
        #if DEBUG
        guard var run = active else { return }
        let elapsed = Int(((CACurrentMediaTime() - start) * 1000).rounded())
        guard elapsed >= 1 else { return }
        run.steps.append("\(name) \(elapsed) ms")
        active = run
        #endif
    }

    /// Records a point-in-time event relative to the tap (e.g. "huntPinsReady").
    static func mark(_ name: String) {
        #if DEBUG
        guard var run = active else { return }
        let at = ms(since: run.started)
        run.steps.append("\(name) @\(at) ms")
        active = run
        #endif
    }

    #if DEBUG
    private static func watchNextFrame(for id: Int) {
        stopLink()
        let p = DisplayProxy()
        p.onFrame = {
            stopLink()
            guard var current = active, current.id == id else { return }
            current.frameMs = ms(since: current.started)
            active = current
            // Give any async follow-up (like HUNT's background recompute) a brief window to log
            // its completion mark, then write the line.
            flushTask?.cancel()
            flushTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(350))
                guard active?.id == id else { return }
                flush()
            }
        }
        let dl = CADisplayLink(target: p, selector: #selector(DisplayProxy.tick))
        dl.add(to: .main, forMode: .common)
        proxy = p
        link = dl
    }

    private static func stopLink() {
        link?.invalidate()
        link = nil
        proxy = nil
    }

    private static func flush() {
        flushTask?.cancel()
        flushTask = nil
        stopLink()
        guard let run = active else { return }
        active = nil
        let at = Date()
        writer.async { write(run, at: at) }
    }

    private static func ms(since start: CFTimeInterval) -> Int {
        Int(((CACurrentMediaTime() - start) * 1000).rounded())
    }

    private nonisolated static func write(_ run: Run, at: Date) {
        let tag = run.first ? " (first)" : ""
        var parts: [String] = []
        if let s = run.switchedMs { parts.append("switch \(s) ms") }
        if let c = run.commitMs { parts.append("commit \(c) ms") }
        if let f = run.frameMs { parts.append("frame \(f) ms") }
        if !run.steps.isEmpty { parts.append("[\(run.steps.joined(separator: ", "))]") }
        let line = "\(ISO8601DateFormatter().string(from: at)) \(run.from)→\(run.to)\(tag): \(parts.joined(separator: " · "))\n"
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        let file = caches.appendingPathComponent("tab-timing.log")
        if let handle = try? FileHandle(forWritingTo: file) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: file)
        }
    }
    #endif
}
