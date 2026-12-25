import Foundation
import SceneKit

/// Runs on the cloud Mac only: SceneKit does not exist elsewhere.
@main
enum SceneMeshTest {
    static func main() throws {
        let scene = SCNScene()
        let node = SCNNode(geometry: SCNBox(width: 0.2, height: 0.1, length: 0.05, chamferRadius: 0))
        node.position = SCNVector3(1, 2, 3)
        node.eulerAngles.y = .pi / 2
        scene.rootNode.addChildNode(node)
        scene.rootNode.addChildNode(SCNNode(geometry: SCNSphere(radius: 0.03)))
        try check("made in code", scene)

        scene.rootNode.enumerateHierarchy { node, _ in node.geometry = node.geometry.map(SceneMesh.plain) }
        try check("made plain", scene)

        // The floor and walls of a plan go through the same steps.
        node.geometry = SceneMesh.make(SceneMesh.read(SCNNode(geometry: node.geometry)))
        try check("rebuilt", scene)

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("mesh-test.usdz")
        guard scene.write(to: url, options: nil, delegate: nil, progressHandler: nil) else { fatalError("no usdz") }
        try check("read from usdz", SCNScene(url: url))
    }

    private static func check(_ name: String, _ scene: SCNScene) throws {
        let mesh = SceneMesh.read(scene.rootNode)
        var volume: Float = 0
        for triangle in mesh.triangles {
            let a = mesh.points[Int(triangle.x)], b = mesh.points[Int(triangle.y)], c = mesh.points[Int(triangle.z)]
            volume += simd_dot(a, simd_cross(b, c)) / 6
        }
        let expected: Float = 0.2 * 0.1 * 0.05 + 4 / 3 * .pi * 0.03 * 0.03 * 0.03
        let xs = mesh.points.map(\.x)
        let good = abs(volume - expected) / expected < 0.02 && abs((xs.max() ?? 0) - 1.025) < 0.0001
        print(good ? "ok   " : "FAIL ", "triangles \(name): \(mesh.triangles.count), volume \(volume) of \(expected)")
        if good { return }
        scene.rootNode.enumerateHierarchy { node, _ in
            guard let geometry = node.geometry else { return }
            for source in geometry.sources {
                print("  source", source.semantic.rawValue, "count", source.vectorCount, "parts", source.componentsPerVector,
                      "bytes", source.bytesPerComponent, "offset", source.dataOffset, "stride", source.dataStride, "data", source.data.count)
            }
            for element in geometry.elements {
                print("  element", element.primitiveType.rawValue, "count", element.primitiveCount, "bytes", element.bytesPerIndex,
                      "channels", element.indicesChannelCount, element.hasInterleavedIndicesChannels, "data", element.data.count,
                      "range", element.primitiveRange)
            }
            let single = SceneMesh.read(node)
            print("  box", node.boundingBox, "read", single.points.reduce(SIMD3(repeating: Float.infinity), pointwiseMin),
                  single.points.reduce(SIMD3(repeating: -Float.infinity), pointwiseMax), "transform", node.simdWorldTransform)
        }
        exit(1)
    }
}
