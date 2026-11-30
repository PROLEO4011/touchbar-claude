import Cocoa
import ApplicationServices

// Touchbar Claude Assist: presses buttons in the Claude app for the Touch Bar, through the macOS
// accessibility interface (the way a screen reader does). It is a separate app that rarely
// changes because macOS ties the Accessibility permission to the exact build: the Touch Bar app
// can be rebuilt freely without you having to grant it again.
//
// It only ever acts on the Claude app. Requests are JSON files from the Touch Bar app:
//   ~/.claude/claudebar/assist/<id>.req  {"op": "press", "label": "...", "context": ["question", "session title"]}
//                                        {"op": "stop", "context": ["session title"], "names": ["stop", ...]}
//                                        {"op": "dump", "all": true}   (what it can see, for diagnosis)
// How buttons are matched (roles, names, how far up to look) can come in the request, so the
// Touch Bar app can tune it without this helper changing.
//   ~/.claude/claudebar/assist/<id>.res  {"ok": true} or {"ok": false, "why": "..."}
// and status.json says whether the permission has been granted.

let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/claudebar/assist")
let claudeApp = "com.anthropic.claudefordesktop"
let pressable: Set<String> = ["AXButton", "AXRadioButton", "AXCheckBox", "AXMenuItem", "AXLink", "AXPopUpButton"]

// MARK: Reading the accessibility tree

func value(_ e: AXUIElement, _ name: String) -> CFTypeRef? {
    var v: CFTypeRef?
    return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil
}
func text(_ e: AXUIElement, _ name: String) -> String { (value(e, name) as? String) ?? "" }
func kids(_ e: AXUIElement) -> [AXUIElement] { (value(e, kAXChildrenAttribute) as? [AXUIElement]) ?? [] }
func parent(_ e: AXUIElement) -> AXUIElement? {
    guard let v = value(e, kAXParentAttribute), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
    return (v as! AXUIElement)
}
func role(_ e: AXUIElement) -> String { text(e, kAXRoleAttribute) }
/// What a person would read for this element: its title, else its description, else its value.
func label(_ e: AXUIElement) -> String {
    for a in [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute] {
        let s = text(e, a).trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.isEmpty { return s }
    }
    return ""
}
func norm(_ s: String) -> String {
    s.lowercased().replacingOccurrences(of: "\u{2019}", with: "'").components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
}

/// Every element under `e`, depth first (bounded, the app's tree is large).
func walk(_ e: AXUIElement, depth: Int = 0, budget: inout Int, _ visit: (AXUIElement, Int) -> Void) {
    guard budget > 0, depth < 80 else { return }
    budget -= 1
    visit(e, depth)
    for k in kids(e) { walk(k, depth: depth + 1, budget: &budget, visit) }
}

var notes: [String] = []        // what the last lookup found, for dumps

