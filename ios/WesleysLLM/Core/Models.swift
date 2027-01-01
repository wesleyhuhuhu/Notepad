import SwiftUI

// How much a model can think before it answers, least first (bridge/thinking.js).
struct Thinking: Equatable {
    static let label = ["none": "Off", "low": "Low", "medium": "Medium", "high": "High", "xhigh": "Extra high", "max": "Max"]
    let levels: [String], usual: String
    var now: String
    init?(_ j: J) {
        levels = j["levels"] as? [String] ?? []; usual = j.str("usual") ?? ""; now = j.str("now") ?? ""
        if levels.count < 2 { return nil }
    }
}

struct ModelInfo: Identifiable, Equatable {
    let id: String
    var loaded: Bool?
    var vision: Bool?
    var context: Double?
    var maxContext: Double?
    var second: String? // set for the model on the other graphics card; "off" when unloaded by hand
    var gpu: String?
    var note: String?
    var thinking: Thinking? // nil: nothing to choose
    var size: Double? { context ?? maxContext }
    init(_ j: J) {
        id = j.str("id") ?? ""
        loaded = j.flag("loaded")
        vision = j.flag("vision")
        context = j.dbl("context").flatMap { $0 > 0 ? $0 : nil }
        maxContext = j.dbl("maxContext").flatMap { $0 > 0 ? $0 : nil }
        second = j.str("second") ?? (j.flag("second") == true ? "on" : nil)
        gpu = j.str("gpu"); note = j.str("note"); thinking = j.obj("thinking").flatMap(Thinking.init)
    }
}

struct SecondModel: Equatable {
    var id: String, gpu: String?, context: Double?, mode: String?, state: String?, error: String?, idleMinutes: Int
    init(_ j: J) {
        id = j.str("id") ?? ""; gpu = j.str("gpu"); context = j.dbl("context"); mode = j.str("mode"); state = j.str("state")
        error = j.str("error"); idleMinutes = j.int("idleMinutes") ?? 0
    }
}

// When the PC sleeps (bridge/sleep.js). Only the owner gets it.
struct SleepState: Equatable {
    var minutes: Int, times: [Int], proven: Bool, ready: Bool, problem: String?
    init(_ j: J) {
        minutes = j.int("minutes") ?? 0; times = (j["times"] as? [Any])?.compactMap { ($0 as? NSNumber)?.intValue } ?? [0]
        proven = j.flag("proven") ?? false; ready = j.flag("ready") ?? false; problem = j.str("problem")
    }
}

// "guest" signs in with just a name. "codepad" is what they may do with it: full, own, off or blocked
// (bridge/people.js); empty from a bridge that doesn't know about it.
struct Person: Identifiable, Equatable {
    let id: String, name: String, admin: Bool, guest: Bool, codepad: String
    init(_ j: J) { id = j.str("id") ?? ""; name = j.str("name") ?? ""; admin = j.flag("admin") ?? false; guest = j.flag("guest") ?? false; codepad = j.str("codepad") ?? "" }
}

struct Status {
    var reachable = false, models: [ModelInfo] = [], defaultModel = "", allowModelEdits = true, allowCodeReading = true, autoCompact = true, compactAt = 0.0
    var projectsRoot = "", second: SecondModel?, loading = "", user: Person?, users: [Person] = []
    var newNames: Bool?, newCodepad: Bool?, invite = "", sleep: SleepState? // only the owner gets these
    init(_ j: J) {
        let server = j.obj("modelServer") ?? j.obj("lmStudio") ?? [:]
        reachable = server.flag("reachable") ?? false
        models = server.list("models").map(ModelInfo.init)
        defaultModel = j.str("defaultModel") ?? ""
        allowModelEdits = j.flag("allowModelEdits") ?? false
        allowCodeReading = j.flag("allowCodeReading") ?? false
        autoCompact = j.flag("autoCompact") ?? false
        compactAt = j.dbl("compactAt") ?? 0
        projectsRoot = j.str("projectsRoot") ?? ""
        second = j.obj("secondModel").map(SecondModel.init)
        let basalt = j.obj("basalt")
        loading = j.str("loading") ?? (basalt?.str("state") == "loading" ? basalt?.str("id") ?? "" : "")
        user = j.obj("user").map(Person.init)
        sleep = j.obj("sleep").map(SleepState.init)
        take(people: j)
    }
    mutating func take(people j: J) {
        if j.has("users") { users = j.list("users").map(Person.init) }
        newNames = j.flag("newNames") ?? newNames
        newCodepad = j.flag("newCodepad") ?? newCodepad
        invite = j.str("invite") ?? invite
    }
}

