import SwiftUI

// A sheet with the site's look: title, scrolling fields, and buttons that stay in view.
// So that a dropdown can bring its choices into view.
private struct SheetScroll: EnvironmentKey { static var defaultValue: ScrollViewProxy? { nil } }
extension EnvironmentValues { var sheetScroll: ScrollViewProxy? { get { self[SheetScroll.self] } set { self[SheetScroll.self] = newValue } } }

struct SheetFrame<Content: View, Buttons: View>: View {
    let title: String
    var note = ""
    @ViewBuilder let content: Content
    @ViewBuilder let buttons: Buttons
    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { scroll in ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(title).font(.g(22, 650)).tracking(-0.4).foregroundStyle(C.text).accessibilityAddTraits(.isHeader)
                        if !note.isEmpty { Text(note).font(.g(14)).foregroundStyle(C.muted).lineSpacing(3).fixedSize(horizontal: false, vertical: true) }
                    }
                    content
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(20).padding(.top, 8)
                .environment(\.sheetScroll, scroll)
            }
            .scrollDismissesKeyboard(.interactively) }
            HStack(spacing: 8) { buttons }.padding(.horizontal, 20).padding(.vertical, 12).background(C.panel).overlay(alignment: .top) { Rectangle().fill(C.border).frame(height: 1) }
        }
        .foregroundStyle(C.text)
        .presentationDragIndicator(.visible)
    }
}
struct Labeled<Content: View>: View {
    let label: String
    var hint = ""
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(label).font(.g(13.5, 600))
            content
            if !hint.isEmpty { Text(hint).font(.g(12.5)).foregroundStyle(C.muted).lineSpacing(2).fixedSize(horizontal: false, vertical: true) }
        }
    }
}
struct Choice: Identifiable, Equatable { let id: String, title: String; var sub = "", off = false, action = false }

// A dropdown inside a sheet: it unfolds in place.
struct Dropdown: View {
    let choices: [Choice]
    let value: String
    var name = ""
    var disabled = false
    let pick: (String) -> Void
    @State private var open = false
    @State private var picked: String?
    @State private var me = UUID()
    @Environment(\.sheetScroll) private var scroll
    @Namespace private var ns
    var body: some View {
        let cur = choices.first { $0.id == value }
        VStack(spacing: 0) {
            Button { Haptic.tap(); UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil); withAnimation(Move.soft) { open.toggle(); picked = nil }; if open { Task { try? await Task.sleep(for: .milliseconds(60)); withAnimation(Move.soft) { scroll?.scrollTo(me) } } } } label: {
                HStack { Text(cur?.title ?? "None").font(.g(16)).foregroundStyle(C.text).lineLimit(1).contentTransition(.opacity); Spacer(); Image(systemName: "chevron.down").font(.system(size: 12, weight: .bold)).foregroundStyle(C.muted).rotationEffect(.degrees(open ? 180 : 0)) }
                    .padding(.horizontal, 12).frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain).accessibilityLabel("\(name): \(cur?.title ?? "none")").accessibilityIdentifier("pick-" + name)
            if open {
                Rectangle().fill(C.border).frame(height: 1)
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(choices.enumerated()), id: \.element.id) { i, c in
                            MenuRow(title: c.title, sub: c.sub, on: !c.action && c.id == (picked ?? value), off: c.off, tint: c.action ? C.accent : C.text, index: i, ns: ns, lead: { EmptyView() }) {
                                Haptic.pick()
                                withAnimation(Move.snap) { picked = c.id }
                                Task { try? await Task.sleep(for: .milliseconds(c.action || Move.calm ? 0 : 200)); withAnimation(Move.soft) { open = false }; if c.id != value { pick(c.id) } }
                            }
                        }
                    }
                    .padding(5)
                }
                .frame(maxHeight: 290).fixedSize(horizontal: false, vertical: true).scrollBounceBehavior(.basedOnSize).transition(.opacity)
            }
        }
        .background(C.panel).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(open ? C.borderStrong.mixed(C.accent, 0.5) : C.borderStrong))
        .disabled(disabled).opacity(disabled ? 0.6 : 1).id(me)
    }
}
struct Entry: View {
    let hint: String
    @Binding var text: String
    var lines: ClosedRange<Int>?
    var secret = false, url = false, id = ""
    @FocusState private var on: Bool
    var body: some View {
        Group {
            if secret { SecureField("", text: $text, prompt: prompt).textContentType(.password) } else if let lines { TextField("", text: $text, prompt: prompt, axis: .vertical).lineLimit(lines) } else { TextField("", text: $text, prompt: prompt).keyboardType(url ? .URL : .default) }
        }
        .font(.g(16)).foregroundStyle(C.text).focused($on).autocorrectionDisabled(secret || url).textInputAutocapitalization(secret || url ? .never : .sentences).modifier(Field(focused: on)).accessibilityIdentifier(id)
    }
    private var prompt: Text { Text(hint).foregroundColor(C.faint) }
}

