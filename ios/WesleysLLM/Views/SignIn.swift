import SwiftUI

// The first screen for whoever isn't signed in, as on the website. A name is enough with an invite link;
// a name that's in use already takes its owner's access token or sign-in link.
struct SignInView: View {
    @Environment(Store.self) private var store
    @State private var name = ""
    @State private var invite = ""
    @State private var token = ""
    @State private var taken = "" // the name that's in use, as it's written there
    @State private var asking = false // for the token of that name
    @State private var problem = ""
    @State private var trouble = false
    @State private var busy = false
    @FocusState private var at: Part?
    private enum Part { case name, invite, token }

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                Orb(size: 130).frame(height: 130).modifier(Rise(step: 0))
                VStack(spacing: 7) {
                    Text("Wesley's Local LLM").font(.g(27, 650)).tracking(-0.7).foregroundStyle(C.text).accessibilityAddTraits(.isHeader)
                    Text(asking ? "Welcome back. Enter the access token for \(taken), or paste your sign-in link." : "Chat with an AI that will do literally anything.")
                        .font(.g(14.5)).foregroundStyle(C.muted).lineSpacing(3).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).contentTransition(.opacity)
                }
                .padding(.top, 8).modifier(Rise(step: 1))
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("What's your name?").font(.g(13.5, 600))
                        TextField("", text: $name).font(.g(16)).focused($at, equals: .name).textContentType(.username).textInputAutocapitalization(.words).autocorrectionDisabled()
                            .submitLabel(.go).onSubmit { go() }
                            .modifier(Field(focused: at == .name)).accessibilityLabel("Your name").accessibilityIdentifier("name")
                            .onChange(of: name) { _, n in if n.count > 30 { name = String(n.prefix(30)) }; another() }
                        if !asking {
                            (Text("Your name is your login. ").font(.g(12.5, 600)).foregroundColor(C.text) + Text("After signing out, type it again on this phone to get back to your chats. On another device, use your sign-in link (you'll find it in Settings)."))
                                .font(.g(12.5)).foregroundStyle(C.muted).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if asking {
                        VStack(alignment: .leading, spacing: 7) {
                            Text("Access token").font(.g(13.5, 600))
                            SecureField("", text: $token).font(.g(16)).focused($at, equals: .token).textContentType(.password).submitLabel(.go).onSubmit { go() }
                                .modifier(Field(focused: at == .token)).accessibilityLabel("Access token").accessibilityIdentifier("signInToken")
                        }
                        .transition(.move(edge: .top).combined(with: .opacity))
                    } else if store.invite.isEmpty {
                        VStack(alignment: .leading, spacing: 7) {
                            Text("Invite link").font(.g(13.5, 600))
                            HStack(spacing: 6) {
                                TextField("", text: $invite, prompt: Text("Paste it here").foregroundColor(C.faint)).font(.g(16)).focused($at, equals: .invite).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                                    .submitLabel(.go).onSubmit { go() }
                                    .accessibilityLabel("Invite link").accessibilityIdentifier("invite")
                                // A tap in a link puts the cursor somewhere inside it, so another one pasted there wouldn't work.
                                if !invite.isEmpty {
                                    Button { Haptic.tap(); invite = ""; at = .invite } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 16)).foregroundStyle(C.faint).frame(width: 34, height: 40).contentShape(Rectangle()) }
                                        .buttonStyle(Press()).padding(.vertical, -10).padding(.trailing, -8).transition(.opacity).accessibilityLabel("Clear").accessibilityIdentifier("clear-invite")
                                }
                            }
                            .modifier(Field(focused: at == .invite)).animation(Move.fade, value: invite.isEmpty)
                            Text("The link you were sent, or just the 4 characters at its end. If you have an access token, leave this empty.").font(.g(12.5)).foregroundStyle(C.muted).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                        }
                        .transition(.opacity)
                    }
                }
                .foregroundStyle(C.text).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 26).modifier(Rise(step: 2))
                let why = problem.isEmpty ? store.signInWhy : problem
                if !why.isEmpty {
                    Text(why).font(.g(13.5)).foregroundStyle(C.bad).lineSpacing(2).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 14).transition(.opacity).accessibilityIdentifier("signInProblem")
                }
                Button { go() } label: { HStack(spacing: 9) { if busy { Spinner(size: 14, width: 2, color: AnyShapeStyle(.white)) }; Text(busy && store.problem?.kind == "busy" ? "Waking up the PC…" : "Continue") }.frame(maxWidth: .infinity, minHeight: 44) }
                    .buttonStyle(Primary()).disabled(busy || name.trimmed.isEmpty).padding(.top, 18).accessibilityIdentifier("signIn")
                if !taken.isEmpty, !asking {
                    quiet("This is my name") { withAnimation(Move.soft) { asking = true; problem = "" }; at = .token }.accessibilityIdentifier("myName")
                }
                if trouble { quiet("Connection settings") { store.sheet = .settings }.accessibilityIdentifier("connection") }
            }
            .frame(maxWidth: 380).padding(.horizontal, 22).padding(.vertical, 24).frame(maxWidth: .infinity)
        }
        .defaultScrollAnchor(.center, for: .alignment).scrollBounceBehavior(.basedOnSize).scrollDismissesKeyboard(.interactively).scrollIndicators(.hidden)
        .animation(Move.fade, value: problem)
    }
    private func quiet(_ title: String, _ tap: @escaping () -> Void) -> some View {
        Button { Haptic.tap(); tap() } label: { Text(title).font(.g(14, 550)).foregroundStyle(C.muted).padding(.horizontal, 14).frame(minHeight: 42).contentShape(Rectangle()) }.buttonStyle(Press()).padding(.top, 8).transition(.opacity)
    }
    // Another name after all: back to only the name.
    private func another() {
        guard !taken.isEmpty || asking else { return }
        withAnimation(Move.soft) { taken = ""; asking = false; token = ""; problem = "" }
    }
    private func go() {
        guard !busy, !name.trimmed.isEmpty else { return }
        busy = true; problem = ""; store.signInWhy = ""
        Haptic.tap()
        Task {
            let r = await store.signIn(name: name, invite: invite, token: asking ? token : nil)
            busy = false
            switch r {
            case .done: Haptic.good()
            case .inUse(let who, let text): withAnimation(Move.soft) { taken = who; problem = text }; at = .name; Haptic.warn()
            case .needsInvite(let text): withAnimation(Move.soft) { problem = text }; at = .invite; Haptic.warn()
            case .failed(let text, let t): withAnimation(Move.soft) { problem = text; trouble = t }; if !text.isEmpty { Haptic.warn() }
            }
        }
    }
}

