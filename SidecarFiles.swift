import Foundation

/// Pure rules for the FILES section, following Sidecar 0.4.4's `/fs/*` (docs/sidecar/API.md §1,
/// FIRMWARE_STORAGE_POWER.md): listings `{path, entries:[{n,d,s,t,ro}], free, total, more}`, text replies
/// "<code> <message>", writes (put / mkdir / mv) on the SD card only, deletes permanent (no trash on the device).

struct SidecarListing: Decodable, Equatable {
    struct Entry: Decodable, Equatable {
        var n: String
        var d: Int?
        var s: Int?
        var t: String?
        var ro: Int?
        var isFolder: Bool { (d ?? 0) != 0 }
        /// 1 = boot file / restore backup (read-only), 2 = a folder Sidecar keeps (Samples, Plugins, .rytm).
        var isProtected: Bool { (ro ?? 0) != 0 }
    }
    var path: String
    var entries: [Entry]
    var free: Int?
    var total: Int?
    var more: Bool?
}

enum SidecarFiles {
    /// The Pi page's Go-to shortcuts; those marked `make` are created (mkdir -p) when missing.
    static let shortcuts: [(title: String, path: String, make: Bool)] = [
        ("Card", "/", false), ("Samples", "/Samples", false), (".rytm", "/.rytm", false), ("Plugins", "/Plugins", false),
        ("Recordings", "/Recordings", false), ("GRANULAR", "/GRANULAR", true), ("WAVETABLES", "/WAVETABLES", true),
        ("MULTISAMPLE", "/MULTISAMPLE", true)]
    /// Names never uploaded (macOS and Windows metadata), as the Pi page skips them.
    static let junkNames: Set<String> = [".DS_Store", ".Trashes", ".fseventsd", ".Spotlight-V100", "Thumbs.db", "desktop.ini"]
    static let instrumentExtensions: Set<String> = ["sfz", "elmulti"]

    static func isJunk(_ name: String) -> Bool { junkNames.contains(name) || name.hasPrefix("._") }

    /// Parses an `/fs/ls` reply: JSON, or an error line ("404 no such folder").
    static func listing(_ data: Data) -> Result<SidecarListing, SidecarFileError> {
        if data.first == UInt8(ascii: "{"), let listing = try? JSONDecoder().decode(SidecarListing.self, from: data) { return .success(listing) }
        return .failure(.device(codeLine(String(decoding: data, as: UTF8.self)).message))
    }

    /// Folders first, then by name (natural order) or newest first.
    static func sorted(_ entries: [SidecarListing.Entry], byDate: Bool, showHidden: Bool) -> [SidecarListing.Entry] {
        entries.filter { showHidden || !$0.n.hasPrefix(".") }.sorted { a, b in
            if a.isFolder != b.isFolder { return a.isFolder }
            if byDate, a.t != b.t { return (a.t ?? "") > (b.t ?? "") }
            return a.n.localizedStandardCompare(b.n) == .orderedAscending
        }
    }

    /// "/Samples/kick.wav" from a folder and a name; the root has no doubled slash.
    static func join(_ folder: String, _ name: String) -> String { (folder.hasSuffix("/") ? folder : folder + "/") + name }

    static func parent(_ path: String) -> String {
        let parts = path.split(separator: "/")
        return parts.count <= 1 ? "/" : "/" + parts.dropLast().joined(separator: "/")
    }

