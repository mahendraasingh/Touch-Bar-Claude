import Cocoa
import QuartzCore

// MARK: - Private Touch Bar API (the same calls Pock / MTMR use to own the Touch Bar globally)

enum PrivateTouchBar {
    private static let dfr = dlopen("/System/Library/PrivateFrameworks/DFRFoundation.framework/DFRFoundation", RTLD_NOW)

    static func setControlStripPresence(_ id: NSTouchBarItem.Identifier, _ on: Bool) {
        guard let sym = dlsym(dfr, "DFRElementSetControlStripPresenceForIdentifier") else { return }
        typealias F = @convention(c) (CFString, Bool) -> Void
        unsafeBitCast(sym, to: F.self)(id.rawValue as CFString, on)
    }

    static func showCloseBox(_ on: Bool) {
        guard let sym = dlsym(dfr, "DFRSystemModalShowsCloseBoxWhenFrontMost") else { return }
        typealias F = @convention(c) (Bool) -> Void
        unsafeBitCast(sym, to: F.self)(on)
    }

    static func addSystemTrayItem(_ item: NSTouchBarItem) {
        let sel = NSSelectorFromString("addSystemTrayItem:")
        guard let m = class_getClassMethod(NSTouchBarItem.self, sel) else { return }
        typealias F = @convention(c) (AnyClass, Selector, NSTouchBarItem) -> Void
        unsafeBitCast(method_getImplementation(m), to: F.self)(NSTouchBarItem.self, sel, item)
    }

    static func present(_ bar: NSTouchBar, trayId: NSTouchBarItem.Identifier) {
        let sel = NSSelectorFromString("presentSystemModalTouchBar:systemTrayItemIdentifier:")
        guard let m = class_getClassMethod(NSTouchBar.self, sel) else { return }
        typealias F = @convention(c) (AnyClass, Selector, NSTouchBar, NSString) -> Void
        unsafeBitCast(method_getImplementation(m), to: F.self)(NSTouchBar.self, sel, bar, trayId.rawValue as NSString)
    }

    static func minimize(_ bar: NSTouchBar) {
        let sel = NSSelectorFromString("minimizeSystemModalTouchBar:")
        guard let m = class_getClassMethod(NSTouchBar.self, sel) else { return }
        typealias F = @convention(c) (AnyClass, Selector, NSTouchBar) -> Void
        unsafeBitCast(method_getImplementation(m), to: F.self)(NSTouchBar.self, sel, bar)
    }
}

// MARK: - Status model (reads the files the Claude Code hook writes)

final class StatusModel {
    struct Session { var id: String; var state: String; var since: Double; var workStart: Double; var updated: Double; var tool: String }

    static let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/claudebar/sessions")
    static let doneHold: Double = 60         // wave the flag this long, then go back to idle
    static let staleWorking: Double = 20 * 60

    private(set) var mood: Mood = .idle
    private(set) var animStart = CACurrentMediaTime()
    private(set) var sessions: [Session] = []
    /// Finished sessions whose chip you tapped, by when they finished: their chip goes grey, behind
    /// the working ones, until the session changes state again (you type in it, it asks for
    /// permission...). `seenAt` is when you tapped each one, so the latest tapped comes first.
    var seenDone: [String: Double] = [:]
    var seenAt: [String: Double] = [:]
    private var lastPoll = 0.0
    private var preview: (mood: Mood, until: Double)?
    var onMoodChange: ((Mood) -> Void)?

    func tick() {
        let now = CACurrentMediaTime()
        guard now - lastPoll >= 0.4 else { return }
        lastPoll = now
        sessions = Self.readSessions()
        var m = computeMood()
        if let p = preview {
            if now < p.until { m = p.mood } else { preview = nil }
        }
        setMood(m)
    }

