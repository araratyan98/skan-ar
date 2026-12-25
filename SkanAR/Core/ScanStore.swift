import SwiftUI

@MainActor
final class ScanStore: ObservableObject {
    let library: ScanLibrary
    @Published private(set) var items: [ScanItem] = []
    @Published private(set) var pending: [PendingScan] = []
    @Published var errorText: String?

    init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        library = ScanLibrary(root: documents)
        reload()
    }

    func reload() {
        items = library.items()
        pending = library.pending()
    }

    func update(_ item: ScanItem) {
        perform { try library.save(item) }
    }

    func delete(_ item: ScanItem) {
        perform { try library.delete(item.id) }
    }

    func discard(_ scan: PendingScan) {
        library.discardWork(scan.id)
        reload()
    }

    private func perform(_ work: () throws -> Void) {
        do { try work() } catch { errorText = error.localizedDescription }
        reload()
    }
}