struct SettingsSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var url = ""
    @State private var token = ""
    @State private var system = ""
    @State private var theme = ""
    @State private var result = ""
    var body: some View {
        let guest = !store.signedOut && store.isGuest // with just a name there's no address or token to look after
        SheetFrame(title: "Settings") {
            if !guest {
                Labeled(label: "Bridge URL", hint: "Your PC's address is filled in already. Change it only if that address changes.") { Entry(hint: "https://your-pc.your-tailnet.ts.net", text: $url, url: true, id: "url") }
                Labeled(label: "Access token", hint: "From bridge/config.json on your PC. Stored only on this phone.") { Entry(hint: "", text: $token, secret: true, id: "token") }
            }
            Labeled(label: "Extra system prompt (optional)", hint: "Added after the project and global notes. Use those for anything you want kept on the PC.") { Entry(hint: "", text: $system, lines: 2...8) }
            if guest {
                Labeled(label: "Your sign-in link", hint: "Open it on another device to get to your chats there. Keep one somewhere safe too, in case you lose this phone. Anyone who has it can sign in as you, so don't share it.") {
                    LinkRow(link: store.siteLink("token", store.token), id: "myLink") { EmptyView() }
                }
            }
            if let s = store.status?.second { second(s) }
            if let s = store.status?.sleep { sleep(s) }
            if !store.signedOut { PeopleSettings() }
            Labeled(label: "Theme") { Dropdown(choices: [Choice(id: "", title: "Match system"), Choice(id: "light", title: "Light"), Choice(id: "dark", title: "Dark")], value: theme, name: "Theme") { theme = $0 } }
            VStack(alignment: .leading, spacing: 8) {
                if !guest { Button("Test connection") { test() }.buttonStyle(Plain()).accessibilityIdentifier("test") }
                if !result.isEmpty { Text(result).font(.g(13)).foregroundStyle(C.muted).transition(.opacity).accessibilityIdentifier("testResult") }
            }
            Text("Wesley's Local LLM \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""))").font(.g(12)).foregroundStyle(C.faint)
        } buttons: {
            Spacer()
            Button("Cancel") { dismiss() }.buttonStyle(Plain())
            Button("Save") { Haptic.tap(); store.save(bridge: url, token: token, system: system, theme: theme) }.buttonStyle(Primary()).accessibilityIdentifier("save")
        }
        .onAppear { url = store.bridgeUrl.isEmpty ? Store.defaultBridge : store.bridgeUrl; token = store.token; system = store.system; theme = store.theme }
    }
    private func test() {
        withAnimation(Move.fade) { result = "Testing…" }
        Task {
            var r: String
            do {
                let j = try await Api(base: url.trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/")), token: token.trimmed).json("/api/status", timeout: 20), s = Status(j)
                let who = s.user.map { " as \($0.name)" } ?? ""
                r = s.reachable ? "✓ Connected\(who)" : "⚠ PC reached\(who), but no model server is running"
            } catch let e as ApiError { r = "✕ " + (e.status == 401 ? "reached your PC, but the token is wrong" : e.unreachable ? "could not reach that URL" : e.message) } catch { r = "✕ " + error.localizedDescription }
            withAnimation(Move.fade) { result = r }
        }
    }
    private func sleep(_ s: SleepState) -> some View {
        let hint = !s.ready ? "The Pico that wakes the PC isn't ready\(s.problem.map { " (\($0))" } ?? ""), so the PC stays awake."
            : !s.proven ? "Try it once first, while you're at home: press Sleep now, then open this app again. If that wakes the PC, you can choose a time here."
            : "It wakes up when someone opens the website or app, or sends a message. It stays awake during replies, games, videos and downloads, and while someone uses it."
        return Labeled(label: "Let the PC sleep", hint: hint) {
            Dropdown(choices: s.times.map { Choice(id: String($0), title: Self.after($0)) }, value: String(s.minutes), name: "Let the PC sleep", disabled: !s.proven) { v in setSleep(["minutes": Int(v) ?? 0]) }
            Button("Sleep now") { Haptic.tap(); setSleep(["now": true]) }.buttonStyle(Plain()).disabled(!s.ready).accessibilityIdentifier("sleepNow")
        }
        .task(id: s.ready) { // it may just be connecting
            while !s.ready, (try? await Task.sleep(for: .seconds(3))) != nil { await store.refreshStatus() }
        }
    }
    private static func after(_ n: Int) -> String { n == 0 ? "Never by itself" : n < 60 ? "After \(n) min unused" : n == 60 ? "After 1 hour unused" : "After \(n / 60) hours unused" }
    private func setSleep(_ body: J) { Task { let t = await store.setSleep(body); withAnimation(Move.fade) { result = t } } }
    @ViewBuilder private func second(_ s: SecondModel) -> some View {
        let busy = store.secondBusy, on = busy.isEmpty ? s.mode != "off" : busy == "loading", state = busy.isEmpty ? s.state ?? "" : busy
        let place = s.gpu.map { " on the \($0)" } ?? "", problem = !busy.isEmpty ? "" : !store.secondError.isEmpty ? store.secondError : on ? s.error ?? "" : ""
        let words = ["loaded": "Loaded" + place, "loading": "Loading\(place)… (about 10 s)", "unloading": "Unloading…", "unloaded": "Not loaded", "idle": "Unloaded while unused. Your next message to it loads it again."][state] ?? "Not running"
        Labeled(label: "Secondary model", hint: "Runs next to the main model\(s.gpu.map { ", on the \($0)" } ?? ""). Changes here apply right away. None frees its graphics memory, e.g. for a game.") {
            Dropdown(choices: [Choice(id: "", title: "None", sub: "Keeps the \(s.gpu ?? "other graphics card") free"), Choice(id: s.id, title: s.id, sub: [s.gpu.map { "On the \($0)" } ?? "", s.context.map { kTok($0) + " context" } ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))], value: on ? s.id : "", name: "Secondary model", disabled: !busy.isEmpty) { v in Task { await store.toggleSecond(load: !v.isEmpty) } }
            HStack(spacing: 9) { Dot(kind: state.hasSuffix("ing") ? "busy" : state == "loaded" ? "ok" : problem.isEmpty ? "" : "bad"); Text(problem.isEmpty ? words : problem).font(.g(13)).foregroundStyle(C.muted) }.padding(.horizontal, 3).padding(.top, 2)
            if on {
                let known = [0, 10, 30, 60, 120], all = known.contains(s.idleMinutes) ? known : known + [s.idleMinutes]
                Dropdown(choices: all.map { Choice(id: String($0), title: $0 == 0 ? "Keep it loaded" : $0 == 60 ? "Unload after 1 hour unused" : $0 == 120 ? "Unload after 2 hours unused" : "Unload after \($0) min unused") }, value: String(s.idleMinutes), name: "When unused") { v in Task { let t = await store.setIdle(Int(v) ?? 0); withAnimation(Move.fade) { result = t } } }
            }
        }
    }
}

