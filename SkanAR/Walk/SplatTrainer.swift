import Foundation
import Msplat

/// Grows splats out of pictures, on the graphics chip of the phone itself.
enum SplatTrainer {
    struct Plan: Equatable {
        /// Pictures looked at, one after the other.
        var steps = 4000
        /// Most splats that one part of a home may have.
        var splats = 450_000
        /// Longer side of the pictures while learning.
        var edge = 1440
    }

    struct Report: Sendable {
        var share: Double
        var splats: Int
        /// What the place looks like so far, now and then.
        var picture: RGBAFrame?
    }

    /// `folder` holds `transforms.json`, the points and the pictures; the result is written to `ply`.
    /// `hold` is asked before every step and waits while the app is in the background.
    static func train(
        _ folder: URL, to ply: URL, pictures: Int, width: Int, height: Int, plan: Plan,
        hold: @Sendable () async throws -> Void = {}, report: @Sendable (Report) -> Void
    ) async throws {
        let session = try await MsplatSession(
            datasetURL: folder, options: options(width: width, height: height, plan: plan), config: config(plan, pictures: pictures), maximumGaussianCount: plan.splats)
        do {
            let pose = try await session.cameraPose(at: 0)
            for step in 0..<plan.steps {
                try Task.checkCancellation()
                try await hold()
                let stats = try await session.step()
                let isPicture = step % max(plan.steps / 25, 1) == plan.steps / 50
                guard step % 20 == 0 || isPicture else { continue }
                report(Report(share: Double(step) / Double(plan.steps), splats: stats.splatCount, picture: isPicture ? try await session.renderRGBA(pose: pose) : nil))
            }
            try await session.exportPLY(to: ply)
            try await session.close()
        } catch {
            try? await session.close()
            throw error
        }
    }

    /// Bytes that learning will need at its peak, as the trainer estimates it.
    static func memory(_ plan: Plan, width: Int, height: Int) throws -> Int64 {
        let steps = Int32(plan.steps), change = config(plan, pictures: 1).resolutionSchedule
        return try TrainingPlan(
            inputDimensions: TrainingImageDimensions(width: width, height: height), inputDecodeScale: options(width: width, height: height, plan: plan).downscaleFactor,
            iterationBudget: steps,
            stages: [TrainingResolutionStage(iterations: 1...change - 1, downscaleFactor: 4), TrainingResolutionStage(iterations: change...change * 2 - 1, downscaleFactor: 2),
                     TrainingResolutionStage(iterations: change * 2...steps, downscaleFactor: 1)],
            targetSHDegree: 1, maximumGaussianCount: plan.splats, appearanceMode: .rgbGains).estimatedPeakMemory
    }

    /// Fewer splats rather than being thrown out by the system in the middle of the work.
    static func fitting(_ wish: Plan, width: Int, height: Int, free: Int64) -> Plan {
        var plan = wish
        // An estimate that cannot be made is no reason not to try.
        while free > 0, plan.splats > 120_000, let need = try? memory(plan, width: width, height: height), need > free * 9 / 10 {
            plan.splats = plan.splats * 4 / 5
            if plan.splats < 250_000 { plan.edge = min(plan.edge, 960) }
        }
        return plan
    }

    static func options(width: Int, height: Int, plan: Plan) -> DatasetOptions {
        DatasetOptions(downscaleFactor: max(Float(max(width, height)) / Float(plan.edge), 1), prefetchTrainingTargets: true)
    }

    static func config(_ plan: Plan, pictures: Int) -> TrainingConfig {
        var config = TrainingConfig()
        let steps = Int32(plan.steps)
        config.iterations = steps
        // Coarse pictures first: a quarter, then half, then full size for most of the time.
        config.numDownscales = 2
        config.resolutionSchedule = max(steps / 8, 1)
        config.shDegree = 1
        config.shDegreeInterval = max(steps / 4, 1)
        // The seeds come from the depth sensor and lie well already, so growing can start soon
        // and end early enough for the last details to settle.
        config.warmupLength = max(steps / 12, 100)
        config.refineEvery = 100
        config.resetAlphaEvery = 1_000
        config.stopDensifyAt = steps * 6 / 10
        // Results in metres, where the walk was.
        config.keepCrs = true
        // The camera changes its exposure while walking, and does not know its place exactly.
        config.appearanceMode = .rgbGains
        config.refineCameraPoses = true
        config.bgColor = (0.5, 0.5, 0.5)
        return config
    }
}
