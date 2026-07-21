import Cocoa

// Session chips: one chip per Claude Code session on the full bar, so you can see at a glance
// which terminal tab needs you next, and tap a chip to jump straight to that tab.

struct Chip {
    /// Sort order: asking for permission first, then finished (your turn), then working, then
    /// finished ones you have already tapped to look at (grey, ahead of the idle ones), then idle.
    enum Kind: Int { case waiting = 0, done, working, seen, idle }
    var sessionId: String
    var kind: Kind
    var name: String
    var elapsed: Double?   // how long it has been waiting on you; nil while working or idle
}

/// The hook's per-session meta file (transcript, cwd, app, pid chain, project, branch),
/// re-read at most every 2 seconds per session.
enum SessionMeta {
    static let dir = StatusModel.dir.deletingLastPathComponent().appendingPathComponent("meta")
    private static var cache: [String: (at: Double, lines: [String])] = [:]

    static func lines(_ sid: String) -> [String] {
        let now = CACurrentMediaTime()
        if let c = cache[sid], now - c.at < 2 { return c.lines }
        let l = (try? String(contentsOf: dir.appendingPathComponent(sid), encoding: .utf8))?
            .components(separatedBy: "\n") ?? []
        cache[sid] = (now, l)
        return l
    }

    /// A spare process Claude Code starts ahead of the next background job: it reports a session
    /// start but has no transcript and no tab, so its chip could never jump anywhere.
    /// A session you have just opened has no transcript yet either (it is written from the first
    /// message), so the two are told apart by who started them: a spare is started by another
    /// `claude` process, while a session you open is started by a shell or by the Claude app.
    /// (Whether an app such as Terminal is further up doesn't help: a spare started from a
    /// session in Terminal has Terminal above it too.) A background job, which has a job file,
    /// is kept either way.
    static func isSpare(_ s: StatusModel.Session) -> Bool {
        guard s.state == "idle", let path = lines(s.id).first, !path.isEmpty,
              !FileManager.default.fileExists(atPath: path) else { return false }
        return startedByClaude(pids(s.id)) && SessionTitles.jobName(s.id) == nil
    }

    /// Whether the session's own `claude` process (the first one in its pid chain) has another
    /// `claude` process above it.
    private static func startedByClaude(_ chain: [pid_t]) -> Bool {
        guard let own = chain.firstIndex(where: { isClaude($0) }) else { return false }
        return chain[(own + 1)...].contains { isClaude($0) }
    }

    private static func isClaude(_ pid: pid_t) -> Bool {
        guard kill(pid, 0) == 0 else { return false }
        var buf = [CChar](repeating: 0, count: 1024)
        guard proc_name(pid, &buf, UInt32(buf.count)) > 0 else { return false }
        // "claude" for the native install; installed with npm, Claude Code runs as "node".
        return ["claude", "node"].contains(String(cString: buf))
    }

    /// The hook's pid chain: the session's process and its ancestors.
    static func pids(_ sid: String) -> [pid_t] {
        let l = lines(sid)
        return (l.count > 3 ? l[3] : "").split(separator: " ").compactMap { pid_t($0) }
    }

    /// False once every process in the session's pid chain has exited (tab closed, Claude killed
    /// without its SessionEnd hook). True when there is no chain to check.
    static func isAlive(_ sid: String) -> Bool {
        let pids = pids(sid)
        return pids.isEmpty || pids.contains { kill($0, 0) == 0 }
    }

    /// Project name and a short label: the branch's last part, or the project when on main/master.
    static func names(_ sid: String) -> (project: String, short: String) {
        let l = lines(sid)
        var project = l.count > 4 ? l[4] : ""
        if project.isEmpty, l.count > 1 { project = (l[1] as NSString).lastPathComponent }
        let branch = l.count > 5 ? l[5] : ""
        if !branch.isEmpty, branch != "main", branch != "master" {
            return (project, String(branch.split(separator: "/").last ?? Substring(branch)))
        }
        return (project, project.isEmpty ? "session" : project)
    }
}

