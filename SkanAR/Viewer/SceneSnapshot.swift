import SceneKit
import UIKit

/// A still picture of a 3D scene, for the first page of a PDF.
enum SceneSnapshot {
    static func image(_ scene: SCNScene, yaw: Float, pitch: Float, size: CGSize = CGSize(width: 1560, height: 1300)) -> UIImage? {
        let points = SceneMesh.read(scene.rootNode).points
        guard let first = points.first, let device = MTLCreateSystemDefaultDevice() else { return nil }
        let low = points.reduce(first, pointwiseMin), high = points.reduce(first, pointwiseMax)
        let orbit = OrbitCamera(radius: simd_length(high - low) / 2, yaw: yaw, pitch: pitch)
        let view: Float = 40 * .pi / 180
        let node = SCNNode()
        node.camera = SCNCamera()
        node.camera?.fieldOfView = 40
        node.camera?.projectionDirection = .vertical
        node.camera?.zNear = Double(orbit.radius * 0.01)
        node.camera?.zFar = Double(orbit.radius * 30)
        // The ball around a flat room leaves much empty paper, so step slightly closer.
        let far = orbit.distance(fieldOfView: view, aspect: Float(size.width / size.height)) * 0.96
        let place = (low + high) / 2 + orbit.back * far
        node.simdTransform = simd_float4x4(SIMD4(orbit.right, 0), SIMD4(orbit.up, 0), SIMD4(orbit.back, 0), SIMD4(place, 1))
        scene.rootNode.addChildNode(node)
        scene.background.contents = UIColor.white
        let renderer = SCNRenderer(device: device, options: nil)
        renderer.scene = scene
        renderer.pointOfView = node
        renderer.autoenablesDefaultLighting = true
        return renderer.snapshot(atTime: 0, with: size, antialiasingMode: .multisampling4X)
    }
}
