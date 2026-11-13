import Foundation
import Security

/// The pairing a Sidecar gives this Mac: a client id and a secret, traded for a session token at every connect.
/// Kept in the login keychain, never in UserDefaults; the 8-digit code itself is never stored.
enum SidecarKeychain {
    private static let service = "local.deluge.usbmonitor.sidecar"

    /// Saves the pairing for `host`, replacing an older one.
    static func save(client: String, secret: String, host: String) {
        guard let data = try? JSONEncoder().encode([client, secret]) else { return }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service, kSecAttrAccount as String: host]
        SecItemDelete(query as CFDictionary)
        var item = query; item[kSecValueData as String] = data
        SecItemAdd(item as CFDictionary, nil)
    }

    /// The saved (client, secret) for `host`, if any.
    static func load(host: String) -> (client: String, secret: String)? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: host, kSecReturnData as String: true]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data,
              let pair = try? JSONDecoder().decode([String].self, from: data), pair.count == 2 else { return nil }
        return (pair[0], pair[1])
    }

    static func forget(host: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                    kSecAttrService as String: service, kSecAttrAccount as String: host]
        SecItemDelete(query as CFDictionary)
    }
}

/// HTTP link to the Sidecar's own web API (the one its web page uses). Polls `/status`, which needs no pairing, and
/// holds the session token for the calls that do. Callbacks arrive on the main queue.
final class SidecarLink {
    private(set) var status: SidecarStatus?
    private(set) var health: SidecarHealth = .offline
    private(set) var host: String
    private(set) var token: String?
    /// Posted on the main queue after every poll; read `status` and `health` from the link.
    static let didUpdate = Notification.Name("SidecarLinkDidUpdate")
    /// `/status` carries no version; `/health` does, asked once per connection.
    private var version: String?

    private let session: URLSession
    private var timer: Timer?
    private var polling = false
    private var resuming = false

    init(defaults: UserDefaults) {
        host = defaults.string(forKey: SidecarDefaults.hostKey) ?? SidecarDefaults.directAddress
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = SidecarDefaults.requestTimeout
        session = URLSession(configuration: config)
    }

    /// Starts polling; safe to call again. `SidecarWatch` keeps it running for the menu-bar dot.
    func start() {
        guard timer == nil else { return }
        poll()
        timer = Timer.scheduledTimer(withTimeInterval: SidecarDefaults.pollSeconds, repeats: true) { [weak self] _ in self?.poll() }
    }

    func stop() { timer?.invalidate(); timer = nil }

    private func poll() {
        guard !polling else { return }
        polling = true
        get("/status", as: SidecarStatus.self) { [weak self] result in
            guard let self else { return }
            self.polling = false
            var next = try? result.get()
            if next == nil { self.tryOtherHost(); self.version = nil }
            if next != nil, self.token == nil { self.resume() }
            if next != nil, self.version == nil { self.askVersion() }
            if next?.version == nil { next?.version = self.version }
            self.health = SidecarHealth.judge(next, previous: self.status)
            self.status = next
            NotificationCenter.default.post(name: Self.didUpdate, object: self)
        }
    }

    private func askVersion() {
        get("/health", as: SidecarStatus.self) { [weak self] result in self?.version = (try? result.get())?.version }
    }

    /// Alternates between the cable address and the mDNS name until one answers, so Wi-Fi works without a setting.
    private func tryOtherHost() {
        host = host == SidecarDefaults.directAddress ? SidecarDefaults.mdnsHost : SidecarDefaults.directAddress
        token = nil
    }

    // MARK: Pairing

