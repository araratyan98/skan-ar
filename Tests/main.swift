import Foundation

// Runs on any machine:  swiftc SkanAR/Core/ScanLibrary.swift Tests/main.swift -o t && ./t
var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok   " : "FAIL ", what)
    if !ok { failures += 1 }
}

let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
let lib = ScanLibrary(root: root)
func addPhotos(_ id: UUID, _ count: Int) throws {
    try lib.prepareWork(id)
    for n in 0..<count { try Data([1]).write(to: lib.imagesFolder(id).appendingPathComponent("\(n).HEIC")) }
}

check(lib.items().isEmpty && lib.pending().isEmpty, "empty library reads as empty")

let first = UUID(), second = UUID(), short = UUID()
try addPhotos(first, 25)
try addPhotos(short, 3)
check(lib.pending() == [PendingScan(id: first, photoCount: 25)], "only captures with enough photos can be resumed")

do {
    _ = try lib.finish(first, name: "x", size: nil)
    check(false, "finish without a model must throw")
} catch {
    check(lib.pending().count == 1, "failed finish keeps the photos")
    check(lib.items().isEmpty, "failed finish adds nothing to the library")
}

let size = ModelSize(width: 0.42, height: 0.8, depth: 0.054)
try Data([9]).write(to: lib.draftModelURL(first))
_ = try lib.finish(first, name: "Աթոռ", size: size, date: Date(timeIntervalSince1970: 1))
check(!FileManager.default.fileExists(atPath: lib.workFolder(first).path), "finish drops the photos")

try addPhotos(second, 20)
try Data([9]).write(to: lib.draftModelURL(second))
var newer = try lib.finish(second, name: "Սեղան", size: nil, date: Date(timeIntervalSince1970: 2))
check(lib.items().map(\.name) == ["Սեղան", "Աթոռ"], "newest first")

newer.name = "Նոր"; newer.correction = 1.5
try lib.save(newer)
check(lib.items().first == newer, "edits survive a reload")

check(size.label == "42 × 80 × 5.4 սմ", "size label: \(size.label)")
check(size.scaled(by: 2).label == "84 × 160 × 11 սմ", "scaled label")

try Data("broken".utf8).write(to: lib.folder(second).appendingPathComponent("meta.json"))
check(lib.items().count == 1, "a damaged entry does not hide the others")
try lib.delete(first)
check(lib.items().isEmpty, "delete")
try? FileManager.default.removeItem(at: root)
exit(failures == 0 ? 0 : 1)