extension StatusModel {
    func chips() -> [Chip] {
        let now = Date().timeIntervalSince1970
        var out: [(chip: Chip, since: Double, project: String)] = []
        for s in sessions where SessionMeta.isAlive(s.id) {
            let kind: Chip.Kind, elapsed: Double?
            switch s.state {
            case "waiting": kind = .waiting; elapsed = now - s.since
            case "done" where seenDone[s.id] == s.since: kind = .seen; elapsed = nil
            case "done": kind = .done; elapsed = now - s.since
            case "working" where now - s.updated < Self.staleWorking: kind = .working; elapsed = nil
            default: kind = .idle; elapsed = nil
            }
            let (project, short) = SessionMeta.names(s.id)
            let name = SessionTitles.title(sessionId: s.id) ?? short
            // Tapped finished ones go by when you tapped them, the latest first.
            let order = kind == .seen ? -(seenAt[s.id] ?? 0) : s.since
            out.append((Chip(sessionId: s.id, kind: kind, name: name, elapsed: elapsed), order, project))
        }
        // Projects sharing a prefix ("datadingo-app", "datadingo-api") show only what differs.
        // Each project drops the longest prefix it shares with any other one.
        let projects = Array(Set(out.map(\.project).filter { !$0.isEmpty }))
        var short: [String: String] = [:]
        for p in projects {
            let cut = projects.filter { $0 != p }.map { Self.sharedPrefix([p, $0]) }.max() ?? 0
            short[p] = String(p.dropFirst(cut))
        }
        for i in out.indices where out[i].chip.name == out[i].project {
            out[i].chip.name = short[out[i].project] ?? out[i].project
        }
        // The same label twice: first add the project (one branch in two repos), then number them.
        var counts = Dictionary(grouping: out, by: { $0.chip.name }).mapValues(\.count)
        for i in out.indices where counts[out[i].chip.name, default: 0] > 1 && (short[out[i].project] ?? out[i].project) != out[i].chip.name {
            out[i].chip.name = "\(short[out[i].project] ?? out[i].project) · \(out[i].chip.name)"
        }
        counts = Dictionary(grouping: out, by: { $0.chip.name }).mapValues(\.count)
        var seen: [String: Int] = [:]
        for i in out.indices.sorted(by: { out[$0].chip.sessionId < out[$1].chip.sessionId })
        where counts[out[i].chip.name, default: 0] > 1 {
            let n = seen[out[i].chip.name, default: 0] + 1
            seen[out[i].chip.name] = n
            if n > 1 { out[i].chip.name += " \(n)" }
        }
        // Forget taps on sessions that have since moved on or ended.
        seenDone = seenDone.filter { id, since in sessions.contains { $0.id == id && $0.state == "done" && $0.since == since } }
        seenAt = seenAt.filter { seenDone[$0.key] != nil }
        // Within a group, the one that has been in that state longest comes first.
        return out.sorted { a, b in
            if a.chip.kind != b.chip.kind { return a.chip.kind.rawValue < b.chip.kind.rawValue }
            if a.since != b.since { return a.since < b.since }
            return a.chip.sessionId < b.chip.sessionId
        }.map(\.chip)
    }

    /// Length of the prefix all names share, cut back to just after a "-", "_" or "." (0 if none,
    /// or fewer than two names, or the cut would leave a name empty).
    static func sharedPrefix(_ names: [String]) -> Int {
        guard names.count >= 2, var p = names.first else { return 0 }
        for n in names.dropFirst() { while !n.hasPrefix(p) { p.removeLast() } }
        guard let sep = p.lastIndex(where: { "-_.".contains($0) }) else { return 0 }
        let len = p.distance(from: p.startIndex, to: sep) + 1
        return names.allSatisfy({ $0.count > len }) ? len : 0
    }
}

// MARK: - Drawing

enum ChipsRenderer {
    private static let nameFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
    private static let timeFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
    private static let h: CGFloat = 22, pad: CGFloat = 8, dot: CGFloat = 8, gap: CGFloat = 6
    private static let spacing: CGFloat = 6, maxW: CGFloat = 190, minW: CGFloat = 72

