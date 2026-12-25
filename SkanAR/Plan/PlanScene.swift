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
        let wood = paint(UIColor(red: 0.5, green: 0.27, blue: 0.12, alpha: 1))
        let glass = paint(UIColor(red: 0.45, green: 0.72, blue: 0.95, alpha: 1))
        glass.transparency = 0.45
        glass.roughness.contents = 0.1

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
        for (_, opening) in plan.openingMarks where opening.kind != .passage {
            guard let wall = plan.walls.first(where: { $0.id == opening.wall }) else { continue }
            let (a, b) = plan.ends(wall)
            let along = (b - a).unit
            let centre = a + along * (opening.offset + opening.width / 2)
                + plan.outward(wall) * (PlanDrawing.wallThickness / 2) - middle
            let isDoor = opening.kind == .door
            add(box: (opening.width, min(opening.height, plan.height - opening.sill), isDoor ? 0.04 : 0.02), at: centre,
                bottom: opening.sill, angle: atan2(along.y, along.x), paint: isDoor ? wood : glass, to: scene)
        }
        for item in plan.items {
            add(box: (item.width, item.height, item.depth), at: item.center - middle, bottom: 0,
                angle: item.angle, paint: paint(UIColor(red: 0.96, green: 0.72, blue: 0.5, alpha: 1)), to: scene)
        }
        for beam in plan.overheads ?? [] where beam.isPassage != true {
            add(box: (beam.width, beam.drop, beam.depth), at: beam.middle - middle, bottom: beam.bottom, angle: 0,
                paint: paint(UIColor(red: 0.95, green: 0.55, blue: 0.25, alpha: 1)), to: scene)
        }
        for recess in plan.recesses ?? [] {
            let along: PlanPoint = (recess.shape[1] - recess.shape[0]).unit
            // A ledge is a real box; a niche is shown as its dark opening in the wall.
            let colour = recess.isNiche ? UIColor(red: 0.2, green: 0.5, blue: 0.48, alpha: 1) : UIColor(white: 0.85, alpha: 1)
            add(box: (recess.width, recess.height, recess.isNiche ? max(recess.depth, PlanDrawing.wallThickness + 0.02) : recess.depth),
                at: recess.middle - middle, bottom: recess.bottom, angle: atan2(along.y, along.x), paint: paint(colour), to: scene)
        }
        addFloor(plan, middle: middle, to: scene)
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
        let node = SCNNode(geometry: SceneMesh.plain(shape))
        node.position = SCNVector3(Float(point.x), Float(bottom + box.1 / 2), Float(point.y))
        // The plan's y axis is the scene's z axis, which reverses the turning direction.
        node.eulerAngles.y = Float(-angle)
        scene.rootNode.addChildNode(node)
    }

    private static func addFloor(_ plan: FloorPlan, middle: PlanPoint, to scene: SCNScene) {
        guard plan.loop != nil else { return }
        let shape = SceneMesh.make(plan.floorSlab(thickness: 0.05, middle: middle))
        shape.materials = [paint(UIColor(red: 0.78, green: 0.62, blue: 0.45, alpha: 1))]
        let node = SCNNode(geometry: shape)
        node.position.y = -0.001
        scene.rootNode.addChildNode(node)
    }
}
