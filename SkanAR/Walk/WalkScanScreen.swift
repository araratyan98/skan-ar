import SwiftUI

#if targetEnvironment(simulator)
struct WalkScanScreen: View {
    static let isSupported = true
    let library: ScanLibrary
    let onDone: (Walk) -> Void
    var body: some View { Color.black }
}
#else
import ARKit
import CoreImage
import RealityKit

/// Walking through a home while the phone picks its pictures by itself.
struct WalkScanScreen: View {
    static var isSupported: Bool { ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) }

    let onDone: (Walk) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var scanner: WalkScanner
    @State private var asksToLeave = false

    init(library: ScanLibrary, onDone: @escaping (Walk) -> Void) {
        self.onDone = onDone
        _scanner = StateObject(wrappedValue: WalkScanner(library: library))
    }

    var body: some View {
        ZStack {
            WalkContainer(scanner: scanner).ignoresSafeArea()
            VStack(spacing: 12) {
                HStack(alignment: .top) {
                    Button { if scanner.pictures == 0 { scanner.discard(); dismiss() } else { asksToLeave = true } } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44).background(.regularMaterial, in: Circle())
                    }
                    .foregroundStyle(.white).accessibilityLabel("Փակել")
                    Spacer()
                    if scanner.pictures > 0 { WalkMap(path: scanner.path).frame(width: 120, height: 120).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18)) }
                }
                Text(scanner.message).font(.callout.weight(.medium)).multilineTextAlignment(.center)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(scanner.isTooFast ? AnyShapeStyle(Color.red.opacity(0.85)) : AnyShapeStyle(.regularMaterial), in: RoundedRectangle(cornerRadius: 20))
                Spacer()
                controls
            }
            .padding()
        }
        .preferredColorScheme(.dark)
        .onAppear { scanner.start() }
        .onDisappear { scanner.stop() }
        .confirmationDialog("Դադարեցնե՞լ նկարահանումը", isPresented: $asksToLeave, titleVisibility: .visible) {
            Button("Ջնջել այս նկարահանումը", role: .destructive) { scanner.discard(); dismiss() }
            Button("Շարունակել", role: .cancel) {}
        }
        .alert("Սխալ", isPresented: Binding(get: { scanner.errorText != nil }, set: { if !$0 { scanner.errorText = nil } })) {
            Button("Լավ", role: .cancel) {}
        } message: { Text(scanner.errorText ?? "") }
    }

    @ViewBuilder private var controls: some View {
        if scanner.isFinishing {
            ProgressView("Դասավորում եմ նկարները…").padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        } else if scanner.isWalking {
            if !scanner.missing.isEmpty {
                VStack(spacing: 8) {
                    Text("Այստեղ դեռ չես նայել").font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 10) { ForEach(scanner.missing, id: \.self) { side in Label(side.title, systemImage: side.icon).labelStyle(.titleAndIcon) } }
                        .font(.callout.weight(.semibold)).foregroundStyle(.orange)
                }
                .padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            }
            HStack {
                Text("\(scanner.pictures) նկար").font(.headline).monospacedDigit().frame(maxWidth: .infinity)
                Button { scanner.finish { walk in dismiss(); onDone(walk) } } label: { Label("Ավարտել", systemImage: "checkmark").font(.headline).frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).disabled(scanner.pictures < 40)
            }
            .controlSize(.large)
        } else {
            Button(action: scanner.begin) { Label("Սկսել քայլելը", systemImage: "figure.walk").font(.headline).frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).controlSize(.large).disabled(!scanner.canBegin)
        }
    }
}

private extension WalkCoverage.Side {
    var title: String {
        switch self {
        case .ahead: "առաջ"
        case .left: "ձախ"
        case .right: "աջ"
        case .behind: "հետ"
        case .up: "վերև"
        case .down: "ներքև"
        }
    }

    var icon: String {
        switch self {
        case .ahead: "arrow.up.to.line"
        case .left: "arrow.left"
        case .right: "arrow.right"
        case .behind: "arrow.uturn.backward"
        case .up: "arrow.up"
        case .down: "arrow.down"
        }
    }
}

/// The way so far, seen from above.
private struct WalkMap: View {
    let path: [SIMD3<Float>]

