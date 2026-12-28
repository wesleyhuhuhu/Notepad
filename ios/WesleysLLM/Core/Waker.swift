import Foundation

// The PC sleeps when nobody needs it (bridge/sleep.js). A Raspberry Pi Pico in its USB port wakes it when it
// finds a note on ntfy.sh, under the name the bridge gave this phone. Opening the app, sending, opening a
// chat and starting to type leave one.
extension Store {
    static let sleeping: (kind: String, text: String) = ("", "PC asleep")

    // Kept as the bridge it belongs to, the message service and the name, one per line.
    private var waker: (server: String, topic: String)? {
        let w = Saved.str("waker").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        return w.count == 3 && w[0] == api.base ? (w[1], w[2]) : nil
    }
    func keepWaker(_ j: J?) {
        let new = j.flatMap { w in w.str("topic").map { [api.base, w.str("server") ?? "https://ntfy.sh", $0].joined(separator: "\n") } } ?? ""
        if new != Saved.str("waker") { Saved.set("waker", new) }
    }
    private func talk(_ address: String, leave note: String? = nil, timeout: TimeInterval) async -> String? {
        guard let url = URL(string: address) else { return nil }
        var r = URLRequest(url: url)
        r.timeoutInterval = timeout
        if let note { r.httpMethod = "POST"; r.httpBody = Data(note.utf8) }
        guard let (data, resp) = try? await Api.quick.data(for: r), (resp as? HTTPURLResponse)?.statusCode ?? 500 < 300 else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
    // The Pico leaves word there whether the PC is asleep. If that can't be read, nobody knows: false.
    func checkAsleep() async -> Bool {
        guard let w = waker else { return false }
        // One message a line, the latest last.
        guard let line = await talk("\(w.server)/\(w.topic)-s/json?poll=1&since=latest", timeout: 6)?.split(whereSeparator: \.isNewline).last else { return false }
        return ((try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? J)?.str("message") == "asleep"
    }
    // Before something is asked of the PC: true once it's awake, or if nothing says it isn't.
    func up() async -> Bool {
        if let waking { sayWaking(); return await waking.value }
        guard waker != nil, asleep || Heard.ago > 45 else { return true }
        return await checkAsleep() ? await wakeUp() : true
    }
    private func sayWaking() { if sending { tell("Waking up the PC. Your message goes out as soon as it's awake.", good: true) } }

    @discardableResult func wakeUp() async -> Bool {
        if let waking { return await waking.value }
        guard let w = waker else { return false }
        problem = ("busy", "Waking up the PC…")
        lost()
        sayWaking()
        let base = api.base
        let task = Task { () -> Bool in
            let end = Date().addingTimeInterval(120)
            var told = Date.distantPast
            while Date() < end {
                if told.timeIntervalSinceNow < -40 {
                    let left = await talk("\(w.server)/\(w.topic)", leave: "wake", timeout: 8) != nil
                    told = left ? Date() : Date().addingTimeInterval(-35) // not there: soon again
                }
                if await talk(base + "/health", timeout: 5) != nil { Heard.now(); return true }
                try? await Task.sleep(for: .seconds(1.5))
            }
            return false
        }
        waking = task
        let ok = await task.value
        waking = nil
        asleep = !ok
        if ready { await refreshStatus(here: ok) } else { problem = ("warn", "Not signed in") }
        return ok
    }

    // What the owner sets. Returns what to say about it.
    func setSleep(_ body: J) async -> String {
        do {
            let s = SleepState(try await api.json("/api/sleep", method: "POST", body: body))
            status?.sleep = s
            return body.flag("now") == true ? "The PC goes to sleep now." : s.minutes > 0 ? "Saved. The PC now sleeps when it's unused." : "Saved. The PC now stays awake."
        } catch { return error.localizedDescription }
    }
}
