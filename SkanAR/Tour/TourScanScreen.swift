import SwiftUI

#if targetEnvironment(simulator)
struct TourScanScreen: View {
    static let isSupported = true
    let library: ScanLibrary
    let onDone: (Tour) -> Void
    var body: some View { Color.black }
}
#else
import ARKit
import RealityKit

/// Round pictures from spot to spot, a step or two apart.
struct TourScanScreen: View {
    static var isSupported: Bool { ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) }

    let onDone: (Tour) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var scanner: TourScanner
    @State private var asksToLeave = false

    init(library: ScanLibrary, onDone: @escaping (Tour) -> Void) {
        self.onDone = onDone
        _scanner = StateObject(wrappedValue: TourScanner(library: library))
    }

    var body: some View {
        ZStack {
            TourContainer(scanner: scanner).ignoresSafeArea()
            if scanner.isTaking { aim }
            VStack(spacing: 12) {
                HStack {
                    Button { if scanner.taken == 0, !scanner.isTaking { leave() } else { asksToLeave = true } } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44).background(.regularMaterial, in: Circle())
                    }
                    .foregroundStyle(.white).accessibilityLabel("Փակել")
                    Spacer()
                    if scanner.taken > 0 {
                        Label("\(scanner.taken) կետ", systemImage: "mappin.and.ellipse").font(.headline)
                            .padding(.horizontal, 14).frame(height: 44).background(.regularMaterial, in: Capsule())
                    }
                }
                Text(scanner.message).font(.callout.weight(.medium)).multilineTextAlignment(.center)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                Spacer()
                controls
            }
            .padding()
        }
        .preferredColorScheme(.dark)
        .onAppear { scanner.start() }
        .onDisappear { scanner.stop() }
        .confirmationDialog("Դադարեցնե՞լ նկարահանումը", isPresented: $asksToLeave, titleVisibility: .visible) {
            if scanner.isTaking { Button("Այս կետը նորից սկսել") { scanner.cancelRound() } }
            Button("Ջնջել ամբողջ տուրը", role: .destructive) { scanner.discard(); leave() }
            Button("Շարունակել", role: .cancel) {}
        }
        .alert("Սխալ", isPresented: Binding(get: { scanner.errorText != nil }, set: { if !$0 { scanner.errorText = nil } })) {
            Button("Լավ", role: .cancel) {}
        } message: { Text(scanner.errorText ?? "") }
        .sensoryFeedback(.impact(weight: .medium), trigger: scanner.done)
        .sensoryFeedback(.success, trigger: scanner.taken)
    }

    private func leave() { dismiss() }

    private var aim: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.9), lineWidth: 3)
            Circle().trim(from: 0, to: CGFloat(scanner.done) / CGFloat(max(scanner.total, 1)))
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 6, lineCap: .round)).rotationEffect(.degrees(-90)).padding(-9)
        }
        .frame(width: 76, height: 76).allowsHitTesting(false).accessibilityHidden(true)
    }

    @ViewBuilder private var controls: some View {
        if scanner.isFinishing {
            VStack(spacing: 10) {
                ProgressView(value: scanner.progress).tint(.accentColor)
                Text("Կարում եմ նկարները… մնաց \(scanner.waiting) կետ").font(.callout)
            }
            .padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        } else if scanner.isTaking {
            Text("\(scanner.done) / \(scanner.total)").font(.title3.bold()).monospacedDigit()
                .padding(.horizontal, 20).padding(.vertical, 10).background(.regularMaterial, in: Capsule())
        } else {
            VStack(spacing: 10) {
                Button(action: scanner.beginRound) {
                    Label(scanner.taken == 0 ? "Նկարել առաջին կետը" : "Նկարել այստեղ", systemImage: "camera.aperture").font(.headline).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).disabled(!scanner.canBegin)
                if scanner.taken > 0 {
                    Button { scanner.finish { tour in dismiss(); onDone(tour) } } label: {
                        Label("Ավարտել տուրը", systemImage: "checkmark").font(.headline).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .controlSize(.large)
        }
    }
}

private struct TourContainer: UIViewRepresentable {
    let scanner: TourScanner
    func makeUIView(context: Context) -> ARView { scanner.arView }
    func updateUIView(_ view: ARView, context: Context) {}
}

@MainActor
private final class TourScanner: NSObject, ObservableObject, ARSessionDelegate {
    @Published private(set) var message = "Մի քիչ շարժիր հեռախոսը, որ տեղը գտնի"
    @Published private(set) var isTaking = false
    @Published private(set) var canBegin = false
    @Published private(set) var isFinishing = false
    @Published private(set) var taken = 0
    @Published private(set) var done = 0
    @Published private(set) var total = 0
    /// Rounds still being sewn.
    @Published private(set) var waiting = 0
    @Published private(set) var progress = 0.0
    @Published var errorText: String?

    let arView = ARView(frame: .zero)
    private let library: ScanLibrary
    private var tour = Tour(name: "Տուր " + Date().formatted(date: .numeric, time: .shortened))
    private var round: TourRound?
    private var shots: [PanoramaShot] = []
    private var photos: [URL] = []
    private var isBusy = false
    /// Grows with every new round, so that a late photo cannot end up in the wrong one.
    private var roundNumber = 0
    private var last: (time: TimeInterval, place: simd_float4x4)?
    /// How fast the phone turned and moved during the last second.
    private var speeds: [(time: TimeInterval, turning: Float, moving: Float)] = []
    private var retries = 0
    private var dots: [ModelEntity] = []
    private var shownNext: Int?
    private let dotAnchor = AnchorEntity(world: .zero)
    private let work: URL
    private let writer = DispatchQueue(label: "am.skanar.tour.photos", qos: .userInitiated)
    private let sewer = DispatchQueue(label: "am.skanar.tour.sew", qos: .utility)
    private var whenSewn: (() -> Void)?
    private var isRunning = false

    init(library: ScanLibrary) {
        self.library = library
        work = FileManager.default.temporaryDirectory.appendingPathComponent("Tour-" + UUID().uuidString, isDirectory: true)
    }

    // MARK: Session

    func start() {
        guard !isRunning else { return }
        isRunning = true
        let configuration = ARWorldTrackingConfiguration()
        if let format = ARWorldTrackingConfiguration.recommendedVideoFormatForHighResolutionFrameCapturing { configuration.videoFormat = format }
        configuration.frameSemantics = .sceneDepth
        configuration.planeDetection = [.horizontal]
        DepthFrame.useLatestCorrection()
        arView.automaticallyConfigureSession = false
        arView.scene.addAnchor(dotAnchor)
        arView.session.delegate = self
        arView.session.run(configuration)
        UIApplication.shared.isIdleTimerDisabled = true
        do { try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true) } catch { errorText = error.localizedDescription }
    }

    func stop() {
        isRunning = false
        // The camera must not stay dark for the next screen.
        Task { await Self.setExposure(0) }
        arView.session.pause()
        arView.session.delegate = nil
        UIApplication.shared.isIdleTimerDisabled = false
        let work = work
        // Rounds still in line need their photos first.
        sewer.async { try? FileManager.default.removeItem(at: work) }
    }

    func sessionShouldAttemptRelocalization(_ session: ARSession) -> Bool { true }

    func session(_ session: ARSession, didFailWithError error: Error) { errorText = error.localizedDescription }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let place = frame.camera.transform, before = last
        last = (frame.timestamp, place)
        guard case .normal = frame.camera.trackingState else {
            set(canBegin: false)
            say(taken == 0 ? "Մի քիչ շարժիր հեռախոսը, որ տեղը գտնի" : "Տեղը կորավ։ Հեռախոսն ուղղիր արդեն նկարած տեղին")
            return
        }
        let position = SIMD3(place.columns.3.x, place.columns.3.y, place.columns.3.z)
        let forward = -SIMD3(place.columns.2.x, place.columns.2.y, place.columns.2.z)
        guard round != nil else { set(canBegin: true); sayDistance(position); return }
        showDots(position, forward)
        guard let before, frame.timestamp - before.time < 0.5 else { return }
        let passed = max(frame.timestamp - before.time, 0.001)
        let turned = acos(min(max(simd_dot(place.columns.2, before.place.columns.2), -1), 1)) / Float(passed)
        let moved = simd_distance(place.columns.3, before.place.columns.3) / Float(passed)
        speeds.append((frame.timestamp, turned, moved))
        speeds.removeAll { $0.time < frame.timestamp - 1 }
        guard !isBusy else { return }
        // The last three pictures together, because a single one jitters.
        let recent = speeds.suffix(3), count = Float(recent.count)
        let blur = TourRound.blur(turning: recent.reduce(0) { $0 + $1.turning } / count, moving: recent.reduce(0) { $0 + $1.moving } / count,
                                  exposure: Float(frame.camera.exposureDuration), focal: Self.focal(frame.camera))
        switch round?.advise(position: position, forward: forward, blur: blur, passed: passed) {
        case .comeBack: say("Հեռացար կետից։ Հետ արի ու տեղում պտտվիր")
        case .hold: say("Պահիր անշարժ…")
        case .shoot: shoot(frame, forward)
        default: say("Օղակը տար նարնջագույն կետի վրա։ Տեղում պտտվիր")
        }
    }

    private func sayDistance(_ position: SIMD3<Float>) {
        let near = tour.points.map { simd_distance(SIMD2($0.eye[0], $0.eye[2]), SIMD2(position.x, position.z)) }.min()
        guard let near else { say("Կանգնիր մուտքի մոտ, հեռախոսը պահիր կրծքի բարձրության"); return }
        let text = String(format: "%.1f մ", near)
        if near < 1 { say("Վերջին կետից \(text)։ Քայլիր մինչև 1.5-2.5 մ") } else if near <= 2.8 { say("\(text)՝ լավ հեռավորություն է։ Նկարիր այստեղ") } else { say("\(text)՝ հեռու է։ Մոտեցիր, որ քայլելը սահուն լինի") }
    }

    /// The camera reports sixty times a second; the screen is redrawn only for news.
    private func say(_ text: String) { if message != text { message = text } }
    private func set(canBegin value: Bool) { if canBegin != value { canBegin = value } }

    /// Focal length in pixels of the photo as it is stored.
    private static func focal(_ camera: ARCamera) -> Float {
        camera.intrinsics.columns.0.x * 4032 / Float(max(camera.imageResolution.width, 1))
    }

    // MARK: One round

    func beginRound() {
        guard let place = last?.place, round == nil, canBegin else { return }
        let position = SIMD3(place.columns.3.x, place.columns.3.y, place.columns.3.z)
        let new = TourRound(position: position, forward: -SIMD3(place.columns.2.x, place.columns.2.y, place.columns.2.z))
        round = new
        roundNumber += 1
        (shots, photos, done, total, isBusy, retries) = ([], [], 0, new.total, false, 0)
        for _ in 0..<new.total {
            let dot = ModelEntity(mesh: .generateSphere(radius: 0.028), materials: [UnlitMaterial(color: .white)])
            dotAnchor.addChild(dot)
            dots.append(dot)
        }
        isTaking = true
    }

    func cancelRound() {
        round = nil
        roundNumber += 1
        photos.forEach { try? FileManager.default.removeItem(at: $0) }
        (shots, photos, isBusy) = ([], [], false)
        clearDots()
        isTaking = false
    }

    private func clearDots() {
        dots.forEach { $0.removeFromParent() }
        dots = []
        shownNext = nil
    }

    /// The dots hang around the lens itself, so that they show directions and not places.
    private func showDots(_ position: SIMD3<Float>, _ forward: SIMD3<Float>) {
        guard let round else { return }
        let isShorter = dots.count > round.left.count, next = round.next(forward)
        while dots.count > round.left.count { dots.removeLast().removeFromParent() }
        let isNew = isShorter || next != shownNext
        shownNext = next
        for (index, dot) in dots.enumerated() {
            dot.position = position + round.left[index] * 1.5
            guard isNew else { continue }
            let isNext = index == next
            dot.scale = SIMD3(repeating: isNext ? 1.7 : 1)
            dot.model?.materials = [UnlitMaterial(color: isNext ? .systemOrange : .white.withAlphaComponent(0.75))]
        }
    }

    private func shoot(_ frame: ARFrame, _ forward: SIMD3<Float>) {
        guard let depth = DepthFrame.read(frame) else { return }
        isBusy = true
        let number = roundNumber, needsDark = Self.isBurnt(frame.capturedImage)
        Task {
            var taken: [(shot: PanoramaShot, url: URL)] = []
            if let first = await photo(depth, isDark: false) {
                taken.append(first)
                if needsDark, number == roundNumber {
                    say("Լույսը շատ է, մի նկար էլ եմ անում։ Մի շարժվիր")
                    await Self.setExposure(-2.5)
                    if let second = await photo(depth, isDark: true) { taken.append(second) }
                    await Self.setExposure(0)
                }
            }
            guard number == roundNumber, round != nil, !taken.isEmpty else {
                taken.forEach { try? FileManager.default.removeItem(at: $0.url) }
                if number == roundNumber { isBusy = false }
                return
            }
            keep(taken, forward)
        }
    }

    /// One full-size photo on disk; nil when the hand shook or the camera refused.
    private func photo(_ depth: DepthFrame, isDark: Bool) async -> (shot: PanoramaShot, url: URL)? {
        let session = arView.session
        let taken: ARFrame? = await withCheckedContinuation { done in
            session.captureHighResolutionFrame { frame, _ in done.resume(returning: frame) }
        }
        guard let taken else { return nil }
        let camera = taken.camera, around = speeds.filter { abs($0.time - taken.timestamp) < 0.06 }
        if !around.isEmpty, !isDark, retries < 3 {
            let count = Float(around.count)
            let blur = TourRound.blur(turning: around.reduce(0) { $0 + $1.turning } / count, moving: around.reduce(0) { $0 + $1.moving } / count,
                                      exposure: Float(camera.exposureDuration), focal: Self.focal(camera))
            // The hand moved between the order and the photo.
            if blur > (round?.allowedBlur ?? 2) * 1.6 { retries += 1; return nil }
        }
        let url = work.appendingPathComponent(UUID().uuidString + ".jpg"), picture = taken.capturedImage, writer = writer
        let size: (width: Int, height: Int)? = await withCheckedContinuation { done in
            writer.async { done.resume(returning: try? TourPictures.write(picture, to: url)) }
        }
        guard let size else { return nil }
        func axis(_ column: SIMD4<Float>) -> SIMD3<Float> { SIMD3(column.x, column.y, column.z) }
        let lens = camera.intrinsics, place = camera.transform
        let sx = Float(size.width) / Float(camera.imageResolution.width), sy = Float(size.height) / Float(camera.imageResolution.height)
        return (PanoramaShot(
            depth: depth, axisX: axis(place.columns.0), axisY: axis(place.columns.1), axisZ: axis(place.columns.2), position: axis(place.columns.3),
            focalX: lens.columns.0.x * sx, focalY: lens.columns.1.y * sy, centreX: lens.columns.2.x * sx, centreY: lens.columns.2.y * sy,
            width: size.width, height: size.height, isDark: isDark), url)
    }

    /// Lamps and windows that are nothing but white: more than half a percent of the picture.
    private static func isBurnt(_ buffer: CVPixelBuffer) -> Bool {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard CVPixelBufferGetPlaneCount(buffer) > 0, let base = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) else { return false }
        let width = CVPixelBufferGetWidthOfPlane(buffer, 0), height = CVPixelBufferGetHeightOfPlane(buffer, 0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0), bytes = base.assumingMemoryBound(to: UInt8.self)
        var white = 0, all = 0
        for row in Swift.stride(from: 0, to: height, by: 8) { for column in Swift.stride(from: 0, to: width, by: 8) {
            all += 1
            if bytes[row * stride + column] >= 248 { white += 1 }
        } }
        return white * 200 > all
    }

    /// Exposure in steps of the camera, zero for its own choice. Waits until pictures show it.
    private static func setExposure(_ bias: Float) async {
        guard let camera = ARWorldTrackingConfiguration.configurableCaptureDeviceForPrimaryCamera else { return }
        do { try camera.lockForConfiguration() } catch { return }
        camera.setExposureTargetBias(min(max(bias, camera.minExposureTargetBias), camera.maxExposureTargetBias), completionHandler: nil)
        camera.unlockForConfiguration()
        try? await Task.sleep(for: .milliseconds(450))
    }

    private func keep(_ taken: [(shot: PanoramaShot, url: URL)], _ forward: SIMD3<Float>) {
        shots += taken.map(\.shot)
        photos += taken.map(\.url)
        round?.took(forward)
        done = round?.done ?? 0
        (isBusy, retries) = (false, 0)
        if round?.left.isEmpty == true { endRound() }
    }

    private func endRound() {
        guard let heading = round?.heading else { return }
        let shots = shots, photos = photos, id = (tour.points.map(\.id).max() ?? 0) + 1
        let main = shots.filter { !$0.isDark }, eye = main.reduce(SIMD3<Float>(repeating: 0)) { $0 + $1.position } / Float(max(main.count, 1))
        tour.points.append(Tour.Point(id: id, eye: [eye.x, eye.y, eye.z], floor: eye.y - 1.4, look: heading, tiles: TourPictures.tilesAcross))
        round = nil
        roundNumber += 1
        (self.shots, self.photos) = ([], [])
        clearDots()
        isTaking = false
        taken += 1
        waiting += 1
        let library = library, tourID = tour.id
        sewer.async { [weak self] in
            let result = Result {
                try TourPictures.finish(shots, photos: photos, point: id, tour: tourID, library: library) { share in
                    Task { @MainActor in self?.progress = share }
                }
            }
            photos.forEach { try? FileManager.default.removeItem(at: $0) }
            Task { @MainActor in self?.sewn(id, result) }
        }
    }

    private func sewn(_ id: Int, _ result: Result<Panorama, Error>) {
        waiting -= 1
        guard !isDiscarded else { return }
        switch result {
        case .success(let picture):
            if let index = tour.points.firstIndex(where: { $0.id == id }), let floor = picture.floor { tour.points[index].floor = floor }
            finished.insert(id)
            // Saved after every point: a flat battery costs one spot, not the whole shop.
            do { try library.save(savedTour) } catch { errorText = error.localizedDescription }
        case .failure(let error):
            tour.points.removeAll { $0.id == id }
            taken = tour.points.count
            errorText = "Մի կետը չստացվեց, նորից նկարիր։ " + error.localizedDescription
        }
        if waiting == 0 { whenSewn?() }
    }

    private var finished: Set<Int> = []
    private var isDiscarded = false

    /// Only points whose pictures are on disk.
    private var savedTour: Tour {
        var copy = tour
        copy.points.removeAll { !finished.contains($0.id) }
        return copy
    }

    func finish(then use: @escaping (Tour) -> Void) {
        isFinishing = true
        arView.session.pause()
        let end = { [weak self] in
            guard let self else { return }
            guard !self.savedTour.points.isEmpty else { self.isFinishing = false; self.isRunning = false; self.start(); return }
            use(self.savedTour)
        }
        whenSewn = end
        if waiting == 0 { end() }
    }

    func discard() {
        isDiscarded = true
        whenSewn = nil
        let library = library, id = tour.id
        sewer.async { try? library.deleteTour(id) }
    }
}
#endif

