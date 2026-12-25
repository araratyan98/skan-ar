import SceneKit
import SwiftUI

/// Smooth 3D viewer. One finger turns the model, two fingers move it,
/// a pinch zooms, a double tap brings the first view back.
struct ModelViewer: UIViewRepresentable {
    /// A new value reloads the scene.
    let version: AnyHashable
    var yaw: Float = 0.5
    var pitch: Float = 0.35
    /// While on, taps put measuring points on the model.
    var measuring = false
    /// Receives zero, one or two points, in the model's own metres.
    var onMeasure: (([SIMD3<Float>]) -> Void)?
    let makeScene: () -> SCNScene?

    func makeCoordinator() -> Controller { Controller(yaw: yaw, pitch: pitch) }

    func makeUIView(context: Context) -> SCNView { context.coordinator.view }

    func updateUIView(_ view: SCNView, context: Context) {
        context.coordinator.show(version: version, make: makeScene)
        context.coordinator.onMeasure = onMeasure
        context.coordinator.setMeasuring(measuring)
    }

    static func dismantleUIView(_ view: SCNView, coordinator: Controller) { coordinator.stopGliding() }

    @MainActor
    final class Controller: NSObject, UIGestureRecognizerDelegate {
        let view = ViewerView(frame: .zero)
        private let cameraNode = SCNNode()
        private let startYaw: Float
        private let startPitch: Float
        private var centre = SIMD3<Float>(repeating: 0)
        private var orbit: OrbitCamera
        private var version: AnyHashable?
        private var glide = CGPoint.zero
        var onMeasure: (([SIMD3<Float>]) -> Void)?
        private var measuring = false
        private var marks: [SIMD3<Float>] = []
        private let marksNode = SCNNode()
        private static let marksCategory = 2
        private var link: CADisplayLink?
        private static let fieldOfView: Float = 40 * .pi / 180

        init(yaw: Float, pitch: Float) {
            startYaw = yaw
            startPitch = pitch
            orbit = OrbitCamera(radius: 1, yaw: yaw, pitch: pitch)
            super.init()
            view.antialiasingMode = .multisampling4X
            view.autoenablesDefaultLighting = true
            view.backgroundColor = .secondarySystemBackground
            view.onLayout = { [weak self] in self?.apply() }
            let camera = SCNCamera()
            camera.fieldOfView = CGFloat(Self.fieldOfView * 180 / .pi)
            camera.projectionDirection = .vertical
            cameraNode.camera = camera
            addGestures()
        }

        func show(version: AnyHashable, make: () -> SCNScene?) {
            guard version != self.version, let scene = make() else { return }
            let isFirst = self.version == nil
            self.version = version
            let (low, high) = Self.bounds(of: scene.rootNode)
            centre = (low + high) / 2
            let size = high - low
            let radius = (size * size).sum().squareRoot() / 2
            // Editing a plan reloads the scene; the person's view of it should not jump.
            if isFirst || abs(radius - orbit.radius) > orbit.radius * 0.3 {
                orbit = OrbitCamera(radius: radius, yaw: startYaw, pitch: startPitch)
            }
            scene.background.contents = UIColor.secondarySystemBackground
            cameraNode.camera?.zNear = Double(max(radius * 0.01, 0.0005))
            cameraNode.camera?.zFar = Double(radius * 30)
            scene.rootNode.addChildNode(cameraNode)
            scene.rootNode.addChildNode(marksNode)
            view.scene = scene
            view.pointOfView = cameraNode
            apply()
        }

        private static func bounds(of root: SCNNode) -> (SIMD3<Float>, SIMD3<Float>) {
            var low = SIMD3<Float>(repeating: .infinity), high = SIMD3<Float>(repeating: -.infinity)
            root.enumerateHierarchy { node, _ in
                guard node.categoryBitMask != marksCategory, let box = node.geometry?.boundingBox else { return }
                for x in [box.min.x, box.max.x] {
                    for y in [box.min.y, box.max.y] {
                        for z in [box.min.z, box.max.z] {
                            let corner = node.convertPosition(SCNVector3(x, y, z), to: root)
                            let point = SIMD3(corner.x, corner.y, corner.z)
                            low = pointwiseMin(low, point)
                            high = pointwiseMax(high, point)
                        }
                    }
                }
            }
            return low.x.isFinite ? (low, high) : (SIMD3(repeating: -1), SIMD3(repeating: 1))
        }

        private var aspect: Float {
            view.bounds.height > 0 ? Float(view.bounds.width / view.bounds.height) : 1
        }

        private func apply() {
            let place = centre + orbit.target
                + orbit.back * orbit.distance(fieldOfView: Self.fieldOfView, aspect: aspect)
            let right = orbit.right, up = orbit.up, back = orbit.back
            cameraNode.simdTransform = simd_float4x4(
                SIMD4(right, 0), SIMD4(up, 0), SIMD4(back, 0), SIMD4(place, 1))
            // Marks keep their size on the screen, so zooming in makes placing them finer.
            for node in marksNode.childNodes where node.geometry is SCNSphere {
                node.simdScale = SIMD3(repeating: 1 / orbit.zoom)
            }
        }

        // MARK: Fingers

