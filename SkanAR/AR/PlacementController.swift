import ARKit
import Combine
import RealityKit
import SwiftUI

/// One placed object. The origin is the middle of its base, so it stands on
/// surfaces and grows upwards from the floor when it is enlarged.
@MainActor
final class PlacedObject {
    let item: ScanItem
    let root = Entity()
    let baseSize: ModelSize
    private let marker: ModelEntity

    /// 1 = real size.
    var scale: Float = 1 {
        didSet { root.scale = SIMD3(repeating: scale) }
    }

    init(item: ScanItem, model: ModelEntity) {
        self.item = item
        model.scale *= item.correction
        let bounds = model.visualBounds(relativeTo: nil)
        model.position -= SIMD3(bounds.center.x, bounds.min.y, bounds.center.z)
        model.generateCollisionShapes(recursive: true)
        baseSize = ModelSize(
            width: bounds.extents.x, height: bounds.extents.y, depth: bounds.extents.z)

        let side = max(bounds.extents.x, bounds.extents.z) * 1.25
        marker = ModelEntity(
            mesh: .generatePlane(width: side, depth: side, cornerRadius: side / 2),
            materials: [UnlitMaterial(color: UIColor.systemOrange.withAlphaComponent(0.35))])
        marker.position.y = 0.002
        marker.isEnabled = false

        root.addChild(model)
        root.addChild(marker)
    }

    func setSelected(_ selected: Bool) { marker.isEnabled = selected }

    func contains(_ entity: Entity) -> Bool {
        var current: Entity? = entity
        while let step = current {
            if step === root { return true }
            current = step.parent
        }
        return false
    }
}

@MainActor
final class PlacementController: NSObject, ObservableObject, UIGestureRecognizerDelegate {
    static let scaleRange: ClosedRange<Float> = 0.05...20

    let arView = ARView(frame: .zero)
    @Published private(set) var hasSelection = false
    @Published private(set) var selectedScale: Float = 1
    @Published private(set) var selectedSize: ModelSize?
    @Published private(set) var notice: String?
    @Published var occlusion = true { didSet { applyOcclusion() } }
    /// The model that the next tap on an empty surface places.
    @Published var current: ScanItem

    private let library: ScanLibrary
    private let world = AnchorEntity(world: SIMD3<Float>.zero)
    private var objects: [PlacedObject] = []
    private var templates: [UUID: ModelEntity] = [:]
    private var loads: [UUID: AnyCancellable] = [:]
    private var dragOffset = CGPoint.zero
    private var noticeTask: Task<Void, Never>?

    private var selected: PlacedObject? {
        didSet {
            oldValue?.setSelected(false)
            selected?.setSelected(true)
            publish()
        }
    }

    init(library: ScanLibrary, item: ScanItem) {
        self.library = library
        current = item
        super.init()
        arView.scene.addAnchor(world)
        addGestures()
        addCoaching()
    }