struct Project: Identifiable, Equatable {
    var id: String { name }
    let name: String
    var hasNotes: Bool
}

struct Host: Identifiable, Equatable {
    let id: String, name: String, online: Bool, managed: Bool, terminal: Bool, roots: [String], folders: [String]
    init(_ j: J) {
        id = j.str("id") ?? ""; name = j.str("name") ?? ""; online = j.flag("online") ?? false; managed = j.flag("managed") ?? false
        terminal = j.flag("terminal") ?? false; roots = j.strs("roots"); folders = j.strs("folders")
    }
}

struct Summary: Identifiable, Equatable {
    let id: String
    var owner: String?, kind: String?, title: String?, project: String?, updatedAt: Double, state: String
    var lastState: String?, lastAt: Double, host: String?, cwd: String?, waiting: Int, origin: String?, queued: Int
    var read: Double? // read up to here, on any of its owner's devices; nil from a bridge that doesn't know
    var isCode: Bool { kind == "code" }
    var isTerminal: Bool { origin == "terminal" }
    init(_ j: J) {
        id = j.str("id") ?? ""; owner = j.str("owner"); kind = j.str("kind"); title = j.str("title"); project = j.str("project")
        updatedAt = j.dbl("updatedAt") ?? 0; state = j.str("state") ?? "idle"
        let last = j.obj("lastRun")
        lastState = last?.str("state"); lastAt = last?.dbl("at") ?? 0
        host = j.str("host"); cwd = j.str("cwd"); waiting = j.int("waiting") ?? 0; origin = j.str("origin"); queued = j.int("queued") ?? 0
        read = j.dbl("read")
    }
    // The next message goes out by itself.
    var goesOn: Bool { queued > 0 && lastState == "done" }
}

// A message that waits until the reply in progress is done. The PC keeps it, and sends it.
struct Queued: Identifiable, Equatable {
    let id: String, content: String, attachments: [Attached], error: String, now: Bool
    init(_ j: J) {
        id = j.str("id") ?? ""; content = j.str("content") ?? ""; attachments = j.list("attachments").map(Attached.init); error = j.str("error") ?? ""; now = j.flag("now") ?? false
    }
    static func == (a: Queued, b: Queued) -> Bool { a.id == b.id && a.error == b.error && a.now == b.now }
}

struct Stats: Equatable {
    var tokens = 0.0, thinking = 0.0, tps: Double?, ttft: Double?, prompt = 0.0, rounds = 0
    init?(_ j: J?) {
        guard let j else { return nil }
        tokens = j.dbl("tokens") ?? 0; thinking = j.dbl("thinking") ?? 0; tps = j.dbl("tps"); ttft = j.dbl("ttft"); prompt = j.dbl("prompt") ?? 0; rounds = j.int("rounds") ?? 0
    }
}

struct Gen: Equatable {
    var phase = "", prompt = 0.0, waited = 0.0, tps = 0.0, tokens = 0.0, thinking = 0.0, quiet = 0.0
    var ahead = false, loading = false // it waits for another reply, or for the model to load
    init(_ j: J) {
        phase = j.str("phase") ?? ""; prompt = j.dbl("prompt") ?? 0; waited = j.dbl("waited") ?? 0; tps = j.dbl("tps") ?? 0
        tokens = j.dbl("tokens") ?? 0; thinking = j.dbl("thinking") ?? 0; quiet = j.dbl("quiet") ?? 0
        ahead = (j.int("ahead") ?? 0) > 0; loading = j.flag("loading") ?? false
    }
}

