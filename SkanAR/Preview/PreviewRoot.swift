#if targetEnvironment(simulator)
import SceneKit
import SwiftUI

/// Screens with sample data for screenshots in the cloud build: `SkanAR -screen plan`.
/// Exists only in simulator builds, never in the app on the phone.
struct PreviewRoot: View {
    let screen: String
    @StateObject private var store = ScanStore()

    var body: some View {
        Group {
            switch screen {
            case "plan": NavigationStack { PlanScreen(plan: Self.crooked) }
            case "square": NavigationStack { PlanScreen(plan: Self.square) }
            case "model": NavigationStack { PlanScreen(plan: Self.square, show3D: true) }
            case "pdf": PDFPicture(data: PlanFiles.pdf(Self.square))
            case "quality": QualitySheet { _ in }
            case "car": CarSheet {}
            case "room": RoomSheet { _ in }
            case "space": NavigationStack { SpaceScreen(space: Self.space, dots: Self.dots) }
            case "section": NavigationStack { SpaceScreen(space: Self.space, dots: Self.dots, tab: .section) }
            case "space3d": NavigationStack { SpaceScreen(space: Self.space, dots: SpaceDots([]), tab: .model) }
            case "compare": CompareSheet(plan: Self.byHand, excluding: UUID(), other: Self.space.plan(at: 1.2))
            case "spacepdf": PDFPicture(data: SpaceFiles(space: Self.space, level: 1.2, cutX: 1, cutZ: 2).pdf)
            case "detail": NavigationStack { if let item = store.items.first { DetailScreen(item: item) } }
            default: HomeScreen()
            }
        }
        .environmentObject(store)
        .onAppear {
            if store.plans.isEmpty { store.save(Self.square) }
            if store.items.isEmpty { try? addSample() }
        }
    }

    private func addSample() throws {
        let id = UUID(), scene = SCNScene()
        let body = SCNNode(geometry: SceneMesh.plain(SCNBox(width: 1.6, height: 0.45, length: 0.3, chamferRadius: 0.08)))
        scene.rootNode.addChildNode(body)
        try store.library.prepareWork(id)
        guard scene.write(to: store.library.draftModelURL(id), options: nil, delegate: nil, progressHandler: nil) else { return }
        var item = try store.library.finish(id, name: "Բամպեր", size: ModelSize(width: 1.6, height: 0.45, depth: 0.3), keepPhotos: true)
        item.references = [ScaleReference(onModel: 0.5, real: 0.503), ScaleReference(onModel: 1.2, real: 1.2061)]
        store.update(item)
    }

    /// A beam in the corner of wall and ceiling, one across the middle, and a column.
    static let space: SpaceModel = {
        let xs = [-0.5, 0, 2.41, 2.65, 4.8, 5.2, 5.7], ys = [-0.5, 0, 2.4, 2.5, 2.75, 3.25], zs = [-0.5, 0, 0.3, 3.75, 4.1, 4.6]
        var cells: [SpaceModel.Cell] = []
        for i in 0..<6 { for j in 0..<5 { for k in 0..<5 {
            let inside = (1...4).contains(i) && (1...3).contains(j) && (1...3).contains(k)
            let beam = (k == 1 && j == 3) || (i == 2 && j >= 2), column = i == 4 && k == 3
            cells.append(inside && !beam && !column ? .air : .solid)
        } } }
        return SpaceModel(name: "Հյուրասենյակ", xs: xs, ys: ys, zs: zs, cells: cells, agreement: 0.94,
                          leanX: [0, 0, 0, 0, 0, 1.2, 0], leanZ: Array(repeating: 0, count: 6))
    }()

    static let dots: SpaceDots = {
        var points: [SIMD3<Float>] = []
        for part in [SpaceModel.Part.wall, .beam] {
            let mesh = space.mesh(part)
            for triangle in mesh.triangles {
                let a = mesh.points[Int(triangle.x)], b = mesh.points[Int(triangle.y)], c = mesh.points[Int(triangle.z)]
                for _ in 0..<900 {
                    var u = Float.random(in: 0...1), v = Float.random(in: 0...1)
                    if u + v > 1 { (u, v) = (1 - u, 1 - v) }
                    let shake = SIMD3(Float.random(in: -0.008...0.008), 0, Float.random(in: -0.008...0.008))
                    points.append(a + (b - a) * u + (c - a) * v + shake)
                }
            }
        }
        return SpaceDots(points)
    }()

    static var byHand: FloorPlan {
        PlanBuilder.outline(name: "Ձեռքով չափած", points: [(0.0, 0.0), (5.18, 0.0), (5.18, 4.12), (0.0, 4.12)].map {
            PlanPoint(x: $0.0, y: $0.1) }, closed: true, height: 2.75)
    }

    static var square: FloorPlan { (try? crooked.squared()) ?? crooked }

    static var crooked: FloorPlan {
        let points = [(0.0, 0.05), (5.24, -0.04), (5.31, 2.46), (3.38, 2.41), (3.3, 4.32), (0.06, 4.25)]
        var plan = PlanBuilder.outline(
            name: "Հյուրասենյակ", points: points.map { PlanPoint(x: $0.0, y: $0.1) }, closed: true, height: 2.8)
        plan.openings = [
            PlanOpening(kind: .window, wall: plan.walls[0].id, offset: 1.6, width: 1.8, height: 1.4, sill: 0.9),
            PlanOpening(kind: .door, wall: plan.walls[4].id, offset: 0.5, width: 0.9, height: 2.1, sill: 0),
            PlanOpening(kind: .passage, wall: plan.walls[2].id, offset: 0.4, width: 1.1, height: 2.2, sill: 0)
        ]
        plan.items = [
            PlanItem(name: "Բազմոց", center: PlanPoint(x: 0.6, y: 2), width: 2.1, depth: 0.9, height: 0.8, angle: .pi / 2),
            PlanItem(name: "Սեղան", center: PlanPoint(x: 4.2, y: 1.2), width: 1.4, depth: 0.8, height: 0.75, angle: 0)
        ]
        return plan
    }
}

private struct PDFPicture: View {
    let data: Data
    var body: some View {
        Image(uiImage: render()).resizable().scaledToFit().border(.gray).padding(6)
    }

    private func render() -> UIImage {
        guard let provider = CGDataProvider(data: data as CFData), let page = CGPDFDocument(provider)?.page(at: 1)
        else { return UIImage() }
        let box = page.getBoxRect(.mediaBox)
        return UIGraphicsImageRenderer(size: box.size).image { context in
            UIColor.white.setFill()
            context.fill(box)
            context.cgContext.translateBy(x: 0, y: box.height)
            context.cgContext.scaleBy(x: 1, y: -1)
            context.cgContext.drawPDFPage(page)
        }
    }
}
#endif
