import Cocoa

/// Small text helper shared by the panels (flipped views, so y grows downward).
enum BarText {
    /// Each label is laid out once, into an image, and reused while it reads the same: laying
    /// text out was the costliest part of a frame, and the bar redraws 30-60 times a second.
    /// Opacity is applied when drawing, so a label fading in doesn't make new images.
    private static var cache: [String: NSImage] = [:]

    static func draw(_ s: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = .white,
                     at p: NSPoint, maxWidth: CGFloat = .greatestFiniteMagnitude, mono: Bool = false) {
        guard !s.isEmpty else { return }
        let c = color.usingColorSpace(.sRGB) ?? color
        let solid = c.withAlphaComponent(1)
        let bounded = maxWidth < .greatestFiniteMagnitude
        let key = "\(s)\u{1}\(size)\u{1}\(weight.rawValue)\u{1}\(solid.redComponent),\(solid.greenComponent),\(solid.blueComponent)\u{1}\(bounded ? Int(max(0, maxWidth).rounded()) : -1)\u{1}\(mono)"
        let img: NSImage
        if let hit = cache[key] { img = hit } else {
            guard let made = render(s, size: size, weight: weight, color: solid, maxWidth: bounded ? max(0, maxWidth.rounded()) : nil, mono: mono) else { return }
            if cache.count > 400 { cache.removeAll() }
            cache[key] = made
            img = made
        }
        img.draw(in: NSRect(origin: p, size: img.size), from: .zero, operation: .sourceOver,
                 fraction: c.alphaComponent, respectFlipped: true, hints: nil)
    }

    /// Draws the label the way it always was drawn (truncating at maxWidth), at 2x for the Touch Bar.
    private static func render(_ s: String, size: CGFloat, weight: NSFont.Weight, color: NSColor,
                               maxWidth: CGFloat?, mono: Bool) -> NSImage? {
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        let font = mono ? NSFont.monospacedSystemFont(ofSize: size, weight: weight) : NSFont.systemFont(ofSize: size, weight: weight)
        let a = NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: para])
        let natural = a.size()
        let box = NSSize(width: ceil(maxWidth ?? natural.width), height: ceil(maxWidth == nil ? natural.height : size + 5))
        guard box.width >= 1, box.height >= 1,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(box.width * 2), pixelsHigh: Int(box.height * 2),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let cg = NSGraphicsContext(bitmapImageRep: rep)?.cgContext else { return nil }
        rep.size = box
        cg.scaleBy(x: 2, y: 2)
        cg.translateBy(x: 0, y: box.height); cg.scaleBy(x: 1, y: -1)        // flipped, like the bar
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
        if maxWidth != nil {
            a.draw(with: NSRect(origin: .zero, size: box), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        } else {
            a.draw(at: .zero)
        }
        NSGraphicsContext.restoreGraphicsState()
        let img = NSImage(size: box)
        img.addRepresentation(rep)
        return img
    }

    static func width(_ s: String, size: CGFloat, weight: NSFont.Weight = .regular) -> CGFloat {
        NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight)]).size().width
    }

    private static var fits: [String: String] = [:]

    /// `head + middle + tail` within maxWidth, shortening only the middle ("… 3/7 Run the te…").
    /// Worked out once per text and width, not every frame.
    static func fit(_ head: String, _ middle: String, _ tail: String = "", size: CGFloat, maxWidth: CGFloat,
                    least: Int = 16, orDrop: Bool = false) -> String {
        let key = "\(head)\u{1}\(middle)\u{1}\(tail)\u{1}\(size)\u{1}\(Int(maxWidth))\u{1}\(least)\u{1}\(orDrop)"
        if let hit = fits[key] { return hit }
        var out = head + middle + tail
        if width(out, size: size) > maxWidth {
            let room = maxWidth - width(head + "…" + tail, size: size)
            var lo = 0, hi = middle.count                      // the longest start of `middle` that fits
            while lo < hi {
                let mid = (lo + hi + 1) / 2
                if width(String(middle.prefix(mid)), size: size) <= room { lo = mid } else { hi = mid - 1 }
            }
            // Less than `least` characters of the middle would fit: leave the middle out (`orDrop`),
            // or keep more of it and let the tail go.
            if lo >= least { out = head + middle.prefix(lo).trimmingCharacters(in: .whitespaces) + "…" + tail }
            else { out = orDrop ? (head + tail).trimmingCharacters(in: .whitespaces) : head + middle }
        }
        if fits.count > 200 { fits.removeAll() }
        fits[key] = out
        return out
    }
}

private let clayColor = CGColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 1)