/// The Claude app's windows (or, failing that, its top-level elements).
func claudeWindows() -> [AXUIElement]? {
    notes = []
    let apps = NSRunningApplication.runningApplications(withBundleIdentifier: claudeApp)
    guard let app = apps.first(where: { $0.activationPolicy == .regular }) ?? apps.first else { return nil }
    let el = AXUIElementCreateApplication(app.processIdentifier)
    // Chromium-based apps build their accessibility tree only once something asks for it.
    let manual = AXUIElementSetAttributeValue(el, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    notes.append("pid \(app.processIdentifier) of \(apps.count); AXManualAccessibility -> \(manual.rawValue)")
    for attempt in 0..<4 {
        var roots = (value(el, kAXWindowsAttribute) as? [AXUIElement]) ?? []
        if roots.isEmpty, let f = value(el, kAXFocusedWindowAttribute), CFGetTypeID(f) == AXUIElementGetTypeID() { roots = [f as! AXUIElement] }
        if roots.isEmpty { roots = kids(el) }
        let size = roots.reduce(0) { $0 + kids($1).count }
        notes.append("try \(attempt): \(roots.count) roots, \(size) children; roles \(roots.prefix(4).map(role))")
        if size > 0 { return roots }
        if attempt == 1 {
            let enhanced = AXUIElementSetAttributeValue(el, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            notes.append("AXEnhancedUserInterface -> \(enhanced.rawValue)")
        }
        Thread.sleep(forTimeInterval: 0.4)
    }
    return []
}

/// Whether the subtree under `e` shows text containing `needle` (a question, a session title).
func shows(_ e: AXUIElement, _ needle: String) -> Bool {
    let n = norm(needle)
    guard n.count >= 3 else { return false }
    var budget = 4000, found = false
    walk(e, budget: &budget) { el, _ in if !found, norm(label(el)).contains(n) { found = true } }
    return found
}

/// The smallest ancestor of `e` (up to `levels` up) that also shows `needle`, and how far up it was.
func nearestShowing(_ e: AXUIElement, _ needle: String, levels: Int = 12) -> Int? {
    var cur: AXUIElement? = e, up = 0
    while let c = cur, up <= levels {
        if shows(c, needle) { return up }
        cur = parent(c); up += 1
    }
    return nil
}

// MARK: Operations

/// Presses the button labelled `label`. When several match (split panes can show the same
/// answers), the one closest to the context text (the question, then the session's title) wins.
func press(label want: String, context: [String], roles: Set<String>, levels: Int) -> (Bool, String) {
    guard let windows = claudeWindows() else { return (false, "The Claude app isn't running") }
    var candidates: [AXUIElement] = []
    for w in windows {
        var budget = 60000
        walk(w, budget: &budget) { el, _ in
            if roles.contains(role(el)), norm(label(el)) == norm(want) { candidates.append(el) }
        }
    }
    guard !candidates.isEmpty else { return (false, "No \"\(want)\" button on screen in the Claude app") }
    var best: (el: AXUIElement, score: Int)?
    for c in candidates {
        var score = 0
        for (i, ctx) in context.enumerated() where !ctx.isEmpty {
            if let up = nearestShowing(c, ctx, levels: levels) { score += (40 - min(up, 39)) * (context.count - i) * 10 }
        }
        if best == nil || score > best!.score { best = (c, score) }
    }
    guard let pick = best, candidates.count == 1 || pick.score > 0 else {
        return (false, "Several \"\(want)\" buttons and none next to that question")
    }
    let r = AXUIElementPerformAction(pick.el, kAXPressAction as CFString)
    return r == .success ? (true, "") : (false, "The button didn't take the press (\(r.rawValue))")
}

/// Presses Stop in the pane showing the session's title.
func stop(context: [String], names: Set<String>, levels: Int) -> (Bool, String) {
    guard let windows = claudeWindows() else { return (false, "The Claude app isn't running") }
    var stops: [AXUIElement] = []
    for w in windows {
        var budget = 60000
        walk(w, budget: &budget) { el, _ in
            if role(el) == "AXButton", names.contains(norm(label(el))) { stops.append(el) }
        }
    }
    guard !stops.isEmpty else { return (false, "No Stop button on screen") }
    let title = context.first ?? ""
    let ranked = stops.map { ($0, nearestShowing($0, title, levels: levels) ?? 99) }.sorted { $0.1 < $1.1 }
    guard let pick = ranked.first, stops.count == 1 || pick.1 < 99 else { return (false, "Couldn't tell which session's Stop button") }
    let r = AXUIElementPerformAction(pick.0, kAXPressAction as CFString)
    return r == .success ? (true, "") : (false, "Stop didn't take the press (\(r.rawValue))")
}

/// For diagnosis: the app's pressable elements and short texts, with their nesting depth.
/// Long text (conversation content) is cut to its first few words.
func dump(all: Bool) -> (Bool, String) {
    guard let windows = claudeWindows() else { return (false, "The Claude app isn't running") }
    var lines = notes.map { "# " + $0 }
    for w in windows {
        var budget = 60000
        walk(w, budget: &budget) { el, depth in
            let r = role(el), l = label(el)
            guard all || pressable.contains(r) || (!l.isEmpty && ["AXStaticText", "AXHeading", "AXGroup", "AXWindow"].contains(r)) else { return }
            let short = l.count > 60 ? String(l.prefix(60)) + "…" : l
            lines.append(String(repeating: " ", count: min(depth, 60)) + "\(r) \(short.replacingOccurrences(of: "\n", with: " "))")
        }
    }
    try? lines.joined(separator: "\n").write(to: dir.appendingPathComponent("dump.txt"), atomically: true, encoding: .utf8)
    return (true, "\(lines.count) lines; " + notes.joined(separator: " | "))
}

// MARK: Requests

func handle(_ url: URL) {
    defer { try? FileManager.default.removeItem(at: url) }
    guard let d = try? Data(contentsOf: url), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
    let ctx = (o["context"] as? [String]) ?? []
    var result: (Bool, String) = (false, "Unknown request")
    if !AXIsProcessTrusted() {
        result = (false, "Touchbar Claude Assist needs Accessibility permission")
    } else {
        let levels = o["levels"] as? Int ?? 14
        switch o["op"] as? String {
        case "press":
            let roles = (o["roles"] as? [String]).map(Set.init) ?? pressable
            result = press(label: o["label"] as? String ?? "", context: ctx, roles: roles, levels: levels)
        case "stop":
            let names = (o["names"] as? [String]).map { Set($0.map(norm)) } ?? ["stop", "stop generating", "stop response", "interrupt"]
            result = stop(context: ctx, names: names, levels: levels)
        case "dump": result = dump(all: o["all"] as? Bool ?? false)
        default: break
        }
    }
    let res = url.deletingPathExtension().appendingPathExtension("res")
    let out: [String: Any] = ["ok": result.0, "why": result.1]
    if let data = try? JSONSerialization.data(withJSONObject: out) { try? data.write(to: res, options: .atomic) }
}

func writeStatus() {
    let s: [String: Any] = ["trusted": AXIsProcessTrusted(), "at": Date().timeIntervalSince1970, "pid": getpid()]
    if let data = try? JSONSerialization.data(withJSONObject: s) { try? data.write(to: dir.appendingPathComponent("status.json"), options: .atomic) }
}

try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
// Ask once: macOS shows its own prompt that leads to the Accessibility settings.
_ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
writeStatus()
var lastStatus = Date().timeIntervalSince1970
let timer = Timer(timeInterval: 0.1, repeats: true) { _ in
    let reqs = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
    for r in reqs where r.pathExtension == "req" { handle(r) }
    let now = Date().timeIntervalSince1970
    if now - lastStatus > 2 { lastStatus = now; writeStatus() }
}
RunLoop.main.add(timer, forMode: .common)
app.run()