    /// `/fs/*` changes answer "<code> <message>"; the code in the text is the real status (HTTP may say 200).
    static func codeLine(_ text: String) -> (code: Int, message: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let head = trimmed.prefix(3)
        guard head.count == 3, let code = Int(head) else { return (0, trimmed) }
        return (code, trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces))
    }

    /// A name typed for a new folder or a rename; nil when it cannot be used on the card.
    static func validName(_ typed: String) -> String? {
        let name = typed.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\\"),
              name.unicodeScalars.allSatisfy({ $0.value >= 32 }), name.utf8.count <= 255 else { return nil }
        return name
    }

    /// Writes (upload, new folder, rename) reach the SD card only: the firmware refuses them on drives (403).
    static func writable(_ folder: String) -> Bool { SidecarStorage.volume(ofPath: folder) == "SD" }

    // MARK: Batch delete

    struct DeletePlan: Equatable {
        /// Paths sent to /fs/del, one by one, deepest first is not needed: only the selected entries go.
        var deletable: [String]
        /// Selected but protected by Sidecar (boot files, its own folders): never sent.
        var protected: [String]
        var folders: Int
    }

    static func deletePlan(folder: String, selected: [SidecarListing.Entry]) -> DeletePlan {
        DeletePlan(deletable: selected.filter { !$0.isProtected }.map { join(folder, $0.n) },
                   protected: selected.filter(\.isProtected).map { join(folder, $0.n) },
                   folders: selected.filter { !$0.isProtected && $0.isFolder }.count)
    }

    struct DeleteResult: Equatable {
        var deleted: [String] = []
        var failed: [(path: String, why: String)] = []
        static func == (a: DeleteResult, b: DeleteResult) -> Bool {
            a.deleted == b.deleted && a.failed.map(\.path) == b.failed.map(\.path) && a.failed.map(\.why) == b.failed.map(\.why)
        }
    }

    /// Folds one `/fs/del` answer (or a transport failure) into the result.
    static func record(_ result: inout DeleteResult, path: String, reply: Result<String, Error>) {
        switch reply {
        case .success(let text):
            let line = codeLine(text)
            if line.code == 200 { result.deleted.append(path) } else { result.failed.append((path, explain(line))) }
        case .failure:
            result.failed.append((path, "Sidecar did not answer"))
        }
    }

    /// Device replies in words the user can act on.
    static func explain(_ line: (code: Int, message: String)) -> String {
        if line.code == 401 { return "not paired" }
        if line.message.localizedCaseInsensitiveContains("not empty") { return "folder not empty: delete what is inside first" }
        if line.message.isEmpty { return "error \(line.code)" }
        return line.message
    }

    // MARK: Upload plan

    struct UploadItem: Equatable {
        let local: URL
        let remote: String
        let bytes: Int
    }
    struct UploadPlan: Equatable {
        var folders: [String]       // to make first, parents before children (mkdir p=1)
        var files: [UploadItem]
        var skipped: [String]       // junk names left out
    }

    /// Everything dropped or chosen, folders recursively, kept in their relative structure under `destination`
    /// (an SFZ's relative sample paths keep working). Junk is skipped; symbolic links are not followed.
    static func uploadPlan(_ urls: [URL], into destination: String, fileManager: FileManager = .default) -> UploadPlan {
        var plan = UploadPlan(folders: [], files: [], skipped: [])
        func add(_ url: URL, remoteFolder: String) {
            let name = url.lastPathComponent
            if isJunk(name) { plan.skipped.append(url.path); return }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey])
            if values?.isSymbolicLink == true { plan.skipped.append(url.path); return }
            let remote = join(remoteFolder, name)
            if values?.isDirectory == true {
                plan.folders.append(remote)
                let children = (try? fileManager.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey])) ?? []
                for child in children.sorted(by: { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }) {
                    add(child, remoteFolder: remote)
                }
            } else {
                plan.files.append(UploadItem(local: url, remote: remote, bytes: values?.fileSize ?? 0))
            }
        }
        for url in urls { add(url, remoteFolder: destination) }
        return plan
    }

    // MARK: POOL

    enum PoolList: String { case smp, wt, inst }

    /// The POOL list a card file can join (Sidecar's rules: WAV/AIFF → samples or wavetables, SFZ/.elmulti →
    /// instruments). A WAV is never offered as an instrument: that needs a multisample file.
    static func poolLists(for name: String) -> [PoolList] {
        let ext = (name as NSString).pathExtension.lowercased()
        if SidecarUploadProtocol.audioExtensions.contains(ext) { return [.smp, .wt] }
        if instrumentExtensions.contains(ext) { return [.inst] }
        return []
    }

    /// The console line that adds a card file to the first free row of a bank; nil when the path is too long
    /// for the POOL (159 characters) or the list does not take that file.
    static func poolAddLine(_ list: PoolList, bank: String, path: String) -> String? {
        guard poolLists(for: path).contains(list), path.count <= 159, SidecarSendTarget.banks.contains(bank) else { return nil }
        return "pool=\(list.rawValue):add:\(bank):\(path)"
    }
}

enum SidecarFileError: Error, Equatable {
    case device(String)
    case notPaired
    case noAnswer
}