    private static func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: a)
    }
    private static let clay: UInt32 = 0xD97757, green: UInt32 = 0x283618

    /// Draws the row of session buttons between `x0` and `maxX`. If they don't all fit, even
    /// squeezed, the row scrolls: `scroll` is how far it's dragged left, and `overflow` in the
    /// result is how far it can go. `hits` are the visible buttons, for tapping.
    static func draw(_ c: CGContext, from x0: CGFloat, to maxX: CGFloat, bounds: CGRect, chips: [Chip],
                     pressed: String? = nil, pressLevel: Double = 0,
                     scroll: CGFloat = 0, slide: Bool = false) -> (hits: [(CGRect, String)], overflow: CGFloat) {
        guard !chips.isEmpty else { return ([], 0) }
        let avail = maxX - x0
        let natural = chips.map { min(maxW, pad + dot + gap + width($0.name, nameFont) + timeWidth($0) + pad) }
        let gaps = spacing * CGFloat(chips.count - 1)
        var widths = natural
        if natural.reduce(0, +) + gaps > avail, CGFloat(chips.count) * minW + gaps <= avail {
            widths = fit(natural, room: avail - gaps)   // squeeze them in
        }
        let overflow = max(0, widths.reduce(0, +) + gaps - avail)
        let offset = min(max(0, scroll), overflow)

        let t = CACurrentMediaTime()
        var hits: [(CGRect, String)] = []
        // Where each button belongs in the row, and where it's drawn: with `slide`, a button that
        // changes place (a finished one you tapped, say) glides there instead of jumping.
        var targets: [CGFloat] = []
        var pos: CGFloat = 0
        for w in widths { targets.append(pos); pos += w + spacing }
        let place = slide ? glide(chips.map(\.sessionId), targets, at: t) : targets
        // Every other button asking for permission gets the poke instead of the wave.
        var asks: [Int] = Array(repeating: 0, count: chips.count), n = 0
        for (i, chip) in chips.enumerated() where chip.kind == .waiting { asks[i] = n; n += 1 }
        // A button on the move is drawn last, so it slides over the others.
        let order = chips.indices.sorted { abs(place[$0] - targets[$0]) < abs(place[$1] - targets[$1]) }
        c.saveGState()
        if overflow > 0 { c.clip(to: CGRect(x: x0, y: bounds.minY, width: avail, height: bounds.height)) }
        for i in order {
            let chip = chips[i]
            let r = CGRect(x: x0 - offset + place[i], y: top(bounds), width: widths[i], height: h)
            guard r.maxX > x0, r.minX < maxX else { continue }   // scrolled out of view
            if chip.kind == .waiting {   // asking for permission: Claude peeks over the button
                if asks[i] % 2 == 0 { raisedHand(c, r, t) } else { pointing(c, r, t, front: false) }
            }
            c.setFillColor(background(chip.kind, t))
            c.addPath(CGPath(roundedRect: r, cornerWidth: 6, cornerHeight: 6, transform: nil))
            c.fillPath()
            indicator(c, chip.kind, center: CGPoint(x: r.minX + pad + dot / 2, y: r.midY), t: t)
            if chip.kind == .waiting, asks[i] % 2 == 1 { pointing(c, r, t, front: true) }
            let tx = r.minX + pad + dot + gap
            let tw = timeWidth(chip)
            text(chip.name, nameFont, alpha: chip.kind == .idle || chip.kind == .seen ? 0.6 : 1,
                 x: tx, midY: r.midY, width: r.maxX - pad - tw - tx)
            if let e = chip.elapsed {
                text(elapsedText(e), timeFont, alpha: 0.6, x: r.maxX - pad - tw + 5, midY: r.midY, width: tw - 5)
            }
            if chip.sessionId == pressed, pressLevel > 0 {   // pressed: a light wash
                c.setFillColor(CGColor(gray: 1, alpha: 0.28 * CGFloat(pressLevel)))
                c.addPath(CGPath(roundedRect: r, cornerWidth: 6, cornerHeight: 6, transform: nil))
                c.fillPath()
            }
            hits.append((r.intersection(CGRect(x: x0, y: bounds.minY, width: avail, height: bounds.height)), chip.sessionId))
        }
        c.restoreGState()
        // More to drag to: the row fades out at that end.
        if offset > 0 { edgeFade(c, x: x0, toRight: false, bounds) }
        if offset < overflow { edgeFade(c, x: maxX, toRight: true, bounds) }
        return (hits, overflow)
    }

    /// Where each session's button was last drawn in the row, and when.
    private static var glidePos: [String: CGFloat] = [:]
    private static var glideAt: Double = 0
    /// Moves each button part of the way from where it was towards `targets`, easing out, so a
    /// change of place takes about half a second. New buttons start where they belong.
    private static func glide(_ ids: [String], _ targets: [CGFloat], at t: Double) -> [CGFloat] {
        let dt = min(0.1, max(0, t - glideAt))
        glideAt = t
        let k = CGFloat(1 - exp(-dt / 0.12))
        var out: [CGFloat] = []
        var next: [String: CGFloat] = [:]
        for (id, target) in zip(ids, targets) {
            var x = glidePos[id].map { $0 + (target - $0) * k } ?? target
            if abs(x - target) < 0.3 { x = target }
            out.append(x)
            next[id] = x
        }
        glidePos = next
        return out
    }

    /// A short fade to the bar's black at the row's end, hinting there's more that way.
    private static func edgeFade(_ c: CGContext, x: CGFloat, toRight: Bool, _ bounds: CGRect) {
        let w: CGFloat = 22
        let colors = [CGColor(gray: 0, alpha: 0), CGColor(gray: 0, alpha: 1)] as CFArray
        guard let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(), colors: colors, locations: [0, 1]) else { return }
        let from = toRight ? x - w : x + w, to = x
        c.saveGState()
        c.clip(to: CGRect(x: min(from, to), y: bounds.minY, width: w, height: bounds.height))
        c.drawLinearGradient(g, start: CGPoint(x: from, y: 0), end: CGPoint(x: to, y: 0), options: [])
        c.restoreGState()
    }

    /// Claude peeking up from behind a button that asks for permission: every 3 s the top of its
    /// head (eyes and all) pops up over the edge, its hand follows a beat later and waves, then
    /// both drop back behind the button for a moment. Only what is above the button shows.
    private static func raisedHand(_ c: CGContext, _ r: CGRect, _ t: Double) {
        func lift(_ u: Double) -> Double {
            if u < 0 { return 0 }
            if u < 0.18 { return 1 - pow(1 - u / 0.18, 2) }                  // pop up
            if u < 1.1 { return 1 }                                          // hold
            if u < 1.25 { return 1 - pow((u - 1.1) / 0.15, 3) * 1.2 }        // drop
            if u < 1.4 { return -0.2 * (1 - (u - 1.25) / 0.15) }             // settle
            return 0
        }
        let u = fmod(t, 3.0)
        let head = lift(u), hand = lift(u - 0.1)   // the hand comes up a moment after the head
        guard head > 0 || hand > 0 else { return }
        let wave: CGFloat = u > 0.28 && u < 1.1 ? CGFloat(sin((u - 0.28) / 0.82 * 4 * .pi)) : 0
        let handX = r.maxX - 18
        c.saveGState()
        c.clip(to: CGRect(x: r.minX - 4, y: r.minY - 20, width: r.width + 8, height: 20))   // above the button only
        if head > 0 {   // the top of the mascot's body, scaled down: clay, its eyes just showing
            let w: CGFloat = 22, s = w / 85   // the mascot's body is 85 units wide, its hands 22
            let top = r.minY - headRise * CGFloat(head)
            let hx = handX - 1 - w
            c.setFillColor(rgb(clay))
            c.fill(CGRect(x: hx, y: top, width: w, height: 12))
            c.setFillColor(rgb(0x2A1B16))
            for ex: CGFloat in [9, 65] { c.fill(CGRect(x: hx + ex * s, y: top + 12 * s, width: 11 * s, height: 11 * s)) }
        }
        if hand > 0 {
            let rise = handRise * 1.1 * CGFloat(hand)
            c.setFillColor(rgb(clay))
            c.fill(CGRect(x: handX + wave, y: r.minY - rise, width: 6.5, height: rise + 1))
        }
        c.restoreGState()
    }
    /// The second button asking for permission (so two don't look the same): the top of Claude's
    /// head peeks up beside the "?" and its hand goes straight up from behind the button, right
    /// above the "?". Then, in the same place, the hand comes down and pokes the "?" twice before
    /// both drop back. It runs half a beat after the wave, so the two take turns.
    /// Called twice per frame: `front: false` before the button is filled (what pokes up from
    /// behind it), `front: true` after (the hand coming down over the "?").
    private static func pointing(_ c: CGContext, _ r: CGRect, _ t: Double, front: Bool) {
        let u = fmod(t + 1.5, 3.0)
        func ease(_ a: Double, _ b: Double) -> Double { u <= a ? 0 : u >= b ? 1 : 1 - pow(1 - (u - a) / (b - a), 2) }
        let head = u < 1.7 ? ease(0, 0.18) : 1 - ease(1.7, 1.85)          // up, hold, down
        let hand = u < 1.5 ? ease(0.1, 0.3) : 1 - ease(1.5, 1.65)         // straight up, then back down
        // Two pokes: the hand moves down over the button, onto the top of the "?", and back up.
        let poke = CGFloat(u > 0.55 && u < 1.35 ? abs(sin((u - 0.55) / 0.4 * .pi)) : 0)
        let qx = r.minX + pad + dot / 2                       // the "?"'s centre
        let handW: CGFloat = 5.5, rise = handRise * 1.1 * CGFloat(hand)
        let down = 4.5 * poke                                  // how far below the button's edge the tip goes
        c.saveGState()
        if front {
            if down > 0 {
                c.setFillColor(rgb(clay))
                c.fill(CGRect(x: qx - handW / 2, y: r.minY - rise + down, width: handW, height: rise))
                c.setStrokeColor(rgb(0x2A1B16, 0.6))      // a thin outline so it stands out on the orange
                c.setLineWidth(0.5)
                c.stroke(CGRect(x: qx - handW / 2, y: r.minY - rise + down, width: handW, height: rise).insetBy(dx: -0.25, dy: -0.25))
            }
        } else {
            c.clip(to: CGRect(x: r.minX - 4, y: r.minY - 20, width: r.width + 8, height: 20))   // above the button only
            if head > 0 {
                let w: CGFloat = 22, s = w / 85
                let hx = qx + handW / 2 + 1                    // just right of the hand
                let topY = r.minY - headRise * CGFloat(head)
                c.setFillColor(rgb(clay))
                c.fill(CGRect(x: hx, y: topY, width: w, height: 12))
                c.setFillColor(rgb(0x2A1B16))
                for ex: CGFloat in [9, 65] { c.fill(CGRect(x: hx + ex * s, y: topY + 12 * s, width: 11 * s, height: 11 * s)) }
            }
            if hand > 0 && down == 0 {
                c.setFillColor(rgb(clay))
                c.fill(CGRect(x: qx - handW / 2, y: r.minY - rise, width: handW, height: rise + 1))
            }
        }
        c.restoreGState()
    }

    /// How far the hand rises above the button, and so the room left above every button.
    private static let handRise: CGFloat = 5
    /// How far the head rises: just its top and the top of its eyes.
    private static let headRise: CGFloat = 4

    /// Buttons sit low in the bar, leaving room above them for a raised hand.
    private static func top(_ bounds: CGRect) -> CGFloat { bounds.maxY - 2 - h }

    /// Shares `room` out: chips that need less keep their natural width, the rest split what's left.
    private static func fit(_ nat: [CGFloat], room: CGFloat) -> [CGFloat] {
        var left = room, rest = nat.count, out = nat
        for i in nat.indices.sorted(by: { nat[$0] < nat[$1] }) {
            out[i] = min(nat[i], left / CGFloat(rest))
            left -= out[i]; rest -= 1
        }
        return out
    }

    private static func background(_ k: Chip.Kind, _ t: Double) -> CGColor {
        switch k {
        case .waiting: return rgb(clay, 0.55)   // needs you (Claude peeks over it, see raisedHand)
        case .done: return rgb(green)
        case .working: return CGColor(gray: 1, alpha: 0.10)
        case .idle, .seen: return CGColor(gray: 1, alpha: 0.05)
        }
    }

    /// An SF Symbol in white, bold, centred on `center`.
    private static func symbol(_ name: String, size: CGFloat, center p: CGPoint) {
        guard let img = symbolImage(name, size: size), let ctx = NSGraphicsContext.current else { return }
        let s = img.size
        let r = CGRect(x: p.x - s.width / 2, y: p.y - s.height / 2, width: s.width, height: s.height)
        // AppKit renders a symbol to pixels each time it's drawn; render it once per screen scale
        // and reuse the pixels (the same pixels AppKit would draw).
        let c = ctx.cgContext
        let key = "\(name) \(size) \(c.userSpaceToDeviceSpaceTransform.a)"
        if symbolPixels[key] == nil {
            var rect = CGRect(origin: .zero, size: s)
            symbolPixels[key] = img.cgImage(forProposedRect: &rect, context: ctx, hints: nil)
        }
        guard let px = symbolPixels[key] else { return }
        c.saveGState()
        c.translateBy(x: 0, y: r.maxY + r.minY)   // the view is flipped: draw the image the right way up
        c.scaleBy(x: 1, y: -1)
        c.draw(px, in: r)
        c.restoreGState()
    }
    private static var symbolPixels: [String: CGImage] = [:]

    /// The symbols, made once: building one is costly, and the same two are drawn every frame.
    private static var symbols: [String: NSImage] = [:]
    private static func symbolImage(_ name: String, size: CGFloat) -> NSImage? {
        let key = "\(name) \(size)"
        if let img = symbols[key] { return img }
        let cfg = NSImage.SymbolConfiguration(pointSize: size, weight: .bold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
        let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg)
        symbols[key] = img
        return img
    }

    private static func indicator(_ c: CGContext, _ k: Chip.Kind, center p: CGPoint, t: Double) {
        let r = dot / 2
        switch k {
        case .waiting:   // a white "?", so it stands out on the orange
            symbol("questionmark", size: 10.5, center: p)
        case .done:
            symbol("checkmark", size: 9.5, center: p)
        case .working:
            let a = CGFloat(fmod(t * 6, 2 * .pi))
            c.setStrokeColor(CGColor(gray: 1, alpha: 0.9))
            c.setLineWidth(1.6)
            c.setLineCap(.round)
            c.addArc(center: p, radius: r - 0.8, startAngle: a, endAngle: a + 4.2, clockwise: false)
            c.strokePath()
        case .idle, .seen:
            c.setStrokeColor(CGColor(gray: 1, alpha: 0.4))
            c.setLineWidth(1.2)
            c.strokeEllipse(in: CGRect(x: p.x - r + 0.6, y: p.y - r + 0.6, width: dot - 1.2, height: dot - 1.2))
        }
    }

    /// Minutes only, so the text doesn't shift every second.
    private static func elapsedText(_ s: Double) -> String {
        let m = Int(max(0, s)) / 60
        if m < 1 { return "<1m" }
        return m < 60 ? "\(m)m" : "\(m / 60)h"
    }

    private static func timeWidth(_ chip: Chip) -> CGFloat {
        guard let e = chip.elapsed else { return 0 }
        return ceil(width(elapsedText(e), timeFont)) + 5
    }

    private static func width(_ s: String, _ f: NSFont) -> CGFloat {
        label(s, f, alpha: 1).size.width
    }

    private static func text(_ s: String, _ f: NSFont, alpha: CGFloat, x: CGFloat, midY: CGFloat, width w: CGFloat) {
        guard w > 8 else { return }
        let l = label(s, f, alpha: alpha)
        let lh = l.size.height
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        // Lines laid out once and reused, so nothing is laid out again every frame. One that is too
        // long is cut off with "…" once for each width it is drawn at.
        let line = l.size.width <= w ? l.line : cutLine(l, s, f, alpha: alpha, width: w)
        c.saveGState()
        c.textMatrix = CGAffineTransform(scaleX: 1, y: -1)   // the view is flipped
        c.textPosition = CGPoint(x: x, y: midY - lh / 2 + l.baseline)
        CTLineDraw(line, c)
        c.restoreGState()
    }

    private static var cutLines: [String: CTLine] = [:]
    private static func cutLine(_ l: Label, _ s: String, _ f: NSFont, alpha: CGFloat, width w: CGFloat) -> CTLine {
        let key = "\(f.fontName) \(f.pointSize) \(alpha) \(w) \(s)"
        if let cut = cutLines[key] { return cut }
        if cutLines.count > 300 { cutLines.removeAll() }   // widths change while buttons squeeze or slide
        let dots = CTLineCreateWithAttributedString(NSAttributedString(
            string: "\u{2026}", attributes: [.font: f, .foregroundColor: NSColor(white: 1, alpha: alpha)]))
        let cut = CTLineCreateTruncatedLine(l.line, Double(w), .end, dots) ?? l.line
        cutLines[key] = cut
        return cut
    }

    /// Labels drawn every frame, built, measured and laid out once: by text, font and opacity.
    /// Names and times rarely change, so this stays small; it is emptied if it ever grows past 300.
    private typealias Label = (text: NSAttributedString, size: CGSize, line: CTLine, baseline: CGFloat)
    private static var labels: [String: Label] = [:]
    private static let layout = NSLayoutManager()
    private static let truncating: NSParagraphStyle = {
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail   // a label's start says the most: "pipedrive-a…"
        return para
    }()

    private static func label(_ s: String, _ f: NSFont, alpha: CGFloat) -> Label {
        let key = "\(f.fontName) \(f.pointSize) \(alpha) \(s)"
        if let l = labels[key] { return l }
        if labels.count > 300 { labels.removeAll() }
        let color = NSColor(white: 1, alpha: alpha)
        let a = NSAttributedString(string: s, attributes: [.font: f, .foregroundColor: color, .paragraphStyle: truncating])
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: f, .foregroundColor: color]))
        let l: Label = (a, a.size(), line, layout.defaultBaselineOffset(for: f))
        labels[key] = l
        return l
    }
}

