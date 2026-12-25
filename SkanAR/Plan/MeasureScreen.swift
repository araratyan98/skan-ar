import SwiftUI

enum MeasureMode { case outline, ruler }

#if targetEnvironment(simulator)
struct MeasureScreen: View {
    let mode: MeasureMode
    let onDone: (FloorPlan) -> Void
    var body: some View { Color.black }
}
#else
import ARKit
import Combine
import RealityKit

/// Point at a corner, press the button, and lines with their lengths appear.
struct MeasureScreen: View {
    let onDone: (FloorPlan) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var tool: MeasureController

    init(mode: MeasureMode, onDone: @escaping (FloorPlan) -> Void) {
        self.onDone = onDone
        _tool = StateObject(wrappedValue: MeasureController(mode: mode))
    }

    var body: some View {
        ZStack {
            MeasureContainer(tool: tool).ignoresSafeArea()
            overlay.ignoresSafeArea().allowsHitTesting(false)
            VStack(spacing: 12) {
                HStack {
                    round("xmark", "Փակել") { dismiss() }
                    Spacer()
                    if tool.mode == .ruler { round("camera", "Լուսանկարել", action: tool.takePhoto) }
                    round("arrow.uturn.backward", "Հետ տալ", action: tool.undo)
                }
                Text(tool.message).font(.callout.weight(.medium)).multilineTextAlignment(.center)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
                Spacer()
                controls
            }
            .padding()
        }
        .preferredColorScheme(.dark)
        .onAppear { tool.start() }
        .onDisappear { tool.stop() }
    }

    private var overlay: some View {
        ZStack {
            ForEach(tool.tags) { tag in
                Text(tag.text)
                    .font(.footnote.weight(.bold)).monospacedDigit().foregroundStyle(.black)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(tag.isAngle ? Color.yellow : .white, in: Capsule())
                    .position(tag.position)
            }
            GeometryReader { space in
                Image(systemName: tool.closing ? "checkmark.circle.fill" : "plus.circle")
                    .font(.system(size: 34, weight: .light))
                    .foregroundStyle(tool.canAdd ? Color.white : .red)
                    .shadow(radius: 3)
                    .position(x: space.size.width / 2, y: space.size.height / 2)
            }
        }
    }

    private var controls: some View {
        VStack(spacing: 12) {
            if let live = tool.live {
                Text(live).font(.system(size: 40, weight: .bold)).monospacedDigit().shadow(radius: 4)
            }
            switch tool.step {
            case .points where tool.mode == .outline && tool.way == .walls:
                main("Նշել այս պատը", "rectangle.portrait", tool.add).disabled(!tool.canAdd)
                if tool.canCloseWalls { side("Պատերը վերջացան, փակել", tool.closeWalls) }
                if tool.count == 0 { wayPicker }
            case .points:
                main(tool.closing ? "Փակել գիծը" : "Դնել կետ", tool.closing ? "checkmark" : "plus", tool.add)
                    .disabled(!tool.canAdd)
                if tool.mode == .outline && tool.count >= 2 && !tool.closing {
                    side("Ավարտել առանց փակելու", tool.finishOpen)
                }
                if tool.mode == .outline && tool.count == 0 {
                    wayPicker
                }
            case .height:
                main("Սա է բարձրությունը", "arrow.up.and.down", tool.takeHeight).disabled(!tool.canAdd)
                side(tool.foundHeight.map { String(format: "Վերցնել գտնվածը՝ %.2f մ", $0) } ?? "Բաց թողնել (2.70 մ)", tool.skipHeight)
            case .openings:
                if tool.openingKind == nil {
                    HStack {
                        main("Դուռ", "door.left.hand.closed") { tool.begin(.door) }
                        main("Պատուհան", "window.vertical.closed") { tool.begin(.window) }
                    }
                    side(tool.openingCount == 0 ? "Չկա, բացել գծագիրը" : "Պատրաստ է, բացել գծագիրը") { finish() }
                } else {
                    main("Դնել կետ", "plus", tool.add).disabled(!tool.canAdd)
                }
            }
        }
    }

