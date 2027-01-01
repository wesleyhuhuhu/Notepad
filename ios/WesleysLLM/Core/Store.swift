import SwiftUI
import UIKit
import UserNotifications

struct Command: Identifiable, Equatable {
    var id: String { name }
    let name: String, args: String, help: String, place: String
    static let all = [
        Command(name: "compact", args: "[focus]", help: "Summarize the conversation so far to free up context", place: "both"),
        Command(name: "btw", args: "[question]", help: "Ask something on the side, without interrupting", place: "aside"),
        Command(name: "mode", args: "[ask|edits|auto|plan]", help: "Set the session's permission mode", place: "code"),
        Command(name: "model", args: "[name]", help: "Switch the model, for all conversations (compacts first if needed)", place: "codepad"),
        Command(name: "new", args: "", help: "Start a new chat (in a session: a new session)", place: "both"),
        Command(name: "stop", args: "", help: "Stop the reply or turn in progress", place: "both"),
        Command(name: "help", args: "", help: "Show these commands", place: "both"),
    ]
}

enum Mode {
    static let label = ["default": "Ask permissions", "acceptEdits": "Auto-accept edits", "allowAll": "Auto", "plan": "Plan", "yolo": "YOLO (set in the terminal)"]
    static let words = ["ask": "default", "default": "default", "edits": "acceptEdits", "accept-edits": "acceptEdits", "acceptedits": "acceptEdits", "auto-edit": "acceptEdits", "auto": "allowAll", "all": "allowAll", "allowall": "allowAll", "plan": "plan"]
    static func help(_ m: String, note: Bool, own: Bool = false) -> String {
        if own, m == "allowAll" { return "File changes and commands in the folder run without asking. Anything outside it is refused." }
        switch m {
        case "default": return "Asks before every file change and command."
        case "acceptEdits": return "File changes in the folder are made without asking; commands still ask."
        case "allowAll": return note ? "Note's Auto mode: a safety check decides, and safe actions run without asking." : "File changes in the folder and commands run without asking. File changes outside the folder still ask, and so do commands that plainly name a path outside it."
        case "plan": return "Only plans: no changes until you approve the plan."
        case "yolo": return "Everything runs without asking. Set in the terminal; pick another mode here to leave it."
        default: return ""
        }
    }
}

struct Ask: Identifiable {
    let id = UUID()
    var title: String, text = "", value: String? = nil, ok = "OK", danger = false, only = false
    var done: (String?) -> Void = { _ in }
}

enum Sheet: String, Identifiable { case settings, compact, project, codepad, notes; var id: String { rawValue } }
enum Menu: Equatable { case project, model, mode, sessionModel }
enum Phase: String { case idle, read, think, write, wait }

// What the website's script keeps and does (docs/index.html), for one phone.
@MainActor @Observable final class Store {
    static let shared = Store()
    static let defaultBridge = "https://wesley.cloudforest-mackarel.ts.net"
    static let oldBridges = ["https://wesley.tail67fd7a.ts.net"]
    static let general = "General Chats"
    static let site = "https://wesleyhuhuhu.github.io/Notepad/" // where invite and sign-in links open

    // settings
    var bridgeUrl: String
    var token: String
    var system: String
    var theme: String
    var allowEdits: Bool { didSet { Saved.set("allowEdits", allowEdits) } }
    var project: String
    // Everything uses the model in use (status.defaultModel). Only the secondary model, which has its own
    // GPU, can be set for this device's ordinary chats.
    var plainModel: String
    // from the bridge
    var projects: [Project] = []
    var projectsRoot = ""
    var status: Status?
    var hosts: [Host] = []
    var list: [Summary] = []
    var chat: Chat?
    var messages: [Message] = []
    var problem: (kind: String, text: String)? = ("warn", "Not connected") // shown on the chip instead of the model
    var viewAs: String
    var seen: [String: Double]
    @ObservationIgnored private var telling: Set<String> = []
    // on screen
    // Starting to type wakes a sleeping PC, so it's awake by the time the message is sent.
    var input = "" { didSet { if asleep, waking == nil, !sending, !input.isEmpty, input != oldValue { Task { await wakeUp() } } } }
    var pending: [Pending] = []
    var placeholder: String?
    var sending = false
    var asking = false
    var opening = ""
    var sideOpen = false
    var tightRow = UIDevice.current.userInterfaceIdiom == .phone // little room under the message box (Composer)
    // What was tapped in the open menu. Kept here and not in the menu: iOS can bring a menu that is still
    // closing back as it was, and one that had its tap already would ignore the next.
    var menu: Menu? { didSet { if menu != nil, menu != oldValue { menuPick = nil; menuTurn += 1 } } }
    var menuPick: String?
    @ObservationIgnored var menuTurn = 0
    #if DEBUG
    @ObservationIgnored var menusKept = 0 // for the tests: how often it brought one back
    #endif
    var sheet: Sheet?
    var ask: Ask?
    var showAllCommands = false
    var focusInput = 0
    var secondBusy = ""
    var secondError = ""
    var compactNote = ""
    var compactWaiting = false
    var scrollTick = 0
    var sentTick = 0
    var notesFlash = 0
    var notesTick = 0
    var saying: String? // why something didn't work, until it's closed or a message goes out
    var sayingGood = false // or good news
    var signedOut = false // shows the sign-in screen
    var signInWhy = ""
    var invite: String { didSet { Saved.invite = invite } }
    var leaving: Set<String> = []
    @ObservationIgnored var lastSeq = 0
    @ObservationIgnored private var following: Task<Void, Never>?
    @ObservationIgnored private var watching: Task<Void, Never>?
    @ObservationIgnored private var flashing: Task<Void, Never>?
    @ObservationIgnored private var loadingAgain: Task<Void, Never>?
    @ObservationIgnored private var lookAgain: Task<Void, Never>? // while the PC can't be reached
    @ObservationIgnored private var tries = 0
    var asleep = false // the PC sleeps, says the mailbox (Waker.swift)
    @ObservationIgnored private var dozing = Date.distantPast // when it said it was about to sleep. For a moment it still answers.
    @ObservationIgnored var waking: Task<Bool, Never>?
    @ObservationIgnored private var statusTurn = 0
    @ObservationIgnored private var plainSwitch: (chat: String, from: String, to: String)?
    @ObservationIgnored private var refilled: (id: String, text: String, draft: String)?
    @ObservationIgnored private var openingChat = ""
    @ObservationIgnored private var retrying = false

    init() {
        #if DEBUG
        if ProcessInfo.processInfo.environment["TEST_FRESH"] == "1", let id = Bundle.main.bundleIdentifier { Saved.token = ""; Saved.invite = ""; Saved.keys = []; UserDefaults.standard.removePersistentDomain(forName: id) }
        #endif
        let saved = Saved.str("bridgeUrl").trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        bridgeUrl = saved.isEmpty || Self.oldBridges.contains(saved) ? Self.defaultBridge : saved
        token = Saved.token; invite = Saved.invite; system = Saved.str("system"); theme = Saved.str("theme"); allowEdits = Saved.bool("allowEdits", true)
        project = Saved.str("project"); plainModel = Saved.str("model"); viewAs = Saved.str("viewAs"); seen = Saved.seen
        #if DEBUG
        // The automatic tests talk to a stand-in bridge on the same Mac.
        let env = ProcessInfo.processInfo.environment
        if let u = env["TEST_BRIDGE"] { bridgeUrl = u; if env["TEST_TOKEN"] != "saved" { token = env["TEST_TOKEN"] ?? "" } }
        if let t = env["TEST_THEME"] { theme = t }
        #endif
        signedOut = token.isEmpty
    }

