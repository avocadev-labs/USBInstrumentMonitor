import Foundation

/// The newest stats lines of the Sidecar's log (`/log?since=`), read the way its web page reads them: the engine line
/// (CPU per core, block/pass time, FIFO), the Overbridge line and the USB-C gadget line arrive about once a second.
struct SidecarLogStats: Equatable {
    /// Byte offset to ask `/log?since=` for next; 0 = the whole buffer.
    private(set) var cursor = 0
    private var partial = ""
    private(set) var engine: String?
    private(set) var overbridge: String?
    private(set) var gadget: String?

    /// Takes one `/log` answer: a first line "<start> <end>", then text that may end mid-line.
    mutating func absorb(_ text: String) {
        guard let newline = text.firstIndex(of: "\n") else { return }
        let header = text[..<newline].split(separator: " ").compactMap { Int($0) }
        guard header.count == 2 else { return }
        if header[0] != cursor && cursor != 0 { partial = "" }
        cursor = header[1]
        var lines = (partial + text[text.index(after: newline)...]).components(separatedBy: "\n")
        partial = lines.removeLast()
        for line in lines {
            if line.contains("engine: engine: fifo") { engine = line }
            else if line.range(of: #"rytmob: \d+ms IN"#, options: .regularExpression) != nil { overbridge = line }
            else if line.range(of: #"sidecar: \w+ alt"#, options: .regularExpression) != nil { gadget = line }
        }
    }
}

/// One card of the Status page: as on the Sidecar's web page, the detail's " · " parts go one per line.
struct SidecarTile: Equatable {
    enum Tone: Equatable { case plain, good, bad }
    let key: String, title: String, value: String, detail: [String], tone: Tone
}

/// One label / value row of the Status page's lower boxes (Wi-Fi, Access, MIDI bridge, SD card speed, Storage).
struct SidecarStatusRow: Equatable { let label: String, value: String }

/// Builds the Status page from `/status` and the log, worded and coloured like the Sidecar 0.4.4 web page.
enum SidecarStatusPage {
    /// First capture group of `pattern` in `text`.
    static func capture(_ pattern: String, in text: String?) -> String? {
        guard let text, let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1, let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    private static func tile(_ key: String, _ title: String, _ value: String, _ detail: String, _ tone: SidecarTile.Tone = .plain) -> SidecarTile {
        SidecarTile(key: key, title: title, value: value, detail: detail.components(separatedBy: " · "), tone: tone)
    }

    /// "sidecar.local · 169.254.61.60 · up 0:26:50"
    static func header(_ s: SidecarStatus) -> String {
        "\(s.host ?? "sidecar").local · \(s.ip ?? "–") · up \(s.uptimeText ?? "–")"
    }

    /// The machines on the Pi's USB-A ports: ("Rytm", "connected" / "not connected").
    static func boxes(_ s: SidecarStatus) -> [(name: String, state: String)] {
        (s.boxes ?? []).map { box in
            let name = (box.name ?? "?").replacingOccurrences(of: "Elektron ", with: "").replacingOccurrences(of: "Analog Rytm MKII", with: "Rytm")
            return (name, box.on == 1 ? "connected" : "not connected")
        }
    }

    static func tiles(_ s: SidecarStatus, log: SidecarLogStats) -> [SidecarTile] {
        var out: [SidecarTile] = []
        let e = log.engine
        if let c1 = capture(#"cpu c1 ([\d.]+)"#, in: e), let c2 = capture(#"c2 ([\d.]+)"#, in: e), let c3 = capture(#"c3 ([\d.]+)"#, in: e) {
            var detail = "block max \(capture(#"max (\d+) us \|"#, in: e) ?? "–") us · pass max \(capture(#"pass max (\d+)"#, in: e) ?? "–") us"
            if let mhz = s.cpu?.mhz { detail += " · \(mhz) MHz, voice budget \(s.cpu?.budgetUs.map(String.init) ?? "–") us" }
            out.append(tile("cpu", "CPU (CORES 1/2/3)", "\(c1) / \(c2) / \(c3) %", detail))
        }
        if let min = capture(#"fifo min (\d+)"#, in: e), let max = capture(#"fifo min \d+ max (\d+)"#, in: e),
           let target = capture(#"target (\d+)"#, in: e) {
            out.append(tile("fifo", "FIFO", "\(min)..\(max)", "target \(target) frames", min == "0" ? .bad : .plain))
        }
        if let under = s.underruns {
            let restart = s.restartUnderruns.map { "restart \($0) · streams \(s.streams.map(String.init) ?? "–") · " } ?? ""
            out.append(tile("under", "UNDERRUNS", String(under), restart + "glitches while playing", under > 0 ? .bad : .good))
        }
        if s.streaming == true {
            let ob = log.overbridge, gap = capture(#"gap (\d+)"#, in: ob), lost = capture(#"lost (\d+)"#, in: ob)
            let detail = ob != nil ? "IN \(capture(#"IN (\d+)/s"#, in: ob) ?? "–")/s · gap \(gap ?? "–") · lost \(lost ?? "–") · link \(s.link ?? "–")" : "link \(s.link ?? "–")"
            out.append(tile("ob", "OVERBRIDGE", "streaming", detail, (Int(gap ?? "0") ?? 0) > 0 || (Int(lost ?? "0") ?? 0) > 0 ? .bad : .good))
        } else if let link = s.link {
            out.append(tile("ob", "OVERBRIDGE", "idle", "link \(link)" + (link == "usb" ? " · no Overbridge stream" : "")))
        }
        if let streaming = s.streaming {
            let on = streaming || s.rytmMidi == true
            out.append(tile("rytm", "RYTM", on ? "attached" : "not seen",
                            (streaming ? "Overbridge" : "no stream") + " · " + (s.rytmMidi == true ? "USB MIDI" : "no MIDI"), on ? .good : .plain))
        }
        if let gadget = s.gadget { out.append(gadgetTile(s, gadget: gadget, line: log.gadget)) }
        if let temp = s.temp { out.append(temperatureTile(s, temp: temp)) }
        if let p = s.power { out.append(powerTile(p)) }
        if let web = s.web {
            let busy = (web.refused ?? 0) > 0 ? " · \(web.refused!) busy" : ""
            out.append(tile("web", "THIS PAGE", "\(web.requests ?? 0) req", "max \(web.maxus ?? 0) us · \(web.commands ?? 0) commands" + busy))
        }
        return out
    }

    private static func gadgetTile(_ s: SidecarStatus, gadget: String, line: String?) -> SidecarTile {
        let audio = "computer audio \(s.mac == true ? "on" : "off")"
        var detail = gadget == "sidecar" ? "UAC2 12/12 + MIDI" : gadget == "midi" ? "MIDI echo" : "off"
        if gadget == "sidecar" && s.usbHost == false { detail = "no computer on USB-C · \(audio)" }
        else if let line { detail = "alt \(capture(#"alt (\d+/\d+)"#, in: line) ?? "–") · \(audio) · late \(capture(#"late (\d+/\d+/\d+)"#, in: line) ?? "–")" }
        return tile("gadget", "USB-C", gadget == "0" ? "off" : gadget, detail)
    }

    private static func temperatureTile(_ s: SidecarStatus, temp: Int) -> SidecarTile {
        let low = (s.clockLow ?? 0) > 0 ? "clock lowered to \(s.clockLow!) MHz" : ""
        if s.tempWarn == true {
            return tile("temp", "TEMPERATURE", "\(temp) °C", low.isEmpty ? "SoC · running hot (warning until below 75 °C)" : "SoC · \(low) · warning until below 75 °C", .bad)
        }
        return tile("temp", "TEMPERATURE", "\(temp) °C", low.isEmpty ? "SoC" : "SoC · \(low) (hot)")
    }

    private static func powerTile(_ p: SidecarStatus.Power) -> SidecarTile {
        let bad = p.warn != nil
        var detail = p.maxCurrent.map { "\(Double($0) / 1000) A · " } ?? ""
        detail += p.uvNow == true ? "under-voltage now" : p.uvBoot == true ? "under-voltage since boot" : "no under-voltage"
        if p.throttledNow == true || p.cappedNow == true { detail += " · throttled" }
        if let note = p.note { detail += " · " + note }
        return tile("power", "POWER", p.known != true ? "unknown" : bad ? "too weak" : "ok", detail, bad ? .bad : p.known == true ? .good : .plain)
    }

    // MARK: Lower boxes

    static func wifiRows(_ s: SidecarStatus) -> [SidecarStatusRow] {
        let w = s.wifi
        let network = w?.connected == true ? "Wi-Fi · \(s.ip ?? "–")" : "Ethernet · \(s.ip ?? "–")"
        return [SidecarStatusRow(label: "Network", value: network),
                SidecarStatusRow(label: "Wi-Fi", value: w?.connected == true ? "connected" : w?.on == true ? "on" : "off"),
                SidecarStatusRow(label: "Stored network", value: w?.stored == true ? "stored" : "none")]
    }

    static func accessRows(_ s: SidecarStatus, paired: Bool) -> [SidecarStatusRow] {
        let gate = s.pair?.gate ?? "–"
        return [SidecarStatusRow(label: "Pairing code", value: "\(gate) — \(s.pair?.clients ?? 0) device(s) remembered"),
                SidecarStatusRow(label: "This Mac", value: paired ? "paired and remembered" : "not paired")]
    }

    static func bridgeRows(_ s: SidecarStatus) -> [SidecarStatusRow] {
        guard let b = s.midibridge else { return [] }
        let traffic = "to the Rytm \(bytes(b.toRytm ?? 0)) (\(b.toRytmMsgs ?? 0) msgs), from it \(bytes(b.fromRytm ?? 0)); \(b.drops ?? 0) dropped, "
            + "\(b.blocked ?? 0) OS upgrade and \(b.blockedData ?? 0) +Drive write message(s) blocked"
        return [SidecarStatusRow(label: "Bridge", value: "\(b.state ?? (b.on == true ? "on" : "off")) — port \(b.port.map(String.init) ?? "–")"),
                SidecarStatusRow(label: "Traffic", value: traffic)]
    }

    static func sdTestRows(_ s: SidecarStatus) -> [SidecarStatusRow] {
        guard let t = s.sdtest else { return [] }
        if t.state != "idle" && t.state != "done" && t.state != nil {
            return [SidecarStatusRow(label: "Verdict", value: "testing \(t.progress ?? 0) % (\(t.state!))")]
        }
        guard t.have == 1 else { return [SidecarStatusRow(label: "Verdict", value: "not tested yet")] }
        let n = { (v: Double?) in v.map { $0 == $0.rounded() ? String(Int($0)) : String(format: "%.2f", $0) } ?? "–" }
        let measured = "write \(n(t.writeMBps)) MB/s, read \(n(t.readMBps)) MB/s, 32 KB reads \(n(t.rand32Iops))/s "
            + "(99 % within \(n(t.rand32P99Ms)) ms, worst \(n(t.rand32MaxMs)) ms; \(n(t.mixedMaxMs)) ms while writing), read-ahead \(t.aheadMs ?? 0) ms"
        return [SidecarStatusRow(label: "Verdict", value: t.verdict ?? "–"), SidecarStatusRow(label: "Measured", value: measured)]
    }

    static func storageRows(_ s: SidecarStatus) -> [SidecarStatusRow] {
        let vols = s.stor?.vols ?? []
        func describe(_ v: SidecarStatus.Volume) -> String {
            [v.fs, gbText(v.freeMB, v.totalMB), v.link].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ")
        }
        var rows: [SidecarStatusRow] = []
        if let sd = vols.first(where: { $0.name == "SD" }) { rows.append(SidecarStatusRow(label: "SD card", value: describe(sd))) }
        let usb = vols.filter { ($0.name ?? "").hasPrefix("USB") && $0.state == "mounted" }
        rows.append(SidecarStatusRow(label: "USB drive", value: usb.isEmpty ? "none" : usb.map { "\($0.name!): \(describe($0))" }.joined(separator: "; ")))
        if let nvme = vols.first(where: { $0.name == "NVME" }) {
            rows.append(SidecarStatusRow(label: "NVMe SSD", value: nvme.state == "mounted" ? describe(nvme) : "not on this board"))
        }
        if let exfat = s.stor?.exfat { rows.append(SidecarStatusRow(label: "exFAT", value: exfat ? "on" : "off in this build (FAT32 drives)")) }
        if let lib = s.library {
            let files = NumberFormatter.localizedString(from: NSNumber(value: lib.files ?? 0), number: .decimal)
            rows.append(SidecarStatusRow(label: "Library", value: "\(files) files (\(bytes(lib.bytes ?? 0))), \(lib.state == "READY" ? "all hashed" : (lib.state ?? "–").lowercased()), "
                + "\(lib.dups ?? 0) duplicates (\(bytes(lib.dupBytes ?? 0)))" + ((lib.missing ?? 0) > 0 ? ", \(lib.missing!) missing" : "")))
        }
        return rows
    }

    /// "57 GB free of 59 GB", whole GB like the page.
    static func gbText(_ freeMB: Int?, _ totalMB: Int?) -> String? {
        guard let free = freeMB, let total = totalMB, total > 0 else { return nil }
        return "\(Int((Double(free) / 1024).rounded())) GB free of \(Int((Double(total) / 1024).rounded())) GB"
    }

    /// "155 MB", "2.1 GB", "0 B".
    static func bytes(_ count: Int) -> String {
        let value = Double(count), kb = 1024.0, mb = kb * kb, gb = mb * kb
        if value >= gb { return String(format: "%.1f GB", value / gb) }
        if value >= mb { return "\(Int((value / mb).rounded())) MB" }
        if value >= kb { return "\(Int((value / kb).rounded())) KB" }
        return "\(count) B"
    }
}

/// Self-test: the Status page from a /status and log captured from the real Pi (Rytm unplugged), checked against what
/// its web page showed for the same moment.
func sidecarStatusPageSelfTest() -> String {
    let json = #"{"host":"sidecar","uptime":1610,"ip":"169.254.61.60","link":"usb","gadget":"sidecar","usbHost":true,"mac":true,"clockLow":0,"#
        + #""streaming":false,"rytmMidi":false,"temp":53,"tempWarn":false,"underruns":0,"restartUnderruns":0,"streams":1,"#
        + #""cpu":{"mhz":1500,"budgetUs":125},"web":{"requests":1715,"maxus":19524,"commands":0,"refused":0},"#
        + #""power":{"known":true,"uvNow":false,"uvBoot":false,"throttledNow":false,"cappedNow":false,"maxCurrent":null,"warn":null,"note":null},"#
        + #""boxes":[{"name":"Analog Rytm MKII","on":0,"role":"host"}],"pair":{"gate":"on","clients":4},"#
        + #""midibridge":{"on":false,"state":"off","port":7330,"toRytm":0,"toRytmMsgs":0,"fromRytm":0,"drops":0,"blocked":0,"blockedData":0},"#
        + #""sdtest":{"state":"idle","have":1,"aheadMs":100,"writeMBps":4.67,"readMBps":13.04,"rand32Iops":0,"rand32P99Ms":0,"rand32MaxMs":0,"mixedMaxMs":0,"#
        + #""verdict":"too slow for streaming (7 voices): use RAM mode or a faster card (A1/A2, U3/V30)"},"#
        + #""library":{"state":"READY","files":2488,"bytes":2259818556,"dups":322,"dupBytes":162905137,"missing":0},"#
        + #""stor":{"exfat":false,"vols":[{"name":"SD","state":"mounted","fs":"FAT32","totalMB":60890,"freeMB":58651,"link":"SD HS 4-bit 50 MHz","err":0},"#
        + #"{"name":"USB","state":"absent","totalMB":0,"freeMB":0},{"name":"NVME","state":"absent"}]},"wifi":{"on":false,"connected":false,"stored":false}}"#
    let s = try! JSONDecoder().decode(SidecarStatus.self, from: Data(json.utf8))
    var log = SidecarLogStats()
    log.absorb("1428969 1429600\nNov 14 16:23:14.25 engine: engine: fifo min 96 max 96 target 96 under 0 (restart 0, streams 1) | blocks 0 max 0 us | "
               + "cpu c1 0.0 c2 0.0 c3 0.0 % | pass max 0 us | | midi 0 B\nNov 14 16:23:14.25 sidecar: timer alt 0/0 mac on pk 0 | late 0/0/0 incompl\nNov 14 16:2")
    precondition(log.cursor == 1429600 && log.engine != nil && log.gadget != nil, "log cursor and stats lines")
    let tiles = Dictionary(uniqueKeysWithValues: SidecarStatusPage.tiles(s, log: log).map { ($0.key, $0) })
    func check(_ key: String, _ value: String, _ detail: [String], _ tone: SidecarTile.Tone = .plain) {
        precondition(tiles[key]?.value == value && tiles[key]?.detail == detail && tiles[key]?.tone == tone, "\(key) tile as on the web page")
    }
    check("cpu", "0.0 / 0.0 / 0.0 %", ["block max 0 us", "pass max 0 us", "1500 MHz, voice budget 125 us"])
    check("fifo", "96..96", ["target 96 frames"])
    check("under", "0", ["restart 0", "streams 1", "glitches while playing"], .good)
    check("ob", "idle", ["link usb", "no Overbridge stream"])
    check("rytm", "not seen", ["no stream", "no MIDI"])
    check("gadget", "sidecar", ["alt 0/0", "computer audio on", "late 0/0/0"])
    check("temp", "53 °C", ["SoC"])
    check("power", "ok", ["no under-voltage"], .good)
    check("web", "1715 req", ["max 19524 us", "0 commands"])
    precondition(SidecarStatusPage.header(s) == "sidecar.local · 169.254.61.60 · up 0:26:50", "header line")
    precondition(SidecarStatusPage.boxes(s).first.map { $0.name == "Rytm" && $0.state == "not connected" } == true, "Rytm box chip")
    let storage = SidecarStatusPage.storageRows(s)
    precondition(storage[0].value == "FAT32 · 57 GB free of 59 GB · SD HS 4-bit 50 MHz" && storage[1].value == "none"
                 && storage[2].value == "not on this board", "storage rows")
    precondition(storage.last?.value.hasSuffix("files (2.1 GB), all hashed, 322 duplicates (155 MB)") == true, "library row")
    precondition(SidecarStatusPage.sdTestRows(s)[1].value == "write 4.67 MB/s, read 13.04 MB/s, 32 KB reads 0/s (99 % within 0 ms, worst 0 ms; "
                 + "0 ms while writing), read-ahead 100 ms", "SD speed measured row")
    precondition(SidecarStatusPage.bridgeRows(s)[0].value == "off — port 7330", "bridge row")
    precondition(SidecarStatusPage.accessRows(s, paired: false)[0].value == "on — 4 device(s) remembered", "access row")
    return "PASS: Sidecar Status page tiles, rows and log stats match the web page"
}
