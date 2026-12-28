import Foundation

// The PC sleeps when nobody needs it (bridge/sleep.js). A small device at home wakes it: the bridge gave
// this phone its address and a key that can do nothing else. Opening the app, sending, opening a chat and
// starting to type wake it.
extension Store {
    static let sleeping: (kind: String, text: String) = ("", "PC asleep")

    // Kept as the bridge it belongs to, the device's address and the key, one per line.
    private var waker: (url: String, key: String)? {
        let w = Saved.str("waker").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        return w.count == 3 && w[0] == api.base ? (w[1], w[2]) : nil
    }
    func keepWaker(_ j: J?) {
        let new = j.flatMap { w in w.str("url").map { [api.base, $0, w.str("key") ?? ""].joined(separator: "\n") } } ?? ""
        if new != Saved.str("waker") { Saved.set("waker", new) }
    }
    private func talk(_ address: String, method: String = "GET", body: J? = nil, timeout: TimeInterval) async -> J? {
        guard let url = URL(string: address) else { return nil }
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.timeoutInterval = timeout
        if let body { r.httpBody = try? JSONSerialization.data(withJSONObject: body); r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        guard let (data, resp) = try? await Api.quick.data(for: r), (resp as? HTTPURLResponse)?.statusCode ?? 500 < 300 else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? J
    }
    // Its device says whether it's asleep. If that can't be reached either, nobody knows: false.
    func checkAsleep() async -> Bool {
        guard let w = waker else { return false }
        let j = await talk(w.url + "/status", timeout: 6)
        return j?.flag("awake") == false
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
                if told.timeIntervalSinceNow < -20 {
                    told = Date()
                    Task { _ = await talk(w.url + "/wake", method: "POST", body: ["key": w.key], timeout: 8) }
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
