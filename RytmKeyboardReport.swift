import Foundation

/// Markdown tables for RYTM_KEYBOARD.md, generated from the default bindings, the capability registry and the conflict
/// detector (`--keyboard-reference`), so the document can never drift from the code.
func rytmKeyboardReferenceMarkdown() -> String {
    let bindings = RytmKeyboardLayoutManager.defaults()
    func cell(_ text: String) -> String { text.replacingOccurrences(of: "|", with: "\\|") }
    var out = "### Default key map (letters pad layout)\n\n| Context | Key | Action | MIDI class |\n|---|---|---|---|\n"
    for layer in RytmKeyLayer.allCases {
        for binding in bindings where binding.layer == layer {
            guard let action = binding.action else { continue }
            out += "| \(layer.title) | `\(cell(binding.title))` | \(cell(action.title)) | \(RytmCapabilityRegistry.capability(action).kind.rawValue) |\n"
        }
    }
    out += "\n### Pad keys by pad mode\n\n| Pad mode | Class | What is sent |\n|---|---|---|\n"
    for mode in RytmPadMode.allCases {
        let capability = RytmCapabilityRegistry.pad(mode: mode)
        out += "| \(mode.title) | \(capability.kind.rawValue) | \(cell(capability.evidence)) |\n"
    }
    out += "\n### Capability matrix (every action)\n\n| Action | Class | Evidence | Tested on hardware |\n|---|---|---|---|\n"
    for action in RytmKeyAction.all {
        let capability = RytmCapabilityRegistry.capability(action)
        out += "| \(cell(action.title)) | \(capability.kind.title) | \(cell(capability.evidence)) | \(capability.hardwareTested ? "yes" : "no") |\n"
    }
    out += "\n### Conflict matrix of the default map\n\n| Kind | Status | Detail |\n|---|---|---|\n"
    for conflict in RytmShortcutConflictDetector.conflicts(bindings) {
        out += "| \(conflict.kind.rawValue) | \(conflict.resolved ? "resolved by design" : "UNRESOLVED") | \(cell(conflict.message)) |\n"
    }
    return out
}
