import Foundation

/// Where the arranger's paths live; tunables in one place.
enum OctaCardPaths {
    static let cardVolume = URL(fileURLWithPath: "/Volumes/MICROCTA")
    static let hardware = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/Music Production/Hardware/Octatrack")
    /// Mac mirror: the same set name under the Projects backup folder; browsed read-only while the card is not mounted.
    static let mirrorRoot = hardware.appendingPathComponent("Projects")
    /// The arranger's own files (log, edit backups, removed samples), kept apart from the user's projects.
    static let arrangerFolderName = "_Octatrack Card"
    static let sendScript = hardware.appendingPathComponent("Software/octa_send.py")
    static let lastSetKey = "octaCardLastSet"
    static let audioExtensions: Set<String> = ["wav", "aif", "aiff"]

    /// The set found by the last `discoverSetName()`; read by status labels so they never scan the disk.
    static var currentSetName: String { cachedSetName ?? discoverSetName() }
    private static var cachedSetName: String?
    /// Mount state seen by the last card probe, so a mount or unmount triggers one new discovery.
    static var lastProbeMounted: Bool?

    /// The set on the mounted card (remembered as last used), else the last used one, else the first set in the mirror.
    /// Scans the disk: call it once per store or per mount change, then read `currentSetName`.
    @discardableResult static func discoverSetName() -> String {
        let remembered = monitorDefaults.string(forKey: lastSetKey)
        let name: String
        if let found = octaCardFindSet(in: cardVolume, preferred: remembered) {
            if found != remembered { monitorDefaults.set(found, forKey: lastSetKey) }
            name = found
        } else {
            name = remembered ?? octaCardFindSet(in: mirrorRoot, preferred: nil) ?? "SET"
        }
        cachedSetName = name
        return name
    }
}

/// Finds a set folder at the top of `root`: a folder holding `AUDIO` or a project folder with `project.work`.
/// Folders starting with `_` or `.` (the arranger's own folder, system folders) are never sets.
/// - Parameter root: the card volume or a backup folder.
/// - Parameter preferred: the name to pick when several sets exist (the last used one).
/// - Returns: the set name; `preferred` if it is among them, else the first alphabetically; nil when there is none.
func octaCardFindSet(in root: URL, preferred: String?) -> String? {
    let fileManager = FileManager.default
    func isFolder(_ url: URL) -> Bool { var dir: ObjCBool = false; return fileManager.fileExists(atPath: url.path, isDirectory: &dir) && dir.boolValue }
    func isSet(_ url: URL) -> Bool {
        if isFolder(url.appendingPathComponent("AUDIO")) { return true }
        let children = (try? fileManager.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
        return children.contains { fileManager.fileExists(atPath: $0.appendingPathComponent("project.work").path) }
    }
    let entries = (try? fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)) ?? []
    let sets = entries.filter { !$0.lastPathComponent.hasPrefix("_") && !$0.lastPathComponent.hasPrefix(".") && isFolder($0) && isSet($0) }.map(\.lastPathComponent).sorted()
    if let preferred, sets.contains(preferred) { return preferred }
    return sets.first
}

/// A sample on the card (or the mirror).
struct OctaCardSample {
    /// Relative to the set root, e.g. `AUDIO/LOOPS/128_DRM.wav`.
    var path: String
    var info: OctaSampleInfo?
    var bytes: Int
    var hasOT: Bool
    /// "PROJECT FLEX 3"-style labels of every slot that loads this sample.
    var usedBy: [String]
    var name: String { (path as NSString).lastPathComponent }
    var folder: String { (path as NSString).deletingLastPathComponent }
}

/// One scan of a set: its folders, samples and the project slots that reference them.
struct OctaCardScan {
    var folders: [String] = []
    var samples: [OctaCardSample] = []
    var projects: [String] = []
    /// "PROJECT FLEX 3 → AUDIO/x.wav" for every slot whose sample is not in the set; the Octatrack shows those slots empty.
    var missing: [String] = []
}