struct Attached: Identifiable, Equatable {
    let id = UUID()
    let kind: String, name: String, thumb: UIImage?, frames: Int
    let chars: Int, badge: String // of a file: how much of it the model gets, and which part of it that is
    init(_ j: J) {
        let all = j.int("chars") ?? 0, kept = j.int("kept")
        chars = kept ?? all; badge = kept.map { "first \(max(1, $0 * 100 / max(1, all)))%" } ?? ""
        kind = j.str("kind") ?? "image"; name = j.str("name") ?? ""; frames = j.int("frames") ?? 0
        thumb = j.str("thumb").flatMap { UIImage.fromDataURL($0) }
    }
}

extension UIImage {
    static func fromDataURL(_ s: String) -> UIImage? {
        guard s.hasPrefix("data:"), let comma = s.firstIndex(of: ","), let d = Data(base64Encoded: String(s[s.index(after: comma)...]), options: .ignoreUnknownCharacters) else { return nil }
        return UIImage(data: d)
    }
}

struct ToolCall: Identifiable, Equatable {
    let id: String
    var name: String, scope = "", path = "", query = "", url = "", site = "", start: Int?, end: Int?, ok: Bool?, result = ""
    init(id: String, name: String, args: J?) {
        self.id = id; self.name = name
        let a = args ?? [:]
        scope = a.str("scope") ?? ""; path = a.str("path") ?? ""; query = a.str("query") ?? ""; url = a.str("url") ?? ""; site = a.str("site") ?? ""
        start = a.int("start_line"); end = a.int("end_line")
    }
    var label: String {
        let notes = scope == "global" ? "global notes" : "project notes"
        switch name {
        case "read_claude_md": return "Read " + notes
        case "append_to_claude_md": return "Added to " + notes
        case "replace_in_claude_md": return "Edited " + notes
        case "write_claude_md": return "Wrote " + notes
        case "list_project_files": return "Listed " + (path.isEmpty ? "project files" : path)
        case "search_project": return "Searched for \"\(query)\"" + (path.isEmpty ? "" : " in " + path)
        case "web_search": return "Searched the web for \"\(query)\"" + (site.isEmpty ? "" : " on " + site)
        case "web_fetch":
            guard let u = URL(string: url), let h = u.host() else { return "Read a web page" }
            return "Read " + h + (u.path().count > 1 ? String(u.path().prefix(40)) : "")
        case "read_project_file":
            let range = start != nil || end != nil ? " (lines \(start ?? 1)–\(end.map(String.init) ?? "end"))" : ""
            return "Read " + (path.isEmpty ? "a file" : path) + range
        default: return name
        }
    }
}

// A step on the checklist Codepad keeps while it works (bridge/checklist.js).
struct Todo: Equatable, Identifiable {
    let id: String, text: String, state: String
    init(_ j: J) {
        id = j.str("id") ?? UUID().uuidString; state = j.str("state") ?? ""
        text = (state == "in_progress" ? j.str("doing") : nil) ?? j.str("text") ?? ""
    }
}

// A question from Codepad, and what to pick from.
struct Question: Identifiable {
    struct Option {
        let label: String, about: String
        var tip: Bool { label.lowercased().hasSuffix("(recommended)") }
        var name: String { tip ? String(label.dropLast(13)).trimmed : label }
    }
    let id: Int, text: String, many: Bool, options: [Option]
}

// A part of a Codepad reply: text, thinking, a step, or an approval.
@MainActor @Observable final class Block: Identifiable {
    enum Kind: String { case text, thinking, tool, permission }
    let id = UUID()
    let kind: Kind
    var text = ""
    // steps
    var toolId = ""
    var name = ""
    var input: J?
    var rawInput = ""
    var ok: Bool?
    var result: String?
    var shot: UIImage? // the picture it gave back, such as a screenshot
    var open = false
    var later = false // left out when the chat was opened (Store.fill)
    // approvals
    var requestId = ""
    var blockedPath: String?
    var state = ""
    var always = false
    var answering = false
    // questions and plans, which come as approvals with a card of their own (Views/Asks.swift)
    var asked = false // the step one came with, which isn't shown
    var picks: [Int: Set<String>] = [:] // picked, not sent yet
    var answers: [String: String] = [:] // what you made of it: picks,
    var said = "" // your own words,
    var how = "" // and the approval mode for a plan
    @ObservationIgnored let body = BodyModel()

