import Cocoa

/// When Claude asks you a question (AskUserQuestion), the bar shows it with its options as keys:
/// tap one to answer (multiple choice: tap to select, then Done). Several questions come one at
/// a time. Typing your own answer still happens in the Claude app (tap the question to go there).
enum QuestionPanel {
    typealias Question = (header: String, question: String, options: [String], multi: Bool)
    private static let clay = CGColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 1)
    private static let keyFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
    private static let textMin: CGFloat = 120          // room kept for the question (a long one glides along)

    /// Key rectangles for the options (and Done, for multiple choice), right-aligned.
    static func layout(_ b: CGRect, _ q: Question) -> (options: [CGRect], done: CGRect?, textEnd: CGFloat) {
        let gap: CGFloat = 6
        var labels = q.options.prefix(4).map { $0 }
        if q.multi { labels.append("Done") }
        guard !labels.isEmpty else { return ([], nil, b.maxX - 6) }
        var widths = labels.enumerated().map { i, l in min(170, max(56, width(l) + 22 + (q.multi && i < q.options.count ? Feedback.tickRoom : 0))) }
        let room = b.maxX - 3 - (b.minX + 50 + textMin + 8)
        let total = widths.reduce(0, +) + gap * CGFloat(widths.count - 1)
        if total > room {                                   // squeeze evenly; labels truncate
            let k = (room - gap * CGFloat(widths.count - 1)) / widths.reduce(0, +)
            widths = widths.map { max(44, $0 * k) }
        }
        var x = b.maxX - 3
        var rects: [CGRect] = []
        for w in widths.reversed() {
            rects.insert(CGRect(x: x - w, y: b.minY + 1, width: w, height: b.height - 2), at: 0)
            x -= w + gap
        }
        let done = q.multi ? rects.removeLast() : nil
        return (rects, done, (rects.first ?? done ?? CGRect(x: b.maxX, y: 0, width: 0, height: 0)).minX - 8)
    }

    static func draw(_ c: CGContext, bounds b: CGRect, q: Question, index: Int, count: Int, selected: Set<Int>,
                     pressed: (Int) -> Bool, donePressed: Bool, label: String, t: Double) {
        Renderer.draw(c, bounds: CGRect(x: b.minX + 2, y: b.minY, width: 44, height: b.height),
                      scene: Scene(mood: .waiting, t: t, title: "", subtitle: ""), compact: true)
        let l = layout(b, q)
        let tx = b.minX + 50, tw = l.textEnd - tx
        var top = q.header.isEmpty ? "QUESTION" : q.header.uppercased()
        top += q.multi ? " · PICK ANY" : " · PICK ONE"                      // say how to answer (Done ends a pick-any)
        if count > 1 { top += " · \(index + 1)/\(count)" }
        BarText.draw(top, size: 9, weight: .semibold, color: NSColor(srgbRed: 1, green: 0.7, blue: 0.58, alpha: 0.85),
                     at: NSPoint(x: tx, y: b.minY + 1.5), maxWidth: tw)
        if !label.isEmpty {
            let w = BarText.width(top, size: 9, weight: .semibold)
            BarText.draw(label, size: 9, color: NSColor(white: 1, alpha: 0.4), at: NSPoint(x: tx + w + 8, y: b.minY + 1.5), maxWidth: tw - w - 8)
        }
        let line = l.options.isEmpty && l.done == nil ? "\(q.question)  · answer in the Claude app" : q.question
        // Too long to fit: it glides along so all of it can be read (pausing at each end).
        let full = BarText.width(line, size: 11.5, weight: .medium)
        let over = full - tw
        if over > 2 {
            let travel = Double(over) / 30, hold = 1.6
            let phase = t.truncatingRemainder(dividingBy: 2 * (travel + hold))
            let k = phase < hold ? 0 : phase < hold + travel ? (phase - hold) / travel
                : phase < 2 * hold + travel ? 1 : 1 - (phase - 2 * hold - travel) / travel
            c.saveGState()
            c.clip(to: CGRect(x: tx, y: b.minY, width: tw, height: b.height))
            BarText.draw(line, size: 11.5, weight: .medium, at: NSPoint(x: tx - over * CGFloat(k), y: b.minY + 13))
            c.restoreGState()
        } else {
            BarText.draw(line, size: 11.5, weight: .medium, at: NSPoint(x: tx, y: b.minY + 13), maxWidth: tw)
        }
        for (i, r) in l.options.enumerated() {
            key(c, r, q.options[i], pressed: pressed(i), selected: selected.contains(i), check: q.multi)
        }
        if let d = l.done { key(c, d, "Done", pressed: donePressed, selected: false, accent: !selected.isEmpty) }
    }

    private static func key(_ c: CGContext, _ r: CGRect, _ text: String, pressed: Bool, selected: Bool, accent: Bool = false, check: Bool = false) {
        c.saveGState()
        if pressed { c.translateBy(x: r.midX, y: r.midY); c.scaleBy(x: 0.94, y: 0.94); c.translateBy(x: -r.midX, y: -r.midY) }
        c.setFillColor(selected ? clay : CGColor(gray: 1, alpha: pressed ? 0.38 : 0.2))
        c.addPath(CGPath(roundedRect: r, cornerWidth: 6, cornerHeight: 6, transform: nil)); c.fillPath()
        let color: NSColor = accent ? NSColor(srgbRed: 1, green: 0.66, blue: 0.52, alpha: 1) : .white
        let box: CGFloat = check ? Feedback.tickRoom : 0     // pick-any options: a tick shows it toggles
        let w = min(width(text), r.width - 12 - box)
        let x0 = r.midX - (w + box) / 2, ty = r.midY - 8      // the tick and label, centred together
        if check { Feedback.tick(c, at: CGPoint(x: x0 + 5.5, y: Feedback.capMiddle(ty, size: 12, weight: .semibold)), on: selected) }
        BarText.draw(text, size: 12, weight: .semibold, color: color, at: NSPoint(x: x0 + box, y: ty), maxWidth: r.width - 12 - box)
        c.restoreGState()
    }

    private static func width(_ s: String) -> CGFloat {
        NSAttributedString(string: s, attributes: [.font: keyFont]).size().width
    }
}
