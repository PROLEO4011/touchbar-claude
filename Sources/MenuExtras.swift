import Cocoa

// Menu bar additions (toggles, previews of every animation) and the double-tap tricks,
// which play the same previews straight from the Touch Bar.

/// Every animation worth showing off: (name, mood, tweak).
let previewCatalog: [(String, Mood, ((inout Scene) -> Void)?)] = [
    ("Hammering (editing)", .working, nil),
    ("Thinking", .working, { $0.tool = .think; $0.subtitle = "Thinking" }),
    ("Running a command", .working, { $0.tool = .command; $0.subtitle = "Running a command" }),
    ("Reading files", .working, { $0.tool = .read; $0.subtitle = "Reading files" }),
    ("Searching the code", .working, { $0.tool = .search; $0.subtitle = "Searching the code" }),
    ("Browsing the web", .working, { $0.tool = .web; $0.subtitle = "Browsing the web" }),
    ("Running subagents", .working, { $0.tool = .agent; $0.buddies = 3; $0.subtitle = "Running a subagent · 3 agents" }),
    ("Using an MCP tool", .working, { $0.tool = .tool; $0.subtitle = "Using a tool" }),
    ("Compacting", .working, { $0.compacting = true; $0.title = "Compacting..."; $0.subtitle = "Squeezing the context down" }),
    ("Tool failed (ouch)", .working, { $0.failAge = $0.t.truncatingRemainder(dividingBy: 2); $0.subtitle = "Ouch! Running a command failed" }),
    ("Tired (context 92% full)", .working, { $0.tired = 0.92 }),
    ("Needs you", .waiting, nil),
    ("Waiting on subagents", .idle, { $0.buddies = 2; $0.sleeping = false; $0.title = "Waiting..."; $0.subtitle = "Waiting on 2 subagents · 3m" }),
    ("Sleeping", .idle, { $0.sleeping = true; $0.title = "Zzz..."; $0.subtitle = "Napping · idle 12m" }),
    ("Finish: confetti + flag", .done, { $0.celebration = .classic }),
    ("Finish: fireworks", .done, { $0.celebration = .fireworks }),
    ("Finish: dance", .done, { $0.celebration = .dance }),
    ("Finish: big (long task)", .done, { $0.celebration = .big; $0.subtitle = "Finished in 14m 2s" }),
    ("Idle wander", .idle, nil),
]

extension StatusModel {
    private static var trickIndex = 0

    /// Double-tap on the bar: play the next animation, named in the subtitle.
    func playNextTrick() {
        let i = Self.trickIndex % previewCatalog.count
        Self.trickIndex += 1
        let (name, mood, tweak) = previewCatalog[i]
        startPreview(mood) { s in
            tweak?(&s)
            s.subtitle = "Trick \(i + 1)/\(previewCatalog.count): \(name) · double-tap for more"
        }
    }
}

private let sessionsTag = 9101
private let pcStatusTag = 9102
private let pcDisconnectTag = 9103
private let assistTag = 9104

extension AppDelegate {
    func addExtraToggles(to menu: NSMenu) {
        let sounds = menu.addItem(withTitle: "Sounds (needs you / done)", action: #selector(toggleSounds(_:)), keyEquivalent: "")
        sounds.target = self
        sounds.state = Chimes.enabled ? .on : .off
        let approve = menu.addItem(withTitle: "Allow / Deny on Touch Bar", action: #selector(toggleApprove(_:)), keyEquivalent: "")
        approve.target = self
        approve.state = Fleet.approveEnabled ? .on : .off
        let assist = menu.addItem(withTitle: "", action: #selector(openAssistSettings(_:)), keyEquivalent: "")
        assist.target = self
        assist.tag = assistTag
        menu.addItem(.separator())
        let sessions = menu.addItem(withTitle: "", action: nil, keyEquivalent: "")
        sessions.tag = sessionsTag
        sessions.isEnabled = false
        let tip = menu.addItem(withTitle: "Tip: double-tap the Touch Bar mascot for its tricks", action: nil, keyEquivalent: "")
        tip.isEnabled = false
        menu.addItem(.separator())
        let pcStatus = menu.addItem(withTitle: "", action: nil, keyEquivalent: "")
        pcStatus.tag = pcStatusTag
        pcStatus.isEnabled = false
        menu.addItem(withTitle: "Connect a Windows PC…", action: #selector(connectPC(_:)), keyEquivalent: "").target = self
        let disconnect = menu.addItem(withTitle: "Disconnect Windows PC", action: #selector(disconnectPC(_:)), keyEquivalent: "")
        disconnect.target = self
        disconnect.tag = pcDisconnectTag
    }

    /// Called as the menu opens: how many sessions the bar can see, and how to add more.
    @objc func openAssistSettings(_ sender: Any?) { Assist.openSettings() }

    func refreshExtraItems(_ menu: NSMenu) {
        if let a = menu.item(withTag: assistTag) {      // pressing the Claude app's buttons from the bar
            a.title = Assist.ready ? "Answer and Stop from the bar: on"
                : Assist.running ? "Answer and Stop from the bar: switch on Touchbar Claude Assist in Accessibility…"
                : "Answer and Stop from the bar: Touchbar Claude Assist isn't running"
            a.isEnabled = !Assist.ready
        }
        let n = model.fleet.order.count, panes = model.fleet.panes.count
        menu.item(withTag: sessionsTag)?.title = panes >= 2
            ? "Mirroring your \(panes)-pane split view (\(n) session\(n == 1 ? "" : "s") running)"
            : model.fleet.layoutKnown ? "\(n) session\(n == 1 ? "" : "s") running. Split the Claude app's window to split the bar"
            : "\(n) Claude Code session\(n == 1 ? "" : "s"). Start another to split the bar"
        let pc = menu.item(withTag: pcStatusTag)
        if RemoteServer.isConfigured {
            let heard = RemoteServer.shared.lastHeard
            pc?.title = heard == 0 ? "Windows PC: connected, waiting to hear from it"
                : "Windows PC: last heard \(InfoStrip.span(Date().timeIntervalSince1970 - heard)) ago"
        } else {
            pc?.title = "Sessions on your Windows PC: connect it below"
        }
        menu.item(withTag: pcDisconnectTag)?.isHidden = !RemoteServer.isConfigured
    }

    @objc func toggleSounds(_ sender: NSMenuItem) {
        Chimes.enabled.toggle()
        sender.state = Chimes.enabled ? .on : .off
        if Chimes.enabled { model.chimes.play("Glass") }
    }

    @objc func toggleApprove(_ sender: NSMenuItem) {
        Fleet.approveEnabled.toggle()
        sender.state = Fleet.approveEnabled ? .on : .off
    }

    func addExtraPreviews(to menu: NSMenu) {
        for (i, entry) in previewCatalog.enumerated() {
            let it = menu.addItem(withTitle: entry.0, action: #selector(previewExtra(_:)), keyEquivalent: "")
            it.target = self
            it.tag = i
        }
    }

    @objc func previewExtra(_ sender: NSMenuItem) {
        guard previewCatalog.indices.contains(sender.tag) else { return }
        let (_, mood, tweak) = previewCatalog[sender.tag]
        showBar()
        model.startPreview(mood, tweak: tweak)
    }
}