    var api: Api { Api(base: bridgeUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")), token: token, wake: { await Store.shared.up() }) }
    var ready: Bool { !bridgeUrl.isEmpty && !token.isEmpty }
    static func q(_ s: String) -> String {
        var ok = CharacterSet.alphanumerics; ok.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: ok) ?? s
    }

    // ---------------------------------------------------------------- state
    var running: Bool { chat?.running ?? false }
    var isCode: Bool { chat?.isCode ?? false }
    var inTerminal: Bool { chat?.isTerminal ?? false }
    var models: [ModelInfo] { status?.models ?? [] }
    func model(_ id: String) -> ModelInfo? { models.first { $0.id == id } }
    var currentModel: String {
        let picked = isCode ? chat?.model ?? "" : plainModel
        if !picked.isEmpty { return picked }
        if let d = status?.defaultModel, !d.isEmpty { return d }
        return models.first { $0.loaded == true }?.id ?? ""
    }
    func maxContext(_ id: String) -> Double? { model(id)?.size }
    var loadingNow: String {
        if secondBusy == "loading", let s = status?.second { return s.id }
        return status?.loading ?? ""
    }
    var isAdmin: Bool { status?.user?.admin ?? false }
    var isGuest: Bool { status?.user?.guest ?? false }
    var access: String { status?.user.map { $0.codepad.isEmpty ? "full" : $0.codepad } ?? "full" } // to Codepad
    private var listQuery: String { !viewAs.isEmpty && isAdmin ? "?as=" + Self.q(viewAs) : "" }
    func personName(_ id: String) -> String { status?.users.first { $0.id == id }?.name ?? id }
    func message(_ id: String?) -> Message? { id.flatMap { i in messages.last { $0.id == i } } }
    func isStreaming(_ m: Message) -> Bool { chat?.runMessage == m.id && running }
    func host(_ id: String?) -> Host? { hosts.first { $0.id == id } }

    // The chip at the top: this chat's model, green once it's loaded.
    var chip: (kind: String, text: String) {
        if let problem { return problem }
        guard status != nil else { return ("", "Connecting…") }
        if !loadingNow.isEmpty { return ("busy", "Loading \(loadingNow)…") }
        if isCode, let p = chat?.pendingModel { return ("busy", "Switching to \(p.isEmpty ? status?.defaultModel ?? "another model" : p)…") }
        if inTerminal {
            let on = models.filter { $0.loaded == true }.map(\.id)
            return ("ok", on.isEmpty ? "Connected (no model loaded)" : on.joined(separator: ", "))
        }
        let id = currentModel
        if id.isEmpty { return ("ok", "Connected (no model loaded)") }
        return (model(id).map { $0.loaded != false } ?? false ? "ok" : "", id)
    }

    // What the open chat's reply is doing right now, above the message box.
    var liveText: String {
        guard let chat, chat.running else { return "" }
        if chat.runKind == "compact" { return "Compacting the conversation…" }
        guard let m = message(chat.runMessage) else { return "" }
        if !m.notice.isEmpty { return m.notice }
        if let blocks = m.blocks {
            if let b = blocks.first(where: { $0.kind == .permission && $0.state == "pending" }) { return "Waiting for your \(b.name == "AskUserQuestion" ? "answer" : "approval")…" }
            let g = genText(m)
            if !g.isEmpty { return g }
            if let t = blocks.last(where: { $0.kind == .tool && $0.ok == nil }) { return "Running \(t.name)…" }
            return "Working…"
        }
        let g = genText(m)
        if !g.isEmpty { return g }
        if let t = m.tools.last(where: { $0.ok == nil }) { return "Running \(t.name)…" }
        return chat.runState == "queued" ? "Waiting for the model…" : m.gen != nil ? "Working…" : "Starting…"
    }
    var phase: Phase {
        let t = liveText
        if t.isEmpty { return .idle }
        if t.hasPrefix("Waiting for your") { return .wait }
        if ["Reading", "Looking", "Loading", "Starting", "Waiting"].contains(where: { t.hasPrefix($0) }) { return .read }
        return t.hasPrefix("Writing") ? .write : .think
    }

    var greeting: (hello: String, name: String) {
        let h = Calendar.current.component(.hour, from: Date())
        let name = (status?.user?.name ?? "").split(separator: " ").first.map(String.init) ?? ""
        return (h < 5 ? "Up late" : h < 12 ? "Good morning" : h < 18 ? "Good afternoon" : "Good evening", name == "Owner" ? "" : name)
    }

    func flash(_ t: String) {
        withAnimation(Move.fade) { placeholder = t }
        flashing?.cancel()
        flashing = Task { try? await Task.sleep(for: .seconds(4)); if !Task.isCancelled { withAnimation(Move.fade) { placeholder = nil } } }
    }
    func tell(_ t: String?, good: Bool = false) { withAnimation(Move.snap) { saying = t; sayingGood = good } }
    func info(_ t: String) {
        withAnimation(Move.soft) { messages.append(.info(t)) }
        scrollTick += 1
    }

    // ----------------------------------------------------------- connecting
    func connect() async {
        let want = Saved.str("chat")
        missed = false
        // Opening the app wakes the PC. If its device says it sleeps, there's no point in waiting for an answer.
        let first = Task { await refreshStatus(here: true) }
        Task { if await checkAsleep() { first.cancel(); await wakeUp() } }
        guard await first.value else {
            // The PC may be asleep, or the phone not online yet: keep trying, and load the rest then.
            withAnimation(Move.soft) { list = []; projects = [] }
            newChat()
            Saved.set("chat", want)
            missed = true
            if ready { watchList() }
            return
        }
        await loadProjects()
        do { try await loadList() } catch { list = [] }
        watchList()
        if !want.isEmpty, list.contains(where: { $0.id == want }) { await open(want) } else {
            switchProject(project, keepChat: true)
            newChat()
        }
    }
    @ObservationIgnored private var missed = false // the PC didn't answer when the app opened
    private func catchUp() async {
        missed = false
        await loadProjects()
        let want = Saved.str("chat")
        if chat == nil, openingChat.isEmpty, input.isEmpty, pending.isEmpty, list.contains(where: { $0.id == want }) { await open(want) }
    }
    // Phones pause apps in the background: when this one comes back, reconnect right away.
    func resume() {
        guard ready else { return }
        Task { await refreshStatus(here: true) }
        Task { await loadProjects() }
        watchList()
        if let chat { follow(chat.id) }
    }
    func pause() { following?.cancel(); watching?.cancel(); lookAgain?.cancel(); following = nil; watching = nil; lookAgain = nil }

    // `here`: someone just opened the app or came back to it. That counts as using the PC.
    @discardableResult func refreshStatus(here: Bool = false) async -> Bool {
        guard ready else { problem = ("warn", "Not signed in"); askSignIn(); return false }
        statusTurn += 1
        let turn = statusTurn
        do {
            let j = try await api.json("/api/status" + (here ? "?here=1" : ""), timeout: 20, quiet: true), s = Status(j)
            if dozing.timeIntervalSinceNow > -4 { throw ApiError(message: "", unreachable: true) }
            status = s
            keepWaker(j.obj("wake"))
            asleep = false
            if signedOut { withAnimation(Move.soft) { signedOut = false; signInWhy = "" } }
            if tries > 0 {
                // It's back: catch up right away instead of at the next try.
                lookAgain?.cancel(); lookAgain = nil; tries = 0
                if watching != nil { watchList() }
                if following != nil, let chat { follow(chat.id) }
            }
            if saying == Api.gone || saying == Api.stillAsleep { tell(input.trimmed.isEmpty && pending.isEmpty ? nil : "Your PC is back. Your message hasn't been sent yet.", good: true) }
            if s.reachable {
                problem = nil
                loadingAgain?.cancel()
                if !loadingNow.isEmpty { loadingAgain = Task { try? await Task.sleep(for: .seconds(3)); if !Task.isCancelled { await refreshStatus() } } }
            } else { problem = ("warn", "PC online, no model available") }
            // Only the secondary model stays picked here; while a chat is compacted for a switch, the new one.
            let saved = Saved.str("model")
            plainModel = plainSwitch?.to ?? (s.models.contains { $0.id == saved && $0.second != nil } ? saved : "")
            if !viewOptions.contains(where: { $0.id == viewAs }) { viewAs = "" }
            if s.second?.state == "loaded" { secondError = "" }
            if !s.allowModelEdits { allowEdits = false }
            return true
        } catch let e as ApiError {
            if e.status == 401 {
                // Saved until someone signs in, so nothing is lost if the PC was only mistaken for a moment.
                problem = ("bad", "Not signed in"); token = ""
                pause(); newChat(); list = []; projects = []
                askSignIn("That sign-in doesn't work anymore. Please sign in again.")
                return false
            }
            let sleeps = e.unreachable && waking == nil ? await checkAsleep() : false
            guard turn == statusTurn else { return false } // asked again meanwhile, and that one knows better
            if waking == nil {
                asleep = sleeps
                if sleeps { problem = Self.sleeping } else { problem = e.unreachable ? ("bad", "PC unreachable") : ("bad", e.status > 0 ? "Bridge error \(e.status)" : e.message) }
            }
            // Keep trying until it's back, also when only this one request got lost.
            lookAgain?.cancel()
            let wait = min(3 * pow(1.4, Double(tries)), 15)
            tries += 1
            lookAgain = Task { try? await Task.sleep(for: .seconds(wait)); if !Task.isCancelled { await refreshStatus() } }
        } catch {}
        return false
    }

    // It said so itself. The next looks find it asleep until something wakes it, and then catch up.
    private func fellAsleep() {
        guard waking == nil else { return }
        asleep = true
        dozing = Date()
        problem = Self.sleeping
        tries = max(tries, 1)
        lookAgain?.cancel()
        lookAgain = Task { try? await Task.sleep(for: .seconds(4)); if !Task.isCancelled { await refreshStatus() } }
    }
    // Before the PC is woken: once it answers, everything that was missed is fetched.
    func lost() { tries = max(tries, 1); lookAgain?.cancel(); lookAgain = nil }

    // ------------------------------------------------------------- sign in
    // A name is enough (bridge/people.js). The owner, and others with an access token, use that too.
    enum SignIn { case done, inUse(name: String, text: String), needsInvite(String), failed(String, trouble: Bool = false) }
    func askSignIn(_ why: String = "") {
        if signedOut { if !why.isEmpty { signInWhy = why }; return }
        signInWhy = why
        sheet = nil; menu = nil; ask = nil
        withAnimation(Move.soft) { signedOut = true; sideOpen = false }
    }
    // "typed" is the access token or sign-in link of someone whose name is in use already.
    func signIn(name: String, invite given: String, token typed: String?) async -> SignIn {
        if let link = Self.part("bridge", of: typed ?? given) {
            let to = link.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            // A link to someone else's bridge looks the same, but everything typed goes to them.
            if to != api.base, to != Self.defaultBridge, !Self.oldBridges.contains(to) {
                let sure = await withCheckedContinuation { c in
                    ask = Ask(title: "Connect to a different PC?", text: "This link leads to \(to) instead of the PC this app is set up for. Everything you type would go there. Only go on if you know whose it is.", ok: "Connect", danger: true) { c.resume(returning: $0 != nil) }
                }
                guard sure else { return .failed("") }
            }
            bridgeUrl = Self.oldBridges.contains(to) ? Self.defaultBridge : to
        }
        if await checkAsleep(), !(await wakeUp()) { return .failed(Api.stillAsleep) }
        do {
            var to = "", new = false
            if let typed {
                to = Self.part("token", of: typed) ?? typed.trimmed
                guard !to.isEmpty else { return .failed("Enter the access token, or use another name.") }
                try await Api(base: api.base, token: to).json("/api/status", timeout: 20)
            } else {
                var code = Self.part("invite", of: given) ?? given.trimmed
                if code.count == 4 { code = code.lowercased() }
                if code.isEmpty { code = invite }
                let to0 = api.base, keys = Saved.keys.compactMap { $0.hasSuffix(" " + to0) ? String($0.dropLast(to0.count + 1)) : nil }
                let j = try await Api(base: to0, token: "").json("/api/sign-in", method: "POST", body: ["name": name.trimmed, "invite": code, "keys": keys], timeout: 20)
                if j.flag("needsToken") == true {
                    let who = j.str("name") ?? name.trimmed
                    return .inUse(name: who, text: j.str("error") ?? "“\(who)” is already in use. Try adding your last name.")
                }
                if j.flag("needsInvite") == true {
                    invite = ""
                    return .needsInvite(code.isEmpty ? "Paste your invite link to sign in with this name." : "That invite link doesn't work. Ask for a new one.")
                }
                to = j.str("token") ?? ""; new = j.flag("isNew") ?? false
                if !code.isEmpty { invite = code }
            }
            token = to; Saved.token = to; Saved.set("bridgeUrl", bridgeUrl)
            await connect()
            guard !signedOut else { return .failed("Can't connect right now. Try again in a moment.", trouble: true) }
            if new, let u = status?.user { tell("You're signed in as \(u.name). For another device, copy your sign-in link in Settings.", good: true) }
            return .done
        } catch let e as ApiError {
            if e.unreachable { return .failed("Can't connect right now. Try again in a moment.", trouble: true) }
            return .failed(e.status == 401 && typed != nil ? "That access token is wrong." : e.message)
        } catch { return .failed("") }
    }
    // Nothing of this person stays on the phone, except what lets it sign in with the same name again.
    func signOut() {
        // Each key goes with the bridge that gave it, so no other bridge ever gets it.
        if token.hasPrefix("name-") { Saved.keys = Saved.keys.filter { !$0.hasPrefix(token) } + [token + " " + api.base] }
        pause()
        newChat()
        Saved.forgetPerson()
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
        token = ""; system = ""; project = ""; plainModel = ""; viewAs = ""; seen = [:]
        input = ""; pending = []; saying = nil; placeholder = nil
        list = []; projects = []; hosts = []; status = nil
        problem = ("warn", "Not signed in")
        allowEdits = true
        askSignIn()
    }
    // What follows "invite=", "token=" or "bridge=" in a link of the website.
    static func part(_ key: String, of link: String) -> String? {
        guard let i = link.firstIndex(where: { $0 == "#" || $0 == "?" }) else { return nil }
        let found = link[link.index(after: i)...].split(separator: "&").first { $0.hasPrefix(key + "=") }
        guard let v = found.flatMap({ String($0.dropFirst(key.count + 1)).removingPercentEncoding })?.trimmed, !v.isEmpty else { return nil }
        return v
    }
    func siteLink(_ what: String, _ value: String) -> String {
        Self.site + "#" + (api.base == Self.defaultBridge ? "" : "bridge=\(Self.q(api.base))&") + "\(what)=\(value)"
    }

    // --------------------------------------------- other people (the owner's settings)
    // Returns why it didn't work, or nil.
    func change(people body: J) async -> String? {
        do {
            let j = try await api.json("/api/people", method: "POST", body: body)
            withAnimation(Move.soft) { status?.take(people: j) }
            return nil
        } catch { return "That didn't work: \(error.localizedDescription)" }
    }
    // For someone who can't get back in: their name is taken, by themselves.
    func signInLink(of person: Person) async throws -> String {
        guard let key = try await api.json("/api/people", method: "POST", body: ["linkOf": person.id]).str("key") else { throw ApiError(message: "The bridge gave no link.") }
        return siteLink("token", key)
    }

    // Takes a setup link: wesleysllm://setup?bridge=…&token=…&invite=…, or wesleysllm://chat?id=…
    func take(link: URL) {
        let items = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func v(_ k: String) -> String? { items.first { $0.name == k }?.value.flatMap { $0.isEmpty ? nil : $0 } }
        if link.host() == "chat", let id = v("id") { Task { await open(id) }; return }
        guard link.host() == "setup" else { return }
        if let code = v("invite") { invite = code }
        guard v("bridge") != nil || v("token") != nil else { return }
        let to = v("bridge") ?? bridgeUrl
        ask = Ask(title: "Connect to this bridge?", text: to, ok: "Connect") { r in
            guard r != nil else { return }
            self.save(bridge: to, token: v("token") ?? (to == self.bridgeUrl ? self.token : ""), system: self.system, theme: self.theme)
        }
    }
    func save(bridge: String, token: String, system: String, theme: String) {
        let b = bridge.trimmed, t = token.trimmed
        let same = b == bridgeUrl && t == self.token
        bridgeUrl = b; self.token = t; self.system = system; self.theme = theme
        Saved.set("bridgeUrl", b); Saved.token = t; Saved.set("system", system); Saved.set("theme", theme)
        sheet = nil
        // Connecting wakes the PC, which someone who just pressed "Sleep now" doesn't want.
        if !same || (problem != nil && !asleep) { Task { await connect() } }
    }

    // ------------------------------------------------------------- projects
    func loadProjects() async {
        guard ready else { return }
        if let j = try? await api.json("/api/projects", quiet: true) {
            projects = j.list("projects").compactMap { p in p.str("name").map { Project(name: $0, hasNotes: p.flag("hasClaudeMd") ?? false) } }
            projectsRoot = j.str("root") ?? ""
            if !project.isEmpty, !projects.contains(where: { $0.name == project }) { project = "" }
        } else { projects = [] }
    }
    func switchProject(_ name: String, keepChat: Bool = false) {
        withAnimation(Move.snap) { project = name }
        Saved.set("project", name)
        if keepChat || (chat != nil && !isCode && (chat?.project ?? "") == name) { return }
        if let recent = list.filter({ !$0.isCode && ($0.project ?? "") == name }).max(by: { $0.updatedAt < $1.updatedAt }) { Task { await open(recent.id) } } else { newChat() }
    }
    // Returns an error to show, or nil.
    func createProject(_ name: String, _ about: String, forCode: Bool) async -> String? {
        let name = name.trimmed
        guard !name.isEmpty else { return "Enter a name." }
        do {
            try await api.json("/api/projects", method: "POST", body: ["name": name, "description": about])
            await loadProjects()
            switchProject(name, keepChat: forCode)
            return nil
        } catch { return error.localizedDescription }
    }

    // ---------------------------------------------------------------- chats
    var viewOptions: [(id: String, label: String)] {
        guard let u = status?.user else { return [("", "Mine")] }
        let others = (status?.users ?? []).filter { $0.id != u.id }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if others.isEmpty { return [("", "Mine")] }
        if others.count == 1 { return [("", "Mine"), (others[0].id, others[0].name), ("all", "Everyone")] }
        return [("", "My chats"), ("all", "Everyone’s chats")] + others.map { ($0.id, $0.name + "’s chats") } // a menu: too many to stand side by side
    }
    // Everyone's conversations by person: you first, then the others by name. Each shows the newest few, and
    // whatever is open, running or waiting; the rest is behind "Show more".
    struct Theirs: Identifiable { let id: String, name: String, face: String, all: [Summary], shown: [Summary], open: Bool }
    static let few = 5
    func byPerson(whole: Set<String>) -> [Theirs] {
        let me = status?.user?.id ?? "", chats = Dictionary(grouping: list) { $0.owner ?? me }
        return chats.map { id, theirs in
            let all = theirs.sorted { $0.updatedAt > $1.updatedAt }, isOpen = whole.contains(id)
            let shown = isOpen ? all : all.enumerated().filter { $0.offset < Self.few || $0.element.state != "idle" || $0.element.waiting > 0 || $0.element.id == chat?.id }.map { $0.element }
            return Theirs(id: id, name: id == me ? "You" : personName(id), face: String(personName(id).prefix(1)).uppercased(), all: all, shown: shown, open: isOpen)
        }
        .sorted { a, b in a.id == me ? b.id != me : b.id == me ? false : a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending }
    }
    func setView(_ id: String) {
        guard id != viewAs else { return }
        withAnimation(Move.snap) { viewAs = id }
        Saved.set("viewAs", id)
        newChat(keepSide: true)
        Task {
            do { try await loadList() } catch { list = [] }
            watchList()
        }
    }
    func loadList() async throws {
        let j = try await api.json("/api/chats" + listQuery, quiet: true)
        withAnimation(Move.soft) { list = j.list("chats").map(Summary.init) }
        readOpen()
        tellRead()
    }
    // What was read. The bridge keeps it for all of someone's devices (Summary.read); `seen` is what this
    // one hasn't told it yet, or all there is with a bridge that doesn't know about it.
    private func isMine(_ c: Summary) -> Bool { c.owner == nil || status?.user == nil || c.owner == status?.user?.id }
    private func readTo(_ c: Summary) -> Double { max(c.read ?? 0, seen[c.id] ?? 0) }
    // The open chat counts as read while the app is on the screen.
    func readOpen() {
        guard UIApplication.shared.applicationState == .active, let c = list.first(where: { $0.id == chat?.id }), isMine(c), c.lastAt > readTo(c) else { return }
        seen[c.id] = c.lastAt
        Saved.seen = seen
        tellRead()
    }
    private func tellRead() {
        let known = list.filter { c in
            guard let at = seen[c.id], let read = c.read else { return false }
            return at <= read || !isMine(c)
        }
        if !known.isEmpty { for c in known { seen[c.id] = nil }; Saved.seen = seen }
        for c in list where c.read != nil && !telling.contains(c.id) {
            guard let at = seen[c.id] else { continue }
            telling.insert(c.id)
            Task {
                let j = try? await api.json("/api/chats/\(c.id)/read", method: "POST", body: ["at": at], quiet: true)
                telling.remove(c.id)
                guard let read = j?.dbl("read") else { return } // not reached: with the next list
                if let i = list.firstIndex(where: { $0.id == c.id }), read > (list[i].read ?? 0) { list[i].read = read }
                if seen[c.id] != at { return tellRead() } // read further meanwhile
                seen[c.id] = nil
                Saved.seen = seen
            }
        }
    }
    func dot(_ c: Summary) -> String {
        if c.waiting > 0 { return "approval" }
        if c.state == "running" { return "running" }
        if c.state == "queued" { return "queued" }
        if isMine(c), c.lastAt > readTo(c), chat?.id != c.id { return c.lastState == "error" ? "error" : "unseen" }
        return ""
    }
    private func upsert(_ s: Summary) {
        let before = list.first { $0.id == s.id }
        if let i = list.firstIndex(where: { $0.id == s.id }) { withAnimation(Move.soft) { list[i] = s } } else { withAnimation(Move.soft) { list.append(s) } }
        let title = s.title ?? "Wesley's Local LLM"
        if let before, before.state != "idle", s.state == "idle", !s.goesOn { Notices.finished(id: s.id, title: title, failed: s.lastState == "error") }
        if s.waiting > (before?.waiting ?? 0) { Notices.waiting(id: s.id, title: title, agent: s.isTerminal ? "Note" : "Codepad") }
        if chat?.id == s.id { readOpen() }
    }
    // Follows changes to the chat list (new chats, titles, replies starting and finishing).
    func watchList() {
        watching?.cancel()
        watching = Task {
            var delay = 1.0
            while !Task.isCancelled {
                do {
                    for try await batch in api.events("/api/events" + listQuery) {
                        if Task.isCancelled { return }
                        if batch.isEmpty { try? await loadList(); delay = 1; if problem != nil { await refreshStatus() }; if missed { Task { await catchUp() } } }
                        for ev in batch {
                            switch ev.str("type") {
                            case "hello", "hosts": if ev.has("hosts") { hosts = ev.list("hosts").map(Host.init) }
                            case "model_loading": await refreshStatus()
                            case "sleep": fellAsleep()
                            case "chat": if let c = ev.obj("chat") { upsert(Summary(c)) }
                            case "chat_deleted": withAnimation(Move.soft) { list.removeAll { $0.id == ev.str("id") } }
                            default: break
                            }
                        }
                    }
                } catch {}
                if Task.isCancelled { return }
                if delay >= 4 { await refreshStatus() }
                try? await Task.sleep(for: .seconds(delay))
                delay = min(delay * 2, 15)
            }
        }
    }

    func newChat(keepSide: Bool = false) {
        following?.cancel(); following = nil
        openingChat = ""
        withAnimation(Move.soft) { opening = ""; chat = nil; messages = []; if !keepSide { sideOpen = false } }
        lastSeq = 0
        Saved.set("chat", "")
    }
    func show(_ j: J) async {
        let c = Chat(j)
        let ms = j.list("messages").map { Message($0) }
        // What's at the end is formatted before it's shown, so opening a chat doesn't jump.
        var left = 14
        let until = BodyModel.patience, place = Paths.place(of: c, ms)
        for m in ms.reversed() where left > 0 {
            if m.role == "assistant" {
                if let blocks = m.blocks { for b in blocks.suffix(30) where b.kind == .text { await b.body.ready(b.text, in: place, until: until) } } else { await m.body.ready(m.split.content, in: place, until: until) }
                left -= 1
            } else if m.role == "aside" { await m.body.ready(m.content, in: place, until: until) }
        }
        let other = chat?.id != c.id
        withAnimation(other ? Move.fade : nil) { chat = c; messages = ms }
        lastSeq = j.int("seq") ?? 0
        Saved.set("chat", c.id)
        readOpen()
        if !c.isCode || !(c.project ?? "").isEmpty, (c.project ?? "") != project { switchProject(c.project ?? "", keepChat: true) }
        scrollTick += 1
    }
    func open(_ id: String) async {
        following?.cancel(); following = nil
        openingChat = id
        withAnimation(Move.fade) { opening = id }
        do {
            let j = try await api.json("/api/chats/\(id)?brief=1")
            guard openingChat == id else { return } // something else was opened meanwhile
            await show(j)
            guard openingChat == id else { return }
        } catch {
            guard openingChat == id else { return }
            flash(error.localizedDescription)
            return newChat()
        }
        withAnimation(Move.soft) { opening = ""; sideOpen = false }
        follow(id)
    }
    // A chat opens without its folded parts (what the model thought, and what its steps printed), which are
    // most of a long one. The first time one is opened, its message is loaded whole. False if it couldn't be.
    @discardableResult func fill(_ m: Message) async -> Bool {
        guard m.later, let chat else { return true }
        if let busy = m.filling { return await busy.value }
        let load = Task { () -> Bool in
            do {
                let j = try await api.json("/api/chats/\(chat.id)/messages/\(m.id)")
                withAnimation(Move.soft) { m.fill(j) }
                return true
            } catch {
                // Folded again, so opening it is another try.
                withAnimation(Move.soft) { m.thoughtsOpen = false; for b in m.blocks ?? [] where b.later { b.open = false } }
                tell(error.localizedDescription)
                return false
            }
        }
        m.filling = load
        defer { m.filling = nil }
        return await load.value
    }
    // Streams the open chat's changes. After a dropped connection it picks up where it left off.
    func follow(_ id: String) {
        following?.cancel()
        following = Task {
            var delay = 1.0
            while !Task.isCancelled, chat?.id == id {
                do {
                    for try await batch in api.events("/api/chats/\(id)/stream?since=\(lastSeq)") {
                        if Task.isCancelled { return }
                        delay = 1
                        for ev in batch where chat?.id == id { await apply(ev) }
                    }
                } catch let e as ApiError where e.status == 404 {
                    if !Task.isCancelled, chat?.id == id { newChat() }
                    return
                } catch {}
                if Task.isCancelled { return }
                try? await Task.sleep(for: .seconds(delay))
                delay = min(delay * 2, 15)
            }
        }
    }

    // Applies one change to the open chat, exactly as the bridge applied it to the stored copy.
    private func apply(_ ev: J) async {
        guard let chat else { return }
        if let seq = ev.int("seq"), seq > 0 {
            if seq <= lastSeq { return }
            lastSeq = seq
        }
        switch ev.str("type") {
        case "reload":
            if let j = try? await api.json("/api/chats/\(chat.id)?brief=1", quiet: true), self.chat?.id == j.str("id") { await show(j) }
        case "deleted": newChat()
        case "message":
            guard let j = ev.obj("message"), message(j.str("id")) == nil else { return }
            let m = Message(j)
            m.fresh = true
            withAnimation(m.role == "user" ? Move.pop : Move.soft) {
                messages.append(m)
                if m.role == "user" { chat.rewound = nil }
            }
            if m.role == "user" { sentTick += 1 }
            scrollTick += 1
        case "run": run(ev, chat)
        case "queue": withAnimation(Move.soft) { chat.queue = ev.list("queue").map(Queued.init) }
        case "replace":
            guard let j = ev.obj("message"), let m = message(j.str("id")) else { return }
            withAnimation(Move.fade) { m.take(again: j) }
        case "answered_by": message(ev.str("id"))?.model = ev.str("model") ?? ""
        case "compacted":
            withAnimation(Move.soft) {
                for id in ev.strs("archived") { message(id)?.archived = true }
                if let s = ev.obj("summary") {
                    let m = Message(s)
                    m.fresh = true
                    if let after = ev.str("after"), let i = messages.firstIndex(where: { $0.id == after }) { messages.insert(m, at: i + 1) } else { messages.append(m) }
                }
            }
        case "rewound":
            // As in bridge/chats.js: the messages from here on leave the chat, kept for Undo.
            let real = messages.filter { !$0.local }
            guard let at = real.firstIndex(where: { $0.id == ev.str("from") }) else { return }
            withAnimation(Move.soft) {
                chat.rewoundAt = at
                chat.rewound = Array(real[at...]) + (chat.rewound ?? [])
                messages = Array(real[..<at])
            }
        case "restored":
            guard let r = chat.rewound else { return }
            withAnimation(Move.soft) {
                messages.removeAll { $0.local }
                messages.insert(contentsOf: r, at: min(chat.rewoundAt, messages.count))
                chat.rewound = nil
            }
            scrollTick += 1
        case "aside_text": message(ev.str("id"))?.content += ev.str("text") ?? ""
        case "aside_done":
            guard let m = message(ev.str("id")) else { return }
            withAnimation(Move.soft) {
                m.state = ev.str("state") ?? "done"; m.content = ev.str("content") ?? ""; m.error = ev.str("error") ?? ""; m.seconds = ev.dbl("seconds"); m.waits = false
            }
        case "aside_gone": withAnimation(Move.soft) { messages.removeAll { $0.id == ev.str("id") } }
        case "context":
            guard let m = message(ev.str("id")) else { return }
            withAnimation(Move.soft) { m.ctxEstimate = ev.dbl("estimate"); m.ctxContext = ev.dbl("context") }
        case "usage":
            guard let m = message(ev.str("id")) else { return }
            withAnimation(Move.soft) { m.take(usage: ev.obj("usage")); if let s = Stats(ev.obj("stats")) { m.stats = s } }
        case "compact_status": if let t = ev.str("text"), !t.isEmpty { compactNote = t }
        case "claude_md_updated": notesChanged(ev)
        case "chat": chat.title = ev.str("title")
        case "mode": withAnimation(Move.snap) { chat.mode = ev.str("mode") ?? "default" }
        case "model":
            withAnimation(Move.snap) {
                chat.model = ev.str("model").flatMap { $0.isEmpty ? nil : $0 }
                chat.pendingModel = ev.has("pending") ? ev.str("pending") ?? "" : nil
            }
        default:
            guard let m = message(ev.str("id")) else { return }
            if m.blocks != nil { codeEvent(m, ev) } else { chatEvent(m, ev) }
        }
    }

    private func run(_ ev: J, _ chat: Chat) {
        let state = ev.str("state") ?? "", active = state == "queued" || state == "running"
        let m = message(ev.str("messageId") ?? chat.runMessage)
        withAnimation(Move.soft) {
            chat.runState = active ? state : nil
            chat.runKind = ev.str("kind") ?? ""
            chat.runMessage = active ? ev.str("messageId") : nil
            if let m {
                if !active { for b in m.blocks ?? [] where b.kind == .permission && b.state == "pending" { b.state = "expired" } }
                if state == "queued" { m.notice = "Waiting for the model to finish another reply…" } else if state == "running", m.notice.hasPrefix("Waiting") { m.notice = "" }
                if !active { m.notice = ""; m.gen = nil }
            }
            if active { chat.rewound = nil }
        }
        if !active {
            Pictures.shared.refresh(chat.id)
            chat.lastAt = Date().timeIntervalSince1970 * 1000
            if state == "done", ev.str("kind") != "compact" { Haptic.good() } else if state == "error" { Haptic.warn() }
        }
        if ev.str("kind") == "compact" { compactEnded(state, ev.str("error")) }
    }

    private func chatEvent(_ m: Message, _ ev: J) {
        switch ev.str("type") {
        case "token": m.content += ev.str("text") ?? ""
        case "reasoning": m.reasoning += ev.str("text") ?? ""
        case "round_end": if !m.content.isEmpty, !m.content.hasSuffix("\n\n") { m.content += "\n\n" }
        case "tool_call": withAnimation(Move.pop) { m.tools.append(ToolCall(id: ev.str("toolId") ?? UUID().uuidString, name: ev.str("name") ?? "", args: ev.obj("args"))) }
        case "tool_result":
            if let i = m.tools.firstIndex(where: { $0.id == ev.str("toolId") }) { withAnimation(Move.snap) { m.tools[i].ok = ev.flag("ok") ?? false; m.tools[i].result = Block.words(ev["result"]) } }
        case "claude_md_updated": notesChanged(ev)
        case "status": m.notice = ev.str("text") ?? ""
        case "gen": m.gen = Gen(ev)
        case "error": if let t = ev.str("message"), !t.isEmpty { withAnimation(Move.soft) { m.error = t } }
        default: break
        }
    }
    private func codeEvent(_ m: Message, _ ev: J) {
        func add(_ b: Block) { withAnimation(Move.soft) { m.blocks?.append(b) } }
        switch ev.str("type") {
        case "block_start": m.blocks?.append(Block(ev.str("kind") == "thinking" ? .thinking : .text))
        case "delta":
            if m.blocks?.last?.kind != .text, m.blocks?.last?.kind != .thinking { m.blocks?.append(Block(.text)) }
            m.blocks?.last?.text += ev.str("text") ?? ""
        case "tool_use":
            let b = Block(.tool)
            b.toolId = ev.str("toolId") ?? ""; b.name = ev.str("name") ?? ""; b.take(input: ev["input"])
            b.asked = m.blocks?.contains { $0.isAsk && $0.requestId == b.toolId } ?? false
            add(b)
        case "tool_result":
            guard let b = m.blocks?.last(where: { $0.kind == .tool && $0.toolId == ev.str("toolId") }) else { return }
            withAnimation(Move.pop) { b.ok = ev.flag("ok") ?? false; b.result = Block.words(ev["result"]); if let i = ev.str("image").flatMap({ UIImage.fromDataURL($0) }) { b.shot = i } }
        case "permission_request":
            let b = Block(.permission)
            b.requestId = ev.str("requestId") ?? ""; b.name = ev.str("toolName") ?? ""; b.take(input: ev["input"]); b.blockedPath = ev.str("blockedPath"); b.state = "pending"
            if b.isAsk { withAnimation(Move.soft) { m.blocks?.last(where: { $0.kind == .tool && $0.toolId == b.requestId })?.asked = true } }
            add(b)
            Haptic.warn()
            scrollTick += 1
        case "permission_resolved":
            guard let b = m.blocks?.last(where: { $0.kind == .permission && $0.requestId == ev.str("requestId") }), b.state == "pending" else { return }
            withAnimation(Move.soft) { b.state = ev.flag("allow") == true ? "allowed" : "denied"; b.always = ev.flag("always") ?? false; b.answering = false; if b.isAsk, ev.has("answers") || ev.has("message") || ev.has("mode") { b.take(answer: ev) } }
        case "checklist": withAnimation(Move.soft) { m.checklist = ev.list("items").map(Todo.init) }
        case "result": withAnimation(Move.soft) { m.result = ev.obj("result").map(TurnResult.init); m.notice = ""; m.gen = nil }
        case "ctx_usage": withAnimation(Move.soft) { m.take(ctx: ev.obj("ctx")) }
        case "gen": m.gen = Gen(ev)
        case "status": m.notice = ev.str("text") ?? ""
        case "error": if let t = ev.str("message"), !t.isEmpty { withAnimation(Move.soft) { m.error = t } }
        default: break
        }
    }

    func rename(_ c: Summary) {
        ask = Ask(title: "Rename chat", value: c.title ?? "", ok: "Rename") { t in
            guard let t = t?.trimmed, !t.isEmpty, t != c.title else { return }
            Task {
                do { self.upsert(Summary(try await self.api.json("/api/chats/" + c.id, method: "PATCH", body: ["title": t]))) } catch { self.ask = Ask(title: "The chat wasn't renamed", text: error.localizedDescription, only: true) }
            }
        }
    }
    func delete(_ c: Summary) {
        ask = Ask(title: "Delete this chat?", text: "“\(c.title ?? "New chat")” moves to bridge/chats/.trash on your PC.", ok: "Delete", danger: true) { r in
            guard r != nil else { return }
            Task {
                do {
                    try await self.api.json("/api/chats/" + c.id, method: "DELETE")
                    withAnimation(Move.soft) { self.list.removeAll { $0.id == c.id } }
                    if self.chat?.id == c.id { self.newChat(keepSide: true) }
                } catch { self.ask = Ask(title: "The chat wasn't deleted", text: error.localizedDescription, only: true) }
            }
        }
    }

    // ------------------------------------------------------------- context
    // What gets sent: the latest summary (if any) plus the messages after it that aren't compacted.
    var sendable: (summary: Message?, live: [Message]) {
        let s = messages.lastIndex { $0.role == "summary" && !$0.archived }
        let rest = messages[(s.map { $0 + 1 } ?? 0)...].filter { !$0.local && $0.role != "summary" && $0.role != "aside" && !$0.archived && ($0.role == "user" || !$0.content.isEmpty) }
        return (s.map { messages[$0] }, rest)
    }
    // The size at which a conversation is compacted on a model.
    func compactLimit(_ ctx: Double, code: Bool) -> Double {
        if code { return ctx - (ctx >= 196608 ? 32768 + 8000 : 16384 + 3000) }
        let at = status?.compactAt ?? 0
        return ctx * (at > 0 ? at : 0.8)
    }
    struct Meter: Equatable { var used = 0.0, ctx: Double?, approx = false, code = false, peak = 0.0, tools = 0 }
    var usage: Meter {
        if isCode {
            let ctx = inTerminal ? nil : maxContext(currentModel)
            if let m = messages.last(where: { $0.ctxUsed != nil }) { return Meter(used: m.ctxUsed ?? 0, ctx: ctx ?? m.ctxSize, approx: m.ctxApprox, code: true) }
            return Meter(ctx: ctx, code: true)
        }
        for m in messages.reversed() where !m.archived {
            if m.role == "summary" { return Meter(used: m.tokensAfter, ctx: m.ctxContext, approx: true) }
            if m.role == "assistant", let u = m.usageUsed { return Meter(used: u, ctx: m.usageContext, peak: m.usagePeak, tools: m.tools.count) }
            if m.role == "assistant", let e = m.ctxEstimate { return Meter(used: e, ctx: m.ctxContext, approx: true) }
        }
        let (s, live) = sendable
        var chars = s?.content.count ?? 0, images = 0
        for m in live { chars += m.content.count; for a in m.attachments { if a.kind == "file" { chars += a.chars } else { images += max(1, a.frames) } } }
        return Meter(used: live.isEmpty && s == nil ? 0 : (Double(chars) / 4 + Double(images) * 1000 + 1500).rounded(), approx: true)
    }
    private var loadedContext: Double? {
        let id = plainModel.isEmpty ? status?.defaultModel ?? "" : plainModel
        return (model(id) ?? models.first { $0.loaded == true })?.size
    }
    // What the meter shows; nil when the context isn't known.
    var meter: (Meter, ctx: Double, level: String)? {
        let u = usage
        guard let ctx = (u.code ? nil : loadedContext) ?? u.ctx ?? loadedContext else { return nil }
        let pct = min(1, u.used / ctx)
        let at = u.code ? max(0.5, compactLimit(ctx, code: true) / ctx) : { let a = status?.compactAt ?? 0; return a > 0 ? a : 0.7 }()
        return (u, ctx, pct >= 0.9 ? "full" : pct >= at - 0.05 ? "warn" : "")
    }
    var meterDetail: String {
        guard let (u, ctx, _) = meter else { return "" }
        var s = "Context: about \(num(u.used)) of \(num(ctx)) tokens in use"
        if u.tools > 0, u.peak > u.used + 1000 { s += " (up to \(num(u.peak)) during the last reply, while it used tools)" }
        s += "."
        if u.code { s += " Codepad compacts the session by itself at about \(kTok(compactLimit(ctx, code: true)))." } else if status?.autoCompact == true { s += " Older messages are compacted automatically past \(Int(((status?.compactAt ?? 0.7) * 100).rounded()))%." }
        return s
    }
    func needsCompact(_ id: String) -> Bool {
        guard let ctx = maxContext(id) else { return false }
        return usage.used > compactLimit(ctx, code: isCode)
    }

    // -------------------------------------------------------------- models
    var switchBlocked: String {
        if inTerminal { return "This session runs in a terminal. Switch its model there, with /model." }
        if isCode, chat?.pendingModel != nil { return "Already switching: the conversation is being compacted first." }
        if running { return "Wait for the reply to finish, or stop it, to switch models." }
        return ""
    }
    func openModelMenu() {
        if problem != nil || status == nil {
            Task { if asleep { await wakeUp() } else { await refreshStatus() } }
            return
        }
        withAnimation(Move.pop) { menu = menu == .model ? nil : .model }
        Task { await refreshStatus() } // what's loaded may have changed
    }
    // Switches to a model, for all conversations (the secondary one: only for this device's chats, or this
    // session). A chat too long for the new model is compacted first, on the current one.
    func pick(model id: String) async {
        guard id != currentModel else { return }
        let m = model(id)
        if m?.second == "off" { await toggleSecond(load: true) } // unloaded by hand: picking it loads it again
        if isCode { return await setSessionModel(id) }
        let from = plainModel, used = usage.used
        if let chat, needsCompact(id), !sendable.live.isEmpty {
            plainSwitch = (chat.id, from, id)
            do {
                try await api.json("/api/chats/\(chat.id)/compact", method: "POST", body: ["model": currentModel, "saveProgress": true, "allowEdits": allowEdits])
                info("This chat (about \(kTok(used)) tokens) is too long for \(id), which holds \(kTok(maxContext(id) ?? 0)). Compacting it first; your next message goes to \(id).")
            } catch {
                plainSwitch = nil
                return info("The model wasn't switched: \(error.localizedDescription)")
            }
            return setPlain(id) // compactEnded does the rest
        }
        await use(model: id)
    }
    // Makes it the model in use.
    @discardableResult private func use(model id: String, say: Bool = true) async -> Bool {
        var text = "Model switched to \(id), for your chats on this device."
        if model(id)?.second != nil { setPlain(id) } else {
            do {
                let r = try await api.json("/api/model", method: "POST", body: ["model": id])
                withAnimation(Move.soft) { status?.defaultModel = id }
                setPlain("")
                text = "Model switched to \(id), for all conversations." + (r.flag("loading") == true ? " It's loading now, which takes about 30 seconds." : "")
                Task { await refreshStatus() }
            } catch { info("The model wasn't switched: \(error.localizedDescription)"); return false }
        }
        if say, chat != nil, !messages.isEmpty { info(text) }
        return true
    }
    // How much a model thinks, for everything this person asks it. A reply that is running keeps its level.
    func think(_ level: String, model id: String) async {
        guard let was = model(id)?.thinking, was.now != level else { return }
        func show(_ t: Thinking) {
            guard let i = status?.models.firstIndex(where: { $0.id == id }) else { return }
            withAnimation(Move.snap) { status?.models[i].thinking = t }
        }
        var t = was
        t.now = level
        show(t)
        do {
            if let now = Thinking(try await api.json("/api/thinking", method: "POST", body: ["model": id, "level": level])) { show(now) }
        } catch { show(was); info("The thinking level wasn't changed: \(error.localizedDescription)") }
    }
    private func setPlain(_ v: String) { withAnimation(Move.soft) { plainModel = v }; Saved.set("model", model(v)?.second != nil ? v : "") }

    func setSessionModel(_ value: String) async {
        guard let chat, chat.isCode, !chat.isTerminal else { return }
        if currentModel == value { return info("\(value) is already in use.") }
        if running { return info("Wait for Codepad to finish (or stop it), then switch models.") }
        do {
            let r = try await api.json("/api/chats/\(chat.id)/model", method: "POST", body: ["model": value])
            if r.flag("compacting") != true {
                withAnimation(Move.snap) { chat.model = r.str("model").flatMap { $0.isEmpty ? nil : $0 } }
                await refreshStatus()
            }
        } catch { info("The model wasn't switched: \(error.localizedDescription)") }
    }
    func setSessionMode(_ mode: String) async {
        guard let chat, chat.isCode else { return }
        let before = chat.mode
        withAnimation(Move.snap) { chat.mode = mode }
        do {
            try await api.json("/api/chats/\(chat.id)/mode", method: "POST", body: ["mode": mode])
            flash("Mode: \(Mode.label[mode] ?? mode). \(Mode.help(mode, note: chat.isTerminal, own: access == "own"))")
        } catch { chat.mode = before; flash(error.localizedDescription) }
    }
    func toggleSecond(load: Bool) async {
        secondBusy = load ? "loading" : "unloading"; secondError = ""
        do {
            let s = SecondModel(try await api.json("/api/second-model", method: "POST", body: ["action": load ? "load" : "unload"], timeout: 180))
            status?.second = s
            flash(load ? "\(s.id) is loaded." : "\(s.id) is unloaded; its GPU memory is free.")
        } catch { secondError = error.localizedDescription; flash(secondError) }
        secondBusy = ""
        await refreshStatus()
    }
    // Returns a line for the settings sheet.
    func setIdle(_ minutes: Int) async -> String {
        do {
            status?.second = SecondModel(try await api.json("/api/second-model", method: "POST", body: ["idleMinutes": minutes]))
            return minutes > 0 ? "The secondary model now unloads after \(minutes) min unused." : "The secondary model now stays loaded."
        } catch { return error.localizedDescription }
    }

    // ---------------------------------------------------------- compaction
    func openCompact() {
        guard !running, chat != nil else { return }
        let (s, live) = sendable
        compactNote = !live.isEmpty ? "" : s != nil ? "Nothing new since the last compaction." : "This chat is empty."
        compactWaiting = false
        sheet = .compact
    }
    func runCompact(focus: String, save: Bool) async {
        guard let chat, !running else { return }
        compactWaiting = true
        compactNote = "Starting…"
        do {
            var body: J = ["instructions": focus, "saveProgress": save, "allowEdits": allowEdits]
            if !plainModel.isEmpty { body["model"] = plainModel }
            try await api.json("/api/chats/\(chat.id)/compact", method: "POST", body: body)
        } catch { compactNote = error.localizedDescription; compactWaiting = false }
    }
    private func compactEnded(_ state: String, _ error: String?) {
        guard state != "queued", state != "running" else { return }
        compactWaiting = false
        if let p = plainSwitch, p.chat == chat?.id {
            // It was for a model switch: go back to the old model if it didn't finish.
            plainSwitch = nil
            if state == "done" { Task { await use(model: p.to) } } else {
                setPlain(p.from)
                info("Compacting didn't finish, so the model wasn't switched to \(p.to).")
            }
        }
        guard sheet == .compact else { return }
        if state == "done" { sheet = nil; scrollTick += 1 } else { compactNote = state == "stopped" ? "Stopped." : error ?? "Compaction failed." }
    }

    // --------------------------------------------------------------- notes
    // The project whose notes are shown: the selected one, or a Codepad session's folder.
    var notesProject: String {
        guard isCode, let chat else { return project }
        guard let root = status?.projectsRoot, !root.isEmpty, host(chat.host)?.managed == true else { return "" }
        let slashes = CharacterSet(charactersIn: "/\\")
        let cwd = chat.cwd.trimmingCharacters(in: slashes).lowercased(), name = chat.cwd.baseName
        return String(cwd.dropLast(name.count)).trimmingCharacters(in: slashes) == root.trimmingCharacters(in: slashes).lowercased() && projects.contains { $0.name == name } ? name : ""
    }
    private func notesChanged(_ ev: J) {
        let global = ev.str("scope") == "global", p = ev.str("project") ?? ""
        if !global, let i = projects.firstIndex(where: { $0.name == p }) { projects[i].hasNotes = true }
        notesTick += 1
        if global || p == notesProject { notesFlash += 1 }
    }
    func loadNotes(_ project: String) async throws -> (content: String, path: String, exists: Bool) {
        let j = try await api.json("/api/claude-md" + (project.isEmpty ? "" : "?project=" + Self.q(project)))
        return (j.str("content") ?? "", j.str("path") ?? "", j.flag("exists") ?? false)
    }
    func saveNotes(_ project: String, _ text: String) async throws {
        try await api.json("/api/claude-md" + (project.isEmpty ? "" : "?project=" + Self.q(project)), method: "PUT", body: ["content": text])
        if let i = projects.firstIndex(where: { $0.name == project }) { projects[i].hasNotes = true }
    }
    func generateNotes() {
        if isCode {
            return send(text: "Look through the files in this folder (README, config and main source files) and write or update CLAUDE.md here. Sections: Overview, Tech stack, Structure, Commands (build/run/test), Conventions, Notes. Be concise and only include what the files show. Keep anything useful that is already in it.")
        }
        guard !project.isEmpty else { return }
        allowEdits = true
        send(text: "Look through this project's files (README, config and main source files) and write its CLAUDE.md with write_claude_md. Sections: Overview, Tech stack, Structure, Commands (build/run/test), Conventions, Notes. Be concise and only include what the files show. Keep anything useful that is already in the current CLAUDE.md.")
    }

    // -------------------------------------------------------- side questions
    var canAside: Bool { chat != nil && !inTerminal && messages.contains { $0.role == "user" } }
    // While something runs, what's typed can be asked on the side.
    var showAside: Bool {
        let t = input.trimmed
        return running && !t.isEmpty && (!t.hasPrefix("/") || t.range(of: #"^/btw\s+\S"#, options: [.regularExpression, .caseInsensitive]) != nil) && pending.isEmpty && canAside
    }
    @discardableResult func askAside(_ question: String) async -> Bool {
        if question.isEmpty { flash("Type your question after /btw."); return false }
        guard canAside, let chat else { flash(inTerminal ? "Side questions don't work in terminal sessions." : "Start the conversation first, then ask on the side."); return false }
        if asking { return false }
        asking = true
        defer { asking = false }
        do {
            var body: J = ["question": question, "allowEdits": allowEdits]
            if !isCode, !plainModel.isEmpty { body["model"] = plainModel }
            try await api.json("/api/chats/\(chat.id)/aside", method: "POST", body: body)
            scrollTick += 1
            return true
        } catch { info(error.localizedDescription); return false }
    }
    func askTyped() async {
        let text = input.trimmed
        let question = text.replacingOccurrences(of: #"^/btw\b\s*"#, with: "", options: [.regularExpression, .caseInsensitive])
        if await askAside(question), input.trimmed == text { input = "" }
    }
    func dismiss(aside m: Message) {
        guard let chat else { return }
        Task { do { try await api.json("/api/chats/\(chat.id)/aside", method: "POST", body: ["dismiss": m.id]) } catch { flash(error.localizedDescription) } }
    }

    // -------------------------------------------------------------- rewind
    // Which messages can be rewound to (the bridge has the same rule): not compacted ones, and not
    // while something runs.
    var rewindable: Set<String> {
        guard chat != nil, !inTerminal, !running else { return [] }
        var out: Set<String> = []
        for m in messages.reversed() where !m.local {
            if isCode, m.role == "info", m.compacted || m.content.hasPrefix("Conversation compacted") { break }
            if m.role == "user", !m.archived, !(isCode && m.content.hasPrefix("/")) { out.insert(m.id) }
        }
        return out
    }
    func rewind(to m: Message) async {
        guard let chat, !running, !sending else { return }
        do {
            let r = try await api.json("/api/chats/\(chat.id)/rewind", method: "POST", body: ["messageId": m.id])
            guard self.chat?.id == chat.id else { return }
            refilled = (chat.id, r.str("content") ?? "", input)
            input = r.str("content") ?? ""
            focusInput += 1
            let n = r.int("attachments") ?? 0
            if n > 0 { flash("Attach \(n == 1 ? "its file" : "its files") again if you still want to send \(n == 1 ? "it" : "them").") }
        } catch { flash(error.localizedDescription) }
    }
    func undoRewind() async {
        guard let chat else { return }
        do {
            try await api.json("/api/chats/\(chat.id)/rewind", method: "POST", body: ["undo": true])
            if let r = refilled, r.id == chat.id, self.chat?.id == chat.id, input == r.text { input = r.draft }
            refilled = nil
        } catch { flash(error.localizedDescription) }
    }

    // ----------------------------------------------------------- try again
    // The last reply, unless what it answers was compacted or is a command (as in bridge/chats.js, retry).
    var retryable: String? {
        guard chat != nil, !inTerminal, !running else { return nil }
        var last: Message?, compacted = false
        for m in messages.reversed() where !m.local {
            if m.role == "info", m.compacted || m.content.hasPrefix("Conversation compacted") { compacted = true }
            if let last {
                if m.role == "user" { return m.archived || (isCode && (compacted || m.content.hasPrefix("/"))) ? nil : last.id }
                if m.role == "assistant" { return nil }
            } else if m.role == "user" || (m.role == "assistant" && m.archived) { return nil } else if m.role == "assistant" { last = m }
        }
        return nil
    }
    // Answers the same message again, with another model if one is named (which is the model in use from then on).
    func tryAgain(_ m: Message, with other: String? = nil) async {
        guard let chat, !running, !retrying else { return }
        retrying = true
        defer { retrying = false }
        do {
            if let other {
                if chat.isCode {
                    let r = try await api.json("/api/chats/\(chat.id)/model", method: "POST", body: ["model": other])
                    withAnimation(Move.snap) { chat.model = r.str("model").flatMap { $0.isEmpty ? nil : $0 } }
                    await refreshStatus()
                    if r.flag("compacting") == true { return }
                } else {
                    let ok = await use(model: other, say: false)
                    if !ok { return }
                }
            }
            var body = howToAnswer(chat)
            body["messageId"] = m.id
            try await api.json("/api/chats/\(chat.id)/retry", method: "POST", body: body)
            tell(nil)
            scrollTick += 1
        } catch { Haptic.warn(); tell(error.localizedDescription) }
    }
    func show(version n: Int, of m: Message) async {
        guard let chat else { return }
        do { try await api.json("/api/chats/\(chat.id)/retry", method: "POST", body: ["messageId": m.id, "version": n]) } catch { tell(error.localizedDescription) }
    }
    // An ordinary chat's reply uses this device's settings; a Codepad session has its own.
    private func howToAnswer(_ chat: Chat) -> J {
        guard !chat.isCode else { return [:] }
        var body: J = ["allowEdits": allowEdits]
        if !plainModel.isEmpty { body["model"] = plainModel }
        if !system.isEmpty { body["system"] = system }
        return body
    }

    // --------------------------------------------------------------- queue
    // What's written while something runs waits on the PC, which sends it when the reply is done.
    var canQueue: Bool { running && (!input.trimmed.isEmpty || !pending.isEmpty) }
    @discardableResult private func queue(_ body: J) async -> J? {
        guard let chat else { return nil }
        do { return try await api.json("/api/chats/\(chat.id)/queue", method: "POST", body: body, timeout: 180) } catch {
            Haptic.warn()
            tell(error.localizedDescription)
            return nil
        }
    }
    func sendNow(_ q: Queued) async { await queue(["now": q.id]) }
    func remove(_ q: Queued) async { await queue(["remove": q.id]) }
    // Back into the message box, before anything already in it.
    func edit(_ q: Queued) async {
        guard let r = await queue(["remove": q.id]) else { return }
        withAnimation(Move.snap) {
            input = [r.str("content") ?? "", input].filter { !$0.isEmpty }.joined(separator: "\n\n")
            pending = r.list("attachments").map { Pending($0) } + pending
        }
        focusInput += 1
    }

    // ------------------------------------------------------------- commands
    var commands: [Command] {
        Command.all.filter { c in c.place == "both" || (c.place == "aside" && !inTerminal) || (c.place == "code" && isCode) || (c.place == "codepad" && isCode && !inTerminal) }
    }
    var commandHits: [Command] {
        if showAllCommands { return commands }
        guard input.range(of: #"^/[a-zA-Z-]*$"#, options: .regularExpression) != nil else { return [] }
        return commands.filter { $0.name.hasPrefix(input.dropFirst().lowercased()) }
    }
    func pick(command c: Command) {
        showAllCommands = false
        input = "/" + c.name + (c.args.isEmpty ? "" : " ")
        focusInput += 1
        if c.args.isEmpty { send() }
    }
    enum Ran { case no, yes, keep }
    private func command(_ text: String) async -> Ran {
        guard text.range(of: #"^/[a-zA-Z-]+(\s|$)"#, options: .regularExpression) != nil else { return .no }
        let parts = text.dropFirst().split(maxSplits: 1, whereSeparator: \.isWhitespace)
        let name = (parts.first ?? "").lowercased(), arg = parts.count > 1 ? String(parts[1]).trimmed : ""
        guard commands.contains(where: { $0.name == name }) else { return .no }
        switch name {
        case "help": withAnimation(Move.pop) { showAllCommands = true }
        case "new": if isCode { newSession() } else { newChat(); focusInput += 1 }
        case "btw": return await askAside(arg) ? .yes : .keep // the question stays in the box if it couldn't be asked
        case "stop": if running { stop() } else { flash("Nothing is running.") }
        case "mode":
            if arg.isEmpty {
                withAnimation(Move.pop) { menu = .mode }
                flash("Mode: \(Mode.label[chat?.mode ?? "default"] ?? ""). Type /mode ask, edits, auto or plan.")
            } else if let m = Mode.words[arg.lowercased()] { await setSessionMode(m) } else { flash("Unknown mode \"\(arg)\". Use ask, edits, auto or plan.") }
        case "model":
            if arg.isEmpty { openModelMenu(); break }
            let want = arg.lowercased(), ids = models.map(\.id)
            var hits = ids.filter { $0.lowercased() == want } + ids.filter { $0.lowercased() != want && $0.lowercased().contains(want) }
            if hits.isEmpty { info("No model matches \"\(arg)\". Models: \(ids.joined(separator: ", "))"); break }
            if hits.count > 1, hits[0].lowercased() != want {
                // "heretic" fits the big model and the small one on the other card: the big one is meant.
                let big = hits.filter { model($0)?.second == nil }
                if big.count != 1 { info("\"\(arg)\" matches \(hits.joined(separator: ", ")). Type more of the name."); break }
                hits = big
            }
            await setSessionModel(hits[0])
        case "compact":
            // In a Codepad or Note session, the agent compacts its own context: send it on.
            if isCode { return .no }
            guard let chat, !sendable.live.isEmpty else { flash("Nothing to compact yet."); break }
            if running { flash("Wait for the reply to finish, or /stop it."); break }
            do {
                var body: J = ["instructions": arg, "saveProgress": true, "allowEdits": allowEdits]
                if !plainModel.isEmpty { body["model"] = plainModel }
                try await api.json("/api/chats/\(chat.id)/compact", method: "POST", body: body)
                flash("Compacting…")
            } catch { flash(error.localizedDescription) }
        default: return .no
        }
        return .yes
    }

    // ------------------------------------------------------------- sending
    func stop() {
        guard let chat else { return }
        Haptic.firm()
        Task { do { try await api.json("/api/chats/\(chat.id)/stop", method: "POST") } catch { tell(error.localizedDescription) } }
    }
    // Sends what's in the box; while a reply runs, it waits for that one (the queue). Replies are
    // written on the PC and keep going if the app closes.
    func send(text override: String? = nil) {
        Task { await post(override) }
    }
    private func post(_ override: String?) async {
        let typed = override == nil
        showAllCommands = false
        if sending { return }
        let text = (override ?? input).trimmed
        if typed, pending.contains(where: \.loading) { return flash("Still reading attachments…") }
        let atts = typed ? pending.filter { $0.error == nil && (!$0.images.isEmpty || ($0.kind == "file" && $0.data != nil)) } : []
        if text.isEmpty, atts.isEmpty { return }
        if typed, atts.isEmpty, text.hasPrefix("/") {
            switch await command(text) { case .yes: input = ""; return; case .keep: return; case .no: break }
        }
        guard ready else { askSignIn(); return }
        if typed, atts.isEmpty, let b = openAsk {
            withAnimation(Move.snap) { input = "" }
            if await !answer(b, typed: text) { input = [text, input].filter { !$0.isEmpty }.joined(separator: "\n\n") }
            return
        }
        let keepText = input, keepPending = pending
        if typed { withAnimation(Move.snap) { input = ""; pending = [] } }
        sending = true
        defer { sending = false }
        do {
            if chat == nil {
                let c = try await api.json("/api/chats", method: "POST", body: project.isEmpty ? [:] : ["project": project])
                await show(c)
                if let id = c.str("id") { follow(id) }
            }
            guard let chat else { return }
            var body = howToAnswer(chat)
            body["content"] = text
            body["attachments"] = atts.map { $0.json(code: chat.isCode) }
            try await api.json("/api/chats/\(chat.id)/\(chat.running ? "queue" : "messages")", method: "POST", body: body, timeout: 180)
            tell(nil)
            Haptic.tap()
            Notices.askOnce()
        } catch {
            // Back in the box, before anything typed meanwhile.
            if typed { withAnimation(Move.snap) { input = [keepText, input].filter { !$0.isEmpty }.joined(separator: "\n\n"); pending = keepPending + pending } }
            Haptic.warn()
            tell(error.localizedDescription)
        }
    }

    // ------------------------------------------------------------- Codepad
    func answer(_ b: Block, allow: Bool, always: Bool = false, more: J = [:]) {
        Task { await tell(b, ["allow": allow, "always": always].merging(more) { $1 }) }
    }
    // The picks on a question's card, for each question in the order they're listed.
    func answer(_ b: Block, picked all: [Question]) {
        let picks = all.map { q in (q.text, q.options.map(\.label).filter { b.picks[q.id]?.contains($0) ?? false }.joined(separator: ", ")) }
        answer(b, allow: true, more: ["answers": Dictionary(picks, uniquingKeysWith: { $1 })])
    }
    @discardableResult private func tell(_ b: Block, _ body: J) async -> Bool {
        guard let chat else { return false }
        withAnimation(Move.fade) { b.answering = true }
        Haptic.firm()
        do {
            try await api.json("/api/chats/\(chat.id)/permission", method: "POST", body: body.merging(["requestId": b.requestId]) { $1 })
            if b.isAsk { b.take(answer: body) }
            return true
        } catch {
            withAnimation(Move.fade) { b.answering = false }
            flash(error.localizedDescription)
            return false
        }
    }
    // A question or a plan that waits for you: what's typed in the message box answers it.
    var openAsk: Block? { chat?.running == true ? message(chat?.runMessage)?.blocks?.last(where: { $0.isAsk && $0.state == "pending" }) : nil }
    private func answer(_ b: Block, typed text: String) async -> Bool {
        let all = b.name == "AskUserQuestion" ? b.questions : []
        return await tell(b, all.count == 1 ? ["allow": true, "answers": [all[0].text: text]] : ["allow": false, "message": text])
    }
    // What "for this session" covers, said on the button (alwaysAllow in bridge/hosts.js).
    func alwaysWhat(_ b: Block) -> String? {
        guard !inTerminal, b.blockedPath == nil else { return nil }
        if b.inBrowser { return "the browser" }
        return ["Bash": "all commands", "Write": "all file changes", "Edit": "all file changes"][b.name]
    }
    func newSession() {
        if access == "off" { flash("Codepad is turned off for you. The owner of this PC can turn it on.") } else { sheet = .codepad }
    }
    func loadHosts() async -> String? {
        do { hosts = try await api.json("/api/hosts").list("hosts").map(Host.init); return nil } catch { return error.localizedDescription }
    }
    func projectFolder(_ name: String) -> String {
        guard let root = status?.projectsRoot, !root.isEmpty else { return "" }
        return root.trimmingCharacters(in: CharacterSet(charactersIn: " ")).replacingOccurrences(of: #"[\\/]+$"#, with: "", options: .regularExpression) + (root.contains("\\") ? "\\" : "/") + name
    }
    func startSession(host: String, dir: String, mode: String) async -> String? {
        do {
            let c = try await api.json("/api/chats", method: "POST", body: ["kind": "code", "host": host, "cwd": dir, "permissionMode": mode])
            Saved.set("codeHost", host); Saved.set("codeDir", dir)
            guard let id = c.str("id") else { return "Something went wrong." }
            sheet = nil
            await open(id)
            focusInput += 1
            return nil
        } catch { return error.localizedDescription }
    }
}
