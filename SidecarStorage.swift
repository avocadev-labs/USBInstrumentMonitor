import Foundation

/// Pure storage rules for the STORAGE section, built only from what Sidecar 0.4.4 reports (docs/sidecar/
/// FIRMWARE_STORAGE_POWER.md). The device does the eject itself (`POST /usb/eject`); the app decides what to offer,
/// explains why an action is unavailable, and accepts an eject only when the device confirms it.

/// One storage device as the STORAGE section shows it.
struct SidecarDrive: Equatable {
    enum Kind: Equatable { case systemCard, usb, nvme }
    enum Action: Equatable { case eject, rescan, removeCardGuide }

    let name: String              // Sidecar's volume id: SD, USB, USB2, USB3, NVME
    let kind: Kind
    let state: String             // mounted / present / ejected / absent
    let filesystem: String?
    let totalMB: Int?
    let freeMB: Int?
    let model: String?            // USB: VID:PID, NVMe: model string — the only identifier Sidecar reports
    let link: String?
    let pulls: Int
    /// What uses the drive right now, as sentences for the UI.
    let users: [String]
    /// The actions shown, and the reason each one shown greyed out cannot run now.
    let actions: [Action]
    let unavailable: [Action: String]

    var usedMB: Int? { totalMB.flatMap { total in freeMB.map { total - $0 } } }
    var title: String {
        switch kind {
        case .systemCard: return "microSD card"
        case .usb: return name == "USB" ? "USB drive" : "USB drive \(name.dropFirst(3))"
        case .nvme: return "NVMe SSD"
        }
    }
}

/// A transfer this app runs, so eject and card removal can name it (Sidecar does not track open files).
struct SidecarTransfer: Equatable {
    enum Direction: Equatable { case upload, download }
    let direction: Direction
    let volume: String            // SD, USB, …
    let path: String
}

enum SidecarStorage {
    /// Volumes Sidecar lists but the dashboard leaves out: not on this board, or an empty extra USB port.
    static func shown(_ volume: SidecarStatus.Volume) -> Bool {
        guard let name = volume.name, let state = volume.state else { return false }
        if state == "unavailable" { return false }
        if state == "absent" { return name == "SD" || name == "USB" }
        return true
    }

    /// Volume id from a card path as `/fs/*` takes it: "/USB/Recordings/x.wav" → USB, "/Samples/k.wav" → SD.
    static func volume(ofPath path: String) -> String {
        let first = path.split(separator: "/").first.map(String.init) ?? ""
        return ["USB", "USB2", "USB3", "NVME"].contains(first) ? first : "SD"
    }

    /// What uses `name` right now: the recorder, the bench, a bundle job, take playback, and this app's transfers.
    static func users(of name: String, status: SidecarStatus, transfers: [SidecarTransfer]) -> [String] {
        var users: [String] = []
        if (status.rec?.state ?? 0) != 0, (status.rec?.vol ?? "SD") == name {
            users.append("This drive is being used by the recorder (armed or recording): stop the take first.")
        }
        let bench = status.stor?.bench
        let benchHere = bench?.state == "running" && bench?.vol == name
        // `busy` is set only by the bench (stor_vol.cpp), and eject refuses it.
        if benchHere || status.stor?.vols?.first(where: { $0.name == name })?.busy == true {
            users.append("The storage speed test is running on this drive: cancel it first.")
        }
        if let phase = status.bundle?.phase, !["IDLE", "DONE", "FAILED", "CANCELLED", ""].contains(phase), name != "SD" {
            // The job does not report its drive; eject would cancel a job on this stick, so it must be stopped first.
            users.append("A project bundle job is running (\(phase.lowercased())): finish or cancel it in Projects first.")
        }
        if [2, 3].contains(status.play?.state ?? 0), let take = status.play?.take, volume(ofTake: take) == name {
            users.append("A recorded take on this drive is playing: stop playback first.")
        }
        for transfer in transfers where transfer.volume == name {
            users.append(transfer.direction == .upload ? "Upload in progress: \(transfer.path)" : "Download in progress: \(transfer.path)")
        }
        return users
    }

    static func volume(ofTake take: String) -> String {
        guard let colon = take.firstIndex(of: ":") else { return "SD" }
        return String(take[..<colon])
    }

    /// Every shown drive with its users and actions.
    static func drives(_ status: SidecarStatus, transfers: [SidecarTransfer] = []) -> [SidecarDrive] {
        (status.stor?.vols ?? []).filter(shown).compactMap { volume in
            guard let name = volume.name, let state = volume.state else { return nil }
            let kind: SidecarDrive.Kind = name == "SD" ? .systemCard : name == "NVME" ? .nvme : .usb
            let users = users(of: name, status: status, transfers: transfers)
            var actions: [SidecarDrive.Action] = []
            var unavailable: [SidecarDrive.Action: String] = [:]
            switch kind {
            case .systemCard:
                // stor::eject(SD) always refuses: the card holds the running system and is written continuously.
                actions = [.removeCardGuide]
            case .nvme:
                if state == "mounted" {
                    actions = [.eject]
                    unavailable[.eject] = "Sidecar's eject request handles USB drives only; an NVMe SSD stays attached until power-off."
                }
            case .usb:
                switch state {
                case "mounted":
                    actions = [.eject]
                    if !users.isEmpty { unavailable[.eject] = users.joined(separator: " ") }
                case "ejected":
                    actions = [.rescan]
                case "present":
                    actions = [.rescan]
                default:
                    break
                }
            }
            return SidecarDrive(name: name, kind: kind, state: state, filesystem: volume.fs, totalMB: volume.totalMB,
                                freeMB: volume.freeMB, model: volume.model, link: volume.link, pulls: volume.pulls ?? 0,
                                users: users, actions: actions, unavailable: unavailable)
        }
    }

