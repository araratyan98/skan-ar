import SceneKit
import UIKit

/// The 3D model of a floor plan. It is built from the plan's numbers, so a
/// straightened plan gives an equally straight model.
enum PlanScene {
    static func make(_ plan: FloorPlan) -> SCNScene {
        let scene = SCNScene()
        let bounds = PlanDrawing.bounds(of: plan)
        let middle = PlanPoint(x: bounds.midX, y: bounds.midY)
        let wallPaint = paint(UIColor(white: 0.93, alpha: 1))

        let angles = plan.angles
        for wall in plan.walls {
            let (a, b) = plan.ends(wall)
            let along = (b - a).unit, out = plan.outward(wall)
            let thick = PlanDrawing.wallThickness, total = plan.length(wall)
            for piece in plan.pieces(of: wall) where piece.width > 0.001 && piece.height > 0.001 {
                // Walls run past outer corners, so no notch is left there. At inner
                // corners the walls already overlap and must not poke into the room.
                let before = piece.offset < 0.001 && angles[wall.start] ?? 0 < 180 ? thick : 0
                let after = piece.offset + piece.width > total - 0.001 && angles[wall.end] ?? 0 < 180 ? thick : 0
                let width = piece.width + before + after
                let centre = a + along * (piece.offset + (piece.width + after - before) / 2) + out * (thick / 2) - middle
                add(box: (width, piece.height, thick), at: centre, bottom: piece.bottom,
                    angle: atan2(along.y, along.x), paint: wallPaint, to: scene)
            }
        }
        for item in plan.items {
            add(box: (item.width, item.height, item.depth), at: item.center - middle, bottom: 0,
                angle: item.angle, paint: paint(UIColor(red: 0.96, green: 0.72, blue: 0.5, alpha: 1)), to: scene)
        }
        addFloor(plan, middle: middle, to: scene)
        return scene
    }

    /// Adds a camera and light for looking at the model on screen. Not part of the file.
    static func preview(_ plan: FloorPlan) -> SCNScene {
        let scene = make(plan)
        let bounds = PlanDrawing.bounds(of: plan)
        let size = Float(max(bounds.width, bounds.height, 2))
        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.zFar = 200
        camera.camera?.fieldOfView = 45
        camera.position = SCNVector3(size * 0.75, size * 1.9, size * 1.6)
        camera.look(at: SCNVector3(0, 0, 0))
        scene.rootNode.addChildNode(camera)
        scene.background.contents = UIColor.secondarySystemBackground
        return scene
    }

    static func usdz(_ plan: FloorPlan) throws -> URL {
        let url = try PlanFiles.write(Data(), plan: plan, type: "usdz")
        try FileManager.default.removeItem(at: url)
        guard make(plan).write(to: url, options: nil, delegate: nil, progressHandler: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return url
    }

    private static func paint(_ colour: UIColor) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.diffuse.contents = colour
        material.roughness.contents = 0.9
        material.isDoubleSided = true
        return material
    }

    private static func add(
        box: (Double, Double, Double), at point: PlanPoint, bottom: Double, angle: Double,
        paint: SCNMaterial, to scene: SCNScene
    ) {
        let shape = SCNBox(width: box.0, height: box.1, length: box.2, chamferRadius: 0)
        shape.materials = [paint]
        let node = SCNNode(geometry: shape)
        node.position = SCNVector3(Float(point.x), Float(bottom + box.1 / 2), Float(point.y))
        // The plan's y axis is the scene's z axis, which reverses the turning direction.
        node.eulerAngles.y = Float(-angle)
        scene.rootNode.addChildNode(node)
    }

    private static func addFloor(_ plan: FloorPlan, middle: PlanPoint, to scene: SCNScene) {
        guard let loop = plan.loop else { return }
        let path = UIBezierPath()
        for (index, corner) in loop.enumerated() {
            let point = plan.corners[corner] - middle
            // The shape is drawn upright and then laid down, hence the minus.
            let place = CGPoint(x: point.x, y: -point.y)
            if index == 0 { path.move(to: place) } else { path.addLine(to: place) }
        }
        path.close()
        let shape = SCNShape(path: path, extrusionDepth: 0.05)
        shape.materials = [paint(UIColor(red: 0.78, green: 0.62, blue: 0.45, alpha: 1))]
        let node = SCNNode(geometry: shape)
        node.eulerAngles.x = -.pi / 2
        node.position.y = -0.026
        scene.rootNode.addChildNode(node)
    }
}
