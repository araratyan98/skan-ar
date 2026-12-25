import AVFoundation
import CoreMotion
import RealityKit
import SwiftUI

/// Fast: one walk around, then straight to 3D. Best: three heights and the underside.
/// Car: part of something large that stays in place, for making new parts on a computer.
enum ScanQuality { case fast, best, car }

#if !targetEnvironment(simulator)
/// Drives one scan: aim → box → photos → 3D model.
@MainActor
final class CaptureFlow: ObservableObject {
    enum Phase: Equatable {
        case preparing
        case aiming
        case adjustingBox
        case shooting
        case saving
        case building(Double)
        case done(ScanItem)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .preparing
    @Published private(set) var session: ObjectCaptureSession?
    @Published private(set) var photoCount = 0
    @Published private(set) var hint: String?
    @Published private(set) var canFlip = true
    @Published private(set) var passCompleted = false
    @Published private(set) var pass = 1
    @Published private(set) var canShoot = false
    @Published private(set) var remaining: TimeInterval?

    static var isSupported: Bool {
        ObjectCaptureSession.isSupported && PhotogrammetrySession.isSupported
    }

    var canFinish: Bool { photoCount >= ScanLibrary.minimumPhotos }

    let quality: ScanQuality
    private let id: UUID
    private let library: ScanLibrary
    private let resuming: Bool
    private var lastState: ObjectCaptureSession.CaptureState?
    private var cameraAttempts = 0
    private var started = false
    private var closed = false
    private var watchers: [Task<Void, Never>] = []
    private var builder: Task<Void, Never>?
    private let motion = CMMotionManager()
    private var lastShot: CMQuaternion?
    private var lapDone = false
    private var hasProblem = false
    /// One lap is enough for a clean model only with this many views.
    static let fastPhotos = 40

    init(library: ScanLibrary, quality: ScanQuality, resume scan: PendingScan? = nil) {
        self.quality = quality
        self.library = library
        id = scan?.id ?? UUID()
        resuming = scan != nil
        photoCount = scan?.photoCount ?? 0
    }

    func start() {
        // The system may hide and show the screen once while it opens.
        guard !started || closed else { return }
        if case .done = phase { return }
        started = true
        closed = false
        UIApplication.shared.isIdleTimerDisabled = true
        // Photos that already exist are never thrown away for a new start.
        let hasPhotos = library.pending().contains { $0.id == id }
        if resuming || hasPhotos { build() } else { connectCamera() }
    }

    // MARK: Capture

    /// A camera that a previous screen has just let go of needs a moment.
    func connectCamera() {
        let access = AVCaptureDevice.authorizationStatus(for: .video)
        if access == .denied || access == .restricted {
            phase = .failed("Տեսախցիկը արգելված է։ Միացրու՝ Settings → Skan AR → Camera")
            return
        }
        session?.cancel()
        releaseSession()
        phase = .preparing
        let pause = cameraAttempts == 0 ? 0.3 : 1.2
        cameraAttempts += 1
        builder = Task { [weak self] in
            try? await Task.sleep(for: .seconds(pause))
            guard let self, !Task.isCancelled, !self.closed else { return }
            self.startCapture()
        }
    }

    private func startCapture() {
        // A failed attempt may have left files that would stop the next one.
        library.discardWork(id)
        do {
            try library.prepareWork(id, area: quality == .car)
        } catch {
            phase = .failed(error.localizedDescription)
            return
        }
        let session = ObjectCaptureSession()
        var configuration = ObjectCaptureSession.Configuration()
        configuration.checkpointDirectory = library.checkpointFolder(id)
        // Extra photos that the phone cannot use still make the model on a computer finer.
        configuration.isOverCaptureEnabled = quality == .car
        self.session = session
        lapDone = false
        lastShot = nil
        motion.deviceMotionUpdateInterval = 0.1
        motion.startDeviceMotionUpdates()
        watch(session)
        session.start(imagesDirectory: library.imagesFolder(id), configuration: configuration)
        handle(session.state, from: session)
        watchers.append(Task { [weak self] in await self?.supervise(session) })
    }