// MARK: - Session names

/// The session's name, as Claude Code shows it (and sets as the terminal tab's title): a name you
/// gave it, else its agent name, else its AI-written title. Read from the transcript, only the
/// bytes added since the last read, at most every 2 seconds per session.
enum SessionTitles {
    private struct Entry { var offset: UInt64 = 0; var tail = Data(); var custom = "", agent = "", ai = ""; var checked = -10.0 }
    private static var cache: [String: Entry] = [:]
    private static let needles = ["\"custom-title\"", "\"agent-name\"", "\"ai-title\""].map { Data($0.utf8) }

    static func title(sessionId sid: String) -> String? {
        if Demo.active { return Demo.title(sid) }
        if let j = jobName(sid) { return j }
        guard let path = SessionMeta.lines(sid).first, !path.isEmpty else { return nil }
        var e = cache[path] ?? Entry()
        let now = CACurrentMediaTime()
        if now - e.checked >= 2 {
            e.checked = now
            read(path, &e)
            cache[path] = e
        }
        let t = !e.custom.isEmpty ? e.custom : !e.agent.isEmpty ? e.agent : e.ai
        return t.isEmpty ? nil : t
    }

    /// A background session's job name (`~/.claude/jobs/<first 8 of the id>/state.json`). It is
    /// what `claude agents` puts in the title of the Terminal tab showing the session, and some
    /// sessions have no name in their transcript at all.
    private static var jobCache: [String: (at: Double, name: String?)] = [:]
    static func jobName(_ sid: String) -> String? {
        let now = CACurrentMediaTime()
        if let c = jobCache[sid], now - c.at < 2 { return c.name }
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/jobs/\(sid.prefix(8))/state.json")
        var name: String?
        if let d = try? Data(contentsOf: url), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           (o["sessionId"] as? String) == sid, let n = o["name"] as? String, !n.isEmpty {
            name = n
        }
        jobCache[sid] = (now, name)
        return name
    }