    var body: some View {
        Canvas { context, size in
            guard let last = path.last else { return }
            let xs = path.map(\.x), zs = path.map(\.z), low = SIMD2(xs.min()!, zs.min()!), high = SIMD2(xs.max()!, zs.max()!)
            let wide = max(high.x - low.x, high.y - low.y, 3), scale = (min(size.width, size.height) - 24) / CGFloat(wide)
            func at(_ place: SIMD3<Float>) -> CGPoint {
                CGPoint(x: size.width / 2 + CGFloat(place.x - (low.x + high.x) / 2) * scale, y: size.height / 2 + CGFloat(place.z - (low.y + high.y) / 2) * scale)
            }
            var line = Path()
            line.addLines(path.map(at))
            context.stroke(line, with: .color(.orange), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            let here = at(last)
            context.fill(Path(ellipseIn: CGRect(x: here.x - 5, y: here.y - 5, width: 10, height: 10)), with: .color(.white))
        }
        .accessibilityLabel("Անցած ճանապարհը")
    }
}

private struct WalkContainer: UIViewRepresentable {
    let scanner: WalkScanner
    func makeUIView(context: Context) -> ARView { scanner.arView }
    func updateUIView(_ view: ARView, context: Context) {}
}

@MainActor
private final class WalkScanner: NSObject, ObservableObject, ARSessionDelegate {
    @Published private(set) var message = "Մի քիչ շարժիր հեռախոսը, որ տեղը գտնի"
    @Published private(set) var isTooFast = false
    @Published private(set) var canBegin = false
    @Published private(set) var isWalking = false
    @Published private(set) var isFinishing = false
    @Published private(set) var pictures = 0
    @Published private(set) var path: [SIMD3<Float>] = []
    @Published private(set) var missing: [WalkCoverage.Side] = []
    @Published var errorText: String?

    let arView = ARView(frame: .zero)
    private let library: ScanLibrary
    private let id = UUID()
    private var picker = WalkPicker()
    private var coverage = WalkCoverage()
    private var frames: [WalkFrame] = []
    /// The phone corrects its map while one walks on. Marks left on the way move with it, and
    /// the pictures taken near a mark are moved the same way in the end.
    private var marks: [(anchor: ARAnchor, first: Int)] = []
    private var last: (time: TimeInterval, place: simd_float4x4)?
    private var speeds: [(turning: Float, moving: Float)] = []
    private var lastLook: TimeInterval = 0
    private var lastFast: TimeInterval = 0
    private var writing = 0
    private var isRunning = false
    private let queue = DispatchQueue(label: "am.skanar.walk", qos: .userInitiated)
    private static let most = 1600

    init(library: ScanLibrary) { self.library = library }

    // MARK: Session

    func start() {
        guard !isRunning else { return }
        isRunning = true
        let configuration = ARWorldTrackingConfiguration()
        configuration.frameSemantics = .sceneDepth
        configuration.planeDetection = [.horizontal, .vertical]
        DepthFrame.useLatestCorrection()
        arView.automaticallyConfigureSession = false
        arView.session.delegate = self
        arView.session.run(configuration)
        Self.limitExposure(true)
        UIApplication.shared.isIdleTimerDisabled = true
        do { try FileManager.default.createDirectory(at: library.walkData(id), withIntermediateDirectories: true) } catch { errorText = error.localizedDescription }
    }

    func stop() {
        isRunning = false
        Self.limitExposure(false)
        arView.session.pause()
        arView.session.delegate = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }

    /// While walking a little noise is better than smear: noise averages out over the pictures.
    private static func limitExposure(_ isOn: Bool) {
        guard let camera = ARWorldTrackingConfiguration.configurableCaptureDeviceForPrimaryCamera, (try? camera.lockForConfiguration()) != nil else { return }
        camera.activeMaxExposureDuration = isOn ? CMTime(value: 1, timescale: 100) : .invalid
        camera.unlockForConfiguration()
    }

    func sessionShouldAttemptRelocalization(_ session: ARSession) -> Bool { true }