struct CompactSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var focus = ""
    @State private var save = true
    var body: some View {
        SheetFrame(title: "Compact this chat", note: "The model writes a summary of the conversation so far, and the summary replaces it, freeing up context. Earlier messages stay visible but are no longer sent. Project and global notes are always kept.") {
            Labeled(label: "Anything the summary should focus on? (optional)") { Entry(hint: "e.g. keep the details of the login bug and the database schema", text: $focus, lines: 2...6) }
            if !store.project.isEmpty, store.allowEdits { Button { Haptic.pick(); withAnimation(Move.pop) { save.toggle() } } label: { HStack(spacing: 9) { Check(on: save); Text("Save progress to this project's notes").font(.g(14.5, 500)) }.contentShape(Rectangle()) }.buttonStyle(.plain) }
            if !store.compactNote.isEmpty { HStack(spacing: 9) { if store.running || store.compactWaiting { Spinner(size: 13) }; Text(store.compactNote).font(.g(13.5)).foregroundStyle(C.muted).contentTransition(.opacity) }.animation(Move.fade, value: store.compactNote) }
        } buttons: {
            Spacer()
            Button("Cancel") { if store.running, store.chat?.runKind == "compact" { store.stop() }; dismiss() }.buttonStyle(Plain())
            Button("Compact") { Haptic.firm(); Task { await store.runCompact(focus: focus, save: save) } }.buttonStyle(Primary()).disabled(store.compactWaiting || store.running || store.sendable.live.isEmpty).accessibilityIdentifier("runCompact")
        }
        .presentationDetents([.medium, .large])
    }
}