    private static func read(_ path: String, _ e: inout Entry) {
        guard let fh = FileHandle(forReadingAtPath: path) else { return }
        defer { try? fh.close() }
        let size = (try? fh.seekToEnd()) ?? 0
        if size < e.offset { e = Entry(checked: e.checked) }   // file was rewritten
        guard size > e.offset else { return }
        try? fh.seek(toOffset: e.offset)
        let new = fh.readDataToEndOfFile()
        e.offset += UInt64(new.count)
        var lines = (e.tail + new).split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
        e.tail = Data(lines.removeLast())   // a half-written last line waits for the next read
        for line in lines where needles.contains(where: { line.range(of: $0) != nil }) {
            guard let o = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { continue }
            switch o["type"] as? String {
            case "custom-title": e.custom = (o["customTitle"] as? String) ?? (o["title"] as? String) ?? e.custom
            case "agent-name": e.agent = (o["agentName"] as? String) ?? e.agent
            case "ai-title": e.ai = (o["aiTitle"] as? String) ?? e.ai
            default: break
            }
        }
    }
}

// MARK: - Opening a session's chat in the Claude app

/// The Claude app's own id for a session it runs (`local_...`), which `claude://code/continue`
/// needs. The hook saves it from the session's environment; for a session that hasn't run the
/// hook since, it is looked up in the app's session files, which record both ids.
enum ClaudeAppSessions {
    private static var cache: [String: String] = [:]
    /// When a lookup last found nothing, so tapping the same chip again doesn't search again at once.
    private static var missedAt: [String: Double] = [:]
    static let idPattern = "^local_[A-Za-z0-9-]{1,64}$"

