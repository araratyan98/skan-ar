import SceneKit
import UIKit

/// The 3D view of a measured room. Walls are visible only from inside, so from above one
/// looks straight into the room, like into a doll's house.
enum SpaceScene {
    static func make(_ space: SpaceModel, dots: SpaceDots? = nil, seeThrough: Bool = true) -> SCNScene {
        let scene = SCNScene()
        for part in SpaceModel.Part.allCases {
            let mesh = space.mesh(part)
            guard !mesh.triangles.isEmpty else { continue }
            let shape = SceneMesh.make(mesh), material = SCNMaterial()
            material.lightingModel = .physicallyBased
            material.roughness.contents = 0.9
            material.isDoubleSided = !seeThrough
            material.diffuse.contents = switch part {
            case .floor: UIColor(red: 0.78, green: 0.62, blue: 0.45, alpha: 1)
            case .ceiling: UIColor(white: 0.97, alpha: 1)
            case .wall: UIColor(white: 0.9, alpha: 1)
            case .beam: UIColor(red: 0.95, green: 0.55, blue: 0.25, alpha: 1)
            }
            shape.materials = [material]
            scene.rootNode.addChildNode(SCNNode(geometry: shape))
        }
        if let dots, !dots.x.isEmpty { scene.rootNode.addChildNode(cloud(dots)) }
        return scene
    }

    private static func cloud(_ dots: SpaceDots) -> SCNNode {
        let places = dots.x.indices.map { index -> SCNVector3 in
            let p = dots.point(index)
            return SCNVector3(Float(p.x), Float(p.y), Float(p.z))
        }
        let element = SCNGeometryElement(indices: Array(0..<Int32(places.count)), primitiveType: .point)
        element.pointSize = 0.012
        element.minimumPointScreenSpaceRadius = 0.6
        element.maximumPointScreenSpaceRadius = 2
        let shape = SCNGeometry(sources: [SCNGeometrySource(vertices: places)], elements: [element])
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = UIColor.systemRed
        shape.materials = [material]
        return SCNNode(geometry: shape)
    }
}

/// Files made from a measured room.
struct SpaceFiles {
    enum Kind { case package, pdf, drawing, solid, usdz, stl }

    let space: SpaceModel
    let level: Double
    let cutX: Double
    let cutZ: Double

    private var folder: String { space.id.uuidString }
    private var sheets: [(title: String, latin: String, plan: FloorPlan, isSection: Bool)] {
        [("Հատակագիծ", "Plan", space.plan(at: level), false),
         ("Կտրվածք Ա-Ա", "Section A-A", space.section(across: .x, at: cutX), true),
         ("Կտրվածք Բ-Բ", "Section B-B", space.section(across: .z, at: cutZ), true)]
    }

    var pdf: Data {
        PlanFiles.pdf(sheets.map { PlanFiles.Sheet(plan: $0.plan, title: $0.title, isSection: $0.isSection) })
    }

    func make(_ kind: Kind) throws -> URL {
        switch kind {
        case .pdf: return try write(pdf, ".pdf")
        case .drawing: return try write(Data(PlanDXF.sheet(sheets.map { ($0.latin, $0.plan) }).utf8), " 2D.dxf")
        case .solid: return try write(Data(PlanDXF.solid(space).utf8), " 3D.dxf")
        case .stl:
            var mesh = TriangleMesh()
            for part in SpaceModel.Part.allCases { mesh.append(space.mesh(part)) }
            return try write(MeshFiles.stl(mesh, scale: 1), ".stl")
        case .usdz:
            let url = try write(Data(), ".usdz")
            try FileManager.default.removeItem(at: url)
            guard SpaceScene.make(space, seeThrough: false).write(to: url, options: nil, delegate: nil, progressHandler: nil)
            else { throw CocoaError(.fileWriteUnknown) }
            return url
        case .package: return try package()
        }
    }

    /// Everything an architect may need, in one ZIP.
    private func package() throws -> URL {
        let files = try [Kind.pdf, .drawing, .solid, .usdz, .stl].map(make)
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent(self.folder + "-package", isDirectory: true).appendingPathComponent(PlanFiles.safe(space.name))
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for file in files { try FileManager.default.copyItem(at: file, to: folder.appendingPathComponent(file.lastPathComponent)) }
        return try ObjectFiles.zip(folder, to: folder.appendingPathExtension("zip"))
    }

    private func write(_ data: Data, _ ending: String) throws -> URL {
        try PlanFiles.write(data, name: space.name, ending: ending, folder: folder)
    }
}
