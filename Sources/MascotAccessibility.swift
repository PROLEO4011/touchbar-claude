import Cocoa

/// VoiceOver reads what the bar shows (kept apart from MascotView.swift to keep that file short).
extension MascotView {
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityPerformPress() -> Bool { onTap?(CGPoint(x: 20, y: 15)); return true }

    override func accessibilityLabel() -> String? {
        if compact { let s = model.scene(); return "Claude: \(s.title), \(s.subtitle)" }
        if mode == .ask, let ask = model.fleet.asks.first, let q = ask.questions.first {
            return "Claude asks: \(q.question) Options: \(q.options.joined(separator: ", "))."
        }
        if mode == .ask, let ask = model.fleet.asks.first {
            return "Claude asks to allow \(ask.tool): \(ask.summary). Tap Deny, or hold Allow for a second."
        }
        if showingDetails {
            return infoChips().map { $0.section ? $0.value : "\($0.label.capitalized) \($0.value)" }.joined(separator: ", ")
        }
        if mode == .lanes {
            return model.lanes().map { "\($0.title): \($0.subtitle)" }.joined(separator: "; ")
        }
        let s = model.scene()
        let step = s.plan.map { ", step \($0.number) of \($0.total): \($0.step)" } ?? ""
        return "Claude: \(s.title.trimmingCharacters(in: CharacterSet(charactersIn: "."))), \(s.subtitle)\(step)"
    }
}