    /// Update messages can be missed, for example one sent before anyone listened. Reading
    /// the state directly as well means the screen can never wait for a lost message.
    private func supervise(_ session: ObjectCaptureSession) async {
        let begin = ContinuousClock.now
        while !Task.isCancelled, self.session === session {
            handle(session.state, from: session)
            guard self.session === session else { return }
            if photoCount != session.numberOfShotsTaken { photoCount = session.numberOfShotsTaken }
            if canShoot != session.canRequestImageCapture { canShoot = session.canRequestImageCapture }
            shootWhileMoving(session)
            if phase == .preparing, ContinuousClock.now - begin > .seconds(12) {
                cameraDidNotStart(session)
                return
            }
            try? await Task.sleep(for: .milliseconds(phase == .shooting ? 150 : 400))
        }
    }

    /// Takes a photo at every five degrees of the walk, more often than the system does by
    /// itself. One lap then gives enough views, and nobody has to wait for the shutter.
    private func shootWhileMoving(_ session: ObjectCaptureSession) {
        guard phase == .shooting, quality != .car else { return }
        if quality == .fast, lapDone, photoCount >= Self.fastPhotos {
            lapDone = false
            finishShooting()
            return
        }
        guard !hasProblem, !passCompleted, session.canRequestImageCapture,
              photoCount < (quality == .fast ? 70 : 160), let now = motion.deviceMotion?.attitude.quaternion
        else { return }
        if let last = lastShot {
            let same = abs(now.w * last.w + now.x * last.x + now.y * last.y + now.z * last.z)
            guard 2 * acos(min(same, 1)) > 5 * .pi / 180 else { return }
        }
        lastShot = now
        session.requestImageCapture()
    }

    private func cameraDidNotStart(_ session: ObjectCaptureSession) {
        if cameraAttempts < 2 {
            connectCamera()
            return
        }
        let details = "\(session.state), \(session.cameraTracking)"
        session.cancel()
        releaseSession()
        phase = .failed("Տեսախցիկը չմիացավ։ Փակիր տեսախցիկ օգտագործող մյուս հավելվածներն ու տեսազանգերը և նորից փորձիր։\n(\(details))")
    }

    var canRetryCamera: Bool { !resuming && !canFinish }

    func retryCamera() {
        cameraAttempts = 0
        connectCamera()
    }

    private func watch(_ session: ObjectCaptureSession) {
        watchers = [
            Task { [weak self] in
                for await state in session.stateUpdates { self?.handle(state, from: session) }
            },
            Task { [weak self] in
                for await feedback in session.feedbackUpdates { self?.handle(feedback) }
            },
            Task { [weak self] in
                for await count in session.numberOfShotsTakenUpdates { self?.photoCount = count }
            },
            Task { [weak self] in
                for await completed in session.userCompletedScanPassUpdates {
                    self?.handlePass(completed)
                }
            },
            Task { [weak self] in
                for await ready in session.canRequestImageCaptureUpdates { self?.canShoot = ready }
            }
        ]
    }

    private func handle(_ state: ObjectCaptureSession.CaptureState, from source: ObjectCaptureSession) {
        guard !closed, source === session, state != lastState else { return }
        lastState = state
        switch state {
        case .initializing: phase = .preparing
        case .ready: phase = .aiming
        case .detecting: phase = .adjustingBox
        case .capturing: phase = .shooting
        case .finishing: phase = .saving
        case .completed:
            releaseSession()
            build()
        case .failed(let error):
            releaseSession()
            phase = .failed(error.localizedDescription)
        @unknown default: break
        }
    }

    private func handle(_ feedback: Set<ObjectCaptureSession.Feedback>) {
        canFlip = !feedback.contains(.objectNotFlippable)
        hasProblem = !feedback.isDisjoint(with: [
            .movingTooFast, .outOfFieldOfView, .objectTooClose, .objectTooFar, .environmentTooDark, .overCapturing])
        // Most blocking problem first: only one hint fits on the screen.
        let messages: [(ObjectCaptureSession.Feedback, String)] = [
            (.environmentTooDark, "Շատ մութ է, լույս միացրու"),
            (.objectNotDetected, "Առարկան չեմ գտնում, պահիր կենտրոնում"),
            (.outOfFieldOfView, "Առարկան դուրս է եկել կադրից"),
            (.movingTooFast, "Ավելի դանդաղ շարժվիր"),
            (.objectTooClose, "Մի քիչ հեռացիր"),
            (.objectTooFar, "Մի քիչ մոտեցիր"),
            (.environmentLowLight, "Լույսը քիչ է, որակը կտուժի"),
            (.overCapturing, "Այս կողմը հերիք է, անցիր մյուսին")
        ]
        hint = messages.first { feedback.contains($0.0) }?.1
    }