    func startPreview(_ m: Mood) {
        preview = (m, CACurrentMediaTime() + (m == .done ? 20 : 12))
        mood = m == .idle ? .working : .idle   // force a change so the animation restarts
        lastPoll = 0
        tick()
    }

    private func setMood(_ m: Mood) {
        guard m != mood else { return }
        mood = m
        animStart = CACurrentMediaTime()
        onMoodChange?(m)
    }

    private static func readSessions() -> [Session] {
        if let demo = Demo.sessions() { return demo }
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(atPath: dir.path) else { return [] }
        let now = Date().timeIntervalSince1970
        var out: [Session] = []
        for f in files where !f.hasPrefix(".") {
            let url = dir.appendingPathComponent(f)
            guard let s = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let parts = s.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ", maxSplits: 4).map(String.init)
            guard parts.count >= 4, let since = Double(parts[1]), let ws = Double(parts[2]), let up = Double(parts[3]) else { continue }
            if now - up > 12 * 3600 { try? fm.removeItem(at: url); continue }   // abandoned session
            let session = Session(id: f, state: parts[0], since: since, workStart: ws, updated: up, tool: parts.count > 4 ? parts[4] : "")
            if !SessionMeta.isSpare(session) { out.append(session) }
        }
        return out
    }

    var working: [Session] {
        let now = Date().timeIntervalSince1970
        return sessions.filter { $0.state == "working" && now - $0.updated < Self.staleWorking }
    }
    var waiting: [Session] { sessions.filter { $0.state == "waiting" } }
    var done: [Session] {
        let now = Date().timeIntervalSince1970
        return sessions.filter { $0.state == "done" && now - $0.since < Self.doneHold }
    }

    private func computeMood() -> Mood {
        if !waiting.isEmpty { return .waiting }
        if !working.isEmpty { return .working }
        if !done.isEmpty { return .done }
        return .idle
    }

    // MARK: Details (shown when you tap the mascot)

    private let reader = TranscriptReader()
    private var detailCache: (at: Double, sid: String?, details: SessionDetails?, limits: Limits?)?

    /// The session the bar is currently about: the one driving the mood, else the most recent.
    var focusSession: Session? {
        let group: [Session]
        switch mood {
        case .waiting: group = waiting
        case .working: group = working
        case .done: group = done
        case .idle: group = sessions
        }
        return (group.isEmpty ? sessions : group).max { $0.updated < $1.updated }
    }

    /// Details for `sessionId` (a chip you held), else for the focus session.
    func detailInfo(for sessionId: String? = nil) -> (SessionDetails?, Limits?) {
        let now = CACurrentMediaTime()
        let sid = sessionId ?? focusSession?.id
        if let sid, let demo = Demo.details(sid) { return demo }
        if let c = detailCache, now - c.at < 1, c.sid == sid { return (c.details, c.limits) }
        var d: SessionDetails?
        if let sid {
            let meta = Self.dir.deletingLastPathComponent().appendingPathComponent("meta/\(sid)")
            if let lines = (try? String(contentsOf: meta, encoding: .utf8))?.components(separatedBy: "\n"), lines.count > 1 {
                var info = reader.details(transcript: lines[0]) ?? SessionDetails()
                // Lines 5-6 come from the hook; a session last seen by an older hook only has its folder.
                info.project = lines.count > 5 ? lines[4] : (lines[1] as NSString).lastPathComponent
                info.branch = lines.count > 5 ? lines[5] : ""
                d = info
            }
        }
        var l: Limits?
        if let sid, let d { l = Limits.read(sessionId: sid, details: d) }
        detailCache = (now, sid, d, l)
        return (d, l)
    }

    // MARK: Jump to the session (tap)

    /// Brings the app running the focus session to the front (Terminal, iTerm, VS Code, Claude...).
    func activateFocusApp() { activate(sessionId: focusSession?.id) }

