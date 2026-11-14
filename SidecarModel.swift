import Foundation

/// Where the Sidecar (the Raspberry Pi expander for the Rytm) is reached, and the limits the SIDECAR view warns on.
/// Defaults live here only.
enum SidecarDefaults {
    /// A direct Ethernet cable gives the Pi this fixed link-local address (no DHCP on its Ethernet).
    static let directAddress = "169.254.61.60"
    /// The Pi's mDNS name, used once it is on Wi-Fi or a router.
    static let mdnsHost = "sidecar.local"
    static let pollSeconds: TimeInterval = 2
    static let requestTimeout: TimeInterval = 3
    /// The Pi throttles near 78 °C (`cpu.socMaxC`); warn a little before.
    static let hotCelsius = 72
    /// New underruns between two polls that count as audible dropouts.
    static let underrunBurst = 50
    static let hostKey = "sidecarHost"
    /// The menu-bar dot stays orange this long after a warning, so a one-poll underrun burst is still seen.
    static let warningHoldSeconds: TimeInterval = 30
    /// SEND: chunk size the Sidecar's own page uploads with, the default card folder, and a chunk's time limit.
    static let uploadChunkBytes = 48 * 1024
    static let sendFolder = "/Samples/Mac"
    static let uploadTimeout: TimeInterval = 20
    /// The Pi page's limits: 64 KB per /fs/get piece, and 6 "409 expected" resumes of one file before giving up.
    static let downloadPieceBytes = 64 * 1024
    static let uploadMaxResumes = 6
    /// One notification per kind of warning in this window.
    static let alertCooldownSeconds: TimeInterval = 300
}

/// The part of the Sidecar's `/status` JSON the SIDECAR view shows. Every field is optional: an older or newer
/// Sidecar that drops or renames one still decodes, and the view shows "–" for what is missing.
struct SidecarStatus: Decodable, Equatable {
    struct CPU: Decodable, Equatable { var mhz: Int?; var socMaxC: Int?; var capped: Bool?; var budgetUs: Int? }
    struct Idle: Decodable, Equatable { var asleepPct: [Int]? }
    /// One volume as `stor.vols[]` reports it (stor_vol.cpp). `state`: mounted / present / ejected / absent /
    /// unavailable; `why` explains present/absent; `busy` = the storage bench runs on it; `pulls` = pulled without eject.
    struct Volume: Decodable, Equatable {
        var name: String?; var totalMB: Int?; var freeMB: Int?
        var state: String?; var fs: String?; var link: String?; var model: String?
        var why: String?; var err: String?; var busy: Bool?; var pulls: Int?
    }
    struct Bench: Decodable, Equatable { var state: String?; var vol: String?; var progress: Int?; var phase: String? }
    struct Storage: Decodable, Equatable { var vols: [Volume]?; var bench: Bench?; var exfat: Bool? }
    /// Project bundle export/import job; `phase` IDLE when none runs.
    struct Bundle: Decodable, Equatable { var phase: String? }
    /// Settings edits held in RAM before the card write (`store`, undocumented: read as "not yet written").
    struct Store: Decodable, Equatable { var unwritten: Int?; var held: Int? }
    /// Take playback; `take` is "take_004" (card) or "USB:take_004" (a drive), `state` 2/3 = playing.
    struct Playback: Decodable, Equatable { var state: Int?; var take: String? }
    struct WiFi: Decodable, Equatable { var on: Bool?; var connected: Bool?; var mode: String?; var stored: Bool?; var networks: Int?; var join: String? }
    /// `rec` also carries the recording volume's space: Sidecar 0.4.4 sends no `stor` in /status.
    struct Recorder: Decodable, Equatable { var state: Int?; var take: String?; var vol: String?; var freeMB: Int?; var totalMB: Int? }
    /// What plays one Rytm track: "RYTM" (the Rytm itself), a Sidecar machine ("WAVE", "PLAITS"…), or "?".
    struct TrackSource: Decodable, Equatable { var m: String? }
    /// `known` false = the Pi cannot tell; `warn` set = a supply too weak (the page's red banner); `maxCurrent` in mA (Pi 5).
    struct Power: Decodable, Equatable {
        var throttledNow: Bool?; var uvNow: Bool?
        var known: Bool?; var uvBoot: Bool?; var cappedNow: Bool?; var maxCurrent: Int?; var warn: String?; var note: String?
    }
    struct SendFX: Decodable, Equatable { var type: String? }
    /// The Pi web server's own counters (the page's THIS PAGE tile).
    struct Web: Decodable, Equatable { var requests: Int?; var maxus: Int?; var commands: Int?; var refused: Int? }
    /// The SD card speed test; `verdict` is the Sidecar's own sentence, `have` 1 once a result exists.
    struct SDTest: Decodable, Equatable {
        var state: String?; var progress: Int?; var have: Int?; var verdict: String?; var aheadMs: Int?
        var writeMBps: Double?; var readMBps: Double?; var rand32Iops: Double?; var rand32P99Ms: Double?; var rand32MaxMs: Double?; var mixedMaxMs: Double?
    }
    /// The sample library index on the card.
    struct Library: Decodable, Equatable { var state: String?; var files: Int?; var bytes: Int?; var dups: Int?; var dupBytes: Int?; var missing: Int?; var unreadable: Int? }
    /// A machine on the Pi's USB-A ports; `on` 1 = attached now.
    struct Box: Decodable, Equatable { var name: String?; var on: Int?; var role: String? }
    /// The Rytm MIDI bridge for computer test tools (TCP `port`).
    struct MidiBridge: Decodable, Equatable {
        var on: Bool?; var state: String?; var port: Int?; var toRytm: Int?; var toRytmMsgs: Int?; var fromRytm: Int?
        var drops: Int?; var blocked: Int?; var blockedData: Int?
    }
    /// The pairing gate: `clients` = devices remembered.
    struct Pairing: Decodable, Equatable { var gate: String?; var clients: Int? }