    init(_ kind: Kind, text: String = "") { self.kind = kind; self.text = text }

    static func of(_ j: J) -> Block? {
        guard let k = j.str("type").flatMap(Kind.init) else { return nil }
        let b = Block(k, text: j.str("text") ?? "")
        b.toolId = j.str("id") ?? ""
        b.name = j.str("name") ?? j.str("toolName") ?? ""
        b.take(input: j["input"])
        b.ok = j.flag("ok")
        b.result = j.has("result") ? Block.words(j["result"]) : nil
        b.requestId = j.str("requestId") ?? ""
        b.blockedPath = j.str("blockedPath")
        b.state = j.str("state") ?? ""
        b.always = j.flag("always") ?? false
        b.later = j.flag("later") ?? false
        b.asked = j.flag("asked") ?? false
        b.take(answer: j)
        b.shot = j.str("image").flatMap { UIImage.fromDataURL($0) }
        return b
    }
    func fill(_ j: J) {
        text = j.str("text") ?? ""; take(input: j["input"]); result = j.has("result") ? Block.words(j["result"]) : nil; shot = j.str("image").flatMap { UIImage.fromDataURL($0) }
        later = false
    }
    func take(answer j: J) {
        answers = (j.obj("answers") ?? [:]).compactMapValues { $0 as? String }; said = j.str("message") ?? ""; how = j.str("mode") ?? ""
    }
    var isAsk: Bool { kind == .permission && (name == "AskUserQuestion" || name == "ExitPlanMode") }
    var isList: Bool { kind == .tool && ["TaskCreate", "TaskUpdate", "TaskList", "TaskGet"].contains(name) }
    var plan: String {
        let t = input?.str("plan")?.trimmed ?? ""
        return t.isEmpty ? "*The plan is in the reply above.*" : t
    }
    var questions: [Question] {
        (input?.list("questions") ?? []).enumerated().compactMap { i, q in
            guard let text = q.str("question") else { return nil }
            return Question(id: i, text: text, many: q.flag("multiSelect") ?? false, options: q.list("options").map { .init(label: $0.str("label") ?? "", about: $0.str("description") ?? "") })
        }
    }
    var hasThought: Bool { kind == .thinking && (later || !text.trimmed.isEmpty) }
    static func words(_ v: Any?) -> String {
        if let s = v as? String { return s }
        guard let v, !(v is NSNull), JSONSerialization.isValidJSONObject(v), let d = try? JSONSerialization.data(withJSONObject: v, options: [.prettyPrinted, .withoutEscapingSlashes]) else { return "" }
        return String(decoding: d, as: UTF8.self)
    }
    func take(input v: Any?) {
        if let o = v as? J { input = o } else if let s = v as? String {
            rawInput = s
            input = (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? J
        }
    }

    // The browser's tools, as what they do.
    static let browser = "mcp__browser__browser_"
    var inBrowser: Bool { name.hasPrefix(Block.browser) }
    private var browserLine: String {
        let a = input ?? [:], what = String(name.dropFirst(Block.browser.count)), on = a.str("element") ?? a.str("target") ?? "the page"
        switch what {
        case "navigate": return "open " + (a.str("url") ?? "a page")
        case "navigate_back": return "go back"
        case "snapshot": return "read the page"
        case "take_screenshot": return "take a screenshot"
        case "click": return "click " + on
        case "hover": return "point at " + on
        case "type": return "type \"" + (a.str("text") ?? "") + "\" in " + on
        case "press_key": return "press " + (a.str("key") ?? "a key")
        case "fill_form": return "fill in a form"
        case "select_option": return "choose an option in " + on
        case "drag": return "drag something"
        case "console_messages": return "read the page's errors and messages"
        case "network_requests": return "look at the page's requests"
        case "evaluate": return "run a script in the page"
        case "resize": return "change the window size"
        case "handle_dialog": return "answer a dialog"
        case "wait_for": return "wait"
        default: return what.replacingOccurrences(of: "_", with: " ")
        }
    }
    var line: String { Paths.short(words) }
    private var words: String {
        let a = input ?? [:]
        if inBrowser { return "Browser: " + browserLine }
        switch name {
        case "mcp__files__read_document": return "Read " + (a.str("file_path") ?? "a document")
        case "Bash": return "$ " + (a.str("command") ?? "")
        case "Read", "Write", "Edit": return name + " " + (a.str("file_path") ?? "")
        case "Glob", "Grep": return name + " " + (a.str("pattern") ?? "") + (a.str("path").map { " in " + $0 } ?? "")
        case "WebFetch": return "WebFetch " + (a.str("url") ?? "")
        case "WebSearch": return "WebSearch \"" + (a.str("query") ?? "") + "\""
        case "mcp__web__find_pictures": return "Look at pictures of \"" + (a.str("query") ?? "") + "\""
        case "TaskStop": return "Stop a command running in the background"
        case "TaskCreate": return "Checklist: add " + (a.str("subject") ?? "a step")
        case "TaskUpdate": return "Checklist: update a step"
        case "TaskList", "TaskGet": return "Checklist: look at it"
        case "AskUserQuestion": return "Ask you a question"
        case "ExitPlanMode": return "Show you the plan"
        default: return name
        }
    }
    var whole: String { line + (result.map { "\n\n" + Paths.short($0) } ?? "") }
    var icon: String {
        if inBrowser { return "globe" }
        switch name {
        case "Bash", "TaskStop": return "terminal"
        case "Read", "mcp__files__read_document": return "doc.text"
        case "Write", "Edit", "NotebookEdit": return "pencil"
        case "Glob", "Grep": return "magnifyingglass"
        case "WebFetch", "WebSearch": return "globe"
        case "mcp__web__find_pictures": return "photo"
        default: return "ellipsis"
        }
    }
    // What an approval card shows: the command, or the file and the change.
    var detail: String {
        guard let a = input else { return rawInput }
        var s: String
        switch name {
        case "Bash": s = (a.str("command") ?? "") + (a.str("description").map { "\n\n# " + $0 } ?? "")
        case "Write": s = (a.str("file_path") ?? "") + "\n\n" + String((a.str("content") ?? "").prefix(3000))
        case "Edit": s = (a.str("file_path") ?? "") + "\n\n- " + String((a.str("old_string") ?? "").prefix(1500)) + "\n+ " + String((a.str("new_string") ?? "").prefix(1500))
        default:
            guard inBrowser else { s = Block.words(a); break }
            s = browserLine.prefix(1).uppercased() + browserLine.dropFirst()
            if name.hasSuffix("_evaluate"), let f = a.str("function") { s += "\n\n" + f }
            if name.hasSuffix("_fill_form") { s += "\n\n" + Block.words(a["fields"]) }
        }
        if let blockedPath { s += "\n\n(outside the session folder: \(blockedPath))" }
        return Paths.home(s)
    }
    var question: String {
        if inBrowser { return "Use the browser for this?" }
        return ["mcp__files__read_document": "Read this document?", "Bash": "Run this command?", "Write": "Create or overwrite this file?", "Edit": "Make this change?", "WebFetch": "Open this web page?", "WebSearch": "Search the web?"][name] ?? "Use \(name)?"
    }
}

struct TurnResult: Equatable {
    var turns = 0, durationMs = 0.0, isError = false, stopped = false, stats: Stats?
    init(_ j: J) {
        turns = j.int("turns") ?? 0; durationMs = j.dbl("durationMs") ?? 0; isError = j.flag("isError") ?? false; stopped = j.flag("stopped") ?? false; stats = Stats(j.obj("stats"))
    }
}

@MainActor @Observable final class Message: Identifiable {
    let id: String
    let role: String
    let at: Double?
    var content = ""
    var archived = false
    var notice = ""
    var error = ""
    var reasoning = ""
    var tools: [ToolCall] = []
    var blocks: [Block]?
    var checklist: [Todo] = []
    var listOpen: Bool? // folded or opened by hand
    var gen: Gen?
    var stats: Stats?
    var result: TurnResult?
    var usageUsed: Double?
    var usageContext: Double?
    var usagePeak = 0.0
    var ctxEstimate: Double?
    var ctxContext: Double?
    var ctxUsed: Double? // a Codepad reply's
    var ctxSize: Double?
    var ctxApprox = false
    // after "Try again": how many answers there are, which one this is, and the model that wrote it
    var versions = 0
    var version = 0
    var model = ""
    let attachments: [Attached]
    // summaries
    let auto: Bool, count: Int, tokensBefore: Double, tokensAfter: Double, progressSaved: Bool, compacted: Bool
    // side questions
    let question: String
    var state = ""
    var seconds: Double?
    var waits = false
    // only on this phone
    var later = false // some of it was left out when the chat was opened
    @ObservationIgnored var filling: Task<Bool, Never>?
    var thoughtsOpen = false
    var summaryOpen = false
    var fresh = false
    var leaving = false
    let local: Bool
    @ObservationIgnored let body = BodyModel()

