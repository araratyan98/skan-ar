import SwiftUI

@MainActor
final class ScanStore: ObservableObject {
    let library: ScanLibrary
    @Published private(set) var items: [ScanItem] = []
    @Published private(set) var plans: [FloorPlan] = []
    @Published private(set) var spaces: [SpaceModel] = []
    @Published private(set) var pending: [PendingScan] = []
    @Published var errorText: String?

    init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        library = ScanLibrary(root: documents)
        reload()
    }

    func reload() {
        items = library.items()
        plans = library.plans()
        spaces = library.spaces()
        pending = library.pending()
    }

    func update(_ item: ScanItem) {
        perform { try library.save(item) }
    }

    func delete(_ item: ScanItem) {
        perform { try library.delete(item.id) }
    }

    func save(_ plan: FloorPlan) {
        perform { try library.save(plan) }
    }

    func delete(_ plan: FloorPlan) {
        perform { try library.deletePlan(plan.id) }
    }

    func save(_ space: SpaceModel, dots: SpaceDots? = nil) {
        perform { try library.save(space, dots: dots) }
    }

    func delete(_ space: SpaceModel) {
        perform { try library.deleteSpace(space.id) }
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
