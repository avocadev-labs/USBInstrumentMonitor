import Foundation

/// Where sent samples go and whether they join the project's POOL. Kept between sends.
struct SidecarSendTarget: Equatable {
    enum Pool: String, CaseIterable { case none = "NO POOL", smp = "SMP", wt = "WT" }
    var folder: String
    var pool: Pool
    var bank: String

    static let folderKey = "sidecarSendFolder", poolKey = "sidecarSendPool", bankKey = "sidecarSendBank"
    static let banks = ["A", "B", "C", "D", "E", "F", "G", "H"]

    static func load(_ defaults: UserDefaults) -> SidecarSendTarget {
        SidecarSendTarget(folder: defaults.string(forKey: folderKey) ?? SidecarDefaults.sendFolder,
                          pool: Pool(rawValue: defaults.string(forKey: poolKey) ?? "") ?? .none,
                          bank: defaults.string(forKey: bankKey).flatMap { banks.contains($0) ? $0 : nil } ?? "A")
    }
    func save(_ defaults: UserDefaults) {
        defaults.set(folder, forKey: Self.folderKey); defaults.set(pool.rawValue, forKey: Self.poolKey); defaults.set(bank, forKey: Self.bankKey)
    }

    /// "/Samples/Kicks" from whatever was typed ("Samples/Kicks/", " /Samples//Kicks ").
    static func cleanFolder(_ typed: String) -> String {
        "/" + typed.trimmingCharacters(in: .whitespaces).split(separator: "/").joined(separator: "/")
    }
}

/// The Sidecar's upload protocol, as its web page speaks it: `/fs/put` in chunks of multipart form data, each answered
/// "200 ok <next offset>" until "200 done <size>", the whole file's zlib CRC-32 on every chunk so the Pi can check it.
enum SidecarUploadProtocol {
    static let audioExtensions: Set<String> = ["wav", "aif", "aiff"]