    /// Text for a drive's state line, in the device's own terms.
    static func stateText(_ drive: SidecarDrive, why: String?) -> String {
        switch drive.state {
        case "mounted": return drive.kind == .systemCard ? "In use: holds the running Sidecar system" : "Mounted"
        case "ejected": return "Ejected: Sidecar reports it safe to remove"
        case "present": return "Plugged in, not mounted: \(why ?? "unknown reason")"
        case "absent": return "No drive"
        default: return drive.state
        }
    }

    enum EjectOutcome: Equatable {
        /// The device said ok AND a later /status shows the drive ejected.
        case confirmed(String)
        /// The device refused, with its reason (recorder, bench, nothing to eject…).
        case refused(String)
        /// Anything else: no answer, ok without the state flip, a lost connection. Never shown as success.
        case unconfirmed(String)
    }

    /// Judges an eject from the `/usb/eject` reply and the first /status read after it.
    /// - Parameters:
    ///   - reply: decoded `{ok, msg, error}`, or nil when no answer arrived.
    ///   - after: the drive's volume in a /status polled after the reply, or nil when none arrived.
    static func ejectOutcome(reply: EjectReply?, after: SidecarStatus.Volume?) -> EjectOutcome {
        guard let reply else { return .unconfirmed("The device did not answer; the drive may still be in use. Check its state before removing it.") }
        guard reply.ok else { return .refused(reply.error ?? reply.msg ?? "Sidecar refused the eject") }
        guard let after else { return .unconfirmed("The device accepted the eject but its status could not be read; do not remove the drive yet.") }
        guard after.state == "ejected" else {
            return .unconfirmed("The device accepted the eject but still reports the drive as \(after.state ?? "unknown"); do not remove it.")
        }
        return .confirmed(reply.msg ?? "safe to remove")
    }

    struct EjectReply: Decodable, Equatable { var ok: Bool; var msg: String?; var error: String? }

    /// The SD card cannot be released while Sidecar runs and 0.4.4 has no shutdown command. Before telling the
    /// user to unplug power, nothing may record, run a job or transfer, and Sidecar must report no edit waiting to
    /// be written in two polls at least `settleSeconds` apart (settings are written about 1 s after the last edit).
    struct CardRemovalCheck: Equatable {
        var blockers: [String]
        var settled: Bool
        var ready: Bool { blockers.isEmpty && settled }
    }

    static let settleSeconds: TimeInterval = 3

    /// - Parameters:
    ///   - quietSince: when Sidecar first reported nothing unwritten in the current run of quiet polls, or nil.
    static func cardRemovalCheck(_ status: SidecarStatus?, transfers: [SidecarTransfer], quietSince: Date?, now: Date) -> CardRemovalCheck {
        guard let status else { return CardRemovalCheck(blockers: ["Sidecar is not answering, so its state is unknown."], settled: false) }
        var blockers: [String] = []
        if (status.rec?.state ?? 0) != 0 { blockers.append("The recorder is armed or recording: stop the take so its files are finished.") }
        if let phase = status.bundle?.phase, !["IDLE", "DONE", "FAILED", "CANCELLED", ""].contains(phase) {
            blockers.append("A project bundle job is running (\(phase.lowercased())).")
        }
        if status.stor?.bench?.state == "running" { blockers.append("The storage speed test is running.") }
        blockers += transfers.map { "\($0.direction == .upload ? "Upload" : "Download") in progress: \($0.path)" }
        if (status.store?.unwritten ?? 0) > 0 || (status.store?.held ?? 0) > 0 {
            blockers.append("Sidecar still has settings waiting to be written to the card.")
        }
        let settled = quietSince.map { now.timeIntervalSince($0) >= settleSeconds } ?? false
        return CardRemovalCheck(blockers: blockers, settled: settled)
    }

    /// True when Sidecar reports nothing waiting to be written (the start of a quiet run for `cardRemovalCheck`).
    static func nothingUnwritten(_ status: SidecarStatus?) -> Bool {
        guard let store = status?.store else { return false }
        return (store.unwritten ?? 0) == 0 && (store.held ?? 0) == 0
    }
}

