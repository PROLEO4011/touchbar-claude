import Cocoa

/// Talks to Touchbar Claude Assist (Sources/Assist), the helper that presses buttons in the Claude
/// app for the bar: a request file in, an answer file out.
enum Assist {
    static let dir = Fleet.root.appendingPathComponent("assist")

    /// The helper is running (it reports every 2 s) and has Accessibility permission.
    static var ready: Bool { status?.trusted == true }
    /// The helper is running, permission or not.
    static var running: Bool { status != nil }

    private static var status: (trusted: Bool, at: Double)? {
        guard let d = try? Data(contentsOf: dir.appendingPathComponent("status.json")),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let at = o["at"] as? Double, Date().timeIntervalSince1970 - at < 6 else { return nil }
        return (o["trusted"] as? Bool ?? false, at)
    }

    /// Sends a request; `done` runs on the main thread with whether it worked, and why not.
    static func send(_ req: [String: Any], timeout: Double = 12, done: @escaping (Bool, String) -> Void) {
        let id = "\(Int(Date().timeIntervalSince1970 * 1000))-\(Int.random(in: 1000...9999))"
        let reqURL = dir.appendingPathComponent("\(id).req"), resURL = dir.appendingPathComponent("\(id).res")
        DispatchQueue.global(qos: .userInitiated).async {
            let fm = FileManager.default
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            // Answers nobody waited for (a press that outlasted its wait) are only clutter.
            for f in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            where f.pathExtension == "res" {
                let m = (try? f.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if Date().timeIntervalSince(m) > 60 { try? fm.removeItem(at: f) }
            }
            guard let data = try? JSONSerialization.data(withJSONObject: req) else { return }
            let tmp = dir.appendingPathComponent("\(id).tmp")             // whole files only: write, then rename
            try? data.write(to: tmp)
            try? fm.moveItem(at: tmp, to: reqURL)
            let start = Date()
            while Date().timeIntervalSince(start) < timeout {
                if let d = try? Data(contentsOf: resURL), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                    try? fm.removeItem(at: resURL)
                    let ok = o["ok"] as? Bool ?? false, why = o["why"] as? String ?? ""
                    if !ok { note(req, why) }
                    DispatchQueue.main.async { done(ok, why) }
                    return
                }
                Thread.sleep(forTimeInterval: 0.05)
            }
            try? fm.removeItem(at: reqURL)
            note(req, "Touchbar Claude Assist didn't answer")
            DispatchQueue.main.async { done(false, "Touchbar Claude Assist didn't answer") }
        }
    }

    /// The last request that didn't work, and why (assist/last-failure.txt), for diagnosis.
    private static func note(_ req: [String: Any], _ why: String) {
        let line = "\(Date()) \(req["op"] as? String ?? "?") \"\(req["label"] as? String ?? "")\": \(why)\n"
        try? line.write(to: dir.appendingPathComponent("last-failure.txt"), atomically: true, encoding: .utf8)
    }

    /// Opens the Accessibility page of System Settings, where Touchbar Claude Assist is switched on.
    static func openSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}
