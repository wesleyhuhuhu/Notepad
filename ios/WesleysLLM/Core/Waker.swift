import Foundation

// The PC sleeps when nobody needs it (bridge/sleep.js). A Raspberry Pi Pico in its USB port wakes it when it
// finds a note in a mailbox on the internet (wake/mailbox.sql), under the name the bridge gave this phone.
// Opening the app, sending, opening a chat and starting to type leave one.
extension Store {
    static let sleeping: (kind: String, text: String) = ("", "PC asleep")

    // Kept as the bridge it belongs to, the mailbox, its public key and the name, one per line.
    private var waker: (url: String, key: String, name: String)? {
        let w = Saved.str("waker").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        return w.count == 4 && w[0] == api.base ? (w[1], w[2], w[3]) : nil
    }
    func keepWaker(_ j: J?) {
        var new = ""
        if let j, let url = j.str("url"), let key = j.str("key"), let name = j.str("name") { new = [api.base, url, key, name].joined(separator: "\n") }
        if new != Saved.str("waker") { Saved.set("waker", new) }
    }
    private func answers(_ r: URLRequest) async -> Any? {
        guard let (data, resp) = try? await Api.quick.data(for: r), (resp as? HTTPURLResponse)?.statusCode ?? 500 < 300 else { return nil }
        return try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
    }
    private func mailbox(_ what: String, timeout: TimeInterval) async -> Any? {
        guard let w = waker, let url = URL(string: "\(w.url)/rest/v1/rpc/\(what)") else { return nil }
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.timeoutInterval = timeout
        r.setValue(w.key, forHTTPHeaderField: "apikey")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try? JSONSerialization.data(withJSONObject: ["name": w.name])
        return await answers(r)
    }
    // The Pico leaves word there whether the PC is asleep. If that can't be read, nobody knows: false.
    func checkAsleep() async -> Bool {
        (await mailbox("pc_look", timeout: 6) as? J)?.flag("asleep") == true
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
        guard waker != nil else { return false }
        problem = ("busy", "Waking up the PC…")
        lost()
        sayWaking()
        let base = api.base
        let task = Task { () -> Bool in
            let end = Date().addingTimeInterval(120)
            var told = Date.distantPast, misses = 0
            while Date() < end {
                if told.timeIntervalSinceNow < -40 {
                    let left = await mailbox("pc_wake", timeout: 8) as? Bool == true
                    misses = left ? 0 : misses + 1
                    told = left ? Date() : Date().addingTimeInterval(-39) // not there: soon again
                    if misses > 2 { return false } // no use waiting for a PC that doesn't know
                }
                if let u = URL(string: base + "/health"), await answers(URLRequest(url: u, timeoutInterval: 5)) != nil { Heard.now(); return true }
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
