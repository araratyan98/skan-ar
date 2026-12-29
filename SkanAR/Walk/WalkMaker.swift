#if canImport(Msplat)
import Msplat
import os
import SwiftUI

/// Works on a walk part by part. Every finished part is stored, so a stop costs one part at most.
@MainActor
final class WalkMaker: ObservableObject {
    enum Quality: String, CaseIterable, Identifiable {
        case quick, fine
        var id: Self { self }

        var plan: SplatTrainer.Plan {
            switch self {
            case .quick: SplatTrainer.Plan(steps: 1500, splats: 250_000, edge: 960)
            case .fine: SplatTrainer.Plan(steps: 5000, splats: 450_000, edge: 1440)
            }
        }
    }

    /// The one that is running, whichever screen is open: the graphics chip can serve only one.
    static let shared = WalkMaker()

    @Published private(set) var walk: Walk?
    @Published private(set) var part = 0
    @Published private(set) var share = 0.0
    @Published private(set) var secondsLeft: Double?
    @Published private(set) var picture: UIImage?
    @Published private(set) var note: String?
    @Published var errorText: String?
    private var task: Task<Void, Never>?
    private let gate = WalkGate()

    var isRunning: Bool { task != nil }

    /// iOS lets nobody use the graphics chip in the background.
    func setActive(_ isActive: Bool) { gate.isOpen = isActive }

    func stop() { task?.cancel() }

    func start(_ first: Walk, quality: Quality, store: ScanStore) {
        guard task == nil else { return }
        (walk, share, secondsLeft, picture, errorText) = (first, 0, nil, nil, nil)
        UIApplication.shared.isIdleTimerDisabled = true
        task = Task { [library = store.library] in
            do {
                var walk = first
                for index in walk.parts.indices where walk.parts[index].splats == 0 {
                    (part, share, secondsLeft) = (index, 0, nil)
                    walk = try await make(index, of: walk, quality: quality, library: library)
                    self.walk = walk
                    store.reload()
                }
            } catch is CancellationError {
            } catch { errorText = error.localizedDescription }
            task = nil
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    private func make(_ index: Int, of walk: Walk, quality: Quality, library: ScanLibrary) async throws -> Walk {
        let folder = library.walkPart(index, of: walk.id), ply = folder.appendingPathComponent("trained.ply"), gate = gate
        var plan = quality.plan
        // A browser on a phone shows about two million splats smoothly, however large the home.
        plan.splats = min(plan.splats, max(1_800_000 / walk.parts.count, 150_000))
        plan = try fitting(plan, walk)
        let began = ContinuousClock.now
        try await SplatTrainer.train(folder, to: ply, pictures: walk.parts[index].pictures, width: walk.width, height: walk.height, plan: plan, hold: { try await gate.pass() }) { report in
            Task { @MainActor [weak self] in
                guard let self else { return }
                share = report.share
                note = gate.isHot ? "Հեռախոսը տաք է, մի քիչ դանդաղ եմ գնում" : nil
                let spent = Double((ContinuousClock.now - began).components.seconds)
                // Later steps take longer than the first ones, on small pictures.
                if report.share > 0.3 { secondsLeft = spent / report.share * (1 - report.share) * 1.15 }
                if let frame = report.picture { picture = Self.image(frame) }
            }
        }
        (share, secondsLeft) = (1, nil)
        let done = try await Task.detached(priority: .userInitiated) {
            try library.finishPart(index, of: walk, ply: ply) { try ($0 as NSData).compressed(using: .zlib) as Data }
        }.value
        try? FileManager.default.removeItem(at: ply)
        return done
    }

    /// Fewer splats rather than being thrown out by iOS in the middle of the work.
    private func fitting(_ wish: SplatTrainer.Plan, _ walk: Walk) throws -> SplatTrainer.Plan {
        var plan = wish
        let free = Int64(os_proc_available_memory())
        while plan.splats > 120_000 {
            let scale = max(Float(max(walk.width, walk.height)) / Float(plan.edge), 1), quarter = Int32(max(plan.steps / 8, 1))
            let need = try TrainingPlan(
                inputDimensions: TrainingImageDimensions(width: walk.width, height: walk.height), inputDecodeScale: scale, iterationBudget: Int32(plan.steps),
                stages: [TrainingResolutionStage(iterations: 1...quarter, downscaleFactor: 4), TrainingResolutionStage(iterations: quarter + 1...quarter * 2, downscaleFactor: 2),
                         TrainingResolutionStage(iterations: quarter * 2 + 1...Int32(plan.steps), downscaleFactor: 1)],
                targetSHDegree: 1, maximumGaussianCount: plan.splats, appearanceMode: .rgbGains).estimatedPeakMemory
            if free == 0 || need < free * 9 / 10 { return plan }
            plan.splats = plan.splats * 4 / 5
            if plan.splats < 250_000 { plan.edge = min(plan.edge, 960) }
        }
        return plan
    }

    /// The camera's pictures lie on their side; the phone was held upright.
    private static func image(_ frame: RGBAFrame) -> UIImage? {
        guard let provider = CGDataProvider(data: frame.data as CFData),
              let image = CGImage(width: frame.width, height: frame.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: frame.bytesPerRow,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return UIImage(cgImage: image, scale: 1, orientation: .right)
    }
}

/// Lets the work through only while the app is in front, and slowly while the phone is hot.
final class WalkGate: @unchecked Sendable {
    private let lock = NSLock()
    private var open = true

    var isOpen: Bool {
        get { lock.withLock { open } }
        set { lock.withLock { open = newValue } }
    }

    var isHot: Bool { ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue }

    func pass() async throws {
        while !isOpen || ProcessInfo.processInfo.thermalState == .critical { try await Task.sleep(for: .milliseconds(300)) }
        if ProcessInfo.processInfo.thermalState == .serious { try await Task.sleep(for: .milliseconds(40)) }
    }
}
#endif
