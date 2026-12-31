import Foundation
import os
import Security

typealias J = [String: Any]

extension Dictionary where Key == String, Value == Any {
    func str(_ k: String) -> String? { self[k] as? String }
    func dbl(_ k: String) -> Double? { (self[k] as? NSNumber)?.doubleValue }
    func int(_ k: String) -> Int? { (self[k] as? NSNumber).map { Int($0.doubleValue) } }
    func flag(_ k: String) -> Bool? { (self[k] as? NSNumber)?.boolValue }
    func obj(_ k: String) -> J? { self[k] as? J }
    func list(_ k: String) -> [J] { (self[k] as? [Any])?.compactMap { $0 as? J } ?? [] }
    func strs(_ k: String) -> [String] { (self[k] as? [Any])?.compactMap { $0 as? String } ?? [] }
    func has(_ k: String) -> Bool { self[k] != nil }
}

struct ApiError: LocalizedError {
    let message: String
    var status = 0
    var unreachable = false
    var errorDescription: String? { message }
}

// When the PC last said something.
enum Heard {
    private static let at = OSAllocatedUnfairLock(initialState: Date.distantPast)
    static func now() { at.withLock { $0 = Date() } }
    static var ago: TimeInterval { -at.withLock { $0 }.timeIntervalSinceNow }
}

// Talks to the bridge, with the same routes and login as the website.
struct Api: Sendable {
    let base: String
    let token: String
    // Before something someone does here is sent: true once the PC is awake (Store.up). What the app asks
    // by itself is `quiet`, and doesn't wake a sleeping PC.
    var wake: (@Sendable () async -> Bool)?

    static let quick: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 60
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.urlCache = nil
        return URLSession(configuration: c)
    }()
    // The bridge pings every 15 s, so 45 s of silence means the connection is gone.
    static let streams: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 45
        c.timeoutIntervalForResource = 60 * 60 * 24
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.urlCache = nil
        c.httpMaximumConnectionsPerHost = 8
        return URLSession(configuration: c)
    }()

    func request(_ path: String, method: String = "GET", body: J? = nil, timeout: TimeInterval? = nil) throws -> URLRequest {
        guard let url = URL(string: base + path), let scheme = url.scheme, scheme.hasPrefix("http") else { throw ApiError(message: "The bridge URL isn't valid.") }
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let timeout { r.timeoutInterval = timeout }
        if let body { r.httpBody = try JSONSerialization.data(withJSONObject: body) }
        return r
    }

    static let gone = "Could not reach your PC. Is it on, with the bridge running?"
    static let stillAsleep = "The PC is asleep and didn't wake up. Try again in a minute."
    static func friendly(_ e: Error) -> ApiError {
        if let a = e as? ApiError { return a }
        if e is URLError { return ApiError(message: gone, unreachable: true) }
        return ApiError(message: e.localizedDescription)
    }

    @discardableResult
    func json(_ path: String, method: String = "GET", body: J? = nil, timeout: TimeInterval? = nil, quiet: Bool = false) async throws -> J {
        if !quiet, let wake, !(await wake()) { throw ApiError(message: Self.stillAsleep) }
        do {
            let (data, resp) = try await Self.quick.data(for: request(path, method: method, body: body, timeout: timeout))
            Heard.now()
            let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let j = (try? JSONSerialization.jsonObject(with: data)) as? J ?? [:]
            if !(200..<300).contains(status) { throw ApiError(message: j.str("error") ?? (status == 401 ? "Wrong access token" : "Error \(status)"), status: status) }
            return j
        } catch is CancellationError {
            throw CancellationError()
        } catch let e as URLError where e.code == .cancelled {
            throw CancellationError() // the app gave up on it itself; the PC may well be there
        } catch { throw Self.friendly(error) }
    }

    // A file from the PC, with its name there.
    func file(_ path: String, quiet: Bool = false) async throws -> PCFile {
        if !quiet, let wake, !(await wake()) { throw ApiError(message: Self.stillAsleep) }
        do {
            let (data, resp) = try await Self.quick.data(for: request(path))
            Heard.now()
            let r = resp as? HTTPURLResponse, status = r?.statusCode ?? 0
            if !(200..<300).contains(status) { throw ApiError(message: ((try? JSONSerialization.jsonObject(with: data)) as? J)?.str("error") ?? "Error \(status)", status: status) }
            return PCFile(name: r?.value(forHTTPHeaderField: "X-File-Name")?.removingPercentEncoding ?? "file", data: data)
        } catch { throw Self.friendly(error) }
    }

    // One JSON object per "data:" line, until the connection ends.
    func events(_ path: String) -> AsyncThrowingStream<[J], Error> {
        AsyncThrowingStream { out in
            let task = Task.detached(priority: .userInitiated) {
                do {
                    let (bytes, resp) = try await Self.streams.bytes(for: request(path))
                    let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
                    guard (200..<300).contains(status) else { throw ApiError(message: "Bridge error \(status)", status: status) }
                    out.yield([]) // connected
                    for try await line in bytes.lines {
                        Heard.now()
                        guard line.hasPrefix("data:") else { continue }
                        if let j = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(5).utf8)) as? J { out.yield([j]) }
                    }
                    out.finish()
                } catch { out.finish(throwing: error) }
            }
            out.onTermination = { _ in task.cancel() }
        }
    }
}

// What the website keeps in localStorage. What signs this phone in goes in its Keychain: the access token,
// the invite code, and the keys of the names it was signed in with before.
enum Saved {
    static let d = UserDefaults.standard
    static func str(_ k: String, _ fallback: String = "") -> String { d.string(forKey: "llm." + k) ?? fallback }
    static func bool(_ k: String, _ fallback: Bool) -> Bool { d.object(forKey: "llm." + k) as? Bool ?? fallback }
    static func set(_ k: String, _ v: Any) { d.set(v, forKey: "llm." + k) }
    static var seen: [String: Double] {
        get { d.dictionary(forKey: "llm.seen") as? [String: Double] ?? [:] }
        set { d.set(newValue, forKey: "llm.seen") }
    }

    private static func query(_ name: String) -> [String: Any] { [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "local-llm-bridge", kSecAttrAccount as String: name] }
    private static func secret(_ name: String) -> String {
        var q = query(name)
        q[kSecReturnData as String] = true
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return str(name) }
        return String(decoding: data, as: UTF8.self)
    }
    private static func keep(_ name: String, _ value: String) {
        SecItemDelete(query(name) as CFDictionary)
        d.removeObject(forKey: "llm." + name)
        guard !value.isEmpty else { return }
        var q = query(name)
        q[kSecValueData as String] = Data(value.utf8)
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        // Some ways of sideloading leave an app without a Keychain; then it stays in the app's own settings.
        if SecItemAdd(q as CFDictionary, nil) != errSecSuccess { set(name, value) }
    }
    static var token: String { get { secret("token") } set { keep("token", newValue) } }
    static var invite: String { get { secret("invite") } set { keep("invite", newValue) } }
    static var keys: [String] {
        get { secret("keys").split(separator: "\n").map(String.init) }
        set { keep("keys", newValue.suffix(10).joined(separator: "\n")) }
    }
    // Everything about whoever was signed in, except what lets them sign in again with their name.
    static func forgetPerson() {
        let stay: Set<String> = ["llm.bridgeUrl", "llm.theme", "llm.invite", "llm.keys", "llm.waker"]
        for k in d.dictionaryRepresentation().keys where k.hasPrefix("llm.") && !stay.contains(k) { d.removeObject(forKey: k) }
        token = ""
    }
}