    func session(_ session: ARSession, didFailWithError error: Error) { errorText = error.localizedDescription }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let place = frame.camera.transform, before = last
        last = (frame.timestamp, place)
        guard case .normal = frame.camera.trackingState else {
            set(canBegin: false)
            say(pictures == 0 ? "Մի քիչ շարժիր հեռախոսը, որ տեղը գտնի" : "Տեղը կորավ։ Կանգնիր ու հեռախոսն ուղղիր արդեն նկարած տեղին", fast: pictures > 0)
            return
        }
        guard isWalking else { set(canBegin: true); say("Կանգնիր մուտքի մոտ ու սկսիր", fast: false); return }
        guard let before, frame.timestamp - before.time < 0.3 else { return }
        let passed = Float(max(frame.timestamp - before.time, 0.001))
        speeds.append((acos(min(max(simd_dot(place.columns.2, before.place.columns.2), -1), 1)) / passed, simd_distance(place.columns.3, before.place.columns.3) / passed))
        if speeds.count > 3 { speeds.removeFirst() }
        let position = SIMD3(place.columns.3.x, place.columns.3.y, place.columns.3.z), forward = -SIMD3(place.columns.2.x, place.columns.2.y, place.columns.2.z)
        let count = Float(speeds.count)
        let blur = TourRound.blur(turning: speeds.reduce(0) { $0 + $1.turning } / count, moving: speeds.reduce(0) { $0 + $1.moving } / count,
                                  exposure: Float(frame.camera.exposureDuration), focal: frame.camera.intrinsics.columns.0.x)
        // More than a few waiting pictures would keep the camera's own memory occupied.
        if writing < 4, pictures < Self.most {
            switch picker.offer(position: position, forward: forward, blur: blur) {
            case .take: keep(frame, position, forward)
            case .tooFast: lastFast = frame.timestamp
            case .wait: break
            }
        }
        guard frame.timestamp - lastLook > 0.4 else { return }
        lastLook = frame.timestamp
        let sides = Array(coverage.missing(at: position, heading: SIMD3(forward.x, 0, forward.z)).filter { $0 != .ahead }.prefix(3))
        if sides != missing { missing = sides }
        if pictures >= Self.most { say("Հերիք է, ավարտիր։ Մնացած սենյակները առանձին արա", fast: true) } else if frame.timestamp - lastFast < 1.2 { say("Շատ արագ է, դանդաղ քայլիր", fast: true) } else {
            say(missing.isEmpty ? "Լավ է, առաջ գնա դանդաղ" : "Դանդաղ քայլիր ու նայիր նշված կողմերին", fast: false)
        }
    }

    private func say(_ text: String, fast: Bool) {
        if message != text { message = text }
        if isTooFast != fast { isTooFast = fast }
    }
    private func set(canBegin value: Bool) { if canBegin != value { canBegin = value } }

    func begin() { isWalking = true }

    // MARK: Pictures

    private func keep(_ frame: ARFrame, _ position: SIMD3<Float>, _ forward: SIMD3<Float>) {
        guard let depth = DepthFrame.read(frame) else { return }
        func axis(_ column: SIMD4<Float>) -> SIMD3<Float> { SIMD3(column.x, column.y, column.z) }
        let place = frame.camera.transform, lens = frame.camera.intrinsics, size = frame.camera.imageResolution
        let name = String(format: "%04d.jpg", frames.count)
        frames.append(WalkFrame(file: name, axisX: axis(place.columns.0), axisY: axis(place.columns.1), axisZ: axis(place.columns.2), position: position,
                                focalX: lens.columns.0.x, focalY: lens.columns.1.y, centreX: lens.columns.2.x, centreY: lens.columns.2.y, width: Int(size.width), height: Int(size.height)))
        coverage.add(position: position, forward: forward)
        if frames.count % 10 == 1 {
            let anchor = ARAnchor(name: "walk", transform: place)
            marks.append((anchor, frames.count - 1))
            arView.session.add(anchor: anchor)
        }
        pictures = frames.count
        path.append(position)
        writing += 1
        let picture = frame.capturedImage, folder = library.walkData(id)
        queue.async { [weak self] in
            var problem: Error?
            do {
                try TourPictures.write(picture, to: folder.appendingPathComponent(name), width: 1920)
                let points = PictureColours.with(picture) { colours in WalkPoints(depth) { colours.at($0, $1) } }
                try points.data.write(to: folder.appendingPathComponent(name + ".points"))
            } catch { problem = error }
            Task { @MainActor [weak self] in
                self?.writing -= 1
                if let problem { self?.errorText = problem.localizedDescription }
            }
        }
    }