/// Self-test for the storage rules, on fixtures shaped like Sidecar 0.4.4's /status.
func sidecarStorageSelfTest() -> String {
    func status(_ json: String) -> SidecarStatus { try! JSONDecoder().decode(SidecarStatus.self, from: Data(json.utf8)) }
    let vols = #""stor":{"exfat":false,"vols":[{"name":"SD","state":"mounted","fs":"FAT32","totalMB":60890,"freeMB":59670,"err":0},{"name":"USB","state":"mounted","fs":"FAT32","totalMB":30000,"freeMB":10000,"model":"0781:5581","pulls":1},{"name":"USB2","state":"absent"},{"name":"NVME","state":"unavailable","why":"not on this board"}]}"#
    let idle = status("{\(vols),\"rec\":{\"state\":0,\"vol\":\"SD\"},\"bundle\":{\"phase\":\"IDLE\"},\"store\":{\"unwritten\":0,\"held\":0}}")
    let drives = SidecarStorage.drives(idle)
    precondition(idle.stor?.vols?.first?.err == nil, "a numeric err 0 (as 0.4.4 sends it) decodes as no error")
    precondition(drives.map(\.name) == ["SD", "USB"], "empty extra ports and boards without NVMe are left out")
    precondition(drives[0].kind == .systemCard && drives[0].actions == [.removeCardGuide], "the boot card never offers Eject")
    precondition(drives[1].actions == [.eject] && drives[1].unavailable.isEmpty && drives[1].usedMB == 20000, "an idle USB drive can be ejected")

    let recording = status("{\(vols),\"rec\":{\"state\":2,\"vol\":\"USB\"}}")
    precondition(SidecarStorage.drives(recording)[1].unavailable[.eject]?.contains("recorder") == true, "the recorder blocks eject of its drive")
    precondition(SidecarStorage.drives(recording)[0].users.isEmpty, "a USB recording does not mark the card busy")
    let playing = status("{\(vols),\"play\":{\"state\":2,\"take\":\"USB:take_004\"}}")
    precondition(SidecarStorage.drives(playing)[1].unavailable[.eject]?.contains("playing") == true, "take playback blocks eject")
    let transfer = SidecarTransfer(direction: .download, volume: "USB", path: "/USB/Recordings/take_004/01_BD.wav")
    precondition(SidecarStorage.drives(idle, transfers: [transfer])[1].unavailable[.eject]?.contains("Download in progress") == true, "own transfers block eject")
    precondition(SidecarStorage.volume(ofPath: "/USB2/Recordings/a.wav") == "USB2" && SidecarStorage.volume(ofPath: "/Samples/k.wav") == "SD", "path → volume")

    let ejectedVolume = SidecarStatus.Volume(name: "USB", state: "ejected")
    let mountedVolume = SidecarStatus.Volume(name: "USB", state: "mounted")
    let ok = SidecarStorage.EjectReply(ok: true, msg: "safe to remove", error: nil)
    precondition(SidecarStorage.ejectOutcome(reply: ok, after: ejectedVolume) == .confirmed("safe to remove"), "ok + ejected = confirmed")
    if case .unconfirmed = SidecarStorage.ejectOutcome(reply: ok, after: mountedVolume) {} else { preconditionFailure("ok without the state flip is not success") }
    if case .unconfirmed = SidecarStorage.ejectOutcome(reply: ok, after: nil) {} else { preconditionFailure("ok but no status is not success") }
    if case .unconfirmed = SidecarStorage.ejectOutcome(reply: nil, after: ejectedVolume) {} else { preconditionFailure("no answer is not success") }
    let refused = SidecarStorage.EjectReply(ok: false, msg: nil, error: "the recorder writes to it (armed or recording): rec=stop first")
    precondition(SidecarStorage.ejectOutcome(reply: refused, after: mountedVolume) == .refused(refused.error!), "a refusal keeps its reason")

    let now = Date()
    let quiet = SidecarStorage.cardRemovalCheck(idle, transfers: [], quietSince: now.addingTimeInterval(-SidecarStorage.settleSeconds), now: now)
    precondition(quiet.ready, "idle, nothing unwritten for the settle time: ready")
    precondition(!SidecarStorage.cardRemovalCheck(idle, transfers: [], quietSince: now, now: now).ready, "quiet for too short: not ready")
    let unwritten = status("{\(vols),\"store\":{\"unwritten\":2,\"held\":0}}")
    precondition(!SidecarStorage.nothingUnwritten(unwritten) && SidecarStorage.nothingUnwritten(idle), "unwritten edits detected")
    precondition(SidecarStorage.cardRemovalCheck(recording, transfers: [], quietSince: now.addingTimeInterval(-10), now: now).blockers.first?.contains("recorder") == true, "recording blocks card removal")
    precondition(!SidecarStorage.cardRemovalCheck(nil, transfers: [], quietSince: nil, now: now).ready, "offline: never ready")
    precondition(!SidecarStorage.nothingUnwritten(status("{}")), "an old Sidecar without store never reads as quiet")
    return "PASS: Sidecar storage (drives shown, boot card protected, busy users block eject, eject only confirmed by ok + ejected state, card removal settle)"
}