struct ProjectSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    let forCode: Bool
    var made: (String) -> Void = { _ in }
    @State private var name = ""
    @State private var about = ""
    @State private var problem = ""
    @State private var busy = false
    var body: some View {
        SheetFrame(title: "New project") {
            Labeled(label: "Name", hint: store.projectsRoot.isEmpty ? "Creates a folder with starter project notes on your PC." : "Creates a folder in \(Paths.home(of: store.projectsRoot)) with starter project notes.") { Entry(hint: "e.g. Weather App", text: $name, id: "projectName").onChange(of: name) { _, n in if n.count > 80 { name = String(n.prefix(80)) } } }
            Labeled(label: "What is it? (optional)") { Entry(hint: "One or two sentences. Goes in the Overview section of its project notes.", text: $about, lines: 3...7) }
            if !problem.isEmpty { Text(problem).font(.g(13.5)).foregroundStyle(C.bad) }
        } buttons: {
            Spacer()
            Button("Cancel") { dismiss() }.buttonStyle(Plain())
            Button("Create") {
                busy = true; problem = ""
                Task {
                    if let e = await store.createProject(name, about, forCode: forCode) { problem = e; Haptic.warn() } else { Haptic.good(); made(name.trimmed); dismiss() }
                    busy = false
                }
            }
            .buttonStyle(Primary()).disabled(busy).accessibilityIdentifier("create")
        }
        .presentationDetents([.medium, .large]).presentationBackground(C.panel).presentationCornerRadius(26)
    }
}