    func start() {
        let configuration = ARWorldTrackingConfiguration()
        configuration.planeDetection = [.horizontal, .vertical]
        configuration.environmentTexturing = .automatic
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            configuration.sceneReconstruction = .mesh
        }
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.personSegmentationWithDepth) {
            configuration.frameSemantics.insert(.personSegmentationWithDepth)
        }
        arView.session.run(configuration)
        applyOcclusion()
        UIApplication.shared.isIdleTimerDisabled = true
    }

    func stop() {
        arView.session.pause()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    /// Real furniture and walls hide the parts of the model that are behind them.
    private func applyOcclusion() {
        if occlusion {
            arView.environment.sceneUnderstanding.options.insert([.occlusion, .receivesLighting])
        } else {
            arView.environment.sceneUnderstanding.options.remove([.occlusion, .receivesLighting])
        }
    }

    // MARK: Actions

    func resetToRealSize() { setScale(1) }
    func resize(by factor: Float) { setScale((selected?.scale ?? 1) * factor) }

    func duplicate() {
        guard let selected else { return }
        let shift = selected.baseSize.width * selected.scale * 1.15
        let side = selected.root.orientation.act(SIMD3(shift, 0, 0))
        place(selected.item, at: selected.root.position + side,
              orientation: selected.root.orientation, scale: selected.scale)
    }

    func deleteSelected() {
        guard let object = selected else { return }
        selected = nil
        object.root.removeFromParent()
        objects.removeAll { $0 === object }
    }

    /// Puts another model in the place of the selected one, at its own real size.
    func replaceSelected(with item: ScanItem) {
        current = item
        guard let old = selected else { return }
        place(item, at: old.root.position, orientation: old.root.orientation, scale: 1, replacing: old)
    }

    func takePhoto() {
        selected?.setSelected(false)
        arView.snapshot(saveToHDR: false) { [weak self] image in
            guard let self else { return }
            self.selected?.setSelected(true)
            guard let image else {
                self.show("Լուսանկարը չստացվեց")
                return
            }
            UIImageWriteToSavedPhotosAlbum(
                image, self, #selector(self.photoSaved(_:error:context:)), nil)
        }
    }

    @objc private func photoSaved(_ image: UIImage, error: Error?, context: UnsafeMutableRawPointer?) {
        show(error == nil ? "Պահվեց նկարներում" : "Թույլ տուր նկարներ պահել՝ Կարգավորումներ → Skan AR")
    }

    // MARK: Placing

    private func place(
        _ item: ScanItem, at position: SIMD3<Float>, orientation: simd_quatf,
        scale: Float, replacing old: PlacedObject? = nil
    ) {
        withTemplate(for: item) { [weak self] template in
            guard let self else { return }
            let object = PlacedObject(item: item, model: template.clone(recursive: true))
            object.root.position = position
            object.root.orientation = orientation
            object.scale = scale
            self.world.addChild(object.root)
            self.objects.append(object)
            self.selected = object
            if let old {
                old.root.removeFromParent()
                self.objects.removeAll { $0 === old }
            }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        }
    }

    private func withTemplate(for item: ScanItem, use: @escaping (ModelEntity) -> Void) {
        if let ready = templates[item.id] { return use(ready) }
        // Taps while the model is still loading would place it several times.
        guard loads[item.id] == nil else { return }
        show("Մոդելը բեռնվում է…")
        loads[item.id] = Entity.loadModelAsync(contentsOf: library.modelURL(item.id))
            .sink { [weak self] completion in
                self?.loads[item.id] = nil
                if case .failure(let error) = completion {
                    self?.show("Մոդելը չբացվեց. \(error.localizedDescription)")
                }
            } receiveValue: { [weak self] model in
                self?.templates[item.id] = model
                self?.notice = nil
                use(model)
            }
    }

    private func setScale(_ value: Float) {
        guard let selected else { return }
        selected.scale = min(max(value, Self.scaleRange.lowerBound), Self.scaleRange.upperBound)
        publish()
    }

    private func publish() {
        hasSelection = selected != nil
        selectedScale = selected?.scale ?? 1
        selectedSize = selected.map { $0.baseSize.scaled(by: $0.scale) }
    }

    private func show(_ text: String) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            if !Task.isCancelled { self?.notice = nil }
        }
    }

    // MARK: Gestures

    private func addGestures() {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        pan.maximumNumberOfTouches = 1
        let all: [UIGestureRecognizer] = [
            UITapGestureRecognizer(target: self, action: #selector(tapped(_:))),
            pan,
            UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:))),
            UIRotationGestureRecognizer(target: self, action: #selector(rotated(_:)))
        ]
        for gesture in all {
            gesture.delegate = self
            arView.addGestureRecognizer(gesture)
        }
    }

    private func addCoaching() {
        let coaching = ARCoachingOverlayView(frame: arView.bounds)
        coaching.session = arView.session
        coaching.goal = .horizontalPlane
        coaching.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        arView.addSubview(coaching)
    }

    /// Resizing and turning work together; dragging does not mix with them.
    nonisolated func gestureRecognizer(
        _ first: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith second: UIGestureRecognizer
    ) -> Bool {
        (first is UIPinchGestureRecognizer && second is UIRotationGestureRecognizer)
            || (first is UIRotationGestureRecognizer && second is UIPinchGestureRecognizer)
    }

    private func object(at point: CGPoint) -> PlacedObject? {
        guard let entity = arView.entity(at: point) else { return nil }
        return objects.first { $0.contains(entity) }
    }

    private func surface(at point: CGPoint) -> SIMD3<Float>? {
        let hit = arView.raycast(from: point, allowing: .existingPlaneGeometry, alignment: .horizontal).first
            ?? arView.raycast(from: point, allowing: .estimatedPlane, alignment: .horizontal).first
        return hit.map {
            SIMD3($0.worldTransform.columns.3.x, $0.worldTransform.columns.3.y, $0.worldTransform.columns.3.z)
        }
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: arView)
        if let hit = object(at: point) {
            selected = hit
        } else if selected != nil {
            selected = nil
        } else if let position = surface(at: point) {
            // Turn the front of the object towards the person.
            let camera = arView.cameraTransform.translation
            let yaw = atan2(camera.x - position.x, camera.z - position.z)
            place(current, at: position, orientation: simd_quatf(angle: yaw, axis: [0, 1, 0]), scale: 1)
        } else {
            show("Այստեղ մակերես չգտա, հեռախոսը մի քիչ շարժիր")
        }
    }

    @objc private func panned(_ gesture: UIPanGestureRecognizer) {
        let point = gesture.location(in: arView)
        if gesture.state == .began {
            if let hit = object(at: point), hit !== selected { selected = hit }
            guard let selected, let base = arView.project(selected.root.position) else { return }
            dragOffset = CGPoint(x: base.x - point.x, y: base.y - point.y)
        }
        guard gesture.state == .changed, let selected else { return }
        let target = CGPoint(x: point.x + dragOffset.x, y: point.y + dragOffset.y)
        guard let position = surface(at: target) else { return }
        // Follow smoothly: raw raycasts jitter by a few millimetres.
        selected.root.position = mix(selected.root.position, position, t: 0.45)
    }

    @objc private func pinched(_ gesture: UIPinchGestureRecognizer) {
        guard gesture.state == .changed, let selected else { return }
        setScale(selected.scale * Float(gesture.scale))
        gesture.scale = 1
    }

    @objc private func rotated(_ gesture: UIRotationGestureRecognizer) {
        guard gesture.state == .changed, let selected else { return }
        selected.root.orientation = simd_quatf(angle: -Float(gesture.rotation), axis: [0, 1, 0])
            * selected.root.orientation
        gesture.rotation = 0
    }
}