/// What makes a tour look good is decided before the first photo.
struct TourSheet: View {
    let onStart: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("3D տուր").font(.title2.bold())
                row("lightbulb", "Լույսերը վառիր, տեղը հավաքիր", "Լույսը նկարելու ընթացքում չփոխվի։ Մարդիկ թող կադրից դուրս լինեն։")
                row("camera.aperture", "Սրբիր տեսախցիկի ապակին", "Մատնահետքից լամպերի շուրջը մշուշ է լինում։")
                row("arrow.triangle.2.circlepath", "Տեղում պտտվիր", "Հեռախոսը կանգուն պահիր, օղակը տար նարնջագույն կետերի վրա ու մի պահ չշարժվես։ Ինքն է նկարում, երբ ձեռքդ հանգիստ է։")
                row("figure.walk", "Քայլիր 1.5-2.5 մ ու կրկնիր", "Ամեն դռան մեջ էլ մի կետ արա։ Ինչքան խիտ են կետերը, այնքան սահուն է քայլելը։")
                row("exclamationmark.triangle", "Հայելի և ապակի", "Հայելու ուղիղ դիմաց մի կանգնիր, կերևաս։ Ապակու մոտ կարող են կարեր երևալ։")
                Button(action: onStart) {
                    Label("Սկսել", systemImage: "camera.aperture").font(.headline).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
            }
            .padding(24)
        }
    }

    private func row(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.title2).frame(width: 34).foregroundStyle(Color.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}