    init(_ j: J, local: Bool = false) {
        id = j.str("id") ?? UUID().uuidString
        role = j.str("role") ?? "info"
        at = j.dbl("at")
        content = j.str("content") ?? ""
        archived = j.flag("archived") ?? false
        notice = j.str("notice") ?? ""
        error = j.str("error") ?? ""
        reasoning = j.str("reasoning") ?? ""
        tools = Message.calls(j)
        versions = (j["versions"] as? [Any])?.count ?? 0; version = j.int("version") ?? 0; model = j.str("model") ?? ""
        blocks = (j["blocks"] as? [Any])?.compactMap { ($0 as? J).flatMap(Block.of) }
        checklist = j.list("checklist").map(Todo.init)
        stats = Stats(j.obj("stats"))
        result = j.obj("result").map(TurnResult.init)
        attachments = j.list("attachments").map(Attached.init)
        auto = j.flag("auto") ?? false; count = j.int("count") ?? 0
        tokensBefore = j.dbl("tokensBefore") ?? 0; tokensAfter = j.dbl("tokensAfter") ?? 0
        progressSaved = j.flag("progressSaved") ?? false; compacted = j.flag("compacted") ?? false
        question = j.str("question") ?? ""
        state = j.str("state") ?? ""; seconds = j.dbl("seconds"); waits = j.flag("waits") ?? false
        self.local = local
        later = j.flag("later") ?? false
        if role == "summary" { ctxContext = j.dbl("context") } else { ctxEstimate = j.dbl("ctxEstimate"); ctxContext = j.dbl("ctxContext") }
        take(usage: j.obj("usage"))
        take(ctx: j.obj("ctx"))
    }
    private static func calls(_ j: J) -> [ToolCall] {
        j.list("tools").map { t in
            var c = ToolCall(id: t.str("id") ?? UUID().uuidString, name: t.str("name") ?? "", args: t.obj("args"))
            c.ok = t.flag("ok"); c.result = Block.words(t["result"])
            return c
        }
    }
    // The whole message, for one that came without its folded parts.
    func fill(_ j: J) {
        if let blocks { for (b, all) in zip(blocks, j.list("blocks").filter { $0.str("type").flatMap(Block.Kind.init) != nil }) where b.later { b.fill(all) } } else { reasoning = j.str("reasoning") ?? "" }
        later = false
    }
    // This reply starts over (Try again), or shows another of its versions.
    func take(again j: J) {
        content = j.str("content") ?? ""; reasoning = j.str("reasoning") ?? ""; error = j.str("error") ?? ""; notice = ""; gen = nil; later = false
        tools = Self.calls(j); stats = Stats(j.obj("stats"))
        usageUsed = nil; usageContext = nil; usagePeak = 0; take(usage: j.obj("usage"))
        ctxEstimate = j.dbl("ctxEstimate"); ctxContext = j.dbl("ctxContext")
        versions = (j["versions"] as? [Any])?.count ?? 0; version = j.int("version") ?? 0; model = j.str("model") ?? ""
    }
    // What "Copy" under a reply copies.
    var answer: String {
        guard let blocks else { return split.content }
        return Paths.reply(blocks.filter { $0.kind == .text }.map(\.text.trimmed).filter { !$0.isEmpty }.joined(separator: "\n\n"))
    }
    var hasAnswer: Bool { blocks?.contains { $0.kind == .text && $0.text.contains { !$0.isWhitespace } } ?? !content.isEmpty }
    func take(usage u: J?) {
        guard let u else { return }
        usageUsed = u.dbl("used") ?? 0; usageContext = u.dbl("context"); usagePeak = u.dbl("peak") ?? 0
    }
    func take(ctx c: J?) {
        ctxUsed = c?.dbl("used"); ctxSize = c?.dbl("context"); ctxApprox = c?.flag("approx") ?? false
    }
    static func info(_ text: String) -> Message {
        let m = Message(["role": "info", "content": text, "at": Date().timeIntervalSince1970 * 1000], local: true)
        m.fresh = true
        return m
    }