/// File operations on the Octatrack card's set folder. Every change is applied to the card first, then mirrored to the Mac
/// backup, logged to `_Octatrack Card/_card_arranger_log.csv`, and project files whose slots point at a moved sample are rewritten after a backup.
final class OctaCardStore {
    private let fileManager = FileManager.default
    /// The set being shown: on the card when mounted, else the Mac mirror.
    let setRoot: URL
    let mirrorSet: URL
    let isCard: Bool
    /// The set's folder name, resolved once when the store is made (a mount change rebuilds the store).
    let setName: String

    /// - Parameter preferCard: false only for tests and the offline render.
    init(preferCard: Bool = true) {
        setName = OctaCardPaths.discoverSetName()
        let card = OctaCardPaths.cardVolume.appendingPathComponent(setName)
        mirrorSet = OctaCardPaths.mirrorRoot.appendingPathComponent(setName)
        isCard = preferCard && fileManager.fileExists(atPath: card.path)
        setRoot = isCard ? card : mirrorSet
    }
    /// Explicit roots, for checks against a copy of the card.
    init(setRoot: URL, mirrorSet: URL, isCard: Bool) {
        self.setRoot = setRoot; self.mirrorSet = mirrorSet; self.isCard = isCard; setName = setRoot.lastPathComponent
    }
    /// Holds the arranger log, edit backups and removed samples, next to the mirror set but out of the projects list.
    private var arrangerRoot: URL { mirrorSet.deletingLastPathComponent().appendingPathComponent(OctaCardPaths.arrangerFolderName) }
    /// The mirror is only written when its set folder already exists; it is never started from a partial copy.
    private var mirrorExists: Bool { var dir: ObjCBool = false; return fileManager.fileExists(atPath: mirrorSet.path, isDirectory: &dir) && dir.boolValue }

    // MARK: Reading