    private func handlePass(_ completed: Bool) {
        switch quality {
        case .fast:
            guard completed, !lapDone else { return }
            lapDone = true
            // Too few views yet: keep the camera going instead of stopping with a poor model.
            if photoCount < Self.fastPhotos { session?.beginNewScanPass() }
        case .best: passCompleted = completed
        case .car: break
        }
    }

    /// Takes a photo now instead of waiting for the automatic one.
    func shoot() { session?.requestImageCapture() }

    func selectObject() {
        guard let session else { return }
        if !session.startDetecting() {
            hint = "Առարկան չգտա։ Մոտեցիր և պահիր կենտրոնում"
        }
    }

    func resetBox() { _ = session?.resetDetection() }
    /// From the box, or for a car part directly: without a box the system scans the whole area.
    func startShooting() { session?.startCapturing() }
    var isLapDone: Bool { lapDone }

    func anotherPass() {
        passCompleted = false
        pass += 1
        session?.beginNewScanPass()
    }

    func flipped() {
        passCompleted = false
        session?.beginNewScanPassAfterFlip()
    }

    func finishShooting() {
        passCompleted = false
        session?.finish()
    }

    /// The capture session holds the camera and a lot of memory, so it goes away
    /// before reconstruction starts.
    private func releaseSession() {
        watchers.forEach { $0.cancel() }
        watchers = []
        motion.stopDeviceMotionUpdates()
        lastState = nil
        session = nil
    }

    // MARK: Reconstruction

    func build() {
        phase = .building(0)
        builder = Task { [weak self] in await self?.runReconstruction() }
    }

    private func runReconstruction() async {
        do {
            try? FileManager.default.removeItem(at: library.draftModelURL(id))
            var configuration = PhotogrammetrySession.Configuration()
            configuration.checkpointDirectory = library.checkpointFolder(id)
            // A car part has no background to cut away: everything in view is wanted.
            if quality == .car { configuration.isObjectMaskingEnabled = false }
            let session = try PhotogrammetrySession(
                input: library.imagesFolder(id), configuration: configuration)
            // Leaving the screen midway must also stop the heavy work.
            defer { if session.isProcessing { session.cancel() } }
            // iOS supports only the `.reduced` level of detail.
            let request = PhotogrammetrySession.Request.modelFile(
                url: library.draftModelURL(id), detail: .reduced, geometry: nil)
            try session.process(requests: [request])

            outputs: for try await output in session.outputs {
                if Task.isCancelled { return }
                switch output {
                case .requestProgress(_, let fraction): phase = .building(fraction)
                case .requestProgressInfo(_, let info): remaining = info.estimatedRemainingTime
                case .requestError(_, let error): throw error
                case .processingComplete: break outputs
                case .processingCancelled: return
                default: break
                }
            }
            guard !closed else { return }
            let size = Self.measure(library.draftModelURL(id))
            let name = (quality == .car ? "Մեքենա " : "Սկան ") + Date().formatted(date: .numeric, time: .shortened)
            phase = .done(try library.finish(id, name: name, size: size, keepPhotos: quality == .car))
        } catch {
            guard !closed else { return }
            phase = .failed(error.localizedDescription)
        }
    }

    private static func measure(_ url: URL) -> ModelSize? {
        guard let model = try? ModelEntity.loadModel(contentsOf: url) else { return nil }
        let extents = model.visualBounds(relativeTo: nil).extents
        return ModelSize(width: extents.x, height: extents.y, depth: extents.z)
    }

    // MARK: Closing

    /// Keeps the photos when there are enough to build a model later.
    func close() {
        guard !closed else { return }
        closed = true
        UIApplication.shared.isIdleTimerDisabled = false
        builder?.cancel()
        session?.cancel()
        releaseSession()
        if case .done = phase { return }
        if !library.pending().contains(where: { $0.id == id }) {
            library.discardWork(id)
        }
    }
}
#endif