struct CodepadSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var host = ""
    @State private var dir = ""
    @State private var mode = "default"
    @State private var problem = ""
    @State private var busy = false
    @State private var newProject = false
    @State private var extra: String?
    private static let new = "__new_project__"
    var body: some View {
        let able = store.hosts.filter { !$0.terminal }, own = store.access == "own"
        SheetFrame(title: "New Codepad session", note: own ? "Codepad runs on the PC with the local model, and keeps working if you close this app. It works in projects you made, and can use the files in the folder you pick and nothing else on the PC." : "Codepad runs on the computer you pick, with your local model, and keeps working if you close this app. Web searches never need approval; file changes outside the session's folder always do.") {
            Labeled(label: "Computer", hint: own && !able.isEmpty ? "" : able.isEmpty ? "No computers are connected. The PC starts one with the bridge; on others, start a Codepad host (see the README)." : "To add another computer, start a Codepad host on it (see the README).") {
                Dropdown(choices: able.map { Choice(id: $0.id, title: $0.name + ($0.managed ? " (this PC)" : "") + ($0.online ? "" : " (offline)"), off: !$0.online) }, value: host, name: "Computer", disabled: able.isEmpty) { host = $0; pickDir() }
            }
            Labeled(label: "Folder", hint: dir.isEmpty && canMake ? "There is no project yet. Make one to start in." : "") { Dropdown(choices: folders, value: dir, name: "Folder", disabled: folders.isEmpty) { if $0 == Self.new { newProject = true } else { dir = $0 } } }
            Labeled(label: "Approvals", hint: "You can change this at any time in the session, or with /mode.") {
                Dropdown(choices: [Choice(id: "default", title: "Ask before every file change and command"), Choice(id: "acceptEdits", title: "Allow file changes; ask before commands"), Choice(id: "allowAll", title: "Allow file changes and commands (no approvals)"), Choice(id: "plan", title: "Plan only: no changes until you approve a plan")], value: mode, name: "Approvals") { mode = $0 }
            }
            if !problem.isEmpty { Text(problem).font(.g(13.5)).foregroundStyle(C.bad) }
        } buttons: {
            Spacer()
            Button("Cancel") { dismiss() }.buttonStyle(Plain())
            Button(dir.isEmpty && canMake ? "New project…" : "Start") { if dir.isEmpty { newProject = true; return }; busy = true; problem = ""; Haptic.firm(); Task { if let e = await store.startSession(host: host, dir: dir, mode: mode) { problem = e; Haptic.warn() }; busy = false } }
                .buttonStyle(Primary()).disabled(busy || (dir.isEmpty && !canMake) || store.host(host)?.online != true).accessibilityIdentifier("start")
        }
        .task { problem = await store.loadHosts() ?? ""; fill() }
        .onChange(of: store.hosts) { fill() }
        .sheet(isPresented: $newProject) { ProjectSheet(forCode: true) { n in extra = store.projectFolder(n); dir = extra ?? dir }.environment(store) }
    }
    private var canMake: Bool { store.host(host)?.managed == true && !(store.status?.projectsRoot ?? "").isEmpty }
    private var folders: [Choice] {
        guard let h = store.host(host) else { return [] }
        var c = h.folders.map { Choice(id: $0, title: h.roots.contains($0) ? Paths.home(of: $0) : $0.baseName) }
        if let extra, !h.folders.contains(extra) { c.append(Choice(id: extra, title: extra.baseName)) } // just created
        if canMake { c.append(Choice(id: Self.new, title: "+ New project…", action: true)) }
        return c
    }
    private func fill() {
        let able = store.hosts.filter { !$0.terminal && $0.online }, keep = host.isEmpty ? Saved.str("codeHost") : host
        let to = able.contains { $0.id == keep } ? keep : able.first?.id ?? ""
        if to != host || dir.isEmpty { host = to; pickDir() }
    }
    // The selected project's folder first, else the folder used last time.
    private func pickDir() {
        guard let h = store.host(host) else { dir = ""; return }
        let mine = !store.project.isEmpty && h.managed ? h.folders.first { $0.baseName == store.project } : nil, last = Saved.str("codeDir")
        dir = mine ?? (h.folders.contains(last) ? last : h.folders.first ?? "")
    }
}