    var version: String?
    var uptime: Int?
    var ip: String?
    var streaming: Bool?
    var rytmMidi: Bool?
    var temp: Int?
    var tempWarn: Bool?
    var underruns: Int?
    var src: [TrackSource]?
    var cpu: CPU?
    var idle: Idle?
    var stor: Storage?
    var wifi: WiFi?
    var rec: Recorder?
    var power: Power?
    var fx: [SendFX]?
    var bundle: Bundle?
    var store: Store?
    var play: Playback?
    var host: String?
    var link: String?
    var gadget: String?
    var usbHost: Bool?
    var mac: Bool?
    var clockLow: Int?
    var restartUnderruns: Int?
    var streams: Int?
    var web: Web?
    var sdtest: SDTest?
    var library: Library?
    var boxes: [Box]?
    var midibridge: MidiBridge?
    var pair: Pairing?

    /// Busy share of each render core, from how long it slept (`idle.asleepPct`).
    var coreLoads: [Int] { (idle?.asleepPct ?? []).map { max(0, min(100, 100 - $0)) } }

    /// The card: the first `stor` volume when a Sidecar reports one, else the recording volume's space from `rec`.
    var card: Volume? {
        if let first = stor?.vols?.first { return first }
        guard rec?.freeMB != nil || rec?.totalMB != nil else { return nil }
        return Volume(name: rec?.vol, totalMB: rec?.totalMB, freeMB: rec?.freeMB)
    }

    /// "3.4 GB free of 3.7 GB", or nil while the card is unknown.
    var cardText: String? {
        guard let free = card?.freeMB, let total = card?.totalMB else { return nil }
        let gb = { (mb: Int) in String(format: "%.1f GB", Double(mb) / 1024) }
        return "\(gb(free)) free of \(gb(total))"
    }

    /// "3:20:34" from `uptime` seconds.
    var uptimeText: String? {
        guard let s = uptime else { return nil }
        return String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
    }

    /// What plays each of the 12 Rytm tracks, in `sidecarTrackNames` order; "–" where unknown.
    var trackMachines: [String] {
        (src ?? []).map { source in source.m.flatMap { $0.isEmpty ? nil : $0 } ?? "–" }
    }
}

/// Sidecar 0.4.4 sends `err` as a number (0 = none) where older notes expected text; a type mismatch here would fail
/// the whole `/status` decode and show the Pi as offline, so both forms are read. In an extension, so the memberwise
/// init stays.
extension SidecarStatus.Volume {
    private enum CodingKeys: String, CodingKey { case name, totalMB, freeMB, state, fs, link, model, why, err, busy, pulls }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        totalMB = try c.decodeIfPresent(Int.self, forKey: .totalMB)
        freeMB = try c.decodeIfPresent(Int.self, forKey: .freeMB)
        state = try c.decodeIfPresent(String.self, forKey: .state)
        fs = try c.decodeIfPresent(String.self, forKey: .fs)
        link = try c.decodeIfPresent(String.self, forKey: .link)
        model = try c.decodeIfPresent(String.self, forKey: .model)
        why = try c.decodeIfPresent(String.self, forKey: .why)
        busy = try c.decodeIfPresent(Bool.self, forKey: .busy)
        pulls = try c.decodeIfPresent(Int.self, forKey: .pulls)
        if let code = try? c.decodeIfPresent(Int.self, forKey: .err) {
            err = code == 0 ? nil : "error \(code)"
        } else {
            err = try? c.decodeIfPresent(String.self, forKey: .err)
        }
    }
}

/// The Rytm's 12 tracks, in the order `/status` lists `src`.
let sidecarTrackNames = ["BD", "SD", "RS", "CP", "BT", "LT", "MT", "HT", "CH", "OH", "CY", "CB"]

/// How the Sidecar is doing, for the menu-bar dot and the status strip.
enum SidecarHealth: Equatable {
    case offline, ok, warning(String)

    /// Judges one status against the previous one (underruns are a running count, so only their growth matters).
    static func judge(_ status: SidecarStatus?, previous: SidecarStatus?) -> SidecarHealth {
        guard let s = status else { return .offline }
        if s.streaming == false { return .warning("OB STOP: no audio between the Pi and the Rytm") }
        if s.power?.uvNow == true { return .warning("Pi under-voltage: use the official power supply") }
        if s.tempWarn == true || (s.temp ?? 0) >= SidecarDefaults.hotCelsius {
            return .warning("Pi is hot: \(s.temp.map { "\($0) °C" } ?? "temperature warning")")
        }
        if s.power?.throttledNow == true { return .warning("Pi is throttling its CPU") }
        if let now = s.underruns, let before = previous?.underruns, now - before >= SidecarDefaults.underrunBurst {
            return .warning("Audio dropouts: \(now - before) underruns in the last poll")
        }
        return .ok
    }
}