private func rounded(_ c: CGContext, _ r: CGRect, _ radius: CGFloat = 6) {
    c.addPath(CGPath(roundedRect: r, cornerWidth: min(radius, r.width / 2), cornerHeight: min(radius, r.height / 2), transform: nil))
}

// MARK: - Touch feedback

enum Feedback {
    static let flashTime = 1.1

    /// Soft glow under a finger.
    static func highlight(_ c: CGContext, _ r: CGRect) {
        c.setFillColor(CGColor(gray: 1, alpha: 0.12))
        rounded(c, r); c.fillPath()
    }

    /// A key-like button (Apple's Touch Bar look): neutral grey, an SF Symbol, and it brightens
    /// and presses in slightly under a finger.
    /// Full height like the system keys beside it (28 of the bar's 30 points).
    static func keyRect(rightEdge x: CGFloat, in b: CGRect, small: Bool = false) -> CGRect {
        let w: CGFloat = small ? 30 : 40
        return CGRect(x: x - w, y: b.minY + 1, width: w, height: b.height - 2)
    }

    /// SF Symbols in white, built once each: building one takes about 0.4 ms, and the bar draws
    /// several every frame.
    private static var symbols: [String: NSImage] = [:]
    private static func symbolImage(_ name: String, size: CGFloat) -> NSImage? {
        let key = "\(name) \(size)"
        if let img = symbols[key] { return img }
        let cfg = NSImage.SymbolConfiguration(pointSize: size, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
        let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        symbols[key] = img
        return img
    }

    /// The tick of a pick-any option, centred on `p`: an empty ring, or a white disc with a check
    /// in `ink` (drawn by hand: a one-colour symbol fills the check in and centres by guesswork).
    static func tick(_ c: CGContext, at p: CGPoint, on: Bool, ink: CGColor? = nil) {
        let r: CGFloat = 5.5
        c.saveGState()
        if on {
            c.setFillColor(.white)
            c.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
            c.setStrokeColor(ink ?? clayColor); c.setLineWidth(1.6); c.setLineCap(.round); c.setLineJoin(.round)
            c.move(to: CGPoint(x: p.x - 2.6, y: p.y + 0.1))                 // flipped: y grows downwards
            c.addLine(to: CGPoint(x: p.x - 0.8, y: p.y + 2.0))
            c.addLine(to: CGPoint(x: p.x + 2.7, y: p.y - 2.1))
            c.strokePath()
        } else {
            c.setStrokeColor(CGColor(gray: 1, alpha: 0.8)); c.setLineWidth(1.3)
            c.strokeEllipse(in: CGRect(x: p.x - r + 0.65, y: p.y - r + 0.65, width: 2 * r - 1.3, height: 2 * r - 1.3))
        }
        c.restoreGState()
    }
    static let tickRoom: CGFloat = 16          // the tick (11) and the gap before the label (5)

    /// Halfway up the capitals of a line of text drawn at `y` (where a tick beside it centres).
    static func capMiddle(_ y: CGFloat, size: CGFloat, weight: NSFont.Weight) -> CGFloat {
        let f = NSFont.systemFont(ofSize: size, weight: weight)
        return y + f.ascender - f.capHeight / 2
    }

    /// A small SF Symbol, white at the given opacity.
    static func symbol(_ c: CGContext, _ name: String, at p: CGPoint, size: CGFloat, alpha: CGFloat) {
        guard let img = symbolImage(name, size: size) else { return }
        img.draw(in: CGRect(origin: p, size: img.size), from: .zero, operation: .sourceOver, fraction: alpha, respectFlipped: true, hints: nil)
    }

    static func key(_ c: CGContext, _ r: CGRect, symbol: String, pressed: Bool, size: CGFloat = 13) {
        c.saveGState()
        if pressed {
            c.translateBy(x: r.midX, y: r.midY); c.scaleBy(x: 0.92, y: 0.92); c.translateBy(x: -r.midX, y: -r.midY)
        }
        c.setFillColor(CGColor(gray: 1, alpha: pressed ? 0.38 : 0.2))
        rounded(c, r, 6); c.fillPath()
        if let img = symbolImage(symbol, size: size) {
            let s = img.size
            img.draw(in: CGRect(x: r.midX - s.width / 2, y: r.midY - s.height / 2, width: s.width, height: s.height),
                     from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        c.restoreGState()
    }

    /// "Allowed ✓" / "Denied ✕" pops in over the bar, then fades.
    static func flash(_ c: CGContext, _ b: CGRect, text: String, ok: Bool, age: Double) {
        let fadeOut = age > flashTime - 0.3 ? (flashTime - age) / 0.3 : 1
        let pop = age < 0.18 ? 0.85 + 0.15 * power2Out(age / 0.18) : 1
        c.saveGState()
        c.setAlpha(CGFloat(max(0, fadeOut)))
        c.setFillColor(CGColor(gray: 0, alpha: 0.92)); c.fill(b)
        let label = (ok ? "✓  " : "✕  ") + text
        let w = BarText.width(label, size: 13, weight: .bold) + 28
        let chip = CGRect(x: b.midX - w / 2, y: b.minY + 3, width: w, height: b.height - 6)
        c.translateBy(x: chip.midX, y: chip.midY); c.scaleBy(x: CGFloat(pop), y: CGFloat(pop)); c.translateBy(x: -chip.midX, y: -chip.midY)
        c.setFillColor(ok ? CGColor(srgbRed: 0.33, green: 0.68, blue: 0.4, alpha: 1) : CGColor(gray: 0.32, alpha: 1))
        rounded(c, chip); c.fillPath()
        BarText.draw(label, size: 13, weight: .bold, at: NSPoint(x: chip.minX + 14, y: chip.midY - 8.5))
        c.restoreGState()
    }
}

// MARK: - Lanes: one per session when several are running side by side

enum LaneRenderer {
    static func draw(_ c: CGContext, bounds: CGRect, lanes: [Lane], hidden: Int, t: Double,
                     appear: (String) -> Double, pressed: (Int) -> Bool, infoPressed: (Int) -> Bool) {
        guard !lanes.isEmpty else { return }
        let w = bounds.width / CGFloat(lanes.count)
        for (i, lane) in lanes.enumerated() {
            let r = CGRect(x: bounds.minX + CGFloat(i) * w, y: bounds.minY, width: w, height: bounds.height)
            let a = power2Out(appear(lane.sid))                       // a new session slides up and fades in
            c.saveGState()
            c.setAlpha(CGFloat(a))
            c.translateBy(x: 0, y: CGFloat(1 - a) * 8)
            if lane.scene.mood == .waiting {                          // a session asking for you glows
                let g = 0.16 + 0.12 * sin(t * 2 * .pi / 1.4)
                c.setFillColor(clayColor.copy(alpha: CGFloat(g))!)
                rounded(c, r.insetBy(dx: 2, dy: 1)); c.fillPath()
            }
            if pressed(i) { Feedback.highlight(c, r.insetBy(dx: 2, dy: 1)) }
            if i > 0 {
                c.setFillColor(CGColor(gray: 1, alpha: 0.18))
                c.fill(CGRect(x: r.minX, y: r.minY + 5, width: 1, height: r.height - 10))
            }
            Renderer.draw(c, bounds: CGRect(x: r.minX + 2, y: r.minY, width: 44, height: r.height), scene: lane.scene, compact: true)
            if lane.look == .unseen {                                // finished while you were away: a dot until you look
                c.setFillColor(clayColor)
                c.fillEllipse(in: CGRect(x: r.minX + 39, y: r.minY + 3, width: 7, height: 7))
            }
            let key = Feedback.keyRect(rightEdge: r.maxX - 3, in: r, small: true)
            var textEnd = key.minX - 4
            if hidden > 0 && i == lanes.count - 1 {                  // "+2": more sessions than lanes
                let s = "+\(hidden)"
                let bw = BarText.width(s, size: 10, weight: .bold) + 10
                let badge = CGRect(x: key.minX - 4 - bw, y: r.midY - 8, width: bw, height: 16)
                c.setFillColor(CGColor(gray: 1, alpha: 0.14)); rounded(c, badge, 8); c.fillPath()
                BarText.draw(s, size: 10, weight: .bold, color: NSColor(white: 1, alpha: 0.8), at: NSPoint(x: badge.minX + 5, y: badge.minY + 1.5))
                textEnd = badge.minX - 4
            }
            var tx = r.minX + 48
            var offline = false
            if case .offline = lane.look { offline = true }
            if lane.remote {                                         // runs on your PC, relayed here
                Feedback.symbol(c, offline ? "wifi.slash" : "desktopcomputer", at: CGPoint(x: tx, y: r.minY + 3), size: 10, alpha: 0.7)
                tx += 15
            }
            let tw = textEnd - tx
            BarText.draw(lane.title, size: 12, weight: .semibold, at: NSPoint(x: tx, y: r.minY + 0.5), maxWidth: tw)
            let subColor: NSColor = lane.scene.mood == .waiting || lane.look == .unseen ? NSColor(srgbRed: 1, green: 0.72, blue: 0.6, alpha: 1)
                : NSColor(white: 1, alpha: offline ? 0.45 : 0.6)
            let subX = r.minX + 48, subW = textEnd - subX
            var sub = lane.subtitle
            if let p = lane.scene.plan {                             // working through a task list
                let parts = p.laneParts(lane.scene.subtitle)
                sub = BarText.fit(parts.head, parts.step, size: 10.5, maxWidth: subW, least: 6, orDrop: true)
                PlanBar.draw(c, CGRect(x: subX, y: r.maxY - 2.5, width: subW, height: 2), key: lane.sid, fraction: p.fraction)
            }
            BarText.draw(sub, size: 10.5, color: subColor, at: NSPoint(x: subX, y: r.minY + 15), maxWidth: subW)
            Feedback.key(c, key, symbol: "info.circle", pressed: infoPressed(i), size: 11)
            c.restoreGState()
        }
    }
}

// MARK: - Permission prompt: Deny with a tap, Allow by holding until the button fills up

enum AskPanel {
    struct Layout { let deny: CGRect; let allow: CGRect }

    static func layout(_ b: CGRect) -> Layout {
        let allow = CGRect(x: b.maxX - 3 - 128, y: b.minY + 1, width: 128, height: b.height - 2)
        let deny = CGRect(x: allow.minX - 6 - 72, y: allow.minY, width: 72, height: allow.height)
        return Layout(deny: deny, allow: allow)
    }

    static func draw(_ c: CGContext, bounds: CGRect, ask: PermissionAsk, count: Int, label: String,
                     hint: Bool, allowProgress p: Double, denyPressed: Bool, t: Double) {
        Renderer.draw(c, bounds: CGRect(x: bounds.minX + 2, y: bounds.minY, width: 44, height: bounds.height),
                      scene: Scene(mood: .waiting, t: t, title: "", subtitle: ""), compact: true)
        let l = layout(bounds)
        let tx = bounds.minX + 50, tw = l.deny.minX - tx - 8
        var title = "Allow \(friendly(ask.tool))?"
        if count > 1 { title += "  1/\(count)" }
        let tWidth = BarText.width(title, size: 12, weight: .semibold)
        BarText.draw(title, size: 12, weight: .semibold, at: NSPoint(x: tx, y: bounds.minY + 0.5), maxWidth: tw)
        BarText.draw(label, size: 10, color: NSColor(white: 1, alpha: 0.45),
                     at: NSPoint(x: tx + tWidth + 8, y: bounds.minY + 2.5), maxWidth: tw - tWidth - 8)
        BarText.draw(ask.summary.isEmpty ? ask.tool : ask.summary, size: 10.5, color: NSColor(white: 1, alpha: 0.7),
                     at: NSPoint(x: tx, y: bounds.minY + 15), maxWidth: tw, mono: true)

        // Deny: darkens while pressed.
        c.setFillColor(CGColor(gray: 1, alpha: denyPressed ? 0.34 : 0.2))
        rounded(c, l.deny); c.fillPath()
        centred("Deny", in: l.deny)

        // Allow: a neutral key at rest (orange text); it fills orange only while held. A tap
        // nudges the fill a little and the label says to hold.
        let r = l.allow
        c.setFillColor(CGColor(gray: 1, alpha: 0.2))
        rounded(c, r); c.fillPath()
        if p > 0 {
            c.saveGState()
            rounded(c, r); c.clip()
            c.setFillColor(clayColor)
            c.fill(CGRect(x: r.minX, y: r.minY, width: r.width * CGFloat(p), height: r.height))
            c.restoreGState()
        }
        let holding = p > 0 && !hint
        let text = holding ? (p >= 0.98 ? "Allowed" : "Keep holding…") : (hint ? "Hold, don't tap" : "Hold to Allow")
        centred(text, in: r, color: holding ? .white : NSColor(srgbRed: 1, green: 0.66, blue: 0.52, alpha: 1))
    }

    private static func centred(_ text: String, in r: CGRect, color: NSColor = .white) {
        let w = BarText.width(text, size: 12, weight: .semibold)
        BarText.draw(text, size: 12, weight: .semibold, color: color, at: NSPoint(x: r.midX - w / 2, y: r.midY - 8))
    }

    private static func friendly(_ tool: String) -> String {
        switch tool {
        case "Bash": return "command"
        case "Edit", "MultiEdit": return "edit"
        case "Write": return "new file"
        case "WebFetch": return "web fetch"
        case "WebSearch": return "web search"
        case "": return "this"
        default:
            if tool.hasPrefix("mcp__") { return tool.components(separatedBy: "__").last ?? tool }
            return tool
        }
    }
}