    // A reply's text without <think> parts, and those parts.
    var split: (reasoning: String, content: String) {
        guard content.contains("<think>") else { return (reasoning.trimmed, content.trimmed) }
        var out = "", think = "", rest = Substring(content)
        while let a = rest.range(of: "<think>") {
            out += rest[..<a.lowerBound]
            rest = rest[a.upperBound...]
            if let b = rest.range(of: "</think>") { think += rest[..<b.lowerBound]; rest = rest[b.upperBound...] } else { think += rest; rest = "" }
        }
        out += rest
        return ([reasoning, think.trimmed].filter { !$0.isEmpty }.joined(separator: "\n").trimmed, out.trimmed)
    }
}

// The open chat.
@MainActor @Observable final class Chat {
    let id: String, kind: String?, origin: String?, host: String?, cwd: String, hostName: String?, project: String?
    var title: String?
    var model: String?
    var mode: String
    var pendingModel: String? // "" is the default model
    var runState: String?
    var runKind = ""
    var runMessage: String?
    var lastAt = 0.0
    var rewoundAt = 0
    var rewound: [Message]?
    var queue: [Queued]
    init(_ j: J) {
        queue = j.list("queued").map(Queued.init)
        id = j.str("id") ?? ""; kind = j.str("kind"); origin = j.str("origin"); host = j.str("host"); cwd = j.str("cwd") ?? ""; hostName = j.str("hostName")
        project = j.str("project"); title = j.str("title"); model = j.str("model"); mode = j.str("permissionMode") ?? "default"
        pendingModel = j.obj("pendingModel")?.str("model")
        if j.obj("pendingModel") != nil, pendingModel == nil { pendingModel = "" }
        if let r = j.obj("run") { runState = r.str("state") ?? "running"; runKind = r.str("kind") ?? ""; runMessage = r.str("messageId") }
        lastAt = j.obj("lastRun")?.dbl("at") ?? 0
        if let r = j.obj("rewound") { rewoundAt = r.int("at") ?? 0; rewound = r.list("messages").map { Message($0) } }
    }
    var running: Bool { runState != nil }
    var isCode: Bool { kind == "code" }
    var isTerminal: Bool { isCode && origin == "terminal" }
}

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    // The last part of a Windows or Unix path.
    var baseName: String { split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? self }
}

