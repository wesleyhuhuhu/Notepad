import Network
import XCTest

// Drives the real app against the real bridge, with a stand-in model and computer (ios/standin).
class Base: XCTestCase {
    var app: XCUIApplication!
    override func setUp() { continueAfterFailure = true; Self.neverIdle }
    // The tests' own "wait until nothing moves" never ends here: the orb always moves.
    private static let neverIdle: Void = {
        guard let c = NSClassFromString("XCUIApplicationProcess") else { return }
        let one: @convention(block) (AnyObject, Bool) -> Void = { _, _ in }, two: @convention(block) (AnyObject, Bool, Bool) -> Void = { _, _, _ in }
        if let m = class_getInstanceMethod(c, NSSelectorFromString("waitForQuiescenceIncludingAnimationsIdle:")) { method_setImplementation(m, imp_implementationWithBlock(one)) }
        if let m = class_getInstanceMethod(c, NSSelectorFromString("waitForQuiescenceIncludingAnimationsIdle:isPreEvent:")) { method_setImplementation(m, imp_implementationWithBlock(two)) }
    }()
    func start(_ more: [String: String] = [:], theme: String = "dark") {
        app = XCUIApplication()
        app.launchEnvironment = ["TEST_BRIDGE": "http://127.0.0.1:8899", "TEST_TOKEN": "test-login-only", "TEST_THEME": theme, "TEST_FRESH": "1"].merging(more) { $1 }
        app.launch()
    }
    func el(_ id: String) -> XCUIElement { app.descendants(matching: .any).matching(identifier: id).firstMatch }
    // Text on screen. (`label` finds the message box too: what the tests typed is in its label.)
    func words(_ part: String) -> XCUIElement { app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", part)).firstMatch }
    func label(_ part: String) -> XCUIElement { app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", part)).firstMatch }
    func snap(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name; a.lifetime = .keepAlways
        add(a)
    }
    @discardableResult func see(_ e: XCUIElement, _ what: String, _ time: TimeInterval = 30) -> Bool {
        let ok = e.waitForExistence(timeout: time)
        if !ok { snap("missing " + what) }
        XCTAssertTrue(ok, "not shown: \(what)")
        return ok
    }
    func tap(_ e: XCUIElement, _ what: String) { if see(e, what) { e.tap() } }
    func pause(_ s: Double = 0.7) { Thread.sleep(forTimeInterval: s) }
    // Where something is, once it stopped moving. isHittable fails the test when it is asked during a scroll.
    func still(_ e: XCUIElement) -> CGRect? {
        var last: CGRect?
        for _ in 0..<10 { let f: CGRect? = e.exists ? e.frame : nil; if let f, f == last { return f }; last = f; pause(0.3) }
        return last
    }
    func inside(_ f: CGRect?) -> Bool { f.map { $0.midY > 100 && $0.midY < app.frame.height - 160 } ?? false }
    // The last of several alike that is on the screen.
    func shown(_ q: XCUIElementQuery) -> XCUIElement? { pause(1); return q.allElementsBoundByIndex.last { $0.exists && inside($0.frame) } }
    // Scrolls until it is well inside the screen, clear of the bars above and below.
    @discardableResult func bring(_ e: XCUIElement, _ what: String) -> Bool {
        for _ in 0..<10 {
            if let f = still(e) {
                if f.midY > 170, f.midY < app.frame.height - 230 { return true }
                if f.midY <= 170 { app.swipeDown(velocity: .slow) } else { app.swipeUp(velocity: .slow) }
            } else { app.swipeDown(velocity: .slow) }
        }
        snap("not reached " + what); XCTFail("not reached: \(what)"); return false
    }
    // Scrolls in short, exact moves until one of several alike is between the bar at the top and the message box.
    func reach(_ q: XCUIElementQuery, _ what: String) -> XCUIElement? {
        for _ in 0..<20 {
            let bottom = el("input").frame.minY - 75, all = q.allElementsBoundByIndex
            func fits(_ f: CGRect?) -> Bool { f.map { $0.midY > 170 && $0.midY < bottom } ?? false }
            if let e = all.first(where: { $0.exists && fits($0.frame) && fits(still($0)) }) { return e } // waits only for what's on the screen
            let below = all.first.map { $0.exists && $0.frame.midY >= bottom } ?? false
            let a = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)), b = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
            (below ? b : a).press(forDuration: 0.05, thenDragTo: below ? a : b, withVelocity: .slow, thenHoldForDuration: 0.1)
        }
        snap("not reached " + what); XCTFail("not reached: \(what)"); return nil
    }
    // Your message is right below the bar at the top, so the start of the reply to it is on screen.
    func atTop(_ text: String) {
        let e = words(text)
        guard see(e, "the message " + text) else { return }
        let y = still(e)?.minY ?? 0
        if y < 95 || y > 235 { snap("not at the top " + text); XCTFail("\(text) isn't at the top but at \(y)") }
    }
    // Names a moment, so the frames after it can be cut from the screen recording (standin/strip.swift).
    private static var films = 0
    func film(_ name: String) { Self.films += 1; print("FILM \(Date().timeIntervalSince1970) \(Self.films)-\(name)") }
    func type(_ text: String) {
        tap(el("input"), "message box"); el("input").typeText(text)
        var got = ""
        for _ in 0..<12 { got = el("input").value as? String ?? ""; if got == text { break }; pause(0.4) }
        XCTAssertEqual(got, text, "typed text changed; the keys that arrived: \(el("input").label)")
    }
    func say(_ text: String) { type(text); film("sent"); tap(el("send"), "send") }
    // Opens a chat from the list and waits for the list to be gone.
    func open(_ title: String) {
        tap(el("chats"), "chats"); film("open"); tap(el("chat-" + title), title)
        let e = expectation(for: NSPredicate(format: "hittable == false"), evaluatedWith: el("newChat"))
        if XCTWaiter().wait(for: [e], timeout: 60) != .completed { snap("missing opened chat"); XCTFail("the list didn't close") }
        pause(1)
    }
    // Opens or cuts the way to the bridge on port 8890.
    func way(_ word: String) {
        let c = NWConnection(host: "127.0.0.1", port: 8891, using: .tcp), done = expectation(description: word)
        c.start(queue: .global())
        c.send(content: Data(word.utf8), completion: .contentProcessed { _ in })
        c.receive(minimumIncompleteLength: 1, maximumLength: 9) { _, _, _, _ in done.fulfill() }
        wait(for: [done], timeout: 20); c.cancel()
    }
    // Asks the stand-in bridge something itself, as its owner.
    func ask(_ path: String, _ body: String? = nil) -> [String: Any] {
        let c = NWConnection(host: "127.0.0.1", port: 8899, using: .tcp), done = expectation(description: path)
        var got = Data()
        func more() { c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { d, _, end, e in if let d { got.append(d) }; if end || e != nil { done.fulfill() } else { more() } } }
        let b = body ?? ""
        c.start(queue: .global())
        c.send(content: Data("\(body == nil ? "GET" : "POST") \(path) HTTP/1.0\r\nAuthorization: Bearer test-login-only\r\nContent-Type: application/json\r\nContent-Length: \(b.utf8.count)\r\n\r\n\(b)".utf8), completion: .contentProcessed { _ in })
        more()
        wait(for: [done], timeout: 20); c.cancel()
        let text = String(decoding: got, as: UTF8.self)
        guard let a = text.range(of: "\r\n\r\n") else { XCTFail("no answer to \(path)"); return [:] }
        return (try? JSONSerialization.jsonObject(with: Data(text[a.upperBound...].utf8))) as? [String: Any] ?? [:]
    }
    // Types into a field after emptying it.
    func fill(_ id: String, _ text: String) {
        guard see(el(id), id) else { return }
        if el("clear-" + id).exists { el("clear-" + id).tap(); pause() }
        for _ in 0..<3 {
            el(id).coordinate(withNormalizedOffset: CGVector(dx: 0.96, dy: 0.5)).tap(); pause(0.4) // behind its text
            guard let old = el(id).value as? String, !old.isEmpty, old != el(id).placeholderValue else { break }
            el(id).typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: old.count + 1))
        }
        el(id).typeText(text)
    }
    // Presses Continue on the sign-in screen, which the keyboard may cover.
    func goOn() {
        let b = el("signIn"), k = app.keyboards.firstMatch
        for _ in 0..<4 where k.exists && b.exists && b.frame.maxY > k.frame.minY - 6 { app.swipeUp(velocity: .slow); pause(0.5) }
        tap(b, "Continue")
    }
    // Scrolls a sheet until something in it can be tapped.
    func down(to e: XCUIElement, _ what: String) {
        for _ in 0..<9 { pause(0.6); if e.exists, e.frame.midY > 120, e.frame.midY < app.frame.height - 150 { return }; app.swipeUp(velocity: .slow) }
        snap("not reached " + what); XCTFail("not reached: \(what)")
    }
    func signedIn(as name: String) {
        see(el("project"), "the app, signed in as \(name)"); tap(el("chats"), "chats"); see(label("Signed in as \(name)"), "who is signed in"); pause()
    }
    func gone(_ e: XCUIElement, _ what: String, _ time: TimeInterval) {
        let x = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: e)
        if XCTWaiter().wait(for: [x], timeout: time) != .completed { snap("still there " + what); XCTFail("still there: \(what)") }
    }
    func idle(_ time: TimeInterval = 90) {
        let e = expectation(for: NSPredicate(format: "label == 'Send'"), evaluatedWith: el("send"))
        if XCTWaiter().wait(for: [e], timeout: time) != .completed { snap("still running"); XCTFail("the reply didn't end") }
    }
}