    /// zlib / PNG CRC-32 (reflected 0xEDB88320), the one the Sidecar checks.
    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1 }
        }
        return ~crc
    }

    static func putQuery(remote: String, offset: Int, total: Int, crc: UInt32) -> String {
        var query = URLComponents()
        query.queryItems = [.init(name: "path", value: remote), .init(name: "off", value: "\(offset)"),
                            .init(name: "total", value: "\(total)"), .init(name: "crc", value: "\(crc)")]
        return "/fs/put?" + (query.percentEncodedQuery ?? "")
    }

    /// One chunk as the form field "f"; returns the body and its Content-Type.
    static func multipart(_ chunk: Data, filename: String, boundary: String) -> (Data, String) {
        var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"f\"; filename=\"\(filename)\"\r\nContent-Type: application/octet-stream\r\n\r\n".utf8)
        body.append(chunk)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return (body, "multipart/form-data; boundary=\(boundary)")
    }

    /// `/cmd` takes one console line as the single form field `c` ("c=pool%3Dsmp%3Aadd%3AA%3A%2Fx.wav"); its outcome
    /// is only in the Pi's log and next /status.
    static func commandBody(_ line: String) -> Data {
        var allowed = CharacterSet.alphanumerics; allowed.insert(charactersIn: "-._~")
        return Data(("c=" + (line.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")).utf8)
    }

    enum Reply: Equatable { case next(Int), done, failed(String) }

    /// Reads "200 ok 49152" / "200 done 81234" / "507 card full".
    static func parse(_ text: String) -> Reply {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ", maxSplits: 2).map(String.init)
        // "409 expected <offset>": the Pi holds a different part of the file; resume there.
        if words.count == 3, words[0] == "409", words[1] == "expected", let offset = Int(words[2]) { return .next(offset) }
        guard words.count >= 2, words[0] == "200" else { return .failed(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
        if words[1] == "done" { return .done }
        if words[1] == "ok", words.count == 3, let offset = Int(words[2]) { return .next(offset) }
        return .failed(text)
    }

    /// The WAV / AIFF files among dropped or chosen items; folders give their own audio files (not sub-folders), sorted.
    static func audioFiles(_ urls: [URL]) -> [URL] {
        let fm = FileManager.default
        return urls.flatMap { url -> [URL] in
            var isFolder: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isFolder) else { return [] }
            guard isFolder.boolValue else { return audioExtensions.contains(url.pathExtension.lowercased()) ? [url] : [] }
            let inside = (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
            return inside.filter { audioExtensions.contains($0.pathExtension.lowercased()) }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        }
    }
}

/// Sends files to the Sidecar's card one after another, optionally adding each to the POOL. Main queue only.
final class SidecarSender {
    struct Progress { var index: Int; var count: Int; var name: String; var fraction: Double }
    var onProgress: ((Progress) -> Void)?
    /// Called once at the end: sent count, and one line per failure.
    var onFinish: ((Int, [String]) -> Void)?

    private let link: SidecarLink
    private let target: SidecarSendTarget
    private var queue: [URL]
    private let count: Int
    private var sent = 0
    private var failures: [String] = []

    init(link: SidecarLink, files: [URL], target: SidecarSendTarget) {
        self.link = link; self.target = target; queue = files; count = files.count
    }

    func start() {
        var query = URLComponents(); query.queryItems = [.init(name: "path", value: target.folder), .init(name: "p", value: "1")]
        link.postData("/fs/mkdir?" + (query.percentEncodedQuery ?? ""), body: Data(), contentType: nil) { [weak self] _ in self?.next() }
    }

    private func next() {
        guard !queue.isEmpty else { onFinish?(sent, failures); return }
        let file = queue.removeFirst()
        guard let data = try? Data(contentsOf: file) else { fail(file, "cannot read the file"); return }
        let remote = target.folder + "/" + file.lastPathComponent
        upload(file, data, remote: remote, crc: SidecarUploadProtocol.crc32(data), offset: 0)
    }

    private func upload(_ file: URL, _ data: Data, remote: String, crc: UInt32, offset: Int) {
        onProgress?(Progress(index: count - queue.count, count: count, name: file.lastPathComponent,
                             fraction: data.isEmpty ? 1 : Double(offset) / Double(data.count)))
        let chunk = data.subdata(in: offset..<min(data.count, offset + SidecarDefaults.uploadChunkBytes))
        let (body, type) = SidecarUploadProtocol.multipart(chunk, filename: file.lastPathComponent, boundary: UUID().uuidString)
        let path = SidecarUploadProtocol.putQuery(remote: remote, offset: offset, total: data.count, crc: crc)
        link.postData(path, body: body, contentType: type) { [weak self] result in
            guard let self else { return }
            let reply = (try? result.get()).map { SidecarUploadProtocol.parse(String(decoding: $0, as: UTF8.self)) } ?? .failed("no answer")
            switch reply {
            case .next(let at) where at > offset: self.upload(file, data, remote: remote, crc: crc, offset: at)
            case .next: self.fail(file, "the Pi did not move on")
            case .done: self.finished(file, remote: remote)
            case .failed(let why): self.fail(file, why)
            }
        }
    }

    private func finished(_ file: URL, remote: String) {
        sent += 1
        guard target.pool != .none else { next(); return }
        let kind = target.pool == .smp ? "smp" : "wt"
        link.postData("/cmd", body: SidecarUploadProtocol.commandBody("pool=\(kind):add:\(target.bank):\(remote)"),
                      contentType: "application/x-www-form-urlencoded") { [weak self] result in
            if case .failure = result { self?.failures.append("\(file.lastPathComponent): sent, but not added to the POOL") }
            self?.next()
        }
    }

    private func fail(_ file: URL, _ why: String) {
        failures.append("\(file.lastPathComponent): \(why)")
        next()
    }
}

/// Self-test for the upload protocol's pure parts.
func sidecarSendSelfTest() -> String {
    precondition(SidecarUploadProtocol.crc32(Data("123456789".utf8)) == 0xCBF4_3926, "CRC-32 check value")
    precondition(SidecarUploadProtocol.crc32(Data()) == 0, "CRC-32 of nothing")
    precondition(SidecarUploadProtocol.parse("200 ok 49152\n") == .next(49152), "chunk accepted")
    precondition(SidecarUploadProtocol.parse("200 done 81234") == .done, "file complete")
    precondition(SidecarUploadProtocol.parse("507 card full") == .failed("507 card full"), "refusal kept")
    let (body, type) = SidecarUploadProtocol.multipart(Data([1, 2]), filename: "k.wav", boundary: "B")
    let text = String(decoding: body, as: UTF8.self)
    precondition(type == "multipart/form-data; boundary=B" && text.hasPrefix("--B\r\n") && text.contains("filename=\"k.wav\"")
                 && body.range(of: Data([13, 10, 13, 10, 1, 2, 13, 10])) != nil && text.hasSuffix("\r\n--B--\r\n"), "multipart body")
    precondition(SidecarUploadProtocol.putQuery(remote: "/Samples/My Kicks/a.wav", offset: 0, total: 9, crc: 7)
                 == "/fs/put?path=/Samples/My%20Kicks/a.wav&off=0&total=9&crc=7", "put query")
    precondition(SidecarSendTarget.cleanFolder(" Samples//Kicks/ ") == "/Samples/Kicks", "folder cleaned")
    precondition(String(decoding: SidecarUploadProtocol.commandBody("pool=smp:add:A:/My Kicks/k.wav"), as: UTF8.self)
                 == "c=pool%3Dsmp%3Aadd%3AA%3A%2FMy%20Kicks%2Fk.wav", "/cmd body is one field c")
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("sidecar-send-test-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    for name in ["b.WAV", "a.aif", "notes.txt", ".hidden.wav"] { FileManager.default.createFile(atPath: folder.appendingPathComponent(name).path, contents: Data()) }
    precondition(SidecarUploadProtocol.audioFiles([folder]).map(\.lastPathComponent) == ["a.aif", "b.WAV"], "folder gives its audio files, sorted")
    return "PASS: Sidecar send (CRC-32, chunk replies, multipart, put query, folder clean, audio file pick)"
}