    private var wayPicker: some View {
        VStack(spacing: 6) {
            Picker("Ինչպես չափել", selection: $tool.way) {
                Text("Պատ առ պատ").tag(MeasureController.Way.walls)
                Text("Անկյուններով").tag(MeasureController.Way.corners)
            }
            .pickerStyle(.segmented)
            Text(tool.way == .walls ? "Լիքը սենյակի համար. անկյունը երևալը պարտադիր չէ" : "Դատարկ սենյակի համար. հատակի անկյունները պիտի երևան")
                .font(.caption)
        }
        .padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
    }

    private func finish() {
        let plan = tool.plan
        dismiss()
        onDone(plan)
    }

    private func main(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: icon).font(.headline).frame(maxWidth: .infinity) }
            .buttonStyle(.borderedProminent).controlSize(.large)
    }

    private func side(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(title, action: action).buttonStyle(.bordered).controlSize(.large).tint(.white)
    }

    private func round(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).frame(width: 44, height: 44).background(.regularMaterial, in: Circle())
        }
        .foregroundStyle(.white).accessibilityLabel(label)
    }
}

private struct MeasureContainer: UIViewRepresentable {
    let tool: MeasureController
    func makeUIView(context: Context) -> ARView { tool.arView }
    func updateUIView(_ view: ARView, context: Context) {}
}

@MainActor
final class MeasureController: NSObject, ObservableObject {
    enum Step { case points, height, openings }
    /// Pointing at floor corners, or anywhere at one wall after another.
    enum Way { case corners, walls }
    struct Tag: Identifiable {
        let id: Int
        let text: String
        let position: CGPoint
        var isAngle = false
    }

    let mode: MeasureMode
    let arView = ARView(frame: .zero)
    @Published private(set) var step = Step.points
    @Published private(set) var tags: [Tag] = []
    @Published private(set) var live: String?
    @Published private(set) var canAdd = false
    @Published private(set) var closing = false
    @Published private(set) var message = ""

    @Published var way = Way.walls {
        didSet { redraw() }
    }
    @Published private(set) var canCloseWalls = false
    /// Ceiling height as the system itself has recognised it.
    @Published private(set) var foundHeight: Double?
    private var walls: [WallMark] = []
    private var wallTarget: WallMark?
    private var spots: [SIMD3<Float>] = []
    private var floor: Float?
    private var ticks = 0
    @Published private(set) var openingKind: PlanOpening.Kind?
    var openingCount: Int { openings.count }

    var count: Int { max(points.count, walls.count) }

    private struct Corner {
        var wall: Int
        var along: Float
        var height: Float
    }

    /// Doors and windows by wall number, in metres along and above that wall.
    private struct Opening {
        var kind: PlanOpening.Kind
        var from: Corner
        var to: Corner
    }

    private var openings: [Opening] = []
    private var openingStart: Corner?
    private var openingTarget: Corner?

    private var points: [SIMD3<Float>] = []
    private var closed = false
    private var target: SIMD3<Float>?
    private var height: Float?
    private var savedHeight = 2.7
    private let world = AnchorEntity(world: SIMD3<Float>.zero)
    private let drawn = Entity()
    private let liveLine = MeasureController.lineEntity()
    private let liveDot = MeasureController.dotEntity()
    private var updates: (any Cancellable)?

    init(mode: MeasureMode) {
        self.mode = mode
        super.init()
        for part in [drawn, liveLine, liveDot] { world.addChild(part) }
        arView.automaticallyConfigureSession = false
        let coaching = ARCoachingOverlayView(frame: arView.bounds)
        coaching.session = arView.session
        coaching.goal = mode == .outline ? .horizontalPlane : .tracking
        coaching.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        arView.addSubview(coaching)
    }

