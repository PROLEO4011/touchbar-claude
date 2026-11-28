import Foundation

/// How the Claude app's Code tab is split, read from the app's own settings, so the lanes can
/// mirror it: which session sits in each pane (left to right) and what the app calls it.
/// These are the app's internal files, so everything here is best-effort: when they can't be
/// read, the lanes fall back to the order sessions were first seen.
enum AppLayout {
    static let base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Claude")

    /// Session refs of the panes, left to right then top to bottom: "local_…" for sessions on this
    /// Mac, "session_…" (a Remote Control id) for sessions on another computer.
    static func paneRefs() -> [String]? {
        guard let data = try? Data(contentsOf: base.appendingPathComponent("claude_desktop_config.json")),
              let cfg = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let prefs = cfg["preferences"] as? [String: Any],
              let ep = prefs["epitaxyPrefs"] as? [String: Any] else { return nil }
        var store = ep["desktop-frame.paneStore.v1"]
        if let s = store as? String, let d = s.data(using: .utf8) { store = try? JSONSerialization.jsonObject(with: d) }
        guard let st = (store as? [String: Any])?["state"] as? [String: Any] else { return nil }
        var panes: [(row: Int, col: Int, ref: String)] = []
        if let p = st["lastPrimaryCodeSession"] as? [String: Any], let id = p["id"] as? String { panes.append((0, 0, id)) }
        for e in ((st["extraPanesByMode"] as? [String: Any])?["code"] as? [[String: Any]]) ?? [] {
            guard let r = e["ref"] as? [String: Any] else { continue }
            // An empty pane where a new session is being set up ("code-draft") has no id yet.
            let ref = r["id"] as? String ?? ((r["kind"] as? String ?? "").contains("draft") ? "draft:\(r["nonce"] ?? 0)" : nil)
            guard let ref else { continue }
            let pos = e["pos"] as? [String: Any]
            panes.append(((pos?["row"] as? Int) ?? 0, (pos?["col"] as? Int) ?? 0, ref))
        }
        return panes.sorted { ($0.row, $0.col) < ($1.row, $1.col) }.map(\.ref)
    }

    /// The app's record of a session on this Mac: its Claude Code session id, title and the
    /// Remote Control ids it has had.
    static func localSession(_ ref: String) -> (cli: String, title: String)? {
        let root = base.appendingPathComponent("claude-code-sessions")
        let fm = FileManager.default
        for org in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] where !org.hasPrefix(".") {
            let orgDir = root.appendingPathComponent(org)
            for user in (try? fm.contentsOfDirectory(atPath: orgDir.path)) ?? [] where !user.hasPrefix(".") {
                let f = orgDir.appendingPathComponent(user).appendingPathComponent("\(ref).json")
                guard let d = try? Data(contentsOf: f),
                      let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { continue }
                let cli = o["cliSessionId"] as? String ?? o["lastAssistantCliSessionId"] as? String ?? ""
                return (cli, o["title"] as? String ?? "")
            }
        }
        return nil
    }

    /// What the PC told us about its sessions (see claudebar-pc.ps1): session id -> title and
    /// Remote Control ids.
    static func remoteInfo() -> [String: (title: String, bridges: [String])] {
        let dir = Fleet.root.appendingPathComponent("remote/info")
        var out: [String: (String, [String])] = [:]
        for f in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where f.hasSuffix(".json") {
            guard let d = try? Data(contentsOf: dir.appendingPathComponent(f)),
                  let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let sid = o["session_id"] as? String else { continue }
            var bridges: [String] = []
            if let a = o["bridge_ids"] as? [String] { bridges = a } else if let s = o["bridge_ids"] as? String { bridges = [s] }
            out[sid] = (o["title"] as? String ?? "", bridges)
        }
        return out
    }
}

/// One pane of the app's split view, matched to the session in it (when we know it).
struct PaneSlot: Equatable {
    let ref: String
    let sid: String?
    let title: String
    let remote: Bool
}