    /// Brings the session to the front: its own Terminal tab when one shows it (a session run in the
    /// tab, or a background session shown by `claude agents`), else the app running it.
    func activate(sessionId sid: String?) {
        var target: NSRunningApplication?
        var tty: String?
        if let sid {
            let lines = SessionMeta.lines(sid)
            // Walk up from the first ancestor still alive to the GUI app that owns it.
            let pids = (lines.count > 3 ? lines[3] : "").split(separator: " ").compactMap { pid_t($0) }
            if let live = pids.first(where: { kill($0, 0) == 0 }) { target = Self.guiApp(above: live) }
            tty = TerminalTabs.tty(pids: pids)
            if target == nil, lines.count > 2, !lines[2].isEmpty {
                target = NSRunningApplication.runningApplications(withBundleIdentifier: lines[2]).first
            }
            // A session the Claude app runs: open its own chat there, not just the app.
            let claudeApp = "com.anthropic.claudefordesktop"
            if target?.bundleIdentifier == claudeApp || (lines.count > 2 && lines[2] == claudeApp),
               let host = ClaudeAppSessions.appId(cliSession: sid, saved: lines.count > 6 ? lines[6] : ""),
               let url = URL(string: "claude://code/continue?session=\(host)"),
               NSWorkspace.shared.open(url) {
                return
            }
            // No app above it (a background session run by Claude Code's daemon) or Terminal:
            // look for the session's tab in Terminal.
            let terminal = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Terminal").first
            if let terminal, target == nil || target == terminal {
                if TerminalTabs.select(tty: tty, title: SessionTitles.title(sessionId: sid)) { return }
                if target == nil { target = terminal }   // no tab shows it: Terminal is still the best guess
            }
        } else {   // no session info: fall back to the Claude desktop app if it's open
            target = NSRunningApplication.runningApplications(withBundleIdentifier: "com.anthropic.claudefordesktop").first
        }
        target?.activate(options: [.activateIgnoringOtherApps, .activateAllWindows])
    }

    private static func guiApp(above pid: pid_t) -> NSRunningApplication? {
        var p = pid
        for _ in 0..<20 where p > 1 {
            if let app = NSRunningApplication(processIdentifier: p), app.activationPolicy == .regular { return app }
            p = parentPid(p)
        }
        return nil
    }

    private static func parentPid(_ pid: pid_t) -> pid_t {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return 0 }
        return info.kp_eproc.e_ppid
    }

    // MARK: Text for the bar

    func scene() -> Scene {
        let t = CACurrentMediaTime() - animStart
        let now = Date().timeIntervalSince1970
        let isPreview = preview != nil
        switch mood {
        case .idle:
            return Scene(mood: .idle, t: t, title: "Ready", subtitle: "Waiting for your prompt")
        case .waiting:
            let n = waiting.count
            return Scene(mood: .waiting, t: t, title: "Needs you",
                         subtitle: n > 1 ? "\(n) sessions are asking for permission" : "Claude is asking for permission")
        case .working:
            let dots = String(repeating: ".", count: Int(t * 2.5) % 4)
            let w = working.sorted { $0.updated > $1.updated }
            var sub: String
            if let s = w.first, !isPreview {
                sub = "\(Self.label(for: s.tool)) · \(Self.duration(now - s.workStart))"
                if w.count > 1 { sub += " · \(w.count) sessions" }
            } else {
                sub = "Editing files · \(Self.duration(t))"
            }
            // A new spinner verb every few seconds, starting somewhere different each prompt.
            let seed = Int(working.first?.workStart ?? 0) % SpinnerVerbs.all.count
            let verb = SpinnerVerbs.all[(seed + Int(t / 3.2) * 11) % SpinnerVerbs.all.count]  // 11 is coprime with the count, so every verb comes up
            return Scene(mood: .working, t: t, title: verb + dots, subtitle: sub)
        case .done:
            var sub = "All finished"
            if let s = done.max(by: { $0.since < $1.since }), !isPreview, s.workStart > 0, s.since > s.workStart {
                sub = "Finished in \(Self.duration(s.since - s.workStart))"
            }
            return Scene(mood: .done, t: t, title: "Done!", subtitle: sub)
        }
    }

    static func label(for tool: String) -> String {
        switch tool {
        case "": return "Thinking"
        case "Bash", "BashOutput", "KillShell": return "Running a command"
        case "Edit", "MultiEdit", "Write", "NotebookEdit": return "Editing files"
        case "Read": return "Reading files"
        case "Grep", "Glob", "LS": return "Searching the code"
        case "WebFetch", "WebSearch": return "Browsing the web"
        case "Task", "Agent": return "Running a subagent"
        case "TodoWrite": return "Planning"
        default: return tool.hasPrefix("mcp__") ? "Using a tool" : tool
        }
    }

    static func duration(_ s: Double) -> String {
        let s = Int(max(0, s))
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m \(s % 60)s" }
        return "\(s / 3600)h \(s % 3600 / 60)m"
    }
}

