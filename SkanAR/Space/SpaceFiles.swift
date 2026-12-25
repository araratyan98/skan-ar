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
        for hole in space.holes ?? [] {
            let size = (hole.to - hole.from, hole.top - hole.bottom), isX = hole.axis == .x
            let box = SCNBox(width: isX ? 0.02 : size.0, height: size.1, length: isX ? size.0 : 0.02, chamferRadius: 0)
            let shape = SceneMesh.plain(box), material = SCNMaterial()
            material.diffuse.contents = hole.bottom < 0.12 ? UIColor.brown : UIColor(red: 0.45, green: 0.72, blue: 0.95, alpha: 1)
            material.isDoubleSided = true
            shape.materials = [material]
            let node = SCNNode(geometry: shape), along = (hole.from + hole.to) / 2
            node.position = SCNVector3(Float(isX ? hole.plane : along), Float((hole.bottom + hole.top) / 2), Float(isX ? along : hole.plane))
            scene.rootNode.addChildNode(node)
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

    /// Walls with hardly any measured point, and the share of wall length that is confirmed.
    let weak: Set<UUID>
    let confirmed: Double

    private var folder: String { space.id.uuidString }
    private var sheets: [(latin: String, sheet: PlanFiles.Sheet)] {
        let plan = space.plan(at: level)
        let first = PlanDrawing.CutMark(letter: "Ա", axis: .x, value: cutX), second = PlanDrawing.CutMark(letter: "Բ", axis: .z, value: cutZ)
        func section(_ cut: PlanDrawing.CutMark, _ side: String) -> PlanFiles.Sheet {
            PlanFiles.Sheet(
                plan: space.section(across: cut.axis, at: cut.value), title: "Կողքից տեսք \(cut.letter)-\(cut.letter)",
                note: "Պատկերացրու, որ սենյակը կտրել են կապույտ \(cut.letter)-\(cut.letter) գծով, ու դու նայում ես \(side)։ "
                    + "Հաստ սև գիծը կտրված պատն է, հատակն ու առաստաղը, բարակ գծերը՝ հետևում երևացող հեծաններն ու ելուստները։",
                isSection: true, key: (plan, cut))
        }
        return [
            ("Plan", PlanFiles.Sheet(
                plan: plan, title: "Հատակագիծ՝ վերևից",
                note: String(format: "Սենյակը վերևից, կտրված հատակից %.2f մ բարձրության վրա։ Գծիկավոր շերտերը առաստաղի հեծաններն են։ ", level)
                    + "Կապույտ Ա և Բ գծերով արված կողքից տեսքերը հաջորդ էջերում են։",
                weak: weak, cuts: [first, second])),
            ("Section A-A", section(first, "դեպի հատակագծի աջ կողմը")),
            ("Section B-B", section(second, "դեպի հատակագծի վերևը"))
        ]
    }

    var pdf: Data {
        let plan = space.plan(at: level)
        let beams = (plan.overheads ?? []).filter(\.isBeam)
        var facts = [
            ("Հատակի մակերես", String(format: "%.2f մ²", plan.area ?? 0)),
            ("Բարձրություն", String(format: "%.2f մ", space.height)),
            ("Ծավալ", String(format: "%.1f մ³", space.volume)),
            ("Պարագիծ", String(format: "%.2f մ", plan.perimeter))]
        if !beams.isEmpty {
            let sizes = Set(beams.map { String(format: "%.0f×%.0f սմ, տակը %.2f մ", $0.across * 100, $0.drop * 100, $0.bottom) })
            facts.append(("Հեծաններ (լայնք × իջնում է)", sizes.sorted().prefix(3).joined(separator: "\n")))
        }
        facts.append(("Պատերից չափումով հաստատված", "\(Int(confirmed * 100))%"))
        let picture = SceneSnapshot.image(SpaceScene.make(space), yaw: 0.45, pitch: 0.85)
        return PlanFiles.pdf(sheets.map(\.sheet), cover: PlanFiles.Cover(name: space.name, date: space.createdAt, picture: picture, facts: facts))
    }

    func make(_ kind: Kind) throws -> URL {
        switch kind {
        case .pdf: return try write(pdf, ".pdf")
        case .drawing: return try write(Data(PlanDXF.sheet(sheets.map { ($0.latin, $0.sheet.plan) }).utf8), " 2D.dxf")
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