// Numbers and times, worded as on the website.
func kTok(_ n: Double) -> String {
    guard n >= 1000 else { return String(Int(n.rounded())) }
    let s = String(format: "%.1f", n / 1000)
    return (s.hasSuffix(".0") ? String(s.dropLast(2)) : s) + "k"
}
func num(_ n: Double) -> String { Int(n.rounded()).formatted() }

// What the model is reading: what came in since it last wrote, mostly the result of a step. It still has
// the rest of the conversation in memory. When it takes long it may be reading all of that again.
@MainActor func readingWhat(_ m: Message, _ g: Gen) -> String {
    if g.waited >= 20 { return "Reading the conversation" + (g.prompt > 0 ? " (~\(kTok(g.prompt)) tokens)" : "") }
    let name: String, ok: Bool?, path: String
    if let blocks = m.blocks {
        guard let b = blocks.last(where: { $0.kind != .permission }) else { return "Reading your message" }
        guard b.kind == .tool else { return "Reading the conversation" }
        if b.name == "AskUserQuestion" || b.name == "ExitPlanMode" || blocks.contains(where: { $0.kind == .permission && $0.requestId == b.toolId && $0.state == "denied" }) { return "Reading your answer" }
        if b.inBrowser, b.ok != false { return "Reading the page in the browser" }
        name = b.name; ok = b.ok; path = b.input?.str("file_path") ?? b.input?.str("path") ?? ""
    } else {
        guard let t = m.tools.last else { return "Reading your message" }
        name = t.name; ok = t.ok; path = t.path
    }
    if ok == false { return "Reading the error message" }
    let last = String((path.split { $0 == "/" || $0 == "\\" }.last ?? "").prefix(60)), file = last.isEmpty ? "the file" : last
    switch name {
    case "Bash": return "Reading the command's output"
    case "Read", "read_project_file", "mcp__files__read_document": return "Reading " + file
    case "Edit": return "Reading the result of editing " + file
    case "Write": return "Reading the result of writing " + file
    case "Grep", "Glob", "WebSearch", "web_search", "search_project": return "Reading the search results"
    case "WebFetch", "web_fetch": return "Reading the web page"
    case "list_project_files": return "Reading the list of files"
    case "mcp__web__find_pictures": return "Looking at the pictures"
    case "TaskCreate", "TaskUpdate", "TaskList", "TaskGet": return "Reading the checklist"
    case "read_claude_md", "append_to_claude_md", "replace_in_claude_md", "write_claude_md": return "Reading the notes"
    default: return "Reading the result of the last step"
    }
}
@MainActor func genText(_ m: Message) -> String {
    guard let g = m.gen else { return "" }
    let rate = g.tps > 0 ? String(format: " · %.1f tok/s", g.tps) : ""
    switch g.phase {
    case "reading": return (g.loading ? "Loading the model" : g.ahead ? "Waiting for another reply to finish" : readingWhat(m, g)) + " · \(Int(g.waited.rounded())) s"
    case "done": return ""
    case "thinking": return "Thinking · \(num(g.tokens)) tokens" + rate
    case "quiet": return "Working · \(num(g.tokens)) tokens\(rate) · nothing new for \(Int(g.quiet.rounded())) s"
    default: return "Writing · \(num(g.tokens)) tokens" + (g.thinking > 0 ? " (\(num(g.thinking)) thinking)" : "") + rate
    }
}
func statsText(_ s: Stats?, prompt: Bool = true) -> String {
    guard let s, s.tokens > 0 else { return "" }
    var p = ["\(num(s.tokens)) tokens" + (s.thinking > 0 ? " (\(num(s.thinking)) thinking)" : "")]
    if let t = s.tps, t > 0 { p.append(String(format: "%.1f tok/s", t)) }
    if let t = s.ttft { p.append(String(format: "%.1f s to first token", t)) }
    if prompt, s.prompt > 0 { p.append("\(num(s.prompt)) prompt tokens") }
    if s.rounds > 1 { p.append("\(s.rounds) steps") }
    return p.joined(separator: " · ")
}
func ago(_ ms: Double, now: Date) -> String {
    let s = now.timeIntervalSince1970 - ms / 1000
    if s < 60 { return "now" }
    if s < 3600 { return "\(Int(s / 60))m" }
    if s < 86400 { return "\(Int(s / 3600))h" }
    if s < 604800 { return "\(Int(s / 86400))d" }
    return Date(timeIntervalSince1970: ms / 1000).formatted(date: .numeric, time: .omitted)
}
func timeAgo(_ ms: Double, now: Date) -> String {
    let s = max(0, now.timeIntervalSince1970 - ms / 1000)
    func plural(_ n: Int, _ unit: String) -> String { "\(n) \(unit)\(n == 1 ? "" : "s") ago" }
    if s < 45 { return "Just now" }
    if s < 3600 { return plural(max(1, Int((s / 60).rounded())), "minute") }
    if s < 86400 { return plural(Int(s / 3600), "hour") }
    if s < 604800 { return plural(Int(s / 86400), "day") }
    let d = Date(timeIntervalSince1970: ms / 1000)
    let sameYear = Calendar.current.isDate(d, equalTo: now, toGranularity: .year)
    return sameYear ? d.formatted(.dateTime.month(.abbreviated).day()) : d.formatted(.dateTime.month(.abbreviated).day().year())
}
func exactTime(_ ms: Double) -> String { Date(timeIntervalSince1970: ms / 1000).formatted(date: .abbreviated, time: .standard) }