// MARK: - Spinner verbs (the playful words Claude Code shows while it works)

enum SpinnerVerbs {
    // Only words of similar width (about 65-86 pt at the title font), so the subtitle column
    // stays tight: no gap left by one very long word, no tiny ones that look lost.
    static let all = [
        "Forging", "Herding", "Stewing", "Brewing", "Ideating", "Crafting", "Honking",
        "Hustling", "Whirring", "Thinking", "Clauding", "Doodling", "Noodling", "Hatching",
        "Finagling", "Churning", "Shucking", "Puttering", "Tinkering", "Moseying", "Conjuring",
        "Mustering", "Wrangling", "Pondering", "Crunching", "Cogitating", "Marinating", "Simmering",
    ]
}

// MARK: - Views

final class MascotView: NSView {
    let model: StatusModel
    let compact: Bool
    var onTap: (() -> Void)?
    var onLongPress: (() -> Void)?
    /// Full bar only: a tap or hold on one session's chip.
    var onTapSession: ((String) -> Void)?
    var onLongPressSession: ((String) -> Void)?
    private var swallowTap = false
    /// Where each chip was last drawn, for tapping.
    private var chipHits: [(CGRect, String)] = []
    /// More session buttons than fit: drag the row sideways to see the rest. How far it's
    /// dragged, how far it can go, and where a drag started.
    private var rowScroll: CGFloat = 0
    private var rowOverflow: CGFloat = 0
    private var dragStart: CGFloat = 0
    private var dragging = false
    /// The chip under your finger, lit from touch-down until just after its tab is up, so a tap
    /// shows it landed. `pressedUntil` is when the light finishes fading (infinite while held).
    private var pressedChip: String?
    private var pressedUntil: Double = 0
    private static let pressFade: Double = 0.25
    /// 0...1: how lit the pressed chip is now.
    private var pressLevel: Double {
        guard pressedChip != nil else { return 0 }
        return max(0, min(1, (pressedUntil - CACurrentMediaTime()) / Self.pressFade))
    }
    /// Full bar only: show model / context / usage instead of the status text.
    var detailsUntil: Double = 0
    /// The session the details are about (a held chip); nil = the focus session.
    var detailsSession: String?
    /// Menu bar → "Show session buttons" (on unless turned off).
    static var sessionChips: Bool {
        get { UserDefaults.standard.object(forKey: "sessionChips") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "sessionChips") }
    }
    /// How long the details stay up before the bar goes back to the chips or status.
    static let detailsSeconds: Double = 15
    var showingDetails: Bool { !compact && CACurrentMediaTime() < detailsUntil }
    func toggleDetails(session: String? = nil) {
        let same = showingDetails && detailsSession == session
        detailsSession = session
        detailsUntil = same ? 0 : CACurrentMediaTime() + Self.detailsSeconds
    }

    init(model: StatusModel, compact: Bool) {
        self.model = model
        self.compact = compact
        super.init(frame: NSRect(x: 0, y: 0, width: compact ? 46 : MascotView.fullWidth, height: 30))
        wantsLayer = true
        allowedTouchTypes = .direct   // touch-down, to light the chip before the tap is recognised
        let tap = NSClickGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.allowedTouchTypes = .direct
        addGestureRecognizer(tap)
        let hold = NSPressGestureRecognizer(target: self, action: #selector(held(_:)))
        hold.allowedTouchTypes = .direct
        hold.minimumPressDuration = 0.45
        addGestureRecognizer(hold)
        let drag = NSPanGestureRecognizer(target: self, action: #selector(dragged(_:)))
        drag.allowedTouchTypes = .direct
        addGestureRecognizer(drag)
    }

    @objc private func dragged(_ g: NSPanGestureRecognizer) {
        switch g.state {
        case .began:
            guard rowOverflow > 0, !showingDetails else { return }
            dragging = true
            dragStart = rowScroll
            pressedChip = nil   // it's a drag, not a tap: unlight the button under the finger
        case .changed:
            // The row may have stopped overflowing mid-drag (a session ended): just stop scrolling.
            guard dragging, rowOverflow > 0, !showingDetails else { return }
            rowScroll = min(max(0, dragStart - g.translation(in: self).x), rowOverflow)
        default:   // let go: ignore the tap or hold that finger-up might also be read as
            // Always runs, whatever changed during the drag, so `dragging` can't stay stuck on.
            guard dragging else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.dragging = false }
        }
        display()
        CATransaction.flush()
    }
    required init?(coder: NSCoder) { fatalError() }

    static let fullWidth: CGFloat = 660
    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: compact ? 46 : Self.fullWidth, height: 30) }

    private func chip(at g: NSGestureRecognizer) -> String? { chip(at: g.location(in: self)) }

    private func chip(at p: NSPoint) -> String? {
        // Last match: chips are listed in drawing order, so a button sliding over another wins.
        chipHits.last(where: { $0.0.insetBy(dx: -3, dy: -3).contains(p) })?.1
    }

    /// Lights `sid` now, drawn and sent to the Touch Bar before anything else runs.
    private func press(_ sid: String?, until: Double) {
        pressedChip = sid
        pressedUntil = until
        display()
        CATransaction.flush()
    }

    override func touchesBegan(with event: NSEvent) {
        super.touchesBegan(with: event)
        guard !showingDetails, let t = event.touches(matching: .began, in: self).first,
              let sid = chip(at: t.location(in: self)) else { return }
        press(sid, until: .infinity)
    }

    override func touchesEnded(with event: NSEvent) { super.touchesEnded(with: event); releasePress() }
    override func touchesCancelled(with event: NSEvent) { super.touchesCancelled(with: event); releasePress() }
    /// Finger up. A tap is recognised just after this (~0.15 s later), so stay fully lit for a
    /// moment before fading: fading at once and relighting on the tap looked like a double flash.
    /// If no tap comes (a hold, or a slide off), the light then fades.
    private func releasePress() {
        if pressedUntil == .infinity { pressedUntil = CACurrentMediaTime() + 0.35 + Self.pressFade }
    }

    @objc private func tapped(_ g: NSClickGestureRecognizer) {
        if swallowTap { swallowTap = false; return }   // the finger-up that ended a long press
        if dragging { return }
        if showingDetails, let sid = detailsSession { onTapSession?(sid); return }
        guard let sid = chip(at: g) else { onTap?(); return }
        // Keep the chip lit while its tab comes up (that blocks this thread), then fade it.
        press(sid, until: .infinity)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.onTapSession?(sid)
            self.pressedUntil = CACurrentMediaTime() + 0.15 + Self.pressFade
        }
    }

    @objc private func held(_ g: NSPressGestureRecognizer) {
        guard g.state == .began, !dragging else { return }
        swallowTap = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.swallowTap = false }
        if showingDetails { detailsUntil = 0; return }   // holding again closes the details
        if let sid = chip(at: g) { onLongPressSession?(sid) } else { onLongPress?() }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let c = NSGraphicsContext.current?.cgContext else { return }
        if showingDetails {
            chipHits = []
            Renderer.draw(c, bounds: NSRect(x: 0, y: 0, width: 46, height: bounds.height), scene: model.scene(), compact: true)
            let (d, l) = model.detailInfo(for: detailsSession)
            var detailBounds = bounds
            // A held session button: show it left of its details, so you can see whose they are.
            if let sid = detailsSession, let chip = model.chips().first(where: { $0.sessionId == sid }) {
                let x0 = bounds.minX + 54
                let hit = ChipsRenderer.draw(c, from: x0, to: x0 + 150, bounds: bounds, chips: [chip],
                                             pressed: pressedChip, pressLevel: pressLevel).hits
                if let r = hit.first?.0 {   // the details start where they always do, just after the button
                    detailBounds.origin.x = r.maxX + 12 - 54
                    detailBounds.size.width = bounds.maxX - detailBounds.minX
                }
            }
            DetailsRenderer.draw(c, bounds: detailBounds, details: d, limits: l)
        } else if !compact, MascotView.sessionChips, case let chips = model.chips(), chips.count >= 2 {
            // Two or more sessions: one chip per session instead of the status text.
            Renderer.draw(c, bounds: bounds, scene: model.scene(), compact: false, text: false)
            // The Control Strip can cover the bar's right end, so stop where the view is still visible.
            let maxX = min(bounds.maxX, visibleRect.isEmpty ? bounds.maxX : visibleRect.maxX) - 4
            let row = ChipsRenderer.draw(c, from: Renderer.textX(bounds), to: maxX, bounds: bounds, chips: chips,
                                         pressed: pressedChip, pressLevel: pressLevel, scroll: rowScroll, slide: true)
            chipHits = row.hits
            rowOverflow = row.overflow
            rowScroll = min(rowScroll, row.overflow)
        } else {
            chipHits = []
            rowOverflow = 0
            Renderer.draw(c, bounds: bounds, scene: model.scene(), compact: compact)
        }
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSTouchBarDelegate, NSMenuDelegate {
    let model = StatusModel()
    let trayId = NSTouchBarItem.Identifier("com.touchbarclaude.tray")
    let mainId = NSTouchBarItem.Identifier("com.touchbarclaude.main")
    var bar: NSTouchBar!
    var trayView: MascotView!
    var fullView: MascotView!
    var statusItem: NSStatusItem!
    var timer: Timer?
    let statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")

    /// Bring the bar back on every status change, Ready included. Closing it with ✕ (or Hide)
    /// still works: it stays closed until Claude's status next changes.
    var keepShowing: Bool {
        get { UserDefaults.standard.object(forKey: "keepShowing") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "keepShowing") }
    }
    let keepItem = NSMenuItem(title: "Keep on Touch Bar", action: nil, keyEquivalent: "")
    /// While any screenshot UI is on screen (⌘⇧3 thumbnail, ⌘⇧4 crosshair, ⌘⇧5 toolbar, ⌘⇧6),
    /// the bar steps aside so the Touch Bar shows the screenshot controls (Cancel, Options...).
    private var steppedAside = false
    private var lastScreenshotCheck = 0.0
    private static let screenshotApps: Set<String> = ["com.apple.screencaptureui", "com.apple.screencapture", "com.apple.Screenshot"]

    /// Checks window owners only (no window titles or contents, so no Screen Recording permission).
    private static func screenshotOnScreen() -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return false }
        return list.contains { w in
            let name = (w[kCGWindowOwnerName as String] as? String ?? "").lowercased()
            if name.contains("screencapture") || name == "screenshot" { return true }
            guard let pid = w[kCGWindowOwnerPID as String] as? pid_t else { return false }
            return screenshotApps.contains(NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "")
        }
    }

    private func checkScreenshot() {
        let now = CACurrentMediaTime()
        guard now - lastScreenshotCheck > 0.4 else { return }
        lastScreenshotCheck = now
        let on = Self.screenshotOnScreen()
        if on, !steppedAside {
            steppedAside = true
            PrivateTouchBar.minimize(bar)
        } else if !on, steppedAside {
            steppedAside = false
            if keepShowing { showBar() }
        }
    }

    var autoShow: Bool {
        get { UserDefaults.standard.object(forKey: "autoShow") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "autoShow") }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        let titleFont = NSFont.systemFont(ofSize: 14, weight: .semibold)
        Renderer.workingTitleWidth = SpinnerVerbs.all
            .map { NSAttributedString(string: $0 + "...", attributes: [.font: titleFont]).size().width }
            .max() ?? 82
        fullView = MascotView(model: model, compact: false)
        fullView.widthAnchor.constraint(equalToConstant: MascotView.fullWidth).isActive = true
        trayView = MascotView(model: model, compact: true)
        trayView.widthAnchor.constraint(equalToConstant: 46).isActive = true
        // Tap: jump to the app running Claude. Long-press: model / context / usage details.
        trayView.onTap = { [weak self] in self?.showBar() }
        trayView.onLongPress = { [weak self] in
            self?.showBar()
            self?.fullView.detailsSession = nil
            self?.fullView.detailsUntil = CACurrentMediaTime() + MascotView.detailsSeconds
        }
        fullView.onTap = { [weak self] in self?.model.activateFocusApp() }
        fullView.onLongPress = { [weak self] in self?.fullView.toggleDetails() }
        // A session's chip: tap jumps to its Terminal tab, hold shows its details.
        fullView.onTapSession = { [weak self] sid in
            guard let model = self?.model else { return }
            // A finished chip you tap has done its job: grey it and move it behind the working ones.
            if let s = model.sessions.first(where: { $0.id == sid }), s.state == "done" {
                if model.seenDone[sid] != s.since { model.seenAt[sid] = Date().timeIntervalSince1970 }
                model.seenDone[sid] = s.since
            }
            model.activate(sessionId: sid)
        }
        fullView.onLongPressSession = { [weak self] sid in self?.fullView.toggleDetails(session: sid) }

        bar = NSTouchBar()
        bar.delegate = self
        bar.defaultItemIdentifiers = [mainId]

        let tray = NSCustomTouchBarItem(identifier: trayId)
        tray.view = trayView
        PrivateTouchBar.addSystemTrayItem(tray)
        PrivateTouchBar.setControlStripPresence(trayId, true)
        PrivateTouchBar.showCloseBox(false)   // no ✕: hide the bar from the menu bar icon instead

        setupMenuBar()

        model.onMoodChange = { [weak self] m in
            guard let self, !self.steppedAside else { return }
            if self.keepShowing || (self.autoShow && m != .idle) { self.showBar() }
        }
        model.tick()
        showBar()
        if let held = Demo.heldSession {   // README screenshot: details of a held chip, kept up
            fullView.detailsSession = held
            fullView.detailsUntil = .greatestFiniteMagnitude
        }

        startTimer()
        pauseWhileScreensSleep()
    }

    private func frame() {
        model.tick()
        checkScreenshot()
        // macOS skips drawing the full bar on its own while it's hidden. The small mascot in the
        // Control Strip is covered while the full bar is up, but would still be drawn: skip it.
        fullView.needsDisplay = true
        if fullView.window?.isVisible != true { trayView.needsDisplay = true }
    }

    /// While the screens sleep (and the Touch Bar with them), nothing is drawn or checked; it
    /// all picks up again on wake, and a status change in the meantime still pops the bar up then.
    private func pauseWhileScreensSleep() {
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
            self?.timer?.invalidate()
            self?.timer = nil
        }
        nc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.startTimer()
        }
    }

    private func startTimer() {
        guard timer == nil else { return }
        let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.frame() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    @objc func showBar() { PrivateTouchBar.present(bar, trayId: trayId) }
    @objc func hideBar() { PrivateTouchBar.minimize(bar) }

    @objc private func toggleKeep(_ sender: NSMenuItem) {
        keepShowing.toggle()
        sender.state = keepShowing ? .on : .off
        if keepShowing { showBar() }
    }

    func touchBar(_ touchBar: NSTouchBar, makeItemForIdentifier id: NSTouchBarItem.Identifier) -> NSTouchBarItem? {
        guard id == mainId else { return nil }
        let item = NSCustomTouchBarItem(identifier: id)
        item.view = fullView
        return item
    }

    // MARK: Menu bar

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = Self.menuIcon()
        let menu = NSMenu()
        menu.delegate = self
        statusLine.isEnabled = false
        menu.addItem(statusLine)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Show on Touch Bar", action: #selector(showBar), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Hide from Touch Bar", action: #selector(hideBar), keyEquivalent: "").target = self
        keepItem.action = #selector(toggleKeep(_:))
        keepItem.target = self
        keepItem.state = keepShowing ? .on : .off
        menu.addItem(keepItem)
        let auto = menu.addItem(withTitle: "Pop up when status changes", action: #selector(toggleAuto(_:)), keyEquivalent: "")
        auto.target = self
        auto.state = autoShow ? .on : .off
        let chipsItem = menu.addItem(withTitle: "Show session buttons", action: #selector(toggleChips(_:)), keyEquivalent: "")
        chipsItem.target = self
        chipsItem.state = MascotView.sessionChips ? .on : .off
        menu.addItem(.separator())
        let previewMenu = NSMenu()
        for (title, m) in [("Idle", Mood.idle), ("Building", .working), ("Needs you", .waiting), ("Done + flag", .done)] {
            let it = previewMenu.addItem(withTitle: title, action: #selector(preview(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = m.rawValue
        }
        let p = menu.addItem(withTitle: "Preview animation", action: nil, keyEquivalent: "")
        menu.setSubmenu(previewMenu, for: p)
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Touchbar Claude", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
    }

    func menuWillOpen(_ menu: NSMenu) {
        let s = model.scene()
        statusLine.title = "\(s.title.trimmingCharacters(in: CharacterSet(charactersIn: "."))) — \(s.subtitle)"
    }

    @objc private func toggleChips(_ sender: NSMenuItem) {
        MascotView.sessionChips.toggle()
        sender.state = MascotView.sessionChips ? .on : .off
    }

    @objc private func toggleAuto(_ sender: NSMenuItem) {
        autoShow.toggle()
        sender.state = autoShow ? .on : .off
    }

    @objc private func preview(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let m = Mood(rawValue: raw) else { return }
        showBar()
        model.startPreview(m)
    }

    private static func menuIcon() -> NSImage {
        let img = NSImage(size: NSSize(width: 26, height: 18), flipped: true) { r in
            guard let c = NSGraphicsContext.current?.cgContext else { return false }
            Renderer.draw(c, bounds: r.insetBy(dx: 0, dy: 0), scene: Scene(mood: .idle, t: 0, title: "", subtitle: ""), compact: true)
            return true
        }
        return img
    }
}

// `TouchbarClaude --version` style CLI flags are not needed; just run the app.
// `TouchbarClaude --check-terminal-permission`: prints whether this app may control Terminal
// (needed to jump to a session's tab), without asking. `./install.sh --check` runs it through
// `open`, so macOS checks this app and not the terminal you typed it in.
if CommandLine.arguments.contains("--check-terminal-permission") {
    print(TerminalTabs.permissionStatus())
    exit(0)
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
