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