struct NotesSheet: View {
    @Environment(Store.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var scope = "project"
    @State private var text = ""
    @State private var loaded = ""
    @State private var path = ""
    @State private var note = ""
    @State private var busy = false
    @State private var glow = false
    @FocusState private var typing: Bool
    var body: some View {
        let p = store.notesProject, at = scope == "project" ? p : ""
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                Segments(options: [("project", p.isEmpty ? "Project" : p), ("global", "Global")], value: scope, disabled: p.isEmpty ? ["project"] : []) { scope = $0; load() }
                Button("Reload") { load() }.buttonStyle(Plain())
                Button("Close") { dismiss() }.buttonStyle(Plain()).accessibilityIdentifier("closeNotes")
            }
            if !path.isEmpty { Text(path).font(.m(12)).foregroundStyle(C.muted).frame(maxWidth: .infinity, alignment: .leading) }
            if store.tightRow, !store.isCode {
                Button { Haptic.pick(); withAnimation(Move.pop) { store.allowEdits.toggle() } } label: { HStack(spacing: 10) { Check(on: store.allowEdits); Text("Model can edit project notes").font(.g(14)).foregroundStyle(C.muted); Spacer(minLength: 0) }.frame(minHeight: 36).contentShape(Rectangle()) }
                    .buttonStyle(.plain).disabled(store.status?.allowModelEdits == false).opacity(store.status?.allowModelEdits == false ? 0.5 : 1)
                    .accessibilityLabel("Model can edit project notes").accessibilityValue(store.allowEdits ? "On" : "Off").accessibilityIdentifier("allowEdits")
            }
            TextEditor(text: $text).font(.m(13.5)).foregroundStyle(C.text).lineSpacing(3).scrollContentBackground(.hidden).focused($typing).autocorrectionDisabled().textInputAutocapitalization(.never)
                .padding(8).background(C.bg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(alignment: .topLeading) { if text.isEmpty { Text(scope == "project" ? "This project has no notes yet. Write them here, or use \"Generate from code\"." : "The global notes are empty. Write instructions or notes that apply to every chat.").font(.g(14)).foregroundStyle(C.faint).padding(15).allowsHitTesting(false) } }
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(glow || typing ? C.borderStrong.mixed(C.accent, 0.6) : C.borderStrong, lineWidth: glow ? 2.5 : 1))
                .accessibilityIdentifier("notesText")
            HStack(spacing: 8) {
                Text(note).font(.g(12.5)).foregroundStyle(C.muted).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading).contentTransition(.opacity)
                if scope == "project", !p.isEmpty, store.status?.allowCodeReading == true { Button("Generate from code") { dismiss(); store.generateNotes() }.buttonStyle(Plain()) }
                Button("Save") { save(at) }.buttonStyle(Primary()).disabled(busy).accessibilityIdentifier("saveNotes")
            }
        }
        .padding(16).padding(.top, 10).foregroundStyle(C.text).presentationDragIndicator(.visible)
        .animation(Move.fade, value: note)
        .interactiveDismissDisabled(text != loaded)
        .onAppear { scope = p.isEmpty ? "global" : "project"; load() }
        .onChange(of: store.notesTick) { load(byModel: true) }
    }
    private func load(byModel: Bool = false) {
        if byModel, text != loaded { note = "The model changed this file. Reload to see it (your unsaved edits will be lost)."; return }
        if !byModel { note = "Loading…" }
        let at = scope == "project" ? store.notesProject : ""
        Task {
            do {
                let r = try await store.loadNotes(at)
                let changed = r.content != loaded
                loaded = r.content; text = r.content; path = Paths.home(of: r.path)
                note = byModel ? (changed ? "Updated by the model just now." : note) : r.exists ? "" : "Not created yet. Save to create it."
                if byModel, changed { withAnimation(Move.pop) { glow = true }; try? await Task.sleep(for: .seconds(1.2)); withAnimation(.easeOut(duration: 0.6)) { glow = false } }
            } catch { note = "Could not load: " + error.localizedDescription }
        }
    }
    private func save(_ at: String) {
        busy = true; note = "Saving…"
        let t = text
        Task {
            do { try await store.saveNotes(at, t); loaded = t; note = "Saved. The previous version was backed up on your PC."; Haptic.good() } catch { note = "Save failed: " + error.localizedDescription; Haptic.warn() }
            busy = false
        }
    }
}