    static func appId(cliSession sid: String, saved: String) -> String? {
        if saved.range(of: idPattern, options: .regularExpression) != nil { return saved }
        if let c = cache[sid] { return c }
        let now = CACurrentMediaTime()
        if let m = missedAt[sid], now - m < 30 { return nil }
        // The app keeps them two folders down: claude-code-sessions/<account>/<org>/local_....json.
        // List just those folders rather than walking everything under it.
        let fm = FileManager.default
        let base = fm.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")
        func list(_ u: URL) -> [URL] {
            (try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: [.contentModificationDateKey],
                                         options: [.skipsHiddenFiles])) ?? []
        }
        // Newest first: the session you tap is almost always among the most recently active.
        let files = list(base).flatMap(list).flatMap(list)
            .filter { $0.lastPathComponent.hasPrefix("local_") && $0.pathExtension == "json" }
            .map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast) }
            .sorted { $0.1 > $1.1 }
            .prefix(40)
        let needle = Data("\"\(sid)\"".utf8)
        for (url, _) in files {
            guard let d = try? Data(contentsOf: url), d.range(of: needle) != nil,
                  let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  (o["cliSessionId"] as? String) == sid || (o["lastAssistantCliSessionId"] as? String) == sid,
                  let id = o["sessionId"] as? String, id.range(of: idPattern, options: .regularExpression) != nil
            else { continue }
            cache[sid] = id
            return id
        }
        missedAt[sid] = now
        return nil
    }
}