/// Self-test for the file rules, with a disposable SFZ folder as the upload fixture.
func sidecarFilesSelfTest() -> String {
    let listing = try! SidecarFiles.listing(Data(#"{"path":"/Samples","entries":[{"n":"b.wav","d":0,"s":10,"t":"2026-11-13 21:00"},{"n":"Kits","d":1},{"n":".hidden","d":0},{"n":"A.wav","d":0,"s":5,"t":"2026-11-13 22:00"},{"n":"boot.cfg","d":0,"ro":1}],"free":1,"total":2}"#.utf8)).get()
    precondition(SidecarFiles.sorted(listing.entries, byDate: false, showHidden: false).map(\.n) == ["Kits", "A.wav", "b.wav", "boot.cfg"], "folders first, natural names, hidden left out")
    precondition(SidecarFiles.sorted(listing.entries, byDate: true, showHidden: true).first?.n == "Kits", "folders stay first by date")
    if case .failure(.device("no such folder")) = SidecarFiles.listing(Data("404 no such folder".utf8)) {} else { preconditionFailure("error line kept") }
    precondition(SidecarFiles.join("/", "a") == "/a" && SidecarFiles.join("/Samples", "a") == "/Samples/a" && SidecarFiles.parent("/Samples/Kits") == "/Samples" && SidecarFiles.parent("/Samples") == "/", "paths")
    precondition(SidecarFiles.validName(" Kicks ") == "Kicks" && SidecarFiles.validName("a/b") == nil && SidecarFiles.validName("..") == nil, "names")
    precondition(SidecarFiles.writable("/Samples") && !SidecarFiles.writable("/USB/Recordings"), "writes on the card only")

    let selected = listing.entries.filter { ["A.wav", "Kits", "boot.cfg"].contains($0.n) }
    let plan = SidecarFiles.deletePlan(folder: "/Samples", selected: selected)
    precondition(plan.deletable == ["/Samples/Kits", "/Samples/A.wav"] && plan.protected == ["/Samples/boot.cfg"] && plan.folders == 1, "protected never sent")
    var result = SidecarFiles.DeleteResult()
    SidecarFiles.record(&result, path: "/Samples/A.wav", reply: .success("200 deleted"))
    SidecarFiles.record(&result, path: "/Samples/Kits", reply: .success("409 folder not empty"))
    SidecarFiles.record(&result, path: "/Samples/x.wav", reply: .failure(SidecarFileError.noAnswer))
    precondition(result.deleted == ["/Samples/A.wav"] && result.failed.map(\.why) == ["folder not empty: delete what is inside first", "Sidecar did not answer"], "partial failure reported per path")

    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("sidecar-files-test-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: root) }
    let piano = root.appendingPathComponent("Piano")
    try? fm.createDirectory(at: piano.appendingPathComponent("samples"), withIntermediateDirectories: true)
    // No "._C4.wav" fixture: on APFS macOS folds AppleDouble names into the file's attributes instead of creating
    // them; they do appear on FAT/exFAT drives, which `isJunk` covers.
    for (path, text) in [("Piano/Piano.sfz", "<region> sample=samples/C4.wav"), ("Piano/samples/C4.wav", "x"), ("Piano/.DS_Store", "")] {
        fm.createFile(atPath: root.appendingPathComponent(path).path, contents: Data(text.utf8))
    }
    let upload = SidecarFiles.uploadPlan([piano], into: "/MULTISAMPLE")
    precondition(upload.folders == ["/MULTISAMPLE/Piano", "/MULTISAMPLE/Piano/samples"], "folders made parents first")
    precondition(upload.files.map(\.remote) == ["/MULTISAMPLE/Piano/Piano.sfz", "/MULTISAMPLE/Piano/samples/C4.wav"], "SFZ keeps its relative sample path")
    precondition(upload.skipped.map { ($0 as NSString).lastPathComponent } == [".DS_Store"], "junk skipped")
    precondition(SidecarFiles.isJunk("._C4.wav") && SidecarFiles.isJunk("Thumbs.db") && !SidecarFiles.isJunk("C4.wav"), "AppleDouble and Windows junk")

    precondition(SidecarFiles.poolLists(for: "k.WAV") == [.smp, .wt] && SidecarFiles.poolLists(for: "Piano.sfz") == [.inst] && SidecarFiles.poolLists(for: "x.txt").isEmpty, "pool lists by type")
    precondition(SidecarFiles.poolAddLine(.inst, bank: "A", path: "/Samples/k.wav") == nil, "a WAV is never an instrument")
    precondition(SidecarFiles.poolAddLine(.smp, bank: "B", path: "/Samples/k.wav") == "pool=smp:add:B:/Samples/k.wav", "pool add line")
    precondition(SidecarFiles.poolAddLine(.smp, bank: "A", path: "/" + String(repeating: "a", count: 160) + ".wav") == nil, "POOL path limit")
    return "PASS: Sidecar files (listing, sort, names, card-only writes, protected + partial delete, recursive SFZ upload plan, POOL rules)"
}
