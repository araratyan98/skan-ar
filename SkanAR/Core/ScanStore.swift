import SwiftUI

@MainActor
final class ScanStore: ObservableObject {
    let library: ScanLibrary
    @Published private(set) var items: [ScanItem] = []
    @Published private(set) var plans: [FloorPlan] = []
    @Published private(set) var spaces: [SpaceModel] = []
    @Published private(set) var tours: [Tour] = []
    @Published private(set) var walks: [Walk] = []
    @Published private(set) var pending: [PendingScan] = []
    @Published var errorText: String?

    @Published private(set) var calibration = DepthCalibration.stored

    /// Pairs of what the phone measured and what a laser or tape said.
    func learn(_ checks: [(measured: Double, real: Double)], with applied: DepthCalibration.Applied?) {
        guard let applied, !checks.isEmpty else { return }
        for check in checks { _ = calibration.add(measured: check.measured, real: check.real, with: applied) }
        calibration.store()
    }

    func setCalibration(on: Bool) {
        calibration.isOn = on
        calibration.store()
    }

    func forgetCalibration() {
        calibration.clear()
        calibration.store()
    }

    var calibrationText: String? {
        guard let error = calibration.usualError else { return nil }
        let before = String(format: "Հեռախոսը միջինը %.1f սմ էր տարբերվում", error.before * 100)
        return calibration.checks.count < 2 ? before : before + "։ Հաջորդ չափումները կճշտվեն"
    }

    init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        library = ScanLibrary(root: documents)
        reload()
    }

    func reload() {
        items = library.items()
        plans = library.plans()
        spaces = library.spaces()
        tours = library.tours()
        walks = library.walks()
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

    func save(_ walk: Walk) {
        perform { try library.save(walk) }
    }

    func delete(_ walk: Walk) {
        perform { try library.deleteWalk(walk.id) }
    }

    func deletePictures(of walk: Walk) {
        perform { try library.deleteWalkPictures(walk.id) }
    }

    func save(_ tour: Tour) {
        perform { try library.save(tour) }
    }

    func delete(_ tour: Tour) {
        perform { try library.deleteTour(tour.id) }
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

extension DepthCalibration {
    private static let key = "depthCalibration"

    static var stored: DepthCalibration {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(DepthCalibration.self, from: $0) } ?? DepthCalibration()
    }

    func store() { UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.key) }
}
