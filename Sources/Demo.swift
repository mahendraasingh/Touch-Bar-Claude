import Foundation

/// `TouchbarClaude --demo <scene>` shows made-up sessions instead of your real ones, for README
/// screenshots: `chips` (one needs you), `working` (busy), `details` (holding a chip) or `many`
/// (more sessions than fit on the bar) or `finished` (two finished, to try tapping).
/// Nothing is read from or written to ~/.claude while it runs.
enum Demo {
    static let scene: String? = {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--demo") else { return nil }
        return i + 1 < args.count ? args[i + 1] : "chips"
    }()
    static var active: Bool { scene != nil }

    private static let start = Date().timeIntervalSince1970
    private static func session(_ id: String, _ state: String, minutesAgo m: Double, tool: String = "") -> StatusModel.Session {
        let t = start - m * 60
        return StatusModel.Session(id: id, state: state, since: t, workStart: t, updated: start, tool: tool)
    }

    private static let titles = [
        "a": "login bug", "b": "dark mode", "c": "billing", "d": "API docs", "e": "website",
        "f": "onboarding", "g": "search", "h": "flaky tests", "i": "pricing page", "j": "emails",
        "k": "analytics", "l": "release notes",
    ]

    static func sessions() -> [StatusModel.Session]? {
        switch scene {
        case nil: return nil
        case "working":
            return [session("c", "working", minutesAgo: 6, tool: "Edit"), session("d", "working", minutesAgo: 2, tool: "Bash"),
                    session("a", "working", minutesAgo: 1, tool: "Read"), session("b", "done", minutesAgo: 4)]
        case "finished":
            return [session("a", "waiting", minutesAgo: 3), session("b", "done", minutesAgo: 2),
                    session("h", "done", minutesAgo: 5), session("c", "working", minutesAgo: 6, tool: "Edit"),
                    session("e", "idle", minutesAgo: 9)]
        case "many":
            return [session("a", "waiting", minutesAgo: 3), session("g", "waiting", minutesAgo: 1),
                    session("b", "done", minutesAgo: 2), session("h", "done", minutesAgo: 7),
                    session("c", "working", minutesAgo: 6, tool: "Edit"), session("d", "working", minutesAgo: 1, tool: "Bash"),
                    session("f", "working", minutesAgo: 4, tool: "Read"), session("i", "working", minutesAgo: 2, tool: "Write"),
                    session("j", "working", minutesAgo: 8, tool: "Grep"), session("e", "idle", minutesAgo: 9),
                    session("k", "idle", minutesAgo: 15), session("l", "idle", minutesAgo: 30)]
        default:
            return [session("a", "waiting", minutesAgo: 3), session("b", "done", minutesAgo: 2),
                    session("c", "working", minutesAgo: 6, tool: "Edit"), session("d", "working", minutesAgo: 1, tool: "Bash"),
                    session("e", "idle", minutesAgo: 9)]
        }
    }

    static func title(_ sid: String) -> String? { active ? titles[sid] : nil }

    /// The held chip in the `details` scene.
    static var heldSession: String? { scene == "details" ? "c" : nil }

    static func details(_ sid: String) -> (SessionDetails?, Limits?)? {
        guard active else { return nil }
        var d = SessionDetails()
        d.model = "claude-opus-5-5"; d.effort = "high"; d.contextTokens = 84_000
        d.lastReply = Date(); d.project = "acme-web"; d.branch = "refactor-billing"
        var l = Limits()
        l.contextLimit = 1_000_000
        l.fiveHour = 23; l.fiveReset = start + 2 * 3600 + 14 * 60
        l.week = 41; l.weekReset = start + 3 * 86400 + 5 * 3600
        return (d, l)
    }
}