        private func addGestures() {
            let turn = UIPanGestureRecognizer(target: self, action: #selector(turned(_:)))
            turn.maximumNumberOfTouches = 1
            let move = UIPanGestureRecognizer(target: self, action: #selector(moved(_:)))
            move.minimumNumberOfTouches = 2
            move.maximumNumberOfTouches = 2
            let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinched(_:)))
            let home = UITapGestureRecognizer(target: self, action: #selector(wentHome))
            home.numberOfTapsRequired = 2
            let mark = UITapGestureRecognizer(target: self, action: #selector(marked(_:)))
            mark.require(toFail: home)
            for gesture in [turn, move, pinch, home, mark] {
                gesture.delegate = self
                view.addGestureRecognizer(gesture)
            }
        }

        /// Two fingers move and zoom at the same time.
        nonisolated func gestureRecognizer(
            _ first: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith second: UIGestureRecognizer
        ) -> Bool {
            first is UIPinchGestureRecognizer || second is UIPinchGestureRecognizer
        }

        @objc private func turned(_ gesture: UIPanGestureRecognizer) {
            let side = max(min(view.bounds.width, view.bounds.height), 1)
            switch gesture.state {
            case .began:
                stopGliding()
            case .changed:
                let step = gesture.translation(in: view)
                gesture.setTranslation(.zero, in: view)
                orbit.rotate(dx: Float(step.x / side), dy: Float(step.y / side))
                apply()
            case .ended:
                let speed = gesture.velocity(in: view)
                glide = CGPoint(x: speed.x / side, y: speed.y / side)
                startGliding()
            default: break
            }
        }

        @objc private func moved(_ gesture: UIPanGestureRecognizer) {
            stopGliding()
            guard gesture.state == .changed else { return }
            let step = gesture.translation(in: view), height = max(view.bounds.height, 1)
            gesture.setTranslation(.zero, in: view)
            orbit.move(dx: Float(step.x / height), dy: Float(step.y / height),
                       fieldOfView: Self.fieldOfView, aspect: aspect)
            apply()
        }

        @objc private func pinched(_ gesture: UIPinchGestureRecognizer) {
            stopGliding()
            guard gesture.state == .changed else { return }
            orbit.magnify(Float(gesture.scale))
            gesture.scale = 1
            apply()
        }

        @objc private func wentHome() {
            stopGliding()
            orbit.goHome()
            SCNTransaction.begin()
            SCNTransaction.animationDuration = 0.35
            apply()
            SCNTransaction.commit()
        }

        // MARK: Measuring

        func setMeasuring(_ on: Bool) {
            guard on != measuring else { return }
            measuring = on
            marks = []
            drawMarks()
        }

        @objc private func marked(_ gesture: UITapGestureRecognizer) {
            guard measuring else { return }
            let options: [SCNHitTestOption: Any] = [
                .searchMode: SCNHitTestSearchMode.closest.rawValue, .categoryBitMask: 1]
            guard let hit = view.hitTest(gesture.location(in: view), options: options).first else { return }
            if marks.count == 2 { marks = [] }
            marks.append(SIMD3(hit.worldCoordinates.x, hit.worldCoordinates.y, hit.worldCoordinates.z))
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            drawMarks()
            onMeasure?(marks)
        }

        private func drawMarks() {
            marksNode.childNodes.forEach { $0.removeFromParentNode() }
            for mark in marks {
                add(SCNSphere(radius: CGFloat(orbit.radius * 0.014))).simdPosition = mark
            }
            if marks.count == 2 {
                let delta = marks[1] - marks[0], size = simd_length(delta)
                if size > 0 {
                    let line = add(SCNCylinder(radius: CGFloat(orbit.radius * 0.0025), height: CGFloat(size)))
                    line.simdPosition = (marks[0] + marks[1]) / 2
                    line.simdOrientation = simd_quatf(from: SIMD3(0, 1, 0), to: delta / size)
                }
            }
            apply()
        }

        private func add(_ shape: SCNGeometry) -> SCNNode {
            let material = SCNMaterial()
            material.lightingModel = .constant
            material.diffuse.contents = UIColor.systemOrange
            // Visible even where the line passes through the model.
            material.readsFromDepthBuffer = false
            shape.materials = [material]
            let node = SCNNode(geometry: shape)
            node.categoryBitMask = Self.marksCategory
            node.renderingOrder = 10
            marksNode.addChildNode(node)
            return node
        }

        // MARK: Gliding to a stop after the finger leaves

        private func startGliding() {
            guard abs(glide.x) + abs(glide.y) > 0.15 else { return }
            let link = CADisplayLink(target: self, selector: #selector(glided(_:)))
            link.add(to: .main, forMode: .common)
            self.link = link
        }

        func stopGliding() {
            link?.invalidate()
            link = nil
        }

        @objc private func glided(_ link: CADisplayLink) {
            let time = link.targetTimestamp - link.timestamp
            orbit.rotate(dx: Float(glide.x * time), dy: Float(glide.y * time))
            apply()
            let slower = pow(0.03, time)
            glide = CGPoint(x: glide.x * slower, y: glide.y * slower)
            if abs(glide.x) + abs(glide.y) < 0.02 { stopGliding() }
        }
    }
}

/// Tells when its size changes, so that the model always fits.
final class ViewerView: SCNView {
    var onLayout: (() -> Void)?
    override func layoutSubviews() {
        super.layoutSubviews()
        onLayout?()
    }
}
