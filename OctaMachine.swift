import Cocoa
import CoreMIDI

/// Registers the Octatrack self-tests and command-line tools with the shared app.
final class OctaMachineRegistration: MonitorMachineRegistration {
    override class var entry: MonitorMachineEntry {
        MonitorMachineEntry(order: 1, selfTest: octaMachineSelfTest, commands: [], machine: "octa", makeLane: { OctaLaneState(lane: $0) }, shortName: "OCT", title: "Octatrack MKII · octabam",
           liveHardware: "octatrack", usbDevices: [USBDeviceID(vendor: 0x1935, product: 0x0002)],
           menuItems: { monitor in
            let remote = NSMenuItem(title: "Octatrack Remote…", action: #selector(Monitor.openOctaRemote), keyEquivalent: "")
            let card = NSMenuItem(title: "Octatrack Card…", action: #selector(Monitor.openOctaCard), keyEquivalent: "")
            for item in [remote, card] { item.target = monitor }
            return [remote, card]
        },
           primaryClick: PrimaryClick(hint: "click for Remote") { $0.openOctaRemote() },
           didLoad: { rows in OctaBAMDetector.observe { rows.forEach { $0.octaBAMDevicesChanged() } } })
    }
}

/// Octatrack self-tests that used to run inline in MonitorMain.swift.
private func octaMachineSelfTest() {
    testOctaBAMIdentification()
    let octa = channelChoices(device: "octa", count: 20, mono: false)
    precondition(octa.count == 30, "ten pairs × (stereo, L, R)")
    for pair in 0..<10 {
        let (stereo, left, right) = (octa[pair * 3], octa[pair * 3 + 1], octa[pair * 3 + 2])
        precondition(!stereo.mono && stereo.index == pair && stereo.pair == pair, "pair \(pair + 1) stereo")
        precondition(left.mono && left.index == pair * 2 && left.pair == pair, "pair \(pair + 1) left mono")
        precondition(right.mono && right.index == pair * 2 + 1 && right.pair == pair, "pair \(pair + 1) right mono never crosses into the next pair")
    }
    precondition(octa[0].name == "T1 · 1–2" && octa[1].name == "T1 L · 1" && octa[2].name == "T1 R · 2")
    precondition(octa[24].name == "Main · 17–18" && octa[24].index == 8 && octa[27].name == "Cue · 19–20" && octa[27].index == 9)
    precondition(channelChoices(device: "octa", count: 20, mono: true).count == 30, "the Stereo/Mono switch does not apply to the Octatrack")
    let masterStereo = channelChoices(device: "octa", count: 20, mono: false, track8Master: true, cueStudio: true)
    precondition(masterStereo[21].name == "Master · 15–16" && masterStereo[21].index == 7)
    precondition(masterStereo[22].name == "Master L · 15" && masterStereo[23].name == "Master R · 16")
    precondition(masterStereo[27].name == "Cue S · 19–20" && masterStereo[27].index == 9)
    precondition(channelChoices(device: "octa", count: 8, mono: false).count == 12, "a non-octabam layout still offers pair / L / R")
    precondition(toggleOctaMono(current: nil, single: octa[1], choice: octa[2]) == [0, 1], "Shift-click T1 R while T1 L plays: both mono channels")
    precondition(toggleOctaMono(current: nil, single: octa[0], choice: octa[2]) == [0], "Shift-click T1 R off the 1–2 pair: only T1 L is left")
    precondition(toggleOctaMono(current: nil, single: octa[0], choice: octa[4]) == [0, 1, 2], "Shift-click T2 L while the 1–2 pair plays: added")
    precondition(toggleOctaMono(current: [0, 1, 16], single: nil, choice: octa[2]) == [0, 16], "Shift-click a selected channel turns only that one off")
    precondition(toggleOctaMono(current: [16], single: nil, choice: octa[25]).isEmpty, "Shift-click the last channel off: silence")
    precondition(toggleOctaMono(current: [16], single: nil, choice: octa[0]) == [0, 1, 16], "Shift-click a pair adds both of its channels")
    precondition(toggleOctaMono(current: [0, 1, 16], single: nil, choice: octa[0]) == [16], "Shift-click a lit pair removes both of its channels")
    precondition(octaClickToggling(octa[0], single: octa[0], channels: nil) == [], "second click on the only pair: silence, no replacement")
    precondition(octaClickToggling(octa[1], single: octa[1], channels: nil) == [], "second click on the only mono channel: silence")
    precondition(octaClickToggling(octa[2], single: octa[1], channels: nil) == nil, "click an unlit key: it becomes the selection")
    precondition(octaClickToggling(octa[0], single: octa[3], channels: nil) == nil, "T1 pair is not the T2 pair")
    precondition(octaClickToggling(octa[2], single: nil, channels: [0, 1, 16]) == [0, 16], "click one lit key of several: only it goes off")
    precondition(octaClickToggling(octa[0], single: nil, channels: [0, 1, 16]) == [16], "click a pair lit by both its channels: the whole pair goes off")
    precondition(octaClickToggling(octa[0], single: nil, channels: [0, 16]) == nil, "a half-selected pair is unlit: clicking selects it")
    precondition(octaClickToggling(octa[0], single: nil, channels: []) == nil, "from silence a click selects")
    let frames: [Float] = (0..<40).map { Float($0) }   // two frames × 20 channels
    let (dualL, dualR) = sumMonitorMix(frames, channels: 20, weights: octaMonoMix([0, 1]))
    let (pairL, pairR) = selectPair(frames, channels: 20, pair: 0)
    precondition(dualL == [1, 41] && dualR == dualL, "mono 1 + mono 2 = two centred signals in both speakers")
    precondition(pairL == [0, 20] && pairR == [1, 21] && (pairL != dualL || pairR != dualR), "the 1–2 pair keeps its own stereo routing")
    let (mainCueL, mainCueR) = sumMonitorMix(frames, channels: 20, weights: octaMonoMix([16, 19]))
    precondition(mainCueL == [35, 75] && mainCueR == mainCueL, "Main L + Cue R mix as independent mono channels")
    let gridWidth = OctaMetrics.width - 2 * OctaMetrics.margin, gridHeight = octaGridHeight(pairs: 10)
    let octaGrid = octaGridLayout(pairs: 10, width: gridWidth, height: gridHeight)
    precondition(octaGrid.keys.count == 30 && octaGrid.labels.count == 10 && octaGrid.modeKeys.count == 4, "one key per choice, one slot per pair, four mode keys")
    let gridBounds = NSRect(x: 0, y: 0, width: gridWidth, height: gridHeight)
    let placed = octaGrid.keys + octaGrid.labels + octaGrid.modeKeys
    precondition(placed.allSatisfy { gridBounds.contains($0) }, "everything fits the grid")
    for (a, first) in placed.enumerated() { for second in placed[(a + 1)...] { precondition(!first.intersects(second), "nothing overlaps") } }
    func keyX(_ pair: Int, _ offset: Int) -> CGFloat { octaGrid.keys[pair * 3 + offset].minX }
    precondition((0..<4).allSatisfy { octaGrid.labels[$0].minX == 0 && octaGrid.labels[$0 + 4].maxX == gridWidth }, "T1–T4 far left, T5–T8 far right")
    precondition((0..<4).allSatisfy { octaGrid.labels[$0].minY == octaGrid.labels[$0 + 4].minY && octaGrid.keys[$0 * 3].minY == octaGrid.keys[($0 + 4) * 3].minY },
                 "both halves share each row")
    precondition(octaGrid.labels[0].maxX < keyX(0, 0) && keyX(0, 0) < keyX(0, 1) && keyX(0, 1) < keyX(0, 2), "left: T | pair | L | R")
    precondition(keyX(4, 1) < keyX(4, 2) && keyX(4, 2) < keyX(4, 0) && octaGrid.keys[12].maxX < octaGrid.labels[4].minX, "right: L | R | pair | T")
    precondition(abs(keyX(0, 0) - (gridWidth - octaGrid.keys[12].maxX)) < 0.01 && abs(keyX(0, 2) - (gridWidth - octaGrid.keys[13].maxX)) < 0.01, "halves mirror exactly")
    precondition(octaGrid.keys[24].minY == octaGrid.keys[27].minY && octaGrid.keys[24].minY < octaGrid.keys[21].minY, "Main and Cue share the bottom row")
    precondition(keyX(9, 0) < keyX(9, 1) && keyX(9, 1) < keyX(9, 2) && octaGrid.labels[9].maxX <= keyX(9, 0) && keyX(9, 0) > gridWidth / 2, "right: CUE | 19–20 | 19 | 20")
    let centre = NSRect(x: OctaMetrics.sideWidth, y: octaGrid.divider.maxY, width: gridWidth - 2 * OctaMetrics.sideWidth, height: gridHeight - octaGrid.divider.maxY)
    precondition(centre.width > 100 && placed.allSatisfy { !$0.intersects(centre) }, "the centre above MAIN / CUE stays empty")
    print("PASS: Track 8 Normal/Master and Cue Normal/Studio labels preserve routing")
    print("PASS: Octatrack ten pairs (T1–T8, Main, Cue), each stereo or L / R mono; pairs never cross")
    print("INFO: Octatrack panel font = \(panelFont(15).fontName)")
    precondition(octaSpaceAction(keyCode: 49, isRepeat: false, hovering: true, typing: false, playing: nil) == .play, "Space plays when state is unknown")
    precondition(octaSpaceAction(keyCode: 49, isRepeat: false, hovering: true, typing: false, playing: false) == .play)
    precondition(octaSpaceAction(keyCode: 49, isRepeat: false, hovering: true, typing: false, playing: true) == .stop, "Space again stops")
    precondition(octaSpaceAction(keyCode: 49, isRepeat: true, hovering: true, typing: false, playing: true) == .swallow, "held Space sends nothing more")
    precondition(octaSpaceAction(keyCode: 49, isRepeat: false, hovering: false, typing: false, playing: true) == .pass, "pointer outside: Space is not ours")
    precondition(octaSpaceAction(keyCode: 49, isRepeat: false, hovering: true, typing: true, playing: false) == .pass, "typing in BPM keeps Space")
    precondition(octaSpaceAction(keyCode: 0, isRepeat: false, hovering: true, typing: false, playing: false) == .pass, "other keys pass")
    print("PASS: Octatrack Space = Play / Stop only while hovering, not typing, no repeats")
    print("PASS: Octatrack mirrored grid: T1–T4 left (T|pair|L|R), T5–T8 right (L|R|pair|T), MAIN/CUE row, empty centre, no overlaps")
    print("PASS: Octatrack Shift-click mono multi-selection: toggles, each channel centred, never the stereo pair; every key toggles, second click = off")
    precondition(OctaChannelLight.audioKey(selected: false, assigned: true) == .ready && OctaChannelLight.ready.capColor == octaReadyGreen, "audio ready = green")
    precondition(OctaChannelLight.audioKey(selected: true, assigned: true).capColor == octaAudioRed, "audio selected = red")
    precondition(OctaChannelLight.audioKey(selected: false, assigned: false).capColor == octaUnassignedGray, "audio unassigned = grey")
    precondition(OctaChannelLight.midiKey(selected: true, connected: true).capColor == octaMIDIYellow, "MIDI track selected = yellow")
    precondition(OctaChannelLight.midiKey(selected: false, connected: true) == .ready && OctaChannelLight.midiKey(selected: false, connected: false) == .unassigned, "MIDI idle = green, grey without port")
    precondition(!OctaChannelLight.ready.isSelected && !OctaChannelLight.unassigned.isSelected, "green and grey are idle")
    precondition(octaMIDIKeyFrames(width: 672).count == 8, "eight MIDI track keys")
    let labelChoices = channelChoices(device: "octa", count: 20, mono: false)
    func trackLight(_ pair: Int, _ monitored: Set<Int>, assigned: Bool = true, midi: Bool = false) -> OctaChannelLight {
        octaTrackLight(pair: pair, monitored: monitored, assigned: assigned, midiSelected: midi)
    }
    precondition(trackLight(0, [0]) == .audio && trackLight(0, [1]) == .audio, "T1 L or R = red")
    precondition(trackLight(0, octaMonitoredChannels(single: labelChoices[0], channels: nil)) == .audio, "T1 stereo = red")
    precondition(trackLight(1, [0, 1]) == .ready && trackLight(1, [], assigned: false) == .unassigned, "other tracks green / grey")
    precondition(trackLight(2, [], midi: true) == .midi && trackLight(2, [4], midi: true) == .audio, "MIDI yellow; audio red wins")
    precondition(trackLight(8, octaMonitoredChannels(single: labelChoices[24], channels: nil)) == .audio, "Main 17–18 = red")
    let trackSlots = octaGrid.labels[0..<8]
    precondition(trackSlots.allSatisfy { $0.size == trackSlots.first!.size && abs($0.width - $0.height) < 12 }, "eight identical, nearly square track keys")
    precondition(octaMonitoredChannels(single: labelChoices[24], channels: []).isEmpty, "last channel off = no red label")
    print("PASS: Octatrack lights: audio keys green / red / grey, separate MIDI track keys M1–M8 green / yellow / grey")
    print("PASS: Octatrack compact backlit track keys T1–T8: red audio > yellow MIDI > green / grey; Main / Cue audio only")
    print("PASS: octabam MAIN 17–18, stereo, mono, and invalid-pair handling")
    precondition(MonitorMachineRegistration.entry(for: "octa")?.primaryClick != nil, "OT left-click opens Remote")
    precondition(MonitorMachineRegistration.entry(for: "deluge")?.primaryClick == nil, "the Deluge logo keeps listen/stop")
    print("PASS: Octatrack left-click always opens the REMOTE panel; Card only from the menu or Remote")
    print(octaSidetrackKeySelfTest())
    print(octaRemoteSelfTest())
    print(octaRemoteSyncSelfTest())
    print(octaCardSelfTest())
    print(octaCardShortcutSelfTest())
    print(octaSamplerSelfTest())
    print(octaSliceEditSelfTest())
}

/// The Octatrack's right-click menu actions on the shared app delegate.
extension Monitor {
    /// Left-click on the OT logo and right-click "Octatrack Remote…": always the panel's REMOTE tab, never the last-used
    /// page or the Card window. An open panel is switched and focused, not closed or opened twice.
    @objc func openOctaRemote() {
        guard let index = rows.firstIndex(where: { $0.preferred == "octa" }) else { return }
        rows[index].octaPage = 3
        rows[index].layoutOcta()
        items[index].isVisible = true
        if !popovers[index].isShown { showPopover(index) }
        NSApp.activate(ignoringOtherApps: true)
        // Activation can raise an open Card window; the REMOTE panel takes the keyboard instead.
        popovers[index].contentViewController?.view.window?.makeKeyAndOrderFront(nil)
    }
    @objc func openOctaCard() { showOctaCard() }
}