// A link to give away, with its buttons.
struct LinkRow<More: View>: View {
    let link: String, id: String
    @ViewBuilder var more: More
    @State private var copied = false
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(link).font(.m(12.5)).foregroundStyle(C.text).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading)
                .modifier(Field()).accessibilityIdentifier(id)
            HStack(spacing: 8) {
                Button {
                    UIPasteboard.general.string = link
                    Haptic.good()
                    withAnimation(Move.snap) { copied = true }
                    Task { try? await Task.sleep(for: .seconds(1.6)); withAnimation(Move.snap) { copied = false } }
                } label: { Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc").contentTransition(.symbolEffect(.replace)) }
                    .buttonStyle(Plain()).accessibilityIdentifier("copy-" + id)
                more
            }
            .labelStyle(Tight())
        }
    }
}

// The invite link, and what everyone may do with Codepad. Only the owner has these settings.
struct PeopleSettings: View {
    @Environment(Store.self) private var store
    @State private var inviteNote = ""
    @State private var note = ""
    @State private var busy = ""
    private static let access: [String: (title: String, about: String)] = [
        "full": ("Full access", "All projects and computers. Asks before using files outside the folder"),
        "own": ("Own projects only", "Projects they made. Everything else on this PC is refused"),
        "off": ("No Codepad", "Ordinary chats only"),
        "blocked": ("Can't sign in", "This name no longer works. Their chats are kept"),
    ]
    private static let hint = "Changes apply right away. Giving someone less stops a session of theirs that is working."
    var body: some View {
        if let s = store.status, store.isAdmin {
            if !s.invite.isEmpty {
                Labeled(label: "Invite link", hint: inviteNote.isEmpty ? "Whoever opens it signs in with just a name. Only send it to people you trust: with Codepad they can run programs on this PC." : inviteNote) {
                    LinkRow(link: store.siteLink("invite", s.invite), id: "inviteLink") {
                        Button("Replace") { replace() }.buttonStyle(Plain()).accessibilityIdentifier("replaceInvite")
                    }
                }
            }
            let others = s.users.filter { $0.id != s.user?.id && !$0.codepad.isEmpty }
            if !others.isEmpty || s.newNames != nil {
                Labeled(label: "Codepad access", hint: note.isEmpty ? Self.hint : note) {
                    VStack(alignment: .leading, spacing: 14) { ForEach(others) { person($0) } }
                    if let on = s.newNames {
                        tick("New people can sign in with the invite link", on, "newNames") { v in change(["newNames": v], v ? "New people can sign in with the invite link." : "Only people who have signed in before can sign in now.") }
                    }
                    if let on = s.newCodepad {
                        tick("They can use Codepad right away", on, "newCodepad") { v in change(["newCodepad": v], v ? "Everyone you invite can use Codepad, in projects they make." : "People with just a name have ordinary chats only, unless you picked something else for them.") }
                    }
                }
            }
        }
    }
    private func person(_ u: Person) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 9) {
                Face(letter: u.name.prefix(1).uppercased())
                Text(u.name).font(.g(14.5, 550)).lineLimit(1)
                Spacer(minLength: 0)
                // Someone who signs in with just a name can lose their way back in.
                if u.guest { Button("Sign-in link") { give(u) }.buttonStyle(Plain()).accessibilityLabel("Sign-in link for \(u.name)").accessibilityIdentifier("linkOf-" + u.name) }
            }
            Dropdown(choices: choices(u), value: u.codepad, name: "Codepad access for \(u.name)", disabled: u.admin || busy == u.id) { v in
                busy = u.id
                let level = Self.access[v]?.title ?? v
                change(["id": u.id, "codepad": v], "\(u.name): \(level.prefix(1).lowercased() + level.dropFirst()). \(Self.hint)")
            }
        }
    }
    // Someone who signs in with just a name can't have full access.
    private func choices(_ u: Person) -> [Choice] {
        let levels: [String] = u.guest ? ["own", "off", "blocked"] : ["full", "own", "off"]
        return levels.compactMap { l in Self.access[l].map { Choice(id: l, title: $0.title, sub: $0.about) } }
    }
    private func tick(_ title: String, _ on: Bool, _ id: String, _ set: @escaping (Bool) -> Void) -> some View {
        Button { Haptic.pick(); set(!on) } label: { HStack(spacing: 9) { Check(on: on); Text(title).font(.g(14.5, 500)).multilineTextAlignment(.leading) }.frame(minHeight: 34).contentShape(Rectangle()) }
            .buttonStyle(.plain).disabled(busy == "all").accessibilityValue(on ? "On" : "Off").accessibilityIdentifier(id)
    }
    private func change(_ body: J, _ done: String) {
        if busy.isEmpty { busy = "all" }
        Task {
            let why = await store.change(people: body)
            withAnimation(Move.fade) { note = why ?? done; busy = "" }
        }
    }
    private func replace() {
        store.ask = Ask(title: "Replace the invite link?", text: "The current link stops working. People who have signed in before keep their access.", ok: "Replace") { r in
            guard r != nil else { return }
            Task { let why = await store.change(people: ["newInvite": true]); withAnimation(Move.fade) { inviteNote = why ?? "This is the new link. The old one no longer works." } }
        }
    }
    private func give(_ u: Person) {
        Task {
            do {
                let link = try await store.signInLink(of: u)
                store.ask = Ask(title: "\(u.name)’s sign-in link", text: "For when \(u.name) has a new device or got signed out for good. Whoever opens it is signed in as \(u.name), so only send it to them.", ok: "Copy") { r in
                    guard r != nil else { return }
                    UIPasteboard.general.string = link
                    withAnimation(Move.fade) { note = "Copied \(u.name)’s sign-in link." }
                }
            } catch { withAnimation(Move.fade) { note = "That didn't work: \(error.localizedDescription)" } }
        }
    }
}