    func finish(then use: @escaping (Walk) -> Void) {
        isFinishing = true
        isWalking = false
        // Where the marks are by now, after all corrections.
        let now = Dictionary((arView.session.currentFrame?.anchors ?? []).map { ($0.identifier, $0.transform) }, uniquingKeysWith: { one, _ in one })
        var corrected = frames
        for (index, mark) in marks.enumerated() {
            guard let there = now[mark.anchor.identifier] else { continue }
            let change = there * mark.anchor.transform.inverse, end = index + 1 < marks.count ? marks[index + 1].first : frames.count
            for number in mark.first..<end { corrected[number].move(by: change) }
        }
        arView.session.pause()
        let library = library, id = id, name = "Տուն " + Date().formatted(date: .numeric, time: .shortened), frames = corrected
        queue.async { [weak self] in
            let result = Result { () throws -> Walk in
                // Pictures that could not be written are left out rather than stopping everything.
                let there = frames.filter { FileManager.default.fileExists(atPath: library.walkData(id).appendingPathComponent($0.file).path) }
                try? TourPictures.thumbnail(library.walkData(id).appendingPathComponent(there.first?.file ?? ""), to: library.walkPicture(id))
                return try library.prepareWalk(id, name: name, frames: there)
            }
            Task { @MainActor [weak self] in
                switch result {
                case .success(let walk): use(walk)
                case .failure(let error):
                    self?.isFinishing = false
                    self?.errorText = "Չստացվեց։ " + error.localizedDescription
                }
            }
        }
    }

    func discard() {
        isWalking = false
        let library = library, id = id
        queue.async { try? library.deleteWalk(id) }
    }
}

private extension WalkFrame {
    mutating func move(by change: simd_float4x4) {
        func turned(_ axis: SIMD3<Float>) -> SIMD3<Float> { let moved = change * SIMD4(axis, 0); return simd_normalize(SIMD3(moved.x, moved.y, moved.z)) }
        axisX = turned(axisX)
        axisY = turned(axisY)
        axisZ = turned(axisZ)
        let moved = change * SIMD4(position, 1)
        position = SIMD3(moved.x, moved.y, moved.z)
    }
}

/// Colours straight from the camera's own format, brightness and tint apart.
private struct PictureColours {
    let light: UnsafePointer<UInt8>, tint: UnsafePointer<UInt8>
    let width: Int, height: Int, lightRow: Int, tintRow: Int

    static func with<Result>(_ buffer: CVPixelBuffer, _ use: (PictureColours) -> Result) -> Result {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let light = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)!.assumingMemoryBound(to: UInt8.self)
        let tint = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)!.assumingMemoryBound(to: UInt8.self)
        return use(PictureColours(light: light, tint: tint, width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer),
                                  lightRow: CVPixelBufferGetBytesPerRowOfPlane(buffer, 0), tintRow: CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)))
    }

    func at(_ u: Float, _ v: Float) -> SIMD3<Float> {
        let x = min(Int(u * Float(width)), width - 1), y = min(Int(v * Float(height)), height - 1)
        let bright = Float(light[y * lightRow + x]), blue = Float(tint[y / 2 * tintRow + x / 2 * 2]) - 128, red = Float(tint[y / 2 * tintRow + x / 2 * 2 + 1]) - 128
        let colour = SIMD3(bright + 1.402 * red, bright - 0.344 * blue - 0.714 * red, bright + 1.772 * blue) / 255
        return colour.clamped(lowerBound: SIMD3(repeating: 0), upperBound: SIMD3(repeating: 1))
    }
}
#endif

/// Two kinds of virtual places.
struct VirtualSheet: View {
    /// True for walking freely, false for pictures from single spots.
    let onPick: (Bool) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Սիմուլյատոր").font(.title2.bold())
                ChoiceRow(title: "Քայլել ու նկարել", detail: "Քայլում ես տնով, հետո ազատ քայլում ես սիմուլյատորում ու նայում ամեն կողմ", icon: "figure.walk.motion") { onPick(true) }
                    .disabled(!WalkScanScreen.isSupported)
                ChoiceRow(title: "Կետից կետ, 360°", detail: "Ամեն կետում պտտվում ես։ Ամենահստակ նկարն է, ապրանքի ու գնապիտակի համար", icon: "arrow.triangle.2.circlepath.camera") { onPick(false) }
                    .disabled(!TourScanScreen.isSupported)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Որ լավ ստացվի").font(.headline)
                    Label("Բոլոր լույսերը վառիր, դռները բացիր", systemImage: "lightbulb")
                    Label("Շատ դանդաղ քայլիր, կես մետր վայրկյանում", systemImage: "tortoise")
                    Label("Նույն տեղով 3 անգամ անցիր. առաջ նայելով, հետ գալով, պատերին նայելով", systemImage: "repeat")
                    Label("Առաստաղին ու հատակին էլ նայիր", systemImage: "arrow.up.and.down")
                    Label("Մարդիկ ու կենդանիներ կադրում չլինեն", systemImage: "person.slash")
                }
                .font(.subheadline).padding(.top, 6)
            }
            .padding(24)
        }
        .presentationDetents([.large])
    }
}