    /// Lists folders and samples; project folders are those holding a `project.work`.
    func scan() -> OctaCardScan {
        var scan = OctaCardScan()
        scan.projects = projectNames()
        let usage = slotUsage(projects: scan.projects)
        for root in ["AUDIO"] + scan.projects {
            guard let walker = fileManager.enumerator(atPath: setRoot.appendingPathComponent(root).path) else { continue }
            if root == "AUDIO" { scan.folders.append(root) }
            while let item = walker.nextObject() as? String {
                let path = root + "/" + item, name = (item as NSString).lastPathComponent, url = setRoot.appendingPathComponent(path)
                if name.hasPrefix(".") { continue }
                var isDirectory: ObjCBool = false
                fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory)
                if isDirectory.boolValue { if root == "AUDIO" { scan.folders.append(path) }; continue }
                guard OctaCardPaths.audioExtensions.contains(url.pathExtension.lowercased()) else { continue }
                let header = (try? FileHandle(forReadingFrom: url)).map { handle in defer { try? handle.close() }; return handle.readData(ofLength: 65_536) }
                let otURL = url.deletingPathExtension().appendingPathExtension("ot")
                scan.samples.append(OctaCardSample(path: path, info: header.flatMap(octaSampleInfo),
                                                   bytes: (try? fileManager.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0,
                                                   hasOT: fileManager.fileExists(atPath: otURL.path), usedBy: usage[path.lowercased()]?.labels ?? []))
            }
        }
        let present = Set(scan.samples.map { $0.path.lowercased() })
        scan.missing = usage.filter { !present.contains($0.key) }
            .flatMap { entry in entry.value.labels.map { "\($0) → \(entry.value.path)" } }.sorted()
        scan.folders.sort(); scan.samples.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return scan
    }
    /// Folders of the set holding a `project.work`.
    private func projectNames() -> [String] {
        let top = (try? fileManager.contentsOfDirectory(atPath: setRoot.path)) ?? []
        return top.filter { fileManager.fileExists(atPath: setRoot.appendingPathComponent("\($0)/project.work").path) }.sorted()
    }
    /// Lower-cased set-relative sample path → the path as stored and its slot labels, from every project's
    /// `project.work` and `project.strd`.
    private func slotUsage(projects: [String]) -> [String: (path: String, labels: [String])] {
        var usage: [String: (path: String, labels: [String])] = [:]
        for project in projects {
            for file in ["project.work", "project.strd"] {
                guard let (text, _) = readProjectText(setRoot.appendingPathComponent("\(project)/\(file)")) else { continue }
                for reference in octaSlotReferences(in: text) {
                    let path = resolve(reference.path, project: project), key = path.lowercased()
                    let label = "\(project) \(reference.type) \(reference.slot)\(file.hasSuffix("strd") ? " (saved)" : "")"
                    var entry = usage[key] ?? (path, [])
                    if !entry.labels.contains(label) { entry.labels.append(label) }
                    usage[key] = entry
                }
            }
        }
        return usage
    }
    /// Set-relative path of a slot PATH stored in `project`.
    private func resolve(_ stored: String, project: String) -> String {
        stored.hasPrefix("../") ? String(stored.dropFirst(3)) : project + "/" + stored
    }
    /// Project text and the encoding it decoded with, so a rewrite gives back the same bytes everywhere else.
    private func readProjectText(_ url: URL) -> (String, String.Encoding)? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        if let text = String(data: data, encoding: .utf8) { return (text, .utf8) }
        return String(data: data, encoding: .isoLatin1).map { ($0, .isoLatin1) }
    }

    // MARK: Changing

    enum Failure: LocalizedError {
        case readOnly, exists(String), invalidName(String), inUse([String]), missing(String), notEmpty(String), outsideAudio(String)
        var errorDescription: String? {
            switch self {
            case .readOnly: return "The card is not mounted. Put the Octatrack in USB DISK MODE to edit."
            case let .notEmpty(path): return "\(path) is not empty."
            case let .outsideAudio(path): return "\(path) is not an AUDIO folder; project folders are left as the Octatrack wrote them."
            case let .exists(name): return "\(name) already exists there."
            case let .invalidName(name): return "\"\(name)\" is not a safe card name (ASCII, no / \\ : * ? \" < > |)."
            case let .inUse(slots): return "Used by \(slots.count) project slot(s): \(slots.prefix(4).joined(separator: ", "))."
            case let .missing(path): return "\(path) is no longer on the card."
            }
        }
    }

    /// Renames and/or moves a sample with its `.ot`, on the card and the mirror, and repoints project slots.
    /// - Parameters:
    ///   - sample: the sample as scanned.
    ///   - folder: destination folder relative to the set root.
    ///   - name: new file name, extension included.
    /// - Returns: a one-line summary for the status line.
    func move(_ sample: OctaCardSample, to folder: String, name: String) throws -> String {
        guard isCard else { throw Failure.readOnly }
        guard octaValidName(name) else { throw Failure.invalidName(name) }
        let newPath = folder + "/" + name
        guard newPath != sample.path else { return "Nothing changed." }
        let caseOnly = newPath.lowercased() == sample.path.lowercased()
        guard fileManager.fileExists(atPath: setRoot.appendingPathComponent(sample.path).path) else { throw Failure.missing(sample.path) }
        if !caseOnly, fileManager.fileExists(atPath: setRoot.appendingPathComponent(newPath).path) { throw Failure.exists(name) }
        let slots = try repoint(from: sample.path, to: newPath)
        for root in [setRoot, mirrorSet] {
            try moveFile(root.appendingPathComponent(sample.path), to: root.appendingPathComponent(newPath), required: root == setRoot)
            let oldOT = (sample.path as NSString).deletingPathExtension + ".ot", newOT = (newPath as NSString).deletingPathExtension + ".ot"
            try moveFile(root.appendingPathComponent(oldOT), to: root.appendingPathComponent(newOT), required: false)
        }
        cleanSidecars(in: setRoot.appendingPathComponent(folder))
        log("move", sample.path, newPath, slots: slots)
        return "\(sample.name) → \(newPath)" + (slots > 0 ? " · \(slots) project slot(s) repointed" : "")
    }
    /// Deletes a sample and its `.ot` from the card; the mirror copy moves to `_Octatrack Card/_removed from card <date>`.
    /// Refuses while any project slot loads it.
    func delete(_ sample: OctaCardSample) throws -> String {
        guard isCard else { throw Failure.readOnly }
        guard sample.usedBy.isEmpty else { throw Failure.inUse(sample.usedBy) }
        let otPath = (sample.path as NSString).deletingPathExtension + ".ot"
        let removed = arrangerRoot.appendingPathComponent("_removed from card \(Self.day())/\(sample.folder)")
        try fileManager.createDirectory(at: removed, withIntermediateDirectories: true)
        for path in [sample.path, otPath] {
            let url = setRoot.appendingPathComponent(path)
            let kept = removed.appendingPathComponent((path as NSString).lastPathComponent)
            try moveFile(mirrorSet.appendingPathComponent(path), to: kept, required: false)
            // The mirror may never have held this file; the card copy is then the only one, so keep it before removing.
            if !fileManager.fileExists(atPath: kept.path), fileManager.fileExists(atPath: url.path) { try fileManager.copyItem(at: url, to: kept) }
            if fileManager.fileExists(atPath: url.path) { try fileManager.removeItem(at: url) }
        }
        log("delete", sample.path, "", slots: 0)
        return "Deleted \(sample.name) from the card (Mac copy in \(OctaCardPaths.arrangerFolderName)/_removed from card \(Self.day()))."
    }
    /// Creates a folder under AUDIO on the card and the mirror.
    func makeFolder(named name: String, in parent: String) throws -> String {
        guard isCard else { throw Failure.readOnly }
        guard octaValidName(name) else { throw Failure.invalidName(name) }
        let path = parent + "/" + name
        guard !fileManager.fileExists(atPath: setRoot.appendingPathComponent(path).path) else { throw Failure.exists(name) }
        for root in mirrorExists ? [setRoot, mirrorSet] : [setRoot] {
            try fileManager.createDirectory(at: root.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        cleanSidecars(in: setRoot.appendingPathComponent(parent))
        log("mkdir", "", path, slots: 0)
        return "New folder \(path)"
    }
    /// Removes an empty folder under AUDIO from the card, and from the mirror when it is empty there too.
    /// - Parameter path: folder relative to the set root; AUDIO itself and project folders are refused.
    func removeFolder(_ path: String) throws -> String {
        guard isCard else { throw Failure.readOnly }
        guard path.hasPrefix("AUDIO/") else { throw Failure.outsideAudio(path) }
        // An unreadable folder counts as not empty: removeItem would delete whatever it holds.
        let isEmpty = { (url: URL) in
            (try? self.fileManager.contentsOfDirectory(atPath: url.path))?.allSatisfy { $0.hasPrefix("._") || $0 == ".DS_Store" } ?? false
        }
        let card = setRoot.appendingPathComponent(path), mirror = mirrorSet.appendingPathComponent(path)
        guard fileManager.fileExists(atPath: card.path) else { throw Failure.missing(path) }
        guard isEmpty(card) else { throw Failure.notEmpty(path) }
        try fileManager.removeItem(at: card)
        if fileManager.fileExists(atPath: mirror.path), isEmpty(mirror) { try? fileManager.removeItem(at: mirror) }
        log("rmdir", path, "", slots: 0)
        return "Removed folder \(path)"
    }
    /// Copies a sample and its `.ot` into an AUDIO folder on the card and the mirror; no project slot changes.
    /// - Parameters:
    ///   - sample: the sample as scanned.
    ///   - folder: destination under AUDIO, relative to the set root.
    /// - Returns: the copy's set-relative path.
    func copy(_ sample: OctaCardSample, to folder: String) throws -> String {
        guard isCard else { throw Failure.readOnly }
        guard folder == "AUDIO" || folder.hasPrefix("AUDIO/") else { throw Failure.outsideAudio(folder) }
        let newPath = folder + "/" + sample.name
        guard fileManager.fileExists(atPath: setRoot.appendingPathComponent(sample.path).path) else { throw Failure.missing(sample.path) }
        guard !fileManager.fileExists(atPath: setRoot.appendingPathComponent(newPath).path) else { throw Failure.exists(sample.name) }
        let oldOT = (sample.path as NSString).deletingPathExtension + ".ot", newOT = (newPath as NSString).deletingPathExtension + ".ot"
        for root in [setRoot, mirrorSet] {
            for (from, to) in [(sample.path, newPath), (oldOT, newOT)] {
                let source = root.appendingPathComponent(from), target = root.appendingPathComponent(to)
                guard fileManager.fileExists(atPath: source.path), !fileManager.fileExists(atPath: target.path) else { continue }
                try fileManager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fileManager.copyItem(at: source, to: target)
            }
        }
        cleanSidecars(in: setRoot.appendingPathComponent(folder))
        log("copy", sample.path, newPath, slots: 0)
        return newPath
    }
    /// Sends files with octa_send.py (24-bit/44.1k rule, .ot, Mac mirror, orange tag); BPM-named loops land in AUDIO/LOOPS.
    /// - Returns: the script's output.
    func send(_ urls: [URL]) throws -> String {
        guard isCard else { throw Failure.readOnly }
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [OctaCardPaths.sendScript.path] + urls.map(\.path)
        // The script builds its card and mirror paths from OCTA_SET, so it writes to the set shown here.
        process.environment = ProcessInfo.processInfo.environment.merging(["OCTA_SET": setName]) { _, new in new }
        process.standardOutput = pipe; process.standardError = pipe
        try process.run()
        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        process.waitUntilExit()
        log("send", urls.map(\.lastPathComponent).joined(separator: "|"), "AUDIO", slots: 0)
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    /// Copies a ready WAV + .ot pair (a sampler chain) into `folder` on the card, then the mirror. octa_send.py is not used:
    /// it writes its own one-shot .ot and would drop the slices. Refuses when either name exists; a pair that fails halfway
    /// is removed from the card, so a WAV never lands without its slices.
    /// - Parameters: wav, ot: the local pair; folder: destination relative to the set root.
    func sendPair(wav: URL, ot: URL, to folder: String) throws {
        guard isCard else { throw Failure.readOnly }
        let files = [wav, ot], destination = setRoot.appendingPathComponent(folder)
        for name in files.map(\.lastPathComponent) {
            guard octaValidName(name) else { throw Failure.invalidName(name) }
            guard !fileManager.fileExists(atPath: destination.appendingPathComponent(name).path) else { throw Failure.exists(name) }
        }
        try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
        var copied: [URL] = []
        do {
            for file in files {
                let target = destination.appendingPathComponent(file.lastPathComponent)
                try fileManager.copyItem(at: file, to: target); copied.append(target)
                let size = { (url: URL) in (try? self.fileManager.attributesOfItem(atPath: url.path))?[.size] as? Int }
                guard size(target) == size(file) else { throw Failure.missing(folder + "/" + file.lastPathComponent) }
            }
        } catch {
            copied.forEach { try? fileManager.removeItem(at: $0) }
            throw error
        }
        if mirrorExists {
            let mirror = mirrorSet.appendingPathComponent(folder)
            try? fileManager.createDirectory(at: mirror, withIntermediateDirectories: true)
            for file in files { try? fileManager.copyItem(at: file, to: mirror.appendingPathComponent(file.lastPathComponent)) }
        }
        cleanSidecars(in: destination)
        log("send chain", files.map(\.lastPathComponent).joined(separator: "|"), folder, slots: 0)
    }
    /// URL of a sample in the shown set (card or mirror), for audition and Finder.
    func url(of sample: OctaCardSample) -> URL { setRoot.appendingPathComponent(sample.path) }

    // MARK: Helpers

    /// Rewrites every project's slot PATHs from one sample path to another, card and mirror, after backing each file up.
    /// - Returns: the number of slots repointed on the card.
    private func repoint(from old: String, to new: String) throws -> Int {
        var total = 0
        let backup = arrangerRoot.appendingPathComponent("_card_arranger_backups/\(Self.stamp())")
        for project in projectNames() {
            let storedOld = octaProjectRelativePath(sample: old, project: project), storedNew = octaProjectRelativePath(sample: new, project: project)
            for root in [setRoot, mirrorSet] {
                for file in ["project.work", "project.strd"] {
                    let url = root.appendingPathComponent("\(project)/\(file)")
                    guard let (text, encoding) = readProjectText(url) else { continue }
                    let result = octaRewriteSlotPaths(text, from: storedOld, to: storedNew)
                    guard result.count > 0 else { continue }
                    let copy = backup.appendingPathComponent("\(root == setRoot ? "card" : "mirror")/\(project)/\(file)")
                    try fileManager.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fileManager.copyItem(at: url, to: copy)
                    guard let bytes = result.text.data(using: encoding) else { continue }
                    try bytes.write(to: url)
                    if root == setRoot { total += result.count }
                }
            }
            cleanSidecars(in: setRoot.appendingPathComponent(project))
        }
        return total
    }
    /// Moves a file, creating the destination folder; a case-only rename goes through a temporary name (FAT ignores case).
    private func moveFile(_ from: URL, to: URL, required: Bool) throws {
        guard fileManager.fileExists(atPath: from.path) else { if required { throw Failure.missing(from.lastPathComponent) }; return }
        try fileManager.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        if from.path.lowercased() == to.path.lowercased() {
            let temporary = from.deletingLastPathComponent().appendingPathComponent(".arranger-\(UUID().uuidString)")
            try fileManager.moveItem(at: from, to: temporary); try fileManager.moveItem(at: temporary, to: to)
        } else {
            try fileManager.moveItem(at: from, to: to)
        }
    }
    /// macOS leaves `._` AppleDouble files on FAT for every write; the Octatrack lists them as samples. FileManager's
    /// listing includes them, so remove by raw name.
    private func cleanSidecars(in folder: URL) {
        guard isCard, let names = try? fileManager.contentsOfDirectory(atPath: folder.path) else { return }
        names.filter { $0.hasPrefix("._") }.forEach { try? fileManager.removeItem(at: folder.appendingPathComponent($0)) }
    }
    private func log(_ action: String, _ from: String, _ to: String, slots: Int) {
        try? fileManager.createDirectory(at: arrangerRoot, withIntermediateDirectories: true)
        let url = arrangerRoot.appendingPathComponent("_card_arranger_log.csv")
        let quote = { (field: String) in "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        let line = [ISO8601DateFormatter().string(from: Date()), action, from, to, String(slots)].map(quote).joined(separator: ",") + "\n"
        if let handle = try? FileHandle(forWritingTo: url) { handle.seekToEndOfFile(); handle.write(Data(line.utf8)); try? handle.close() }
        else { try? Data(("time,action,from,to,slots_repointed\n" + line).utf8).write(to: url) }
    }
    private static func day() -> String { let format = DateFormatter(); format.dateFormat = "yyyy-MM-dd"; return format.string(from: Date()) }
    private static func stamp() -> String { let format = DateFormatter(); format.dateFormat = "yyyy-MM-dd_HHmmss"; return format.string(from: Date()) }
}