    /// Pairs this Mac with the 8-digit code shown on the Rytm. `completion` gets nil on success, else the Sidecar's reason.
    func pair(code: String, completion: @escaping (String?) -> Void) {
        post("/pair", form: ["code": code, "name": "Rytm.app (Mac)", "remember": "1"], as: PairReply.self) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let reply) where reply.ok:
                if let client = reply.client, let secret = reply.secret { SidecarKeychain.save(client: client, secret: secret, host: self.host) }
                self.token = reply.token
                completion(nil)
            case .success(let reply): completion(reply.error ?? "Sidecar refused the code")
            case .failure(let error): completion("Sidecar did not answer: \(error.localizedDescription)")
            }
        }
    }

    var isPaired: Bool { token != nil }

    /// Trades the saved client id and secret for a session token; a Sidecar that no longer knows us ("stale") drops them.
    private func resume() {
        guard !resuming, let saved = SidecarKeychain.load(host: host) else { return }
        resuming = true
        post("/pair/resume", form: ["client": saved.client, "secret": saved.secret], as: PairReply.self) { [weak self] result in
            guard let self else { return }
            self.resuming = false
            guard case .success(let reply) = result else { return }
            if reply.ok { self.token = reply.token } else if reply.stale == true { SidecarKeychain.forget(host: self.host) }
        }
    }

    private struct PairReply: Decodable {
        var ok: Bool
        var token: String?
        var client: String?
        var secret: String?
        var error: String?
        var stale: Bool?
    }

    // MARK: HTTP

    /// GET `path` and decode its JSON; the token rides along when there is one.
    func get<T: Decodable>(_ path: String, as type: T.Type, completion: @escaping (Result<T, Error>) -> Void) {
        guard let url = URL(string: "http://\(host)\(path)") else { return }
        send(URLRequest(url: url), as: type, completion: completion)
    }

    /// POST a form (`application/x-www-form-urlencoded`, as the web page sends it) and decode the JSON answer.
    func post<T: Decodable>(_ path: String, form: [String: String], as type: T.Type, completion: @escaping (Result<T, Error>) -> Void) {
        guard let url = URL(string: "http://\(host)\(path)") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var body = URLComponents(); body.queryItems = form.map { URLQueryItem(name: $0.key, value: $0.value) }
        request.httpBody = body.percentEncodedQuery?.data(using: .utf8)
        send(request, as: type, completion: completion)
    }

    /// GET `path` and hand back the raw bytes (listings, file pieces).
    func getData(_ path: String, completion: @escaping (Result<Data, Error>) -> Void) {
        guard let url = URL(string: "http://\(host)\(path)") else { return }
        var request = URLRequest(url: url)
        request.timeoutInterval = SidecarDefaults.uploadTimeout
        sendRaw(request, completion: completion)
    }

    /// POST raw bytes (the `/fs/*` and `/cmd` calls answer plain text, not JSON); `completion` gets the answer's bytes.
    func postData(_ path: String, body: Data, contentType: String?, completion: @escaping (Result<Data, Error>) -> Void) {
        guard let url = URL(string: "http://\(host)\(path)") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = SidecarDefaults.uploadTimeout
        if let contentType { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
        request.httpBody = body
        sendRaw(request, completion: completion)
    }

    private func send<T: Decodable>(_ request: URLRequest, as type: T.Type, completion: @escaping (Result<T, Error>) -> Void) {
        sendRaw(request) { result in completion(Result { try JSONDecoder().decode(T.self, from: result.get()) }) }
    }

    // MARK: Storage

    /// Volumes `POST /usb/eject` accepts (bundleweb.cpp): never the boot card, never NVMe.
    static let ejectableVolumes: Set<String> = ["USB", "USB2", "USB3"]

    /// Asks Sidecar to eject a USB drive itself (it refuses while its recorder or bench uses it).
    /// `completion` gets the device's reply, or nil when it did not answer. Main queue.
    func eject(volume: String, completion: @escaping (SidecarStorage.EjectReply?) -> Void) {
        guard Self.ejectableVolumes.contains(volume) else { return completion(SidecarStorage.EjectReply(ok: false, msg: nil, error: "\(volume) cannot be ejected")) }
        post("/usb/eject", form: ["vol": volume], as: SidecarStorage.EjectReply.self) { completion(try? $0.get()) }
    }

    /// Looks for drives again (Pi 4: an ejected stick that is still plugged comes back). The answer is in /status.
    func rescanDrives(completion: @escaping (Bool) -> Void) {
        postData("/cmd", body: SidecarUploadProtocol.commandBody("stor=rescan"), contentType: "application/x-www-form-urlencoded") { result in
            completion((try? result.get()) != nil)
        }
    }

    // MARK: Transport

    /// The Pi serves 4 connections and answers a 5th with 503; its own page keeps 2 in flight and retries 503.
    static let maxInFlight = 2
    static let busyRetrySeconds: [TimeInterval] = [0.3, 0.6, 1.2]
    private var inFlight = 0
    private var waiting: [() -> Void] = []

    /// Sends when fewer than `maxInFlight` calls are out (main queue), retrying a 503 "busy".
    private func sendRaw(_ request: URLRequest, attempt: Int = 0, completion: @escaping (Result<Data, Error>) -> Void) {
        guard inFlight < Self.maxInFlight else {
            waiting.append { [weak self] in self?.sendRaw(request, attempt: attempt, completion: completion) }
            return
        }
        inFlight += 1
        sendNow(request) { [weak self] result, status in
            guard let self else { return }
            self.inFlight -= 1
            self.waiting.isEmpty ? () : self.waiting.removeFirst()()
            if status == 503, attempt < Self.busyRetrySeconds.count {
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.busyRetrySeconds[attempt]) {
                    self.sendRaw(request, attempt: attempt + 1, completion: completion)
                }
            } else {
                completion(result)
            }
        }
    }

    private func sendNow(_ request: URLRequest, completion: @escaping (Result<Data, Error>, Int?) -> Void) {
        var request = request
        if let token { request.setValue(token, forHTTPHeaderField: "X-Sidecar-Auth") }
        // The Pi takes changes only from its own page's origin; present every call as coming from there.
        request.setValue("http://\(host)", forHTTPHeaderField: "Origin")
        request.setValue("http://\(host)/", forHTTPHeaderField: "Referer")
        session.dataTask(with: request) { [weak self] data, response, error in
            // A "not paired" answer carries X-Sidecar-Pair: the token is gone (revoked or the Pi restarted).
            if (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "X-Sidecar-Pair") != nil {
                DispatchQueue.main.async { self?.token = nil }
            }
            let result: Result<Data, Error> = error.map { .failure($0) } ?? .success(data ?? Data())
            let status = (response as? HTTPURLResponse)?.statusCode
            DispatchQueue.main.async { completion(result, status) }
        }.resume()
    }
}
