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
            case "hand": HandSheet { _ in }
            case "check": CheckSheet(plan: Self.surveyed) { _, _ in }
            case "surveyed": NavigationStack { PlanScreen(plan: Self.surveyed) }
            case "tourstart": TourSheet {}
            case "virtual": VirtualSheet { _ in }
            case "walk": NavigationStack { WalkScreen(walk: Self.walk(in: store)) }
            case "walkplan": NavigationStack { WalkScreen(walk: Self.walk(in: store, isReady: false)) }
            case "tour": NavigationStack { TourScreen(tour: Self.tour(in: store)) }
            case "toursettings": NavigationStack { TourScreen(tour: Self.tour(in: store), showsSettings: true) }
            case "dump": Text("PDF").onAppear(perform: Self.dump)
            case "space": NavigationStack { SpaceScreen(space: Self.space, dots: Self.dots) }
            case "section": NavigationStack { SpaceScreen(space: Self.space, dots: Self.dots, tab: .section) }
            case "space3d": NavigationStack { SpaceScreen(space: Self.space, dots: SpaceDots([]), tab: .model) }
            case "compare": CompareSheet(plan: Self.byHand, excluding: UUID(), other: Self.space.plan(at: 1.2))
            case "spacepdf": PDFPicture(data: SpaceFiles(space: Self.space, level: 1.2, cutX: 1, cutZ: 2, weak: [Self.space.plan(at: 1.2).walls[2].id], confirmed: 0.86).pdf, page: 2)
            case "cover": PDFPicture(data: SpaceFiles(space: Self.space, level: 1.2, cutX: 1, cutZ: 2, weak: [], confirmed: 0.86).pdf, page: 1)
            case "side": PDFPicture(data: SpaceFiles(space: Self.space, level: 1.2, cutX: 1, cutZ: 2, weak: [], confirmed: 0.86).pdf, page: 4)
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

    /// A room of coloured spots, stored the way the trainer's result is.
    static func walk(in store: ScanStore, isReady: Bool = true) -> Walk {
        let id = UUID(), folder = store.library.walkData(id)
        var frames: [WalkFrame] = [], points = WalkPoints(), cloud = SplatCloud()
        for x in 0..<70 { for z in 0..<50 { for (height, tint) in [(Float(0), SIMD3<Float>(0.6, 0.42, 0.28)), (2.7, SIMD3<Float>(0.93, 0.93, 0.92))] {
            let place = SIMD3(Float(x) / 10, height, Float(z) / 10), colour = tint * ((x / 5 + z / 5) % 2 == 0 ? 0.85 : 1)
            points.places.append(place)
            points.colours.append(colour)
            cloud.splats.append(.init(place: place, size: SIMD3(-2.9, -5, -2.9), turn: SIMD4(0, 0, 0, 1), opacity: 4, colour: (colour - 0.5) / 0.282, shine: []))
        } } }
        for step in 0..<80 {
            let ahead = PanoramaGuide.direction((turn: 90, rise: 0)), right = SIMD3<Float>(0, 0, 1)
            frames.append(WalkFrame(file: String(format: "%04d.jpg", step), axisX: SIMD3(0, -1, 0), axisY: right, axisZ: -ahead, position: SIMD3(1 + Float(step) * 0.06, 1.4, 2.5),
                                    focalX: 1450, focalY: 1450, centreX: 960, centreY: 720, width: 1920, height: 1440))
        }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            // Every point twice: single ones count as noise.
            for frame in frames.prefix(1) {
                var own = points
                own.places = points.places.map { place in
                    let way = place - frame.position
                    return SIMD3(Vector.dot(way, frame.axisX), Vector.dot(way, frame.axisY), Vector.dot(way, frame.axisZ))
                }
                own.places += own.places
                own.colours += own.colours
                try own.data.write(to: folder.appendingPathComponent(frame.file + ".points"))
            }
            var walk = try store.library.prepareWalk(id, name: "Իմ տունը", frames: frames)
            guard isReady else { return walk }
            let splats = store.library.walkSite(id).appendingPathComponent("splats", isDirectory: true)
            try FileManager.default.createDirectory(at: splats, withIntermediateDirectories: true)
            let file = try cloud.spz { try ($0 as NSData).compressed(using: .zlib) as Data }
            try Data("WALK_FILE('0','".utf8 + file.base64EncodedData() + "')".utf8).write(to: splats.appendingPathComponent("0.js"))
            walk.parts[0].splats = cloud.splats.count
            try store.library.save(walk)
            return walk
        } catch { fatalError("\(error)") }
    }

    /// Two spots in a painted room.
    static func tour(in store: ScanStore) -> Tour {
        if let old = store.library.tours().first { return old }
        let low = SIMD3<Float>(0, 0, 0), high = SIMD3<Float>(7, 2.8, 5)
        var tour = Tour(name: "Փորձնական խանութ", buttonText: "Պատվիրել", buttonLink: "example.com")
        for (index, eye) in [SIMD3<Float>(2, 1.4, 2.5), SIMD3<Float>(4.5, 1.4, 2.5)].enumerated() {
            func trace(_ way: SIMD3<Float>) -> (far: Float, colour: SIMD3<Float>) {
                var far = Float.infinity, face = 0
                for axis in 0..<3 where abs(way[axis]) > 1e-5 {
                    let wall = way[axis] > 0 ? high[axis] : low[axis], there = (wall - eye[axis]) / way[axis]
                    if there < far { far = there; face = axis }
                }
                let spot = eye + way * far, a = face == 0 ? spot.z : spot.x, b = face == 1 ? spot.z : spot.y
                let isDark = (Int(a * 2) + Int(b * 2)) % 2 == 0
                let colour = [SIMD3<Float>(230, 214, 180), way.y < 0 ? SIMD3<Float>(150, 104, 66) : SIMD3<Float>(240, 240, 240), SIMD3<Float>(120, 160, 190)][face]
                return (far, colour * (isDark ? 0.8 : 1))
            }
            var picture = PixelImage(width: 1024, height: 512, bytes: [UInt8](repeating: 255, count: 1024 * 512 * 4)), depth: [Float] = []
            for row in 0..<512 { for column in 0..<1024 {
                let seen = trace(PanoramaBuilder.direction((Float(column) + 0.5) / 1024, (Float(row) + 0.5) / 512))
                for part in 0..<3 { picture.bytes[(row * 1024 + column) * 4 + part] = UInt8(seen.colour[part]) }
                if row % 2 == 0, column % 2 == 0 { depth.append(seen.far) }
            } }
            let data = TourPictures.jpeg(picture, quality: 0.8) ?? Data()
            try? store.library.savePhotos(of: index + 1, in: tour.id, large: data, small: data, depth: depth)
            tour.points.append(.init(id: index + 1, name: ["Մուտք", "Դրամարկղ"][index], eye: [eye.x, eye.y, eye.z], floor: 0, look: .pi / 2))
        }
        tour.tags = [.init(title: "Վաճառասեղան", text: "Բաց է 10:00-20:00", place: [7, 1.2, 2.2])]
        try? store.library.save(tour)
        return tour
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

    /// Leaves the real files where the cloud build can pick them up.
    static func dump() {
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let plan = space.plan(at: 1.2)
        let files = SpaceFiles(space: space, level: 1.2, cutX: 0.8, cutZ: 1.3, weak: [plan.walls[2].id], confirmed: 0.86)
        try? files.pdf.write(to: folder.appendingPathComponent("room.pdf"))
        try? PlanFiles.pdf(surveyed).write(to: folder.appendingPathComponent("plan.pdf"))
        try? Data().write(to: folder.appendingPathComponent("done"))
    }

    /// An empty room as it comes out of measuring by hand: slanted wall, niche, ledge, beam.
    static var surveyed: FloorPlan {
        let points = [(0.0, 0.0), (5.2, 0.02), (6.1, 1.6), (6.08, 4.1), (3.4, 4.08), (3.4, 3.7), (0.0, 3.72)]
        var plan = PlanBuilder.outline(name: "Նոր տուն, սենյակ 1", points: points.map { PlanPoint(x: $0.0, y: $0.1) }, closed: true, height: 2.8)
        plan.cornerHeights = [2.795, 2.801, 2.806, 2.81, 2.804, 2.803, 2.798]
        for index in plan.walls.indices { plan.walls[index].error = 0.008 + 0.002 * Double(index % 3) }
        var notes = SurveyNotes()
        notes.openings = [(.window, .init(wall: 0, (0.9, 0.9), (2.5, 2.3))), (.door, .init(wall: 6, (1.2, 0), (2.1, 2.1)))]
        notes.recesses = [(true, .init(wall: 0, (3.6, 0), (4.5, 1.0)), 0.25), (false, .init(wall: 2, (0.8, 0), (2.0, 0.9)), 0.2)]
        notes.beams = [(PlanPoint(x: 0, y: 2.2), PlanPoint(x: 6.09, y: 2.45), 2.5)]
        return notes.finish(plan)
    }

    /// Like a real store room: two parts with piers between them and a beam along one wall.
    static let space: SpaceModel = {
        let xs = [-0.5, 0, 1.48, 3.55, 3.71, 4.22, 4.34, 5.83, 6.3], ys = [-0.5, 0, 2.68, 2.9, 3.4]
        let zs = [-0.5, 0, 0.23, 0.61, 2.01, 2.29, 3.33, 3.78, 4.3]
        var cells: [SpaceModel.Cell] = []
        for i in 0..<8 { for j in 0..<4 { for k in 0..<8 {
            let x = (xs[i] + xs[i + 1]) / 2, y = (ys[j] + ys[j + 1]) / 2, z = (zs[k] + zs[k + 1]) / 2
            var open = x > 0 && x < 5.83 && y > 0 && y < 2.9 && z > 0 && z < 3.78
            if x > 3.55, x < 4.22, z < 0.61 { open = false }
            if x > 3.71, x < 4.34, z > 2.01 { open = false }
            if x > 4.34, z > 2.29 { open = false }
            if x < 1.48, z > 3.33 { open = false }
            if y > 2.68, z < 0.23 { open = false }
            cells.append(open ? .air : .solid)
        } } }
        return SpaceModel(name: "Պահեստ", xs: xs, ys: ys, zs: zs, cells: cells, agreement: 0.9,
                          leanX: Array(repeating: 0, count: 9), leanZ: Array(repeating: 0, count: 9))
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
    var page = 1
    var body: some View {
        Image(uiImage: render()).resizable().scaledToFit().border(.gray).padding(6)
    }

    private func render() -> UIImage {
        let number = page
        guard let provider = CGDataProvider(data: data as CFData), let page = CGPDFDocument(provider)?.page(at: number)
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
