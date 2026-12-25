import SwiftUI

#if targetEnvironment(simulator)
struct SpaceScanScreen: View {
    static let isSupported = true
    let onDone: (SpaceModel, SpaceDots) -> Void
    var body: some View { Color.black }
}
#else
import ARKit
import RealityKit

/// Measures the room as it really is: every beam, column, niche and ceiling step.
struct SpaceScanScreen: View {
    static var isSupported: Bool { ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) }

    let onDone: (SpaceModel, SpaceDots) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var scanner = SpaceScanner()

    var body: some View {
        ZStack {
            SpaceContainer(scanner: scanner).ignoresSafeArea()
            VStack(spacing: 12) {
                HStack {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44).background(.regularMaterial, in: Circle())
                    }
                    .foregroundStyle(.white).accessibilityLabel("Փակել")
                    Spacer()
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
    }

    @ViewBuilder private var controls: some View {
        switch scanner.phase {
        case .scanning:
            HStack {
                amount("Պատեր", scanner.seen.walls, enough: 10)
                amount("Առաստաղ", scanner.seen.ceiling, enough: 4)
                amount("Հատակ", scanner.seen.floor, enough: 3)
            }
            .padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            Button(action: finish) {
                Label("Ավարտել չափագրումը", systemImage: "checkmark").font(.headline).frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent).controlSize(.large).disabled(!scanner.canFinish)
        case .building:
            ProgressView("Գտնում եմ պատերն ու հեծանները…").padding(20)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        case .failed(let text):
            VStack(spacing: 12) {
                Text(text).multilineTextAlignment(.center)
                Button(action: scanner.resume) {
                    Label("Շարունակել սկանը", systemImage: "arrow.clockwise").font(.headline).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
            }
            .padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
        }
    }

    private func amount(_ title: String, _ area: Float, enough: Float) -> some View {
        VStack(spacing: 2) {
            Text(String(format: "%.0f մ²", area)).font(.headline).monospacedDigit()
                .foregroundStyle(area >= enough ? Color.green : .white)
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private func finish() {
        scanner.finish { model, dots in
            dismiss()
            onDone(model, dots)
        }
    }
}

private struct SpaceContainer: UIViewRepresentable {
    let scanner: SpaceScanner
    func makeUIView(context: Context) -> ARView { scanner.arView }
    func updateUIView(_ view: ARView, context: Context) {}
}

@MainActor
private final class SpaceScanner: ObservableObject {
    enum Phase { case scanning, building, failed(String) }

    @Published private(set) var phase = Phase.scanning
    @Published private(set) var seen = SpaceRecorder.Seen()
    let arView = ARView(frame: .zero)
    private let recorder = SpaceRecorder()

    var canFinish: Bool { seen.walls > 5 && seen.ceiling > 1 && seen.floor > 0.7 }

    /// The first thing still missing.
    var message: String {
        if !seen.steady { return "Դանդաղ շարժվիր, հեռախոսը կորցնում է տեղը" }
        if seen.walls < 3 { return "Շրջիր սենյակով, պատերից 1-3 մ հեռու" }
        if seen.ceiling < 2 { return "Բարձրացրու հեռախոսը՝ առաստաղն ու հեծանները ցույց տուր" }
        if seen.floor < 1.5 { return "Ցույց տուր նաև հատակը" }
        return "Ցույց տուր ամեն անկյուն, հեծանների տակն ու երկու կողմը, սյան բոլոր կողմերը"
    }

    func start() {
        let configuration = ARWorldTrackingConfiguration()
        configuration.planeDetection = [.horizontal, .vertical]
        configuration.frameSemantics = .sceneDepth
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            configuration.sceneReconstruction = .mesh
            // The coloured net over the picture shows what has been seen already.
            arView.debugOptions.insert(.showSceneUnderstanding)
        }
        recorder.onSeen = { [weak self] seen in Task { @MainActor in self?.seen = seen } }
        arView.automaticallyConfigureSession = false
        arView.session.delegate = recorder
        arView.session.delegateQueue = recorder.queue
        arView.session.run(configuration)
        UIApplication.shared.isIdleTimerDisabled = true
    }

    func stop() {
        recorder.onSeen = nil
        arView.session.pause()
        arView.session.delegate = nil
        arView.scene.anchors.removeAll()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    func resume() {
        phase = .scanning
        recorder.setPaused(false)
    }

    func finish(then use: @escaping (SpaceModel, SpaceDots) -> Void) {
        phase = .building
        let name = "Չափագրում " + Date().formatted(date: .numeric, time: .shortened)
        recorder.build(name: name) { [weak self] result in
            Task { @MainActor in
                switch result {
                case .success(let found): use(found.model, found.dots)
                case .failure(let error):
                    let isFloor = (error as? SpaceBuilder.Failure) == .noFloor
                    self?.phase = .failed(isFloor
                        ? "Հատակը չգտա։ Հեռախոսը մի քիչ ուղղիր հատակին և նորից ավարտիր։"
                        : "Չափումները քիչ են։ Ցույց տուր բոլոր պատերն ու առաստաղը։")
                }
            }
        }
    }
}

/// Collects depth pictures on its own queue, so that the camera view never stutters.
private final class SpaceRecorder: NSObject, ARSessionDelegate {
    struct Seen {
        var walls: Float = 0
        var ceiling: Float = 0
        var floor: Float = 0
        var steady = true
    }

    let queue = DispatchQueue(label: "am.skanar.space", qos: .userInitiated)
    var onSeen: ((Seen) -> Void)?
    private var cloud = SpaceCloud()
    private var lastTime: TimeInterval = 0
    private var lastPlace: simd_float4x4?
    private var paused = false

    func setPaused(_ value: Bool) { queue.async { self.paused = value } }

    func build(name: String, then use: @escaping (Result<(model: SpaceModel, dots: SpaceDots), Error>) -> Void) {
        queue.async {
            self.paused = true
            use(Result { try SpaceBuilder.build(self.cloud, name: name) })
        }
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard !paused, frame.timestamp - lastTime > 0.15 else { return }
        let passed = Float(frame.timestamp - lastTime), place = frame.camera.transform
        lastTime = frame.timestamp
        var steady = false
        if case .normal = frame.camera.trackingState { steady = true }
        if let last = lastPlace, passed < 0.5 {
            // Depth and position do not match exactly while the phone swings.
            let turned = acos(min(max(simd_dot(place.columns.2, last.columns.2), -1), 1)) / passed
            let moved = simd_distance(place.columns.3, last.columns.3) / passed
            if turned > 1.6 || moved > 1.2 { steady = false }
        }
        lastPlace = place
        if steady, let picture = Self.read(frame) { cloud.add(picture) }
        onSeen?(Seen(walls: cloud.wallArea, ceiling: cloud.ceilingArea, floor: cloud.floorArea, steady: steady))
    }

    private static func read(_ frame: ARFrame) -> DepthFrame? {
        guard let scene = frame.sceneDepth, let sure = scene.confidenceMap else { return nil }
        let map = scene.depthMap
        let width = CVPixelBufferGetWidth(map), height = CVPixelBufferGetHeight(map)
        guard CVPixelBufferGetWidth(sure) == width, CVPixelBufferGetHeight(sure) == height,
              CVPixelBufferGetPixelFormatType(map) == kCVPixelFormatType_DepthFloat32 else { return nil }
        guard let depth: [Float] = rows(map, width, height), let confidence: [UInt8] = rows(sure, width, height) else { return nil }
        let lens = frame.camera.intrinsics, full = frame.camera.imageResolution
        let sx = Float(width) / Float(full.width), sy = Float(height) / Float(full.height)
        let place = frame.camera.transform
        func axis(_ c: SIMD4<Float>) -> SIMD3<Float> { SIMD3(c.x, c.y, c.z) }
        return DepthFrame(
            width: width, height: height, depth: depth, confidence: confidence,
            focalX: lens.columns.0.x * sx, focalY: lens.columns.1.y * sy,
            centreX: lens.columns.2.x * sx, centreY: lens.columns.2.y * sy,
            axisX: axis(place.columns.0), axisY: axis(place.columns.1), axisZ: axis(place.columns.2),
            position: axis(place.columns.3))
    }

    /// Rows in a picture buffer may have unused bytes at their ends.
    private static func rows<Value>(_ buffer: CVPixelBuffer, _ width: Int, _ height: Int) -> [Value]? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        var result: [Value] = []
        result.reserveCapacity(width * height)
        for row in 0..<height {
            let start = base.advanced(by: row * stride).assumingMemoryBound(to: Value.self)
            result.append(contentsOf: UnsafeBufferPointer(start: start, count: width))
        }
        return result
    }
}
#endif
