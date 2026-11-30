import Cocoa
import CoreVideo
import os

/// Drives the bar's frames. At rest a 30 fps timer is plenty for the animations. While a finger
/// is on the bar or the info strip is still gliding, frames come from a display link instead:
/// it fires once per screen refresh, where a timer drifts and fires 16-25 ms apart, and that
/// unevenness is what made a glide stutter. Fast mode also tells macOS the timing matters
/// (no App Nap, no timer bunching), since an app with no windows otherwise gets throttled.
final class FrameClock {
    var onFrame: () -> Void = {}
    private(set) var fast = false
    private var timer: Timer?
    private var link: CVDisplayLink?
    private var activity: NSObjectProtocol?
    /// The display link's thread only bumps this; the main queue runs one frame per batch, so
    /// frames never pile up if the main thread is briefly busy.
    private let tick = DispatchSource.makeUserDataAddSource(queue: .main)

    // Optional frame-timing log (defaults write com.touchbarclaude.app frameLog -bool YES):
    // after each fast stretch, the unified log (subsystem com.touchbarclaude.app) gets how
    // evenly its frames came.
    private var stamps: [Double] = []
    private var logging: Bool { UserDefaults.standard.bool(forKey: "frameLog") }
    private let log = Logger(subsystem: "com.touchbarclaude.app", category: "frames")   // readable: NSLog text is hidden for login items

    init() {
        tick.setEventHandler { [weak self] in self?.frame() }
        tick.activate()
    }

    func start() { startTimer() }

    func setFast(_ on: Bool) {
        guard on != fast else { return }
        fast = on
        if on {
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical],
                                                             reason: "Following a swipe on the Touch Bar")
            let linked = startLink()
            if logging { log.notice("fast frames on, via \(linked ? "display link" : "timer", privacy: .public)") }
            if linked { timer?.invalidate(); timer = nil; return }
            startTimer()                                   // no display link: a 60 fps timer
        } else {
            if let link { CVDisplayLinkStop(link) }
            if let a = activity { ProcessInfo.processInfo.endActivity(a); activity = nil }
            report()
            startTimer()
        }
    }

    private func frame() {
        if fast && logging { stamps.append(CACurrentMediaTime()) }
        onFrame()
    }

    private func startTimer() {
        timer?.invalidate()
        let t = Timer(timeInterval: fast ? 1.0 / 60 : 1.0 / 30, repeats: true) { [weak self] _ in self?.frame() }
        t.tolerance = 0
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func startLink() -> Bool {
        if link == nil {
            var l: CVDisplayLink?
            guard CVDisplayLinkCreateWithActiveCGDisplays(&l) == kCVReturnSuccess, let l else {
                log.notice("no display link, using a 60 fps timer for swipes")
                return false
            }
            let tick = tick
            CVDisplayLinkSetOutputHandler(l) { _, _, _, _, _ in tick.add(data: 1); return kCVReturnSuccess }
            link = l
        }
        return CVDisplayLinkStart(link!) == kCVReturnSuccess
    }

    private func report() {
        defer { stamps = [] }
        let d = zip(stamps.dropFirst(), stamps).map { ($0 - $1) * 1000 }.sorted()
        guard logging else { return }
        guard d.count > 4 else { log.notice("fast frames off after \(self.stamps.count, privacy: .public) frames"); return }
        let summary = String(format: "%d frames via %@, median %.1f ms, 95th %.1f ms, worst %.1f ms",
                             d.count, link != nil ? "display link" : "timer", d[d.count / 2], d[Int(Double(d.count) * 0.95)], d.last!)
        log.notice("\(summary, privacy: .public)")
    }
}