// MARK: - Jumping to the exact Terminal tab

enum TerminalTabs {
    /// The terminal device (e.g. "ttys003") of the first live process in the hook's pid chain.
    /// For a session run straight in a Terminal tab, it names that tab. (A background session
    /// shown by `claude agents` runs on its own pseudo-terminal, which no tab has.)
    static func tty(pids: [pid_t]) -> String? {
        for pid in pids where kill(pid, 0) == 0 {
            var info = kinfo_proc()
            var size = MemoryLayout<kinfo_proc>.stride
            var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
            guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { continue }
            let dev = info.kp_eproc.e_tdev
            guard dev != -1, let name = devname(dev, mode_t(S_IFCHR)) else { continue }
            let s = String(cString: name)
            if s.hasPrefix("ttys") { return s }
        }
        return nil
    }

    /// Whether macOS lets this app control Terminal, checked without asking you.
    static func permissionStatus() -> String {
        let target = NSAppleEventDescriptor(bundleIdentifier: "com.apple.Terminal")
        let status = AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, false)
        switch status {
        case noErr: return "allowed: Touchbar Claude may control Terminal"
        case OSStatus(errAEEventNotPermitted): return "denied: turn it on in System Settings > Privacy & Security > Automation"
        case OSStatus(errAEEventWouldRequireUserConsent): return "not asked yet: macOS will ask on your first tap"
        case OSStatus(procNotFound): return "unknown: Terminal isn't running"
        default: return "unknown (status \(status))"
        }
    }

    private struct Tab { var window: Int32; var index: Int32; var tty: String; var title: String }

    /// Every Terminal tab. The scripts take no input, so nothing from a session ends up in them.
    /// Asks Terminal for every window's id, tab ttys and tab titles in three bulk requests (~0.2 s);
    /// walking tab by tab costs one request per tab, which took 2-5 s with ~25 windows open,
    /// longer while Terminal is busy printing. The walk stays as the fallback.
    private static func tabs() -> [Tab] {
        let bulk = """
        tell application "Terminal"
            return {id of windows, tty of tabs of windows, custom title of tabs of windows}
        end tell
        """
        var err: NSDictionary?
        if let r = NSAppleScript(source: bulk)?.executeAndReturnError(&err), err == nil, r.numberOfItems == 3,
           let ids = r.atIndex(1), let ttys = r.atIndex(2), let titles = r.atIndex(3),
           ids.numberOfItems == ttys.numberOfItems, ids.numberOfItems == titles.numberOfItems {
            var out: [Tab] = []
            var ok = true
            for wi in stride(from: 1, through: ids.numberOfItems, by: 1) {
                guard let w = ids.atIndex(wi)?.int32Value, let ts = ttys.atIndex(wi), let ns = titles.atIndex(wi),
                      ts.numberOfItems == ns.numberOfItems else { ok = false; break }
                for ti in stride(from: 1, through: ts.numberOfItems, by: 1) {
                    out.append(Tab(window: w, index: Int32(ti), tty: ts.atIndex(ti)?.stringValue ?? "",
                                   title: ns.atIndex(ti)?.stringValue ?? ""))
                }
            }
            if ok { return out }
        }
        return slowTabs()
    }

    private static func slowTabs() -> [Tab] {
        let source = """
        set out to {}
        tell application "Terminal"
            repeat with w in windows
                try -- some windows (Settings, panels) have no tabs
                    set wid to id of w
                    set i to 0
                    repeat with t in tabs of w
                        set i to i + 1
                        set end of out to {wid, i, tty of t, custom title of t}
                    end repeat
                end try
            end repeat
        end tell
        return out
        """
        var err: NSDictionary?
        guard let list = NSAppleScript(source: source)?.executeAndReturnError(&err), err == nil,
              list.numberOfItems > 0 else { return [] }
        return (1...list.numberOfItems).compactMap { i in
            guard let d = list.atIndex(i), d.numberOfItems >= 4,
                  let w = d.atIndex(1)?.int32Value, let n = d.atIndex(2)?.int32Value else { return nil }
            return Tab(window: w, index: n, tty: d.atIndex(3)?.stringValue ?? "", title: d.atIndex(4)?.stringValue ?? "")
        }
    }

    /// A tab title without Claude's leading status mark ("✳ name", "◑ name").
    private static func bareTitle(_ t: String) -> String {
        guard let sp = t.firstIndex(of: " ") else { return t }
        let mark = t[..<sp]
        return mark.count <= 2 && !mark.contains(where: { $0.isLetter || $0.isNumber }) ? String(t[t.index(after: sp)...]) : t
    }

    /// Selects the session's Terminal tab, found by its terminal device, else by its title (the
    /// session's name), and brings its window to the front. The first time, macOS asks whether
    /// Touchbar Claude may control Terminal; if you say no, this returns false.
    static func select(tty: String?, title: String?) -> Bool {
        let all = tabs()
        var match = tty.flatMap { t in all.first { $0.tty == "/dev/\(t)" } }
        if match == nil, let title, !title.isEmpty {
            // Only a title that names exactly one tab: "refactor" must not land on "refactor-billing",
            // and two sessions with the same name can't tell their tabs apart. Better to just bring
            // Terminal forward than to show the wrong session. A tab title may carry more after the
            // name ("login bug — zsh — 80×24", depending on the Terminal profile), so the name may
            // also be followed by a space.
            let same = all.filter { let b = bareTitle($0.title); return b == title || b.hasPrefix(title + " ") }
            if same.count == 1 { match = same[0] }
        }
        guard let m = match else { return false }
        let source = """
        tell application "Terminal"
            set w to window id \(m.window)
            set selected of tab \(m.index) of w to true
            set index of w to 1
            activate
        end tell
        """
        var err: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&err)
        return err == nil
    }
}
