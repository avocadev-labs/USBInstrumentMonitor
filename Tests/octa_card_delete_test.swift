import Foundation

// Regression: deleting a card sample must always leave a Mac copy, even when the Mac mirror never had it.
// Runs in a temp folder only. Build + run through Tests/run_octa_card_delete_test.sh.
let fm = FileManager.default
let root = fm.temporaryDirectory.appendingPathComponent("octa-delete-test-\(UUID().uuidString)")
defer { try? fm.removeItem(at: root) }
let card = root.appendingPathComponent("card"), mirror = root.appendingPathComponent("mirror/SET")
try fm.createDirectory(at: card.appendingPathComponent("AUDIO/LOOPS"), withIntermediateDirectories: true)
try fm.createDirectory(at: mirror, withIntermediateDirectories: true)
let payload = Data(repeating: 7, count: 64)
try payload.write(to: card.appendingPathComponent("AUDIO/LOOPS/lonely.wav"))
let store = OctaCardStore(setRoot: card, mirrorSet: mirror, isCard: true)
let sample = OctaCardSample(path: "AUDIO/LOOPS/lonely.wav", info: nil, bytes: 64, hasOT: false, usedBy: [])
_ = try store.delete(sample)
let saved = (fm.enumerator(at: root.appendingPathComponent("mirror"), includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
    .contains { $0.lastPathComponent == "lonely.wav" && (try? Data(contentsOf: $0)) == payload }
precondition(!fm.fileExists(atPath: card.appendingPathComponent("AUDIO/LOOPS/lonely.wav").path), "card file removed")
precondition(saved, "no Mac copy of a deleted card sample that was never mirrored")
print("PASS: card delete keeps a Mac copy")
