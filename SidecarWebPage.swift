import Foundation

/// WEB PAGE opens the user's own Sidecar page (Sidecar Web, ~/github/SidecarWeb): a small Python server on this Mac
/// that serves the page and passes /api/* to the Pi. When it is not running, Rytm.app starts it; when it cannot,
/// the Pi's built-in page opens instead.
enum SidecarWebPage {
    static let url = URL(string: "http://127.0.0.1:47610/")!
    /// Where the page's source may live, first match wins: the merged checkout, then the branch it was built on.
    static let candidateFolders = ["~/github/SidecarWeb", "~/github/SidecarWeb/.claude/worktrees/first-version"]
    /// GUI apps get a bare PATH; Homebrew's Python first, the system one as a fallback.
    static let pythonSearchPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
    static let startWaitSeconds: TimeInterval = 4

    /// The folder holding `server/__main__.py`, or nil when Sidecar Web is not on this Mac.
    static func sourceFolder(_ candidates: [String] = candidateFolders, fileManager: FileManager = .default) -> URL? {
        candidates.lazy
            .map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            .first { fileManager.fileExists(atPath: $0.appendingPathComponent("server/__main__.py").path) }
    }

    private static var server: Process?

    /// Opens the page, starting its server first if needed. `done` gets nil when the page opened, else why the Pi's
    /// own page was opened instead. Main queue in, main queue out.
    static func open(fallbackHost: String, opener: @escaping (URL) -> Void, done: @escaping (String?) -> Void) {
        answers { up in
            if up { opener(url); return done(nil) }
            guard let folder = sourceFolder() else {
                return fallback(fallbackHost, opener, done, "Sidecar Web not found in ~/github/SidecarWeb")
            }
            do { try start(in: folder) } catch {
                return fallback(fallbackHost, opener, done, "Sidecar Web did not start: \(error.localizedDescription)")
            }
            waitUntilUp(deadline: Date().addingTimeInterval(startWaitSeconds)) { up in
                if up { opener(url); done(nil) } else { fallback(fallbackHost, opener, done, "Sidecar Web did not answer") }
            }
        }
    }

    private static func fallback(_ host: String, _ opener: (URL) -> Void, _ done: (String?) -> Void, _ why: String) {
        if let pi = URL(string: "http://\(host)") { opener(pi) }
        done("\(why); opened the Sidecar's own page")
    }

    /// `python3 -m server` in the source folder, owned by Rytm.app (it keeps running if Rytm.app quits).
    private static func start(in folder: URL) throws {
        if let server, server.isRunning { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", "-m", "server"]
        process.currentDirectoryURL = folder
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = pythonSearchPath
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        server = process
    }

    private static func answers(_ completion: @escaping (Bool) -> Void) {
        // GET, not HEAD: Sidecar Web's stdlib server answers HEAD with 501. The page is a 2 KB file.
        URLSession.shared.dataTask(with: URLRequest(url: url, timeoutInterval: 1)) { _, response, _ in
            let up = (response as? HTTPURLResponse)?.statusCode == 200
            DispatchQueue.main.async { completion(up) }
        }.resume()
    }

    private static func waitUntilUp(deadline: Date, _ completion: @escaping (Bool) -> Void) {
        answers { up in
            if up || Date() > deadline { return completion(up) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { waitUntilUp(deadline: deadline, completion) }
        }
    }
}

/// Self-test: the page's source folder is found by its server entry, first candidate first.
func sidecarWebPageSelfTest() -> String {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("sidecar-web-test-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: root) }
    let merged = root.appendingPathComponent("SidecarWeb"), branch = merged.appendingPathComponent("wt")
    try? fm.createDirectory(at: merged, withIntermediateDirectories: true)
    try? fm.createDirectory(at: branch.appendingPathComponent("server"), withIntermediateDirectories: true)
    fm.createFile(atPath: branch.appendingPathComponent("server/__main__.py").path, contents: Data())
    precondition(SidecarWebPage.sourceFolder([merged.path, branch.path])?.lastPathComponent == "wt", "empty checkout skipped")
    try? fm.createDirectory(at: merged.appendingPathComponent("server"), withIntermediateDirectories: true)
    fm.createFile(atPath: merged.appendingPathComponent("server/__main__.py").path, contents: Data())
    precondition(SidecarWebPage.sourceFolder([merged.path, branch.path])?.lastPathComponent == "SidecarWeb", "merged checkout first")
    precondition(SidecarWebPage.sourceFolder([root.appendingPathComponent("none").path]) == nil, "missing → nil")
    return "PASS: Sidecar WEB PAGE finds Sidecar Web's source folder"
}