    func start() {
        let configuration = ARWorldTrackingConfiguration()
        configuration.planeDetection = [.horizontal, .vertical]
        if ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh) {
            configuration.sceneReconstruction = .mesh
        }
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) { configuration.frameSemantics = .sceneDepth }
        if world.scene == nil { arView.scene.addAnchor(world) }
        arView.session.run(configuration)
        updates = arView.scene.subscribe(to: SceneEvents.Update.self) { [weak self] _ in self?.tick() }
        UIApplication.shared.isIdleTimerDisabled = true
    }

    func stop() {
        updates = nil
        arView.session.pause()
        arView.scene.anchors.removeAll()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    // MARK: Actions

    func add() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if step == .openings {
            addOpeningCorner()
            return
        }
        if mode == .outline, way == .walls {
            addWall()
            return
        }
        guard let target else { return }
        if closing {
            closed = true
            step = .height
        } else {
            points.append(target)
        }
        redraw()
    }

    /// An outline that is not closed can still have a height, doors and windows.
    func finishOpen() {
        step = .height
        redraw()
    }

    func undo() {
        if step == .openings {
            if openingStart != nil {
                openingStart = nil
            } else if openingKind != nil {
                openingKind = nil
            } else if openings.popLast() == nil {
                step = .height
            }
        } else if step == .height {
            step = .points
            closed = false
            if way == .walls { points = [] }
        } else if way == .walls, mode == .outline {
            _ = walls.popLast()
            _ = spots.popLast()
            updateClosing()
        } else {
            _ = points.popLast()
        }
        redraw()
    }

    func takeHeight() {
        if let height { savedHeight = Double(height) }
        step = .openings
    }

    func skipHeight() {
        if let foundHeight { savedHeight = foundHeight }
        step = .openings
    }

    // MARK: Wall by wall

    private func addWall() {
        guard let wall = wallTarget, let spot = target else { return }
        walls.append(wall)
        spots.append(spot)
        updateClosing()
        redraw()
    }

    private func updateClosing() { set(\.canCloseWalls, WallMark.corners(walls) != nil) }

    func closeWalls() {
        guard let corners = WallMark.corners(walls), let floor else { return }
        points = corners.map { SIMD3(Float($0.x), floor, Float($0.y)) }
        closed = true
        step = .height
        redraw()
    }

    private func aimWall(steady: Bool) {
        wallTarget = nil
        target = nil
        if let frame = arView.session.currentFrame, let picture = DepthFrame.read(frame) {
            let patch = picture.patch(share: 0.22)
            if let wall = WallMark(points: patch) {
                wallTarget = wall
                let height = patch.map(\.y).reduce(0, +) / Float(max(patch.count, 1))
                target = SIMD3(Float(wall.point.x), height, Float(wall.point.y))
            }
        }
        let isParallel = walls.last.map { last in wallTarget.map { last.corner(with: $0) == nil } ?? false } ?? false
        liveDot.isEnabled = target != nil
        if let target { liveDot.position = target }
        liveLine.isEnabled = false
        set(\.closing, false)
        set(\.live, wallTarget == nil ? nil : "Պատ \(walls.count + 1)")
        set(\.canAdd, steady && wallTarget != nil && floor != nil && !isParallel)
        set(\.message, wallMessage(steady: steady, isParallel: isParallel))
    }

    private func wallMessage(steady: Bool, isParallel: Bool) -> String {
        if !steady { return "Հեռախոսը դանդաղ շարժիր, սենյակը ճանաչում եմ" }
        if floor == nil { return "Սկզբում մի վայրկյան հատակը ցույց տուր" }
        if wallTarget == nil { return "Նշանը պահիր պատի բաց, հարթ տեղին՝ ապրանքից վերև" }
        if isParallel { return "Այս պատը նախորդին զուգահեռ է։ Նախ նշիր դրանց արանքի նեղ պատը" }
        return walls.isEmpty ? "Սկսիր որևէ պատից ու գնա շրջանով՝ հերթով, ոչ մեկը բաց չթողնես" : "Հիմա՝ հաջորդ պատը, նույն ուղղությամբ"
    }

    /// The real floor and ceiling, from the large surfaces that the system has recognised.
    private func readLevels() {
        guard let anchors = arView.session.currentFrame?.anchors else { return }
        var lowest: Float?, named: Float?, ceiling: Float?
        for case let plane as ARPlaneAnchor in anchors where plane.alignment == .horizontal {
            let height = (plane.transform * SIMD4(plane.center, 1)).y
            let area = plane.planeExtent.width * plane.planeExtent.height
            switch plane.classification {
            case .floor: named = min(named ?? height, height)
            case .ceiling: if area > 0.5 { ceiling = max(ceiling ?? height, height) }
            default: if area > 0.4 { lowest = min(lowest ?? height, height) }
            }
        }
        // Without a name, only something far below the phone may pass for the floor.
        if let named {
            floor = named
        } else if let lowest, lowest < arView.cameraTransform.translation.y - 0.9 {
            floor = lowest
        }
        if let floor, let ceiling, ceiling - floor > 1.8 { set(\.foundHeight, Double(ceiling - floor)) }
    }

    func begin(_ kind: PlanOpening.Kind) {
        openingKind = kind
        openingStart = nil
    }

    private func addOpeningCorner() {
        guard let kind = openingKind, let place = openingTarget else { return }
        guard let start = openingStart else {
            openingStart = place
            return
        }
        guard abs(place.along - start.along) > 0.2, abs(place.height - start.height) > 0.2 else { return }
        openings.append(Opening(kind: kind, from: start, to: place))
        openingStart = nil
        openingKind = nil
        redraw()
    }

    var plan: FloorPlan {
        var result = PlanBuilder.outline(
            name: "Գծագիր " + Date().formatted(date: .numeric, time: .shortened),
            points: points.map { PlanPoint(x: Double($0.x), y: Double($0.z)) },
            closed: closed, height: savedHeight)
        result.openings = openings.map { opening in
            let low = Double(max(min(opening.from.height, opening.to.height), 0))
            let high = Double(max(opening.from.height, opening.to.height))
            // Doors start at the floor even when the lower point was put a little above it.
            let sill = opening.kind == .door ? 0 : low
            return PlanOpening(
                kind: opening.kind, wall: result.walls[opening.from.wall].id,
                offset: Double(min(opening.from.along, opening.to.along)),
                width: Double(abs(opening.to.along - opening.from.along)), height: high - sill, sill: sill)
        }
        result.clampOpenings()
        return result
    }

    func takePhoto() {
        // The labels are drawn over the camera picture, so the whole view is captured.
        guard let window = arView.window else { return }
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
        UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    // MARK: Every frame

    private func tick() {
        let middle = CGPoint(x: arView.bounds.midX, y: arView.bounds.midY)
        var steady = false
        if case .normal? = arView.session.currentFrame?.camera.trackingState { steady = true }
        let ray = arView.ray(through: middle)

        ticks += 1
        if mode == .outline, ticks % 15 == 0 { readLevels() }
        switch step {
        case .points where mode == .outline && way == .walls:
            // Reading depth sixty times a second would only warm the phone.
            if ticks % 6 == 0 { aimWall(steady: steady) }
        case .points: aimPoint(ray: ray, middle: middle, steady: steady)
        case .height: aimHeight(ray: ray, steady: steady)
        case .openings: aimOpening(ray: ray, steady: steady)
        }
        updateTags()
    }

    private func aimPoint(ray: (origin: SIMD3<Float>, direction: SIMD3<Float>)?, middle: CGPoint, steady: Bool) {
        var found: SIMD3<Float>?
        if mode == .outline, let level = points.first?.y ?? floor, let ray {
            // All corners lie on the recognised floor. Crossing the view line with it is
            // steadier than measuring every corner, and goods on the floor do not lift it.
            found = Rays.floor(origin: ray.origin, direction: ray.direction, height: level)
        } else if mode == .ruler {
            let alignment: ARRaycastQuery.TargetAlignment = mode == .outline ? .horizontal : .any
            let hit = arView.raycast(from: middle, allowing: .estimatedPlane, alignment: alignment).first
            found = hit.map { SIMD3($0.worldTransform.columns.3.x, $0.worldTransform.columns.3.y, $0.worldTransform.columns.3.z) }
        }
        if let found, let old = target, simd_distance(found, old) < 0.05 {
            target = mix(old, found, t: 0.3)
        } else {
            target = found
        }
        var nearFirst = false
        if mode == .outline, points.count >= 3, let target, let first = points.first {
            nearFirst = simd_distance(target, first) < 0.15
            if nearFirst { self.target = first }
        }
        set(\.closing, nearFirst)
        set(\.canAdd, steady && target != nil)
        set(\.message, pointMessage(steady: steady))

        liveDot.isEnabled = target != nil
        if let target { liveDot.position = target }
        if let last = points.last, let target, simd_distance(last, target) > 0.005 {
            Self.stretch(liveLine, from: last, to: target)
            liveLine.isEnabled = true
            set(\.live, Self.text(simd_distance(last, target)))
        } else {
            liveLine.isEnabled = false
            set(\.live, nil)
        }
    }

    private func aimHeight(ray: (origin: SIMD3<Float>, direction: SIMD3<Float>)?, steady: Bool) {
        height = nil
        if let ray {
            // Uses the corner that the phone is facing.
            let facing = simd_normalize(SIMD2(ray.direction.x, ray.direction.z))
            let corner = points.max {
                simd_dot(simd_normalize(SIMD2($0.x - ray.origin.x, $0.z - ray.origin.z)), facing)
                    < simd_dot(simd_normalize(SIMD2($1.x - ray.origin.x, $1.z - ray.origin.z)), facing)
            }
            if let corner, let value = Rays.height(origin: ray.origin, direction: ray.direction, above: corner),
               (0.3...15).contains(value) {
                height = value
                let top = corner + SIMD3(0, value, 0)
                Self.stretch(liveLine, from: corner, to: top)
                liveDot.position = top
            }
        }
        liveLine.isEnabled = height != nil
        liveDot.isEnabled = height != nil
        set(\.closing, false)
        set(\.canAdd, steady && height != nil)
        set(\.live, height.map(Self.text))
        set(\.message, "Կանգնիր անկյան դիմաց ու նշանը բարձրացրու մինչև առաստաղ")
    }

    /// Doors and windows lie in a wall that is already known, so the view line is crossed
    /// with that wall. Glass, which the sensor cannot see, does not matter then.
    private func aimOpening(ray: (origin: SIMD3<Float>, direction: SIMD3<Float>)?, steady: Bool) {
        openingTarget = nil
        set(\.closing, false)
        if openingKind != nil, let ray {
            var nearest = Float.infinity
            for (index, wall) in segments.enumerated() where openingStart == nil || openingStart?.wall == index {
                let length = simd_distance(wall.0, wall.1)
                guard let hit = Rays.wall(origin: ray.origin, direction: ray.direction, from: wall.0, to: wall.1),
                      hit.distance < nearest, (-0.1...length + 0.1).contains(hit.along),
                      (-0.3...Float(savedHeight) + 0.3).contains(hit.height) else { continue }
                nearest = hit.distance
                openingTarget = Corner(wall: index, along: min(max(hit.along, 0), length),
                                       height: min(max(hit.height, 0), Float(savedHeight)))
            }
        }
        liveDot.isEnabled = openingTarget != nil
        if let openingTarget { liveDot.position = position(openingTarget) }
        if let start = openingStart, let end = openingTarget {
            Self.stretch(liveLine, from: position(start), to: position(end))
            liveLine.isEnabled = true
            set(\.live, String(format: "%.2f × %.2f մ", abs(end.along - start.along), abs(end.height - start.height)))
        } else {
            liveLine.isEnabled = false
            set(\.live, nil)
        }
        set(\.canAdd, steady && openingTarget != nil)
        set(\.message, openingMessage)
    }

    private var openingMessage: String {
        switch (openingKind, openingStart) {
        case (nil, _): "Հիմա նշիր դռներն ու պատուհանները"
        case (_, nil): "Նշանը պահիր ներքևի մի անկյունին"
        default: "Հիմա՝ վերևի հակառակ անկյունին"
        }
    }

    private func position(_ corner: Corner) -> SIMD3<Float> {
        let wall = segments[corner.wall], length = max(simd_distance(wall.0, wall.1), 0.001)
        return wall.0 + (wall.1 - wall.0) * (corner.along / length) + SIMD3(0, corner.height, 0)
    }

    private func pointMessage(steady: Bool) -> String {
        if !steady { return "Հեռախոսը դանդաղ շարժիր, սենյակը ճանաչում եմ" }
        if mode == .ruler {
            return points.isEmpty ? "Նշանը պահիր չափելու տեղի սկզբին" : "Հիմա՝ հաջորդ կետին"
        }
        if floor == nil && points.isEmpty { return "Սկզբում մի վայրկյան հատակը ցույց տուր" }
        if points.isEmpty { return "Նշանը պահիր հատակի առաջին անկյունին" }
        if closing { return "Սա առաջին կետն է, փակիր գիծը" }
        return points.count < 3 ? "Գնա հաջորդ անկյունին" : "Շարունակիր, վերջում վերադարձիր առաջին կետին"
    }

    /// Publishing only real changes keeps the interface light at 60 frames a second.
    private func set<Value: Equatable>(_ path: ReferenceWritableKeyPath<MeasureController, Value>, _ value: Value) {
        if self[keyPath: path] != value { self[keyPath: path] = value }
    }

    // MARK: Drawing

    private var segments: [(SIMD3<Float>, SIMD3<Float>)] {
        var list = zip(points, points.dropFirst()).map { ($0, $1) }
        if closed, let first = points.first, let last = points.last { list.append((last, first)) }
        return list
    }

    private func redraw() {
        drawn.children.removeAll()
        for point in points {
            let dot = Self.dotEntity()
            dot.position = point
            drawn.addChild(dot)
        }
        if points.isEmpty { drawWalls() }
        for (a, b) in segments {
            let line = Self.lineEntity()
            Self.stretch(line, from: a, to: b)
            drawn.addChild(line)
        }
        for opening in openings {
            var other = opening.from, third = opening.to
            other.along = opening.to.along
            third.along = opening.from.along
            let frame = [opening.from, other, opening.to, third].map(position)
            for index in frame.indices {
                let line = Self.lineEntity(opening.kind == .window ? .systemBlue : .brown)
                Self.stretch(line, from: frame[index], to: frame[(index + 1) % 4])
                drawn.addChild(line)
            }
        }
    }

    /// Marked walls: a dot where each was measured and lines along the floor between corners.
    private func drawWalls() {
        for spot in spots {
            let dot = Self.dotEntity()
            dot.position = spot
            drawn.addChild(dot)
        }
        guard let floor, walls.count >= 2 else { return }
        let corners = zip(walls, walls.dropFirst()).compactMap { $0.corner(with: $1) }
            .map { SIMD3(Float($0.x), floor, Float($0.y)) }
        for (a, b) in zip(corners, corners.dropFirst()) {
            let line = Self.lineEntity()
            Self.stretch(line, from: a, to: b)
            drawn.addChild(line)
        }
    }

    private func updateTags() {
        var list: [Tag] = []
        if points.isEmpty {
            for (index, spot) in spots.enumerated() {
                if let place = screen(spot) { list.append(Tag(id: 2000 + index, text: "Պատ \(index + 1)", position: place)) }
            }
        }
        for (index, segment) in segments.enumerated() {
            if let place = screen((segment.0 + segment.1) / 2) {
                list.append(Tag(id: index, text: Self.text(simd_distance(segment.0, segment.1)), position: place))
            }
        }
        for index in points.indices {
            let hasBefore = index > 0 || closed, hasAfter = index < points.count - 1 || closed
            guard hasBefore, hasAfter, let place = screen(points[index]) else { continue }
            let before = simd_normalize(points[(index + points.count - 1) % points.count] - points[index])
            let after = simd_normalize(points[(index + 1) % points.count] - points[index])
            let angle = acos(min(max(simd_dot(before, after), -1), 1)) * 180 / .pi
            list.append(Tag(id: 1000 + index, text: String(format: "%.1f°", angle),
                            position: CGPoint(x: place.x, y: place.y - 22), isAngle: true))
        }
        if !(list.isEmpty && tags.isEmpty) { tags = list }
    }

    /// Screen position, or nil when the point is behind the camera.
    private func screen(_ point: SIMD3<Float>) -> CGPoint? {
        let camera = arView.cameraTransform
        guard simd_dot(point - camera.translation, camera.rotation.act(SIMD3(0, 0, -1))) > 0.05 else { return nil }
        return arView.project(point)
    }

    private static func text(_ metres: Float) -> String {
        metres < 1 ? String(format: "%.1f սմ", metres * 100) : String(format: "%.2f մ", metres)
    }

    private static func lineEntity(_ colour: UIColor = .systemOrange) -> ModelEntity {
        ModelEntity(mesh: .generateBox(size: SIMD3(1, 0.006, 0.006)), materials: [UnlitMaterial(color: colour)])
    }

    private static func dotEntity() -> ModelEntity {
        ModelEntity(mesh: .generateSphere(radius: 0.012), materials: [UnlitMaterial(color: .white)])
    }

    private static func stretch(_ line: Entity, from: SIMD3<Float>, to: SIMD3<Float>) {
        let delta = to - from, size = simd_length(delta)
        guard size > 0.0001 else { return }
        line.position = (from + to) / 2
        line.orientation = simd_quatf(from: SIMD3(1, 0, 0), to: delta / size)
        line.scale = SIMD3(size, 1, 1)
    }
}
#endif