final class PhoneTests: Base {
    // With the menu of models open: it and the notes button are in the row under the message box, which ends
    // just above the bar for the swipe up, and the menu is above them.
    func underTheBox() {
        let box = el("input").frame, m = el("model").frame, n = el("notes").frame, row = label("small-one").frame, h = app.frame.height
        XCTAssertGreaterThan(m.minY, box.maxY, "the model is under the message box"); XCTAssertGreaterThanOrEqual(n.minX, m.maxX - 1, "the notes button is right of it"); XCTAssertEqual(m.midY, n.midY, accuracy: 2, "on one line")
        XCTAssertLessThan(m.maxY, h - 18, "clear of the bar for the swipe up"); XCTAssertGreaterThan(m.maxY, h - 46, "without much space above that"); XCTAssertLessThanOrEqual(n.maxX, app.frame.width, "on the screen")
        XCTAssertLessThan(row.maxY, m.minY, "the menu is above its button"); XCTAssertGreaterThan(row.minY, 60, "and on the screen")
    }
    func test1WelcomeAndMenus() {
        start()
        see(label("Model: qwen4-35b"), "the loaded model")
        see(el("greeting"), "the greeting")
        pause(1.2); snap("01 welcome")
        see(el("project"), "project button"); film("project-menu"); el("project").tap(); see(label("New project…"), "project menu"); pause(); snap("02 project menu")
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Weather App'")).firstMatch, "Weather App")
        see(label("Explain the forecast page"), "the project's latest chat"); pause(); snap("03 project chat")
        tap(el("model"), "model button"); see(label("small-one"), "model menu"); pause(); snap("04 model menu"); underTheBox()
        label("Close menu").tap(); pause()
        see(el("chats"), "chats button"); film("side-list"); el("chats").tap(); see(el("newChat"), "side list"); pause(); snap("05 side list")
        tap(app.buttons["Everyone"], "Everyone"); pause(1.5); snap("06 everyone")
        tap(app.buttons["Mine"], "Mine"); pause()
        app.swipeLeft(); pause(); snap("07 side closed by swipe")
        app.swipeRight(); pause(); XCTAssertTrue(el("newChat").isHittable, "a swipe opens the list")
    }
    func test2Chat() {
        start(theme: "light")
        see(label("Model: qwen4-35b"), "the loaded model"); pause(1); snap("10 welcome light")
        say("Please think, then write a rate limiter")
        see(words("Please think, then write a rate limiter"), "the message as typed")
        pause(1.2); snap("11 thinking"); pause(2.6); snap("12 writing")
        idle(); pause(1.2); snap("13 done")
        // The buttons in a reply that was just written, which iOS once took to be as big as the reply.
        let copy = app.buttons["Copy code"].firstMatch
        for (e, what) in [(el("thinking"), "Thinking"), (copy, "Copy")] { print("FRAME \(what) \(e.exists ? "\(e.frame)" : "none")"); XCTAssertLessThan(e.exists ? e.frame.height : 999, 60, "the size of \(what)") }
        if bring(copy, "Copy") { copy.tap() }
        see(app.buttons["Copied"].firstMatch, "Copied", 10); snap("13b copied")
        app.swipeDown(velocity: .fast); app.swipeDown(velocity: .fast); pause(); snap("14 scrolled up")
        tap(el("latest"), "Latest"); pause(1)
        tap(el("thinking"), "Thinking"); see(el("longText"), "the thoughts"); pause(1.2); snap("15 thinking open")
        tap(el("thinking"), "Thinking"); pause(1); XCTAssertFalse(el("longText").exists, "the thoughts close again")
        say("Now write slowly")
        see(el("live"), "the live line"); pause(1.5); snap("16 live")
        type("How fast does it refill?"); pause(0.3); snap("17 aside button")
        tap(el("aside"), "aside button"); see(label("It refills at"), "side answer", 60); pause(1.5); snap("18 side answer")
        tap(el("send"), "stop"); idle(); pause(); snap("19 stopped")
        for _ in 0..<8 where shown(app.buttons.matching(identifier: "rewind")) == nil { app.swipeDown() }
        if let b = shown(app.buttons.matching(identifier: "rewind")) { b.tap() } else { XCTFail("no rewind button") }
        see(el("undo"), "Undo"); pause(); snap("20 rewound")
        tap(el("undo"), "Undo"); pause(1); XCTAssertFalse(el("undo").exists); snap("21 restored")
    }
    func test3Codepad() {
        start()
        see(label("Model: qwen4-35b"), "the loaded model")
        tap(el("chats"), "chats"); tap(el("newCodepad"), "Codepad"); see(el("pick-Folder"), "session sheet"); pause(1); snap("30 new session")
        tap(el("pick-Folder"), "Folder"); pause(); snap("31 folders open"); tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'demo' AND NOT (identifier BEGINSWITH 'chat-')")).firstMatch, "demo"); pause()
        tap(el("start"), "Start"); see(label("Codepad on"), "session"); pause(1); snap("32 session")
        say("Add a rate limiter")
        pause(2.5); snap("33 working")
        see(el("allow"), "approval card", 90); pause(); snap("34 approval")
        film("allow"); tap(el("allow"), "Allow"); pause(2); snap("35 allowed")
        idle(120); pause(1); snap("36 done")
        tap(el("replyStart"), "Start of reply"); pause(1.5); atTop("Add a rate limiter"); snap("36b start of reply")
        reach(app.buttons.matching(identifier: "step"), "a step")?.tap(); see(el("longText"), "the step's output"); pause(); snap("37 step open")
        tap(el("latest"), "Latest"); pause(1)
        for _ in 0..<6 where !inside(still(el("mode"))) { app.swipeDown(velocity: .fast) }
        tap(el("mode"), "mode"); pause(); snap("38 mode menu")
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Plan,'")).firstMatch, "Plan"); pause(1); snap("39 plan")
    }
    // A question from Codepad and its finished plan: picked, typed, sent back and approved.
    func testICards() {
        start()
        open("Cards")
        let options = app.buttons.matching(identifier: "option"), answered = app.descendants(matching: .any).matching(identifier: "answered")
        say("Ask a question"); see(el("option"), "the question", 60); pause(); snap("90 question")
        XCTAssertEqual(options.count, 3, "three choices"); XCTAssertFalse(el("sendAnswer").isEnabled, "nothing picked yet"); see(label("Waiting for your answer"), "what it waits for")
        tap(options.element(boundBy: 1), "Red"); tap(options.element(boundBy: 2), "Green"); pause(); snap("91 picked")
        XCTAssertTrue(options.element(boundBy: 2).isSelected, "the pick is marked"); XCTAssertFalse(options.element(boundBy: 1).isSelected, "only one")
        film("answer"); tap(el("sendAnswer"), "Send answer"); see(answered.firstMatch, "what became of it"); idle(60); see(words("Green"), "the answer stays"); snap("92 answered")
        // typed in the message box
        say("Ask a question"); see(el("option"), "the question again", 60); type("Purple please"); snap("93 typing the answer"); tap(el("queue"), "the button beside Stop"); idle(60)
        see(words("Purple please"), "your own words"); XCTAssertFalse(el("queueHead").exists, "it isn't a message that waits")
        say("Ask two questions"); see(el("option"), "two questions", 60); pause(); snap("94 two questions"); tap(el("skip"), "Skip"); idle(60); see(words("Skipped"), "skipped"); snap("95 skipped")
        // a plan
        say("Make a plan"); see(el("approve"), "the plan", 60); pause(); snap("96 plan"); see(words("Create"), "its text")
        tap(el("changePlan"), "Ask for changes"); pause(); el("input").typeText("Use French"); pause(); snap("97 what to change"); tap(el("queue"), "the button beside Stop"); idle(60)
        see(words("Changes to the plan: Use French"), "what you asked for")
        say("Make a plan"); see(el("approveEdits"), "the plan again", 60); tap(el("approveEdits"), "Approve and allow file changes"); idle(60); see(words("Plan approved, file changes allowed"), "approved"); pause(); snap("98 approved")
        // still there when the chat is opened again
        app.terminate(); start(); open("Cards"); see(words("Plan approved"), "the plan's outcome"); snap("99 opened again")
    }
    func testJChecklist() {
        start()
        open("Cards")
        say("Work through a checklist"); see(el("checklist"), "the checklist", 60); see(words("Writing the fix"), "the step it's on", 60); snap("100 checklist")
        XCTAssertEqual(app.descendants(matching: .any).matching(identifier: "todo").count, 3, "three steps"); XCTAssertFalse(words("Checklist: update").exists, "changes to it aren't listed one by one")
        idle(60); see(words("3 of 3 done"), "all done"); pause(1); XCTAssertFalse(el("todo").exists, "it folds when everything is done"); snap("101 all done")
        tap(el("checklist"), "the folded checklist"); see(el("todo"), "its steps"); pause(); snap("102 open again")
        say("Leave a step open"); see(words("It still has to be checked"), "the reply", 60); idle(60); see(words("1 of 2 done"), "a step left open"); snap("102b left open")
        say("Finish the step"); see(words("It is checked"), "the next reply", 60); idle(60); see(words("2 of 2 done"), "the earlier card follows"); XCTAssertFalse(words("1 of 2 done").exists, "nothing says it's open"); snap("102c the earlier card follows")
    }
    // The status line says what the model is reading.
    func testPReading() {
        start()
        open("Cards")
        say("Tell me what you read")
        for t in ["Reading your message", "Reading server.js", "Reading the command's output", "Looking at the pictures", "Reading the error message", "Reading the conversation"] { see(label(t), t, 40); if t.hasPrefix("Looking") { snap("140 looking at pictures") } }
        idle(60); see(label("Look at pictures of \"red panda\""), "the picture step in plain words"); snap("141 what it read")
    }
    // Trying a page in the browser: asked once, steps in plain words, and the screenshot; and a file in a chat.
    func testKBrowser() {
        start()
        open("With a file"); see(label("notes.txt"), "the file"); snap("103 file in a chat")
        open("Cards")
        say("Try it in the browser"); see(words("Use the browser for this?"), "the approval", 60); see(label("Read uploads/brief.docx"), "a document it read"); snap("104 browser")
        see(label("Allow the browser this session"), "for all of it"); tap(el("always"), "Allow the browser"); idle(60)
        see(label("Browser: type \"Ada\" in Name box"), "a step in plain words"); tap(label("Browser: take a screenshot"), "the screenshot step")
        if see(el("shot"), "the picture") { let f = el("shot").frame; XCTAssertGreaterThan(f.width, 200); XCTAssertEqual(f.width / f.height, 1.6, accuracy: 0.05, "its own shape") }
        snap("105 screenshot")
        app.terminate(); start(); open("Cards"); tap(label("Browser: take a screenshot"), "the step, opened again"); see(el("shot"), "the picture again", 30)
    }
    // The header of a long code block stays at the top while you scroll through it, with its file and Copy.
    func testLCodeHeader() {
        start()
        open("Three files"); see(label("Those are the three files."), "the end of the reply"); pause(1); snap("110 the last file")
        let heads = app.descendants(matching: .any).matching(identifier: "codeFile"), bar = el("chats").frame.maxY
        // The header that's at the top of the conversation, if one is.
        func pinned() -> XCUIElement? { heads.allElementsBoundByIndex.first { $0.exists && $0.frame.minY > bar - 6 && $0.frame.minY < bar + 34 } }
        func drag(_ from: Double, _ to: Double) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: from)).press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: to)), withVelocity: .default, thenHoldForDuration: 0.1); pause(0.5)
        }
        tap(el("replyStart"), "Start of reply"); pause(2); atTop("Show me the three files, fast"); snap("111 top"); XCTAssertNil(pinned(), "nothing sticks above the first file")
        var seen: [String] = [], ys: [CGFloat] = [], shots = 0
        for _ in 0..<26 {
            drag(0.72, 0.32)
            if let h = pinned() {
                if seen.last != h.label { seen.append(h.label); shots = 0 }
                ys.append(h.frame.minY); shots += 1
                if shots == 3 {
                    film("header"); snap("112 \(seen.count) \(h.label.split(separator: "/").last ?? "")")
                    if el("replyStart").exists { XCTAssertGreaterThan(el("replyStart").frame.minY, h.frame.maxY, "Start of reply is below the header") }
                    // Copy, where it's drawn: at the right end of the header.
                    app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: app.frame.width - 50, dy: h.frame.midY)).tap()
                    see(app.buttons["Copied"].firstMatch, "Copied", 10); snap("113 \(seen.count) copied")
                }
            }
            if seen.count == 3, !el("latest").exists { break }
        }
        print("HEADERS \(seen) at \(Set(ys.map { $0.rounded() }).sorted()) below \(bar)")
        XCTAssertEqual(seen, ["pipeline.py", "src/components/settings/panels/SettingsPanelContainer.css", "src/state.js"], "each file has its header at the top in turn")
    }
    // A picture in a reply that takes a while and fails at first still arrives, and opens large.
    func testNPictures() {
        start()
        say("Draw me a wallpaper"); see(el("pictureLoading"), "a picture on its way", 60); snap("120 on its way"); idle()
        let all = app.descendants(matching: .any).matching(identifier: "picture")
        see(app.buttons["A custom wallpaper"].firstMatch, "the slow picture", 60)
        let first = app.buttons["A custom wallpaper"].firstMatch
        XCTAssertEqual(first.frame.width / first.frame.height, 960.0 / 540, accuracy: 0.05, "its own shape")
        see(el("pictureFailed"), "the one that isn't there"); snap("121 one arrived, one failed")
        tap(el("pictureFailed"), "Try again"); see(app.buttons["A second picture"].firstMatch, "the second picture", 30); XCTAssertEqual(all.count, 2)
        // At its left side: "Start of reply" and "Latest" float over the middle.
        func press(_ e: XCUIElement) { e.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.3)).tap() }
        if el("replyStart").exists { el("replyStart").tap(); pause(2) }
        press(first); see(el("pictureLarge"), "the picture, large"); pause(1); snap("122 large"); XCTAssertFalse(el("pictureLink").exists, "it only links to itself")
        el("pictureLarge").doubleTap(); pause(1); snap("123 zoomed"); el("pictureLarge").doubleTap(); pause(1)
        tap(el("pictureSave"), "Save")
        let home = XCUIApplication(bundleIdentifier: "com.apple.springboard"), yes = home.buttons.matching(NSPredicate(format: "label IN {'Allow', 'OK', 'Allow Full Access'}")).firstMatch
        if yes.waitForExistence(timeout: 20) { snap("124 may it save"); yes.tap() }
        see(app.buttons["Saved"].firstMatch, "Saved", 30); snap("125 saved")
        tap(el("pictureShare"), "Share")
        // The first share sheet on a new simulator takes its time.
        let sheet = app.descendants(matching: .any).matching(NSPredicate(format: "identifier IN {'ActivityListView', 'UIActivityContentView'} OR label IN {'Save Image', 'AirDrop'}")).firstMatch
        see(sheet, "the share sheet", 45); pause(2); snap("126 share")
        app.terminate(); start(["TEST_FRESH": "0"]); open("Draw me a wallpaper"); see(app.buttons["A second picture"].firstMatch, "the pictures, opened again", 40)
        if bring(app.buttons["A second picture"].firstMatch, "the second picture") { press(app.buttons["A second picture"].firstMatch) }; see(el("pictureLink"), "Open link"); snap("127 with a link")
        tap(el("pictureClose"), "Close"); pause(1); XCTAssertFalse(el("pictureLarge").exists, "closed")
    }
    // Files in the project's folder that a reply links to.
    func testOFiles() {
        start()
        see(label("Model: qwen4-35b"), "the loaded model")
        tap(el("chats"), "chats"); tap(el("newCodepad"), "Codepad"); see(el("pick-Folder"), "session sheet"); pause(1)
        tap(el("pick-Folder"), "Folder"); pause(); tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'demo' AND NOT (identifier BEGINSWITH 'chat-')")).firstMatch, "demo"); pause()
        tap(el("start"), "Start"); see(label("Codepad on"), "session")
        say("Now link the files"); see(app.buttons["The wallpaper"].firstMatch, "the picture in the reply", 60); idle(); pause(1); snap("130 links")
        func link(_ name: String) { reach(app.links.matching(NSPredicate(format: "label == %@", name)), name)?.tap() }
        func words(_ id: String, _ part: String) { if see(el(id), part) { XCTAssertTrue(el(id).label.contains(part), "\(el(id).label) instead of \(part)") } }
        link("PNG wallpaper"); see(el("pictureLarge"), "the PNG"); pause(1); snap("131 png"); tap(el("pictureClose"), "Close"); pause(1)
        link("Drawing source"); see(el("pictureShare"), "the SVG")
        let drawn = expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: el("pictureShare"))
        if XCTWaiter().wait(for: [drawn], timeout: 60) != .completed { XCTFail("the SVG wasn't drawn") }
        pause(1); snap("132 svg"); tap(el("pictureClose"), "Close"); pause(1)
        link("The limiter"); see(el("fileCode"), "the code"); see(label("The limiter"), "its text"); pause(1); snap("133 code")
        tap(el("fileShare"), "Share")
        let sheet = app.descendants(matching: .any).matching(NSPredicate(format: "identifier IN {'ActivityListView', 'UIActivityContentView'} OR label IN {'Save to Files', 'AirDrop'}")).firstMatch
        see(sheet, "the share sheet", 45); pause(2); snap("134 share")
        let shut = app.buttons.matching(NSPredicate(format: "identifier == 'header.closeButton' OR label == 'Close'")).firstMatch
        if shut.exists { shut.tap() } else { app.swipeDown(velocity: .fast) }
        pause(1); if el("fileDone").exists { el("fileDone").tap() }; pause(1)
        link("Notes"); see(el("fileNotes"), "the notes"); pause(1); snap("135 notes")
        tap(app.links["server.js"].firstMatch, "a link in the notes"); see(el("fileCode"), "the code from the notes"); pause(1); snap("136 from the notes")
        app.buttons.matching(identifier: "fileDone").allElementsBoundByIndex.last?.tap(); pause(1); tap(el("fileDone"), "Done"); pause(1)
        link("Report 2026"); see(el("filePages"), "the report"); pause(2); snap("137 pdf"); tap(el("fileDone"), "Done"); pause(1)
        link("Old file"); words("fileWords", "isn't in the project's folder"); snap("138 gone"); tap(el("fileDone"), "Done"); pause(1)
        link("Elsewhere"); words("fileWords", "outside this conversation"); tap(el("fileDone"), "Done"); pause(1)
        link("Settings"); words("fileWords", "may contain secrets"); tap(el("fileDone"), "Done"); pause(1)
        reach(app.buttons.matching(NSPredicate(format: "label == 'The wallpaper'")), "the picture")?.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.5)).tap()
        see(el("pictureLarge"), "it, large"); pause(1); snap("139 large"); tap(el("pictureClose"), "Close")
        pause(1)
        // A model that writes full paths: they're shown short, and open.
        say("Tell me where the file is"); see(el("allow"), "the approval", 60); snap("140 approval"); tap(el("allow"), "Allow"); idle(); pause(1); snap("141 where it is")
        link("drawing.svg"); see(el("pictureLarge"), "the drawing"); tap(el("pictureClose"), "Close"); pause(1)
        let full = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'llm-standin' AND NOT (label CONTAINS 'open(r')"))
        XCTAssertEqual(full.count, 0, full.firstMatch.exists ? full.firstMatch.label : "")
        // The same when it's opened again, coming from no session and from one in another folder.
        let list = ask("/api/chats")["chats"] as? [[String: Any]] ?? [], mine = list.filter { $0["kind"] as? String == "code" }.max { ($0["updatedAt"] as? Double ?? 0) < ($1["updatedAt"] as? Double ?? 0) }
        guard let title = mine?["title"] as? String else { return XCTFail("the session isn't in the list") }
        func opened(_ from: String) {
            open(title); see(app.links["drawing.svg"].firstMatch, "the file's link, opened from \(from)"); pause(1); snap("142 opened from \(from)")
            XCTAssertEqual(full.count, 0, "from \(from): " + (full.firstMatch.exists ? full.firstMatch.label : ""))
        }
        app.terminate(); start(); opened("nothing")
        open("Elsewhere"); see(label("Nothing to change here"), "the other session"); opened("another folder")
    }
    func test4Sheets() {
        start()
        see(label("Model: qwen4-35b"), "the loaded model")
        tap(el("settings"), "settings"); see(el("url"), "settings sheet"); pause(1); snap("40 settings")
        let second = el("pick-Secondary model")
        down(to: second, "the secondary model"); second.tap(); pause(); snap("42 secondary model"); second.tap(); pause()
        down(to: el("test"), "Test connection"); el("test").tap(); see(label("Connected as Sam"), "test result"); pause(); snap("41 settings end")
        app.buttons["Cancel"].firstMatch.tap(); pause()
        tap(el("notes"), "notes"); see(el("notesText"), "notes sheet"); pause(1); snap("43 notes")
        for want in ["Off", "On"] { tap(el("allowEdits"), "the checkbox in the notes"); pause(0.5); XCTAssertEqual(el("allowEdits").value as? String, want, "it switches") }
        el("notesText").tap(); el("notesText").typeText("- Written by the test\n"); tap(el("saveNotes"), "Save"); see(label("Saved."), "saved"); snap("44 notes saved")
        tap(el("closeNotes"), "Close"); pause()
        tap(el("input"), "message box"); el("input").typeText("/"); pause(); snap("45 commands")
        el("input").typeText("help"); tap(el("send"), "send"); pause(); snap("46 help")
        tap(el("project"), "project"); tap(label("New project…"), "New project"); see(el("projectName"), "project sheet"); pause(); snap("47 new project")
        let name = "Test \(Int.random(in: 100...999))"
        el("projectName").tap(); el("projectName").typeText(name); tap(el("create"), "Create")
        let e = expectation(for: NSPredicate(format: "label CONTAINS %@", name), evaluatedWith: el("project"))
        if XCTWaiter().wait(for: [e], timeout: 40) != .completed { XCTFail("the new project isn't the current one") }
        pause(1); snap("48 project made")
    }
    func test5LongChatAndList() {
        start()
        see(label("Model: qwen4-35b"), "the loaded model")
        open("Long chat"); see(label("Want me to add it"), "the end of the chat"); XCTAssertFalse(el("latest").exists, "opens at its end"); snap("50 long chat")
        measure(metrics: [XCTOSSignpostMetric.scrollDecelerationMetric]) { for _ in 0..<3 { app.swipeDown(velocity: .fast) }; for _ in 0..<3 { app.swipeUp(velocity: .fast) } }
        snap("51 after scrolling")
        tap(el("compact"), "Compact"); see(el("runCompact"), "compact sheet"); pause(); snap("52 compact")
        film("compact"); tap(el("runCompact"), "Compact now"); see(label("Context compacted"), "summary", 40); pause(1.5); snap("53 compacted"); XCTAssertFalse(el("latest").exists, "stays at the end")
        tap(label("Context compacted"), "summary"); pause(); snap("54 summary open")
        tap(el("chats"), "chats"); el("chat-Long chat").press(forDuration: 1.1); pause(); snap("55 chat menu")
        tap(app.buttons["Rename"].firstMatch, "Rename"); see(el("askField"), "rename card"); pause(); snap("56 rename")
        el("askField").typeText(" two"); tap(el("askOK"), "Rename"); see(el("chat-Long chat two"), "the new name"); snap("57 renamed")
        el("chat-Long chat two").press(forDuration: 1.1); tap(app.buttons["Delete"].firstMatch, "Delete"); see(label("Delete this chat?"), "delete card"); pause(); snap("58 delete")
        tap(el("askOK"), "Delete"); pause(1); XCTAssertFalse(el("chat-Long chat two").exists); snap("59 deleted")
    }
    func test6ModelSwitch() {
        start()
        if label("Model: nano").waitForExistence(timeout: 6) { // the first try was cut off after switching
            tap(el("model"), "model"); tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'qwen4-35b'")).firstMatch, "qwen4-35b")
        }
        see(label("Model: qwen4-35b"), "the loaded model", 60)
        open("Rate limiter"); see(label("Want me to add it"), "the chat"); snap("60 chat")
        // How much it thinks: the next message asks the model for the level picked.
        tap(el("model"), "model"); tap(app.buttons["Low"], "Low"); pause(1); XCTAssertTrue(app.buttons["Low"].isSelected, "low is picked"); snap("60b thinking")
        label("Close menu").tap(); pause(); say("how hard do you think"); see(label("Asked for: low"), "the level reached the model", 30); idle(30)
        tap(el("model"), "model"); tap(app.buttons["Extra high"], "Extra high"); pause(1); XCTAssertTrue(app.buttons["Extra high"].isSelected, "back to the usual one"); label("Close menu").tap(); pause()
        tap(el("model"), "model"); tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'nano'")).firstMatch, "nano"); see(label("Model switched to nano"), "switch line"); pause(1); snap("61 switched")
        say("And a short answer"); pause(1.5); snap("62 loading"); idle(60); pause(); snap("63 answered")
        // It's the model of every conversation now, until another one is picked.
        open("Long chat"); see(label("Model: nano"), "the same model in another chat"); snap("64 other chat")
        tap(el("model"), "model"); XCTAssertEqual(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Default'")).count, 0, "no default model in the menu"); snap("65 menu")
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'qwen4-35b'")).firstMatch, "qwen4-35b"); see(label("Model switched to qwen4-35b, for all conversations"), "switched back"); see(label("Model: qwen4-35b"), "it loads by itself", 60); snap("66 switched back")
    }
    // The PC is asleep when the app opens, and drops out during a reply.
    func test7Unreachable() {
        way("down")
        start(["TEST_BRIDGE": "http://127.0.0.1:8890"])
        see(label("PC unreachable"), "PC unreachable"); snap("80 unreachable")
        say("Now write slowly"); see(el("notice"), "why it wasn't sent"); snap("81 not sent")
        XCTAssertEqual(el("input").value as? String, "Now write slowly", "the text stays")
        way("up"); see(label("Model: qwen4-35b"), "the model, without doing anything", 60); pause(1); snap("82 connected")
        tap(el("send"), "send"); see(el("live"), "the live line"); pause(3); snap("83 writing")
        way("down"); pause(6); snap("84 cut off")
        way("up"); idle(180); pause(1); snap("85 caught up")
        XCTAssertFalse(label("PC unreachable").exists, "connected again")
        app.terminate(); way("down")
        start(["TEST_BRIDGE": "http://127.0.0.1:8890", "TEST_FRESH": "0"])
        see(label("PC unreachable"), "PC unreachable"); way("up")
        let e = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: el("greeting"))
        if XCTWaiter().wait(for: [e], timeout: 60) != .completed { XCTFail("the chat that was open last didn't come back") }
        pause(1.5); snap("86 same chat again")
    }
    // The PC sleeps (bridge/sleep.js). The open app only says so; sending wakes it, and so does opening the app.
    func testHAsleep() {
        way("up")
        start(["TEST_BRIDGE": "http://127.0.0.1:8890"])
        see(label("Model: qwen4-35b"), "connected", 60)
        way("nap"); see(label("PC asleep"), "PC asleep", 60); pause(8)
        XCTAssertTrue(label("PC asleep").exists, "an open app alone doesn't wake it"); snap("87 asleep")
        tap(el("settings"), "settings"); see(el("url"), "settings sheet"); tap(el("save"), "Save"); pause(4)
        XCTAssertFalse(el("url").exists, "the settings close"); XCTAssertFalse(label("Waking up the PC").exists, "saving the settings doesn't wake it")
        XCTAssertTrue(label("PC asleep").exists, "still asleep after saving the settings"); snap("87b saved")
        say("Now write slowly"); see(label("Waking up the PC"), "waking up"); snap("88 waking")
        see(el("live"), "the message goes out by itself", 90); snap("89 writing"); idle(180)
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label == 'Now write slowly'")).count <= 1, true, "sent once")
        app.terminate(); way("nap")
        start(["TEST_BRIDGE": "http://127.0.0.1:8890", "TEST_FRESH": "0"])
        see(label("Waking up the PC"), "opening the app wakes it"); snap("89b opening")
        let e = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: el("greeting"))
        if XCTWaiter().wait(for: [e], timeout: 90) != .completed { XCTFail("the chat that was open last didn't come back") }
        XCTAssertFalse(label("PC asleep").exists, "awake"); pause(1.5); snap("89c same chat again")
    }
    // Letters typed while a reply is being written all stay, from the first one on.
    func test8Typing() {
        start()
        say("Now write slowly"); see(el("live"), "the live line")
        for i in 0..<8 {
            let t = i % 2 == 0 ? "How fast does it refill?" : "What about bursts?"
            type(t)
            el("input").typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: t.count))
            for _ in 0..<12 where !((el("input").value as? String) ?? "").isEmpty { pause(0.4) }
            XCTAssertEqual(el("input").value as? String ?? "", "", "the text is deleted (round \(i + 1))")
            print("TYPED round \(i + 1), still writing: \(el("live").exists)")
        }
        snap("90 typed")
    }
    // The way back to where a long reply starts: when it's done, while it's written, and past hundreds of steps.
    func testAReplyStart() {
        start()
        see(label("Model: qwen4-35b"), "the loaded model"); XCTAssertFalse(el("replyStart").exists, "nothing to go back to yet")
        say("Fast showcase please"); pause(1); idle()
        tap(el("replyStart"), "Start of reply"); pause(1.5); atTop("Fast showcase please"); snap("70 start of reply")
        XCTAssertFalse(el("replyStart").exists, "gone once you're there")
        tap(el("latest"), "Latest"); pause(1.5); see(el("replyStart"), "Start of reply at the end")
        say("Now write slowly"); see(el("live"), "the live line"); pause(1)
        XCTAssertFalse(el("replyStart").exists, "hidden while the new message is on screen")
        see(el("replyStart"), "the button once the reply is longer than the screen", 90)
        film("reply-start"); tap(el("replyStart"), "Start of reply"); pause(1.5); atTop("Now write slowly"); snap("71 while writing")
        let y = still(words("Now write slowly"))?.minY ?? 0; pause(3)
        XCTAssertEqual(still(words("Now write slowly"))?.minY ?? -1, y, accuracy: 1, "it stays there while more is written")
        XCTAssertTrue(el("live").exists, "still writing")
        tap(el("latest"), "Latest"); pause(1.5); snap("72 back at the end")
        open("Long chat"); pause(1)
        tap(el("replyStart"), "Start of reply"); pause(1.5); atTop("Fast showcase number 12"); snap("73 long chat")
        open("Many steps")
        see(label("All 240 parts are done"), "the end of the session"); pause(1)
        film("many-steps"); tap(el("replyStart"), "Start of reply"); pause(2.5); atTop("Take many steps"); snap("74 past many steps")
        tap(el("latest"), "Latest"); pause(2); see(label("All 240 parts are done"), "the end again"); snap("75 end of many steps")
    }
    // A 10 MB session opens quickly, and what stays folded is there when it's opened.
    func testGHuge() {
        start()
        see(label("Model: qwen4-35b"), "the loaded model")
        tap(el("chats"), "chats"); bring(el("chat-Huge session"), "Huge session"); film("huge")
        let t = Date(); el("chat-Huge session").tap(); see(words("The huge session ends here"), "the end of the session", 60)
        print("HUGE opened after \(String(format: "%.1f", Date().timeIntervalSince(t))) s"); pause(1); snap("h1 huge session"); XCTAssertFalse(el("latest").exists, "opens at its end")
        // Older replies above the screen have such a button too.
        let thinking = app.buttons.matching(identifier: "thinking")
        guard let open = shown(thinking) else { snap("no thinking"); return XCTFail("no Thinking on the screen") }
        XCTAssertTrue(open.label.contains("Thinking (12)"), "all its parts are counted: \(open.label)")
        open.tap(); see(el("longText"), "its thinking"); pause(1.5); snap("h2 its thinking")
        let thoughts = el("longText").value as? String ?? ""; XCTAssertTrue(thoughts.count > 3000 && !thoughts.contains("Loading…"), "the thinking is there: \(thoughts.prefix(40))")
        guard let close = shown(thinking) else { snap("no thinking"); return XCTFail("the button left the screen") }
        close.tap(); pause(1); XCTAssertFalse(el("longText").exists, "it closes again")
        guard let s = reach(app.buttons.matching(identifier: "step"), "a step") else { return }
        s.tap(); see(el("longText"), "the step's output"); pause(1.5); snap("h3 a step's output")
        let out = el("longText").value as? String ?? ""; XCTAssertTrue(out.hasPrefix("Output of 160.") && out.hasSuffix("END"), "all of its output: \(out.prefix(40))")
        for _ in 0..<6 { app.swipeDown(velocity: .fast) }; pause(1); snap("h4 further up"); XCTAssertTrue(el("latest").exists, "it scrolls up through the older part")
    }
    // Both buttons also work while the page is still moving from a swipe. "stops" counts the moving pages
    // they stopped, so a tap that came too late doesn't count as a pass.
    func testCJumpWhileMoving() {
        func stops(_ id: String) -> Int { Int(el(id).value as? String ?? "") ?? -1 }
        func press(_ f: CGRect) { app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: f.midX, dy: f.midY)).tap() }
        start()
        see(label("Model: qwen4-35b"), "the loaded model")
        open("Many steps"); see(label("All 240 parts are done"), "the end of the session"); pause(1)
        tap(el("replyStart"), "Start of reply"); pause(2.5); atTop("Take many steps")
        guard let down = still(el("latest")) else { return XCTFail("no Latest") }
        var caught = false
        for i in 1...4 where !caught {
            let first = stops("latest")
            film("latest-moving-\(i)"); app.swipeUp(velocity: XCUIGestureVelocity(5000)); press(down); pause(2.5)
            see(label("All 240 parts are done"), "the end"); XCTAssertFalse(el("latest").exists, "Latest goes all the way to the end"); snap("8\(i)a latest while moving")
            guard let up = still(el("replyStart")) else { return XCTFail("no Start of reply") }
            let second = stops("replyStart")
            film("start-moving-\(i)"); app.swipeDown(velocity: XCUIGestureVelocity(5000)); press(up); pause(2.5)
            atTop("Take many steps"); snap("8\(i)b start while moving")
            let third = stops("latest")
            print("STOPS \(first) \(second) \(third)")
            caught = first >= 0 && second > first && third > second
        }
        XCTAssertTrue(caught, "no tap came while the page was moving")
    }
    // Messages written during a reply wait for it, one can be sent right away, and "Try again" keeps both answers.
    func testBQueue() {
        start()
        if label("Model: nano").waitForExistence(timeout: 6) { pickModel("qwen4-35b") } // the first try was cut off
        see(label("Model: qwen4-35b"), "the loaded model", 60)
        say("Now write slowly"); see(el("live"), "the live line"); pause(1)
        type("First in line"); pause(); snap("76 writing during a reply"); film("queue"); tap(el("queue"), "the button beside Stop")
        see(words("Sent when this reply is done"), "the queue"); snap("77 one waits")
        type("Second in line"); tap(el("queue"), "the button beside Stop"); see(words("2 messages"), "both wait")
        tap(app.buttons.matching(identifier: "editQueued").element(boundBy: 1), "Edit"); pause()
        XCTAssertEqual(el("input").value as? String, "Second in line", "its text is back in the box")
        tap(el("queue"), "the button beside Stop"); see(words("2 messages"), "both wait again"); snap("78 two wait")
        film("send-now"); tap(app.buttons.matching(identifier: "sendNow").element(boundBy: 1), "Send now")
        gone(el("queueHead"), "the queue", 60); idle(60); pause(1); snap("79 all sent")
        let a = words("Second in line"), b = words("First in line")
        if see(a, "the one sent now"), see(b, "the other one") { XCTAssertLessThan(a.frame.minY, b.frame.minY, "the one sent now went first") }
        tap(el("again"), "Try again"); see(words("2 / 2"), "a second answer", 60); idle(); snap("79b tried again")
        tap(el("earlier"), "Earlier answer"); see(words("1 / 2"), "the first answer again")
        tap(el("againWith"), "another model"); pause(); snap("79c other models")
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Try again with nano'")).firstMatch, "nano")
        see(words("3 / 3"), "a third answer", 90); idle(); see(label("Model: nano"), "it's the model in use"); pause(1); snap("79d by nano")
        // Stop holds the queue until you decide.
        say("Now write slowly"); see(el("live"), "the live line"); type("Not yet"); tap(el("queue"), "the button beside Stop"); see(words("Sent when this reply is done"), "the queue")
        tap(el("send"), "Stop"); see(words("Not sent"), "it waits for you"); snap("79e on hold")
        tap(el("removeQueued"), "Remove"); gone(el("queueHead"), "the queue", 20)
        pickModel("qwen4-35b"); see(label("Model: qwen4-35b"), "the first model again", 60)
    }
    private func pickModel(_ id: String) {
        tap(el("model"), "model"); tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", id)).firstMatch, id)
    }
    // The folder menu takes every tap, also when it's opened again while the last one is still closing.
    func testDFolderMenuAgain() {
        start()
        see(label("Model: qwen4-35b"), "the loaded model")
        let menu = label("New project…")
        func press(_ f: CGRect) { app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: f.midX, dy: f.midY)).tap() }
        func row(_ s: String) -> CGRect { app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND identifier != 'project' AND NOT (identifier BEGINSWITH 'chat-')", s)).firstMatch.frame }
        func now(_ s: String, _ when: String) {
            let e = expectation(for: NSPredicate(format: "label == %@", s), evaluatedWith: el("project"))
            if XCTWaiter().wait(for: [e], timeout: 6) == .completed { return }
            snap("not switched " + when); XCTFail("\(s) wasn't opened \(when), it's \(el("project").label)")
            if menu.exists { label("Close menu").tap(); pause(1) }
        }
        guard let at = still(el("project")) else { return XCTFail("no folder button") }
        press(at); see(menu, "the folder menu"); pause(1); snap("90 folders")
        let demo = row("demo"), weather = row("Weather App"), general = row("General Chats"), beside = CGRect(x: at.midX, y: menu.frame.maxY + 90, width: 1, height: 1)
        press(beside); pause(1); XCTAssertFalse(menu.exists, "a tap beside it closes it")
        func reopen() { pause(0.6); if !menu.waitForExistence(timeout: 5) { press(at); see(menu, "the folder menu"); pause(0.4) } } // the tap came before it was closing; a chat with formulas can take a few seconds to draw first
        for (i, wait) in [0, 0, 0, 0, 0.2, 0.4, 0.8, 1.5].enumerated() {
            press(at); reopen(); if i == 0 { film("folders") }
            press(demo); if wait > 0 { pause(wait) }
            press(at); reopen(); press(weather); now("Project: Weather App", "right after another (\(i))")
            press(at); reopen(); press(beside); if wait > 0 { pause(wait) }
            press(at); reopen(); press(general); now("General Chats", "after closing the menu (\(i))")
        }
        print("KEPT \(el("project").value as? String ?? "?")"); snap("91 folders after")
    }
    // The sign-in screen: a name that's in use, the owner's token, and a new person with the invite link, who
    // uses Codepad in a project of their own, signs out and comes back with just the name.
    func testESignIn() {
        let mia = "Mia\(Int.random(in: 1000...9999))", link = "https://wesleyhuhuhu.github.io/Notepad/#invite=\(ask("/api/status")["invite"] as? String ?? "?")"
        start(["TEST_TOKEN": ""])
        see(el("name"), "the sign-in screen"); pause(1.5); snap("a0 sign in"); XCTAssertFalse(el("project").exists, "nothing else is there")
        fill("name", "Sam"); film("in-use"); goOn()
        see(words("“Sam” is already in use. Try adding your last name."), "the name is in use"); pause(); snap("a1 in use")
        tap(el("myName"), "This is my name"); see(el("signInToken"), "the token field"); pause(); snap("a2 token")
        fill("signInToken", "test-login-only"); goOn(); signedIn(as: "Sam"); snap("a3 signed in with the token")
        XCTAssertFalse(el("signOut").exists, "only people with just a name have Sign out")

        start(["TEST_TOKEN": "", "TEST_THEME": "light"])
        fill("name", mia); goOn(); see(words("Paste your invite link"), "it takes an invite")
        fill("invite", "zzzz"); goOn(); see(words("That invite link doesn't work"), "a wrong one"); pause(); snap("a4 wrong invite")
        fill("invite", "https://wesleyhuhuhu.github.io/Notepad/#bridge=http%3A%2F%2F127.0.0.1%3A8890&invite=test"); goOn(); see(label("Connect to a different PC?"), "the question about another PC"); pause(); snap("a4b another PC"); app.buttons.matching(NSPredicate(format: "label == 'Cancel'")).firstMatch.tap(); pause()
        XCTAssertTrue(el("signIn").exists, "not signed in there")
        fill("invite", link); film("sign-in"); goOn()
        see(label("You're signed in as \(mia)"), "the welcome"); pause(1); snap("a5 signed in with a name")
        signedIn(as: mia); see(el("signOut"), "Sign out"); XCTAssertFalse(el("viewAs").exists, "no one else's chats"); snap("a6 a guest's list")
        tap(el("newCodepad"), "Codepad"); see(words("It works in projects you made"), "what a guest can do"); see(label("There is no project yet"), "no projects of others"); pause(1); snap("a7 a guest's Codepad")
        tap(el("start"), "New project"); fill("projectName", mia + " App"); tap(el("create"), "Create"); pause(1.5)
        tap(el("start"), "Start"); see(label("Codepad on"), "the session"); say("Something short"); see(words("Nothing to change here"), "the answer", 60); idle(); snap("a8 a guest's session")
        tap(el("settings"), "settings"); see(el("copy-myLink"), "their sign-in link"); XCTAssertFalse(el("url").exists, "no address or token to look after"); XCTAssertFalse(el("copy-inviteLink").exists, "no invite link"); XCTAssertFalse(label("Secondary model").exists, "the second model isn't theirs to load"); pause(); snap("a9 a guest's settings")
        // It says so for only 1.6 s, which a slow Mac can miss.
        var copied = false
        for _ in 0..<4 where !copied { tap(el("copy-myLink"), "Copy"); copied = label("Copied").waitForExistence(timeout: 1.5) }
        XCTAssertTrue(copied, "it says Copied"); app.buttons["Cancel"].firstMatch.tap(); pause()

        tap(el("chats"), "chats"); tap(el("signOut"), "Sign out"); see(el("name"), "the sign-in screen again"); XCTAssertFalse(el("invite").exists, "the invite is remembered"); pause(); snap("b0 signed out")
        fill("name", mia.lowercased()); goOn(); signedIn(as: mia); see(label(mia + " App"), "their session is still there"); snap("b1 back again")
        app.terminate(); start(["TEST_TOKEN": "saved", "TEST_FRESH": "0"]); signedIn(as: mia)

        // The same name on another phone.
        start(["TEST_TOKEN": ""]); fill("name", mia); fill("invite", link); goOn(); see(words("“\(mia)” is already in use"), "someone else's name"); pause(); snap("b2 taken")
        fill("name", mia + " Chen"); goOn(); signedIn(as: mia + " Chen")
    }
    // The owner's side: everyone's conversations by person, the invite link, and what each person may do.
    func testFPeople() {
        let zoe = "Zoe\(Int.random(in: 1000...9999))", code = ask("/api/status")["invite"] as? String ?? "?"
        XCTAssertNotNil(ask("/api/sign-in", #"{"name":"Yan\#(Int.random(in: 1000...9999))","invite":"\#(code)"}"#)["token"], "someone new")
        guard let key = ask("/api/sign-in", #"{"name":"\#(zoe)","invite":"\#(code)"}"#)["token"] as? String else { return XCTFail("no token for \(zoe)") }
        start(); see(label("Model: qwen4-35b"), "the loaded model"); tap(el("chats"), "chats")
        tap(el("pick-Whose chats"), "whose chats"); pause(); snap("c0 whose chats"); film("everyone")
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Everyone'")).firstMatch, "Everyone")
        see(el("person-You"), "your group"); see(el("person-Alex"), "Alex's group"); pause(1); snap("c1 everyone by person")
        XCTAssertLessThan(el("person-You").frame.minY, el("person-Alex").frame.minY, "you come first")
        app.swipeLeft(); pause(); tap(el("settings"), "settings")
        down(to: el("copy-inviteLink"), "the invite link"); XCTAssertTrue(el("inviteLink").label.hasSuffix("#bridge=http%3A%2F%2F127.0.0.1%3A8899&invite=\(code)"), "the link: \(el("inviteLink").label)"); snap("c2 invite link")
        tap(el("replaceInvite"), "Replace"); see(label("Replace the invite link?"), "the question"); pause(); snap("c3 replace"); app.buttons.matching(NSPredicate(format: "label == 'Cancel'")).allElementsBoundByIndex.last { $0.isHittable }?.tap(); pause()
        XCTAssertEqual(ask("/api/status")["invite"] as? String, code, "not replaced after Cancel")
        let access = el("pick-Codepad access for " + zoe)
        down(to: access, "Codepad access"); snap("c4 people")
        tap(el("linkOf-" + zoe), "their sign-in link"); see(label("\(zoe)’s sign-in link"), "the card"); pause(); snap("c5 their link"); tap(el("askOK"), "Copy"); pause()
        access.tap(); pause(1.2); snap("c6 levels"); XCTAssertLessThan(app.buttons.matching(NSPredicate(format: "label BEGINSWITH \"Can't sign in\"")).firstMatch.frame.maxY, app.buttons["Save"].firstMatch.frame.minY, "every choice is in view"); tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'No Codepad'")).allElementsBoundByIndex.last ?? access, "No Codepad"); see(words("\(zoe): no Codepad"), "it's changed"); pause(); snap("c7 changed")
        // What that person has then.
        start(["TEST_TOKEN": key]); see(label("What are we working on?"), "the welcome"); pause(1); snap("c8 without Codepad")
        XCTAssertFalse(label("Work in a folder").exists, "no Codepad to start"); see(label("Improve my writing"), "another start")
        tap(el("chats"), "chats"); see(el("newChat"), "the list"); XCTAssertFalse(el("newCodepad").exists, "no Codepad button"); snap("c9 their list")
        _ = ask("/api/people", #"{"id":"\#(key.split(separator: "-")[1])","codepad":"blocked"}"#)
        start(["TEST_TOKEN": key]); see(words("That sign-in doesn't work anymore"), "blocked: back to signing in"); see(el("name"), "the sign-in screen"); snap("d0 blocked")
    }
    // What is read on one device is read on all of them.
    func testMReadMarks() {
        func chat(_ id: String) -> [String: Any] { (ask("/api/chats")["chats"] as? [[String: Any]] ?? []).first { $0["id"] as? String == id } ?? [:] }
        func done(_ c: [String: Any]) -> Double { (c["lastRun"] as? [String: Any])?["at"] as? Double ?? 0 }
        // A conversation of its own with a new reply, so a second try starts afresh.
        func make(_ text: String) -> (id: String, title: String) {
            let id = ask("/api/chats", "{}")["id"] as? String ?? ""
            _ = ask("/api/chats/\(id)/messages", "{\"content\":\"\(text) \(Int.random(in: 1000...9999))\"}")
            for _ in 0..<60 { if done(chat(id)) > 0 { break }; pause(1) }
            let c = chat(id)
            XCTAssertGreaterThan(done(c), c["read"] as? Double ?? .infinity, "a new reply, not read yet")
            return (id, c["title"] as? String ?? "?")
        }
        func becomes(_ title: String, _ want: String, _ what: String) {
            let e = expectation(for: NSPredicate { x, _ in ((x as? XCUIElement)?.value as? String ?? "") == want }, evaluatedWith: el("chat-" + title))
            if XCTWaiter().wait(for: [e], timeout: 60) != .completed { snap("not " + what); XCTFail("\(what): \(String(describing: el("chat-" + title).value))") }
        }
        let one = make("One fast reply"), two = make("Two fast replies")
        start(); see(label("Model: qwen4-35b"), "the loaded model"); tap(el("chats"), "chats"); see(el("chat-" + one.title), one.title); pause()
        becomes(one.title, "New reply", "green"); becomes(two.title, "New reply", "the other green, too"); snap("m0 two new replies")
        _ = ask("/api/chats/\(one.id)/read", "{\"at\":\(Int(done(chat(one.id))))}")
        becomes(one.title, "", "read on another device"); becomes(two.title, "New reply", "the other still green"); snap("m1 one read elsewhere")
        tap(el("chat-" + two.title), two.title)
        for _ in 0..<30 { let c = chat(two.id); if done(c) <= c["read"] as? Double ?? 0 { break }; pause(1) }
        let c = chat(two.id); XCTAssertLessThanOrEqual(done(c), c["read"] as? Double ?? 0, "the PC knows what was read here")
        start(); see(label("Model: qwen4-35b"), "the loaded model"); tap(el("chats"), "chats"); see(el("chat-" + two.title), two.title); becomes(two.title, "", "still read after signing in again"); snap("m2 signed in again")
        if el("pick-Whose chats").exists { tap(el("pick-Whose chats"), "whose chats"); pause() } // a menu, or a row of buttons when there are few
        tap(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Everyone'")).firstMatch, "Everyone")
        see(el("chat-Alex's trip"), "Alex's chat"); becomes("Alex's trip", "", "someone else's isn't green"); snap("m3 everyone")
    }
    // A chat opens even when the page that draws its formulas doesn't start (here for 100 s).
    func test9SlowFormulas() {
        start(["TEST_SLOWMATH": "1"])
        see(label("Model: qwen4-35b"), "the loaded model")
        open("Rate limiter"); see(label("Want me to add it"), "the chat"); snap("95 opened without formulas")
    }
}

final class PadTests: Base {
    func testPad() {
        XCUIDevice.shared.orientation = .landscapeLeft
        start()
        see(label("Model: qwen4-35b"), "the loaded model"); pause(1.5); snap("70 pad welcome")
        tap(el("chat-Rate limiter"), "Rate limiter"); see(label("Want me to add it"), "the chat"); pause(1); snap("71 pad chat")
        tap(el("project"), "project"); pause(); snap("72 pad menu"); label("Close menu").tap()
        XCUIDevice.shared.orientation = .portrait; pause(1.5); snap("73 pad portrait")
    }
    func testPadSignIn() {
        XCUIDevice.shared.orientation = .landscapeLeft
        start(["TEST_TOKEN": ""]); see(el("name"), "the sign-in screen"); pause(1.5); snap("78 pad sign in")
        fill("name", "Alex"); goOn(); see(words("“Alex” is already in use"), "in use"); pause(); snap("79 pad in use")
        XCUIDevice.shared.orientation = .portrait
    }
    // "Send now" and "Try again" in a Codepad session.
    func testPadQueue() {
        XCUIDevice.shared.orientation = .landscapeLeft
        start()
        see(label("Model: qwen4-35b"), "the loaded model")
        tap(el("chat-Many steps"), "Many steps"); see(label("All 240 parts are done"), "the session"); pause(1)
        say("Work patiently"); see(el("live"), "the live line"); pause(1)
        type("Then a short one"); pause(); snap("74 pad writing during a turn"); tap(el("queue"), "the button beside Stop"); see(words("Sent when this reply is done"), "the queue"); pause(); snap("75 pad queue")
        tap(el("sendNow"), "Send now"); see(words("Stopped"), "the first turn was stopped"); see(words("Nothing to change here"), "the answer", 60); idle(); pause(1); snap("76 pad sent now")
        tap(el("again"), "Try again"); pause(1.5); idle(); pause(1); snap("77 pad tried again")
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label == 'Then a short one'")).count, 1, "the message is there once")
        XCUIDevice.shared.orientation = .portrait
    }
}
