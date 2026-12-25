#if !targetEnvironment(simulator)
import ARKit
import Combine
import RealityKit
import SwiftUI

@MainActor
final class SurveyController: ObservableObject {
    enum Step { case walls, levels, marks }
    enum Mark { case door, window, niche, ledge, beam }

    struct ViewState {
        var step = Step.walls
        var message = "Կանգնիր սենյակի մեջտեղում և հեռախոսն ուղղիր որևէ պատի"
        var live: String?
        var progress = 0.0
        /// The wall in view is measured already.
        var isKnown = false
        var walls = 0
        var marks = 0
        var canClose = false
        var isClosed = false
        var corners: [PlanPoint] = []
        var doubtful: [Int] = []
        var marking: Mark?
        var canPlace = false
    }

    @Published private(set) var view = ViewState()
    let arView = ARView(frame: .zero)
    private let recorder = SurveyRecorder()
    private let world = AnchorEntity(world: SIMD3<Float>.zero)
    private let drawn = Entity()
    private let liveLine = ARInk.line()
    private let liveDot = ARInk.dot()
    private var updates: (any Cancellable)?

    private var survey = WallSurvey()
    private var levels = LevelSurvey()
    private var base: FloorPlan?
    /// Corners on the floor, in the room's own coordinates.
    private var feet: [SIMD3<Float>] = []
    private var notes = SurveyNotes()
    private var order: [Mark] = []

    /// Points placed so far for the thing being marked.
    private var firstWall: Int?
    private var first: (along: Double, height: Double)?
    private var depth: Double?
    private var beamLevel: Float?
    private var beamStart: PlanPoint?
    private var target: Target?

    private enum Target {
        case wall(index: Int, along: Double, height: Double, place: SIMD3<Float>)
        case beam(place: SIMD3<Float>)
    }

    init() {
        for part in [drawn, liveLine, liveDot] { world.addChild(part) }
        liveLine.isEnabled = false
        liveDot.isEnabled = false
        arView.automaticallyConfigureSession = false
        recorder.onResult = { [weak self] result in Task { @MainActor in self?.receive(result) } }
    }

    func start() {
        let configuration = ARWorldTrackingConfiguration()
        configuration.planeDetection = [.horizontal, .vertical]
        if ARWorldTrackingConfiguration.supportsFrameSemantics(.sceneDepth) { configuration.frameSemantics = .sceneDepth }
        DepthFrame.useLatestCorrection()
        arView.session.delegate = recorder
        arView.session.delegateQueue = recorder.queue
        if world.scene == nil { arView.scene.addAnchor(world) }
        arView.session.run(configuration)
        updates = arView.scene.subscribe(to: SceneEvents.Update.self) { [weak self] _ in self?.tick() }
        UIApplication.shared.isIdleTimerDisabled = true
    }

    func stop() {
        updates = nil
        recorder.onResult = nil
        arView.session.pause()
        arView.session.delegate = nil
        arView.scene.anchors.removeAll()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    // MARK: Walls

    private func receive(_ result: SurveyRecorder.Result) {
        guard view.step != .marks else { return }
        levels = result.levels
        if view.step == .levels {
            checkLevels()
            return
        }
        let before = survey.walls.count
        survey = result.survey
        var next = view
        next.walls = survey.walls.count
        next.corners = survey.isClosed ? survey.corners(closed: true) ?? [] : openCorners
        next.canClose = survey.walls.count >= 3 && survey.corners(closed: true) != nil
        next.isKnown = false
        next.progress = 0
        next.live = nil
        switch result.event {
        case .searching: next.message = searchMessage(result)
        case .holding(let part):
            next.progress = part
            next.message = "Պահիր այդպես…"
        case .added(let index), .refined(let index):
            next.progress = 1
            next.isKnown = true
            next.message = "Պատ \(index + 1) ✓  Պտտվիր դեպի հաջորդը" + (survey.walls.count >= 3 ? ", վերջում՝ նորից առաջինին" : "")
            next.live = lengthText(index)
        case .skipped: next.message = "Արանքում պատ ես բաց թողել։ Հետ պտտվիր ու նախ դա ցույց տուր"
        case .closed: break
        }
        if !result.isSteady { next.message = "Ավելի դանդաղ պտտվիր" } else if result.moved > 0.9 {
            next.message = "Տեղում մնա, միայն պտտվիր. քայլելը սխալը մեծացնում է"
        }
        view = next
        if survey.walls.count != before {
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            drawWalls()
        }
        if survey.isClosed { roomClosed() }
    }

    private func searchMessage(_ result: SurveyRecorder.Result) -> String {
        survey.walls.isEmpty
            ? "Կանգնիր սենյակի մեջտեղում և հեռախոսն ուղղիր որևէ պատի"
            : "Հարթ պատ չեմ տեսնում։ Նշանը պահիր պատի մաքուր տեղին, 1-4 մ հեռվից"
    }

    /// Ends of the measured part, with true corners in between.
    private var openCorners: [PlanPoint] {
        guard let first = survey.walls.first, let last = survey.walls.last, survey.walls.count > 1,
              let middle = survey.corners(closed: false), let one = middle.first, let end = middle.last else { return [] }
        let ends = [first.point + first.along * first.from, first.point + first.along * first.to]
        let tails = [last.point + last.along * last.from, last.point + last.along * last.to]
        let head = ends.max { ($0 - one).length < ($1 - one).length } ?? one
        let tail = tails.max { ($0 - end).length < ($1 - end).length } ?? end
        return [head] + middle + [tail]
    }

    /// A wall has a length once both of its neighbours are known.
    private func lengthText(_ index: Int) -> String? {
        guard index >= 1, let corners = survey.corners(closed: false), corners.indices.contains(index), index - 1 < corners.count else {
            guard index >= 2, let corners = survey.corners(closed: false), corners.count >= index else { return nil }
            return String(format: "Պատ %d՝ %.2f մ", index, (corners[index - 1] - corners[index - 2]).length)
        }
        return String(format: "Պատ %d՝ %.2f մ", index + 1, (corners[index] - corners[index - 1]).length)
    }

    func removeLast() {
        recorder.change { $0.removeLast() }
        survey.removeLast()
        view.walls = survey.walls.count
        drawWalls()
    }

    func closeRoom() {
        guard survey.close() else { return }
        recorder.change { _ = $0.close() }
        roomClosed()
    }

    private func roomClosed() {
        view.isClosed = true
        view.corners = survey.corners(closed: true) ?? []
        view.doubtful = survey.doubtfulCorners()
        view.canClose = false
        view.progress = 0
        view.live = nil
        view.step = .levels
        checkLevels()
    }

    // MARK: Floor and ceiling

    private func checkLevels() {
        if levels.floor != nil, levels.ceiling != nil {
            startMarks()
        } else if levels.ceiling == nil {
            view.message = "Պատերը պատրաստ են։ Հիմա դանդաղ նայիր առաստաղին"
        } else {
            view.message = "Հիմա դանդաղ նայիր հատակին"
        }
    }

    func skipLevels() { startMarks() }

    private func startMarks() {
        recorder.pause()
        guard let plan = survey.plan(name: "Չափագրում " + Date().formatted(date: .numeric, time: .shortened), levels: levels) else { return }
        base = plan
        let eye = Double(arView.cameraTransform.translation.y)
        feet = plan.corners.map { SIMD3(Float($0.x), Float(levels.floor?.height(at: $0) ?? eye - 1.5), Float($0.y)) }
        view.step = .marks
        view.live = nil
        drawPlan()
        showMarksMessage()
    }

    private func showMarksMessage() {
        var text = String(format: "Բարձրությունը %.2f մ։ Նշիր դռները, պատուհանները, խորշերն ու հեծանները", base?.height ?? 0)
        if !view.doubtful.isEmpty { text = "Կարմիր անկյունը լրիվ չեմ տեսել. եթե այնտեղ սյուն կա, նորից չափիր։ " + text }
        view.message = text
    }

    // MARK: Doors, windows, niches, ledges, beams

    func begin(_ mark: Mark) {
        forgetPoints()
        view.marking = mark
        view.message = switch mark {
        case .door, .window: "Նշանը պահիր ներքևի մի անկյունին"
        case .niche: "Նշանը պահիր խորշի մեջտեղին"
        case .ledge: "Նշանը պահիր ելուստի մեջտեղին"
        case .beam: "Նշանը պահիր հեծանի տակի մեջտեղին"
        }
    }

    func cancelMark() {
        forgetPoints()
        view.marking = nil
        showMarksMessage()
    }

    private func forgetPoints() {
        firstWall = nil
        first = nil
        depth = nil
        beamLevel = nil
        beamStart = nil
        view.live = nil
    }

    func removeMark() {
        guard let last = order.popLast() else { return }
        switch last {
        case .door, .window: _ = notes.openings.popLast()
        case .niche, .ledge: _ = notes.recesses.popLast()
        case .beam: _ = notes.beams.popLast()
        }
        view.marks = notes.count
        drawPlan()
    }

    func placePoint() {
        guard let mark = view.marking else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        switch mark {
        case .beam: placeBeamPoint()
        case .niche, .ledge:
            if depth == nil { readDepth(isNiche: mark == .niche) } else { placeWallPoint(mark) }
        case .door, .window: placeWallPoint(mark)
        }
    }

    /// How far the thing in the middle of the picture lies behind or before its wall.
    private func readDepth(isNiche: Bool) {
        guard case .wall(let index, _, _, _)? = target, let plan = base, let patch = patch(share: 0.1), patch.count > 20 else { return }
        let wall = plan.walls[index], (a, _) = plan.ends(wall), out = plan.outward(wall)
        let gaps = patch.map { (PlanPoint(x: Double($0.x), y: Double($0.z)) - a).dot(out) }.sorted()
        let middle = gaps[gaps.count / 2]
        guard isNiche ? middle > 0.02 : middle < -0.02 else {
            view.message = isNiche ? "Այստեղ խորություն չեմ տեսնում։ Ուղիղ կանգնիր խորշի դիմաց" : "Այստեղ ելուստ չեմ տեսնում։ Նշանը պահիր դրա առջևի երեսին"
            return
        }
        depth = abs(middle)
        firstWall = index
        view.message = String(format: "Խորությունը %.0f սմ։ Հիմա՝ ներքևի մի անկյունը", abs(middle) * 100)
    }

    private func placeWallPoint(_ mark: Mark) {
        guard case .wall(let index, let along, let height, _)? = target else { return }
        guard let start = first else {
            first = (along, height)
            firstWall = index
            view.message = "Հիմա՝ վերևի հակառակ անկյունին"
            return
        }
        guard abs(along - start.along) > 0.08, abs(height - start.height) > 0.08 else { return }
        let box = SurveyNotes.Box(wall: index, start, (along, height))
        switch mark {
        case .door: notes.openings.append((.door, box))
        case .window: notes.openings.append((.window, box))
        case .niche: notes.recesses.append((true, box, depth ?? 0.1))
        case .ledge: notes.recesses.append((false, box, depth ?? 0.1))
        case .beam: break
        }
        markDone(mark)
    }

    private func placeBeamPoint() {
        if beamLevel == nil {
            guard let patch = patch(share: 0.1), patch.count > 20 else { return }
            let heights = patch.map(\.y).sorted()
            // A slanted or broken patch is a side of the beam, not its lower face.
            guard heights[heights.count * 9 / 10] - heights[heights.count / 10] < 0.04 else {
                view.message = "Սա հեծանի տակը չէ։ Տակից ուղիղ վերև նայիր"
                return
            }
            beamLevel = heights[heights.count / 2]
            view.message = "Հիմա՝ հեծանի տակի մի անկյունին"
            return
        }
        guard case .beam(let place)? = target else { return }
        let point = PlanPoint(x: Double(place.x), y: Double(place.z))
        guard let start = beamStart else {
            beamStart = point
            view.message = "Հիմա՝ անկյունագծով հակառակ անկյունին"
            return
        }
        let ground = levels.floor?.height(at: point) ?? Double(feet.first?.y ?? 0)
        notes.beams.append((start, point, Double(beamLevel ?? 0) - ground))
        markDone(.beam)
    }

    private func markDone(_ mark: Mark) {
        order.append(mark)
        forgetPoints()
        view.marking = nil
        view.marks = notes.count
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        drawPlan()
        showMarksMessage()
    }

    func plan() -> FloorPlan? {
        guard var plan = base.map(notes.finish) else { return nil }
        plan.sensor = DepthFrame.correction
        return plan
    }

    private func patch(share: Float) -> [SIMD3<Float>]? {
        arView.session.currentFrame.flatMap(DepthFrame.read)?.patch(share: share, step: 1)
    }

    // MARK: Aiming, every frame

    private func tick() {
        guard view.step == .marks, let mark = view.marking, let plan = base,
              let ray = arView.ray(through: CGPoint(x: arView.bounds.midX, y: arView.bounds.midY)) else {
            liveLine.isEnabled = false
            liveDot.isEnabled = false
            return
        }
        target = nil
        var live: String?
        if mark == .beam {
            if let level = beamLevel, let place = Rays.floor(origin: ray.origin, direction: ray.direction, height: level) {
                target = .beam(place: place)
                if let start = beamStart {
                    let from = SIMD3(Float(start.x), level, Float(start.y))
                    ARInk.stretch(liveLine, from: from, to: place)
                    live = String(format: "%.2f մ", simd_distance(from, place))
                }
            }
        } else {
            // A ledge is outlined on its own front, which stands before the wall.
            let shift = mark == .ledge ? Float(depth ?? 0) : 0
            var nearest = Float.infinity
            for (index, wall) in plan.walls.enumerated() where firstWall == nil || firstWall == index {
                let out = plan.outward(wall), move = SIMD3(Float(-out.x) * shift, 0, Float(-out.y) * shift)
                let a = feet[wall.start] + move, b = feet[wall.end] + move, length = simd_distance(a, b)
                guard let hit = Rays.wall(origin: ray.origin, direction: ray.direction, from: a, to: b), hit.distance < nearest,
                      (-0.1...length + 0.1).contains(hit.along), (-0.3...Float(plan.height) + 0.3).contains(hit.height) else { continue }
                nearest = hit.distance
                let along = min(max(hit.along, 0), length), height = min(max(hit.height, 0), Float(plan.height))
                let place = a + (b - a) * (along / max(length, 0.001)) + SIMD3(0, height, 0)
                target = .wall(index: index, along: Double(along), height: Double(height), place: place)
                if let first {
                    let from = a + (b - a) * (Float(first.along) / max(length, 0.001)) + SIMD3(0, Float(first.height), 0)
                    ARInk.stretch(liveLine, from: from, to: place)
                    live = String(format: "%.2f × %.2f մ", abs(Double(along) - first.along), abs(Double(height) - first.height))
                } else {
                    // The distance to the corner ties the opening to the room.
                    live = String(format: "անկյունից %.2f մ, հատակից %.2f մ", min(along, length - along), height)
                }
            }
        }
        liveLine.isEnabled = live != nil && (first != nil || beamStart != nil)
        switch target {
        case .wall(_, _, _, let place), .beam(let place):
            liveDot.position = place
            liveDot.isEnabled = true
        case nil: liveDot.isEnabled = false
        }
        let canPlace = target != nil || (mark == .beam && beamLevel == nil)
        if view.live != live { view.live = live }
        if view.canPlace != canPlace { view.canPlace = canPlace }
    }

    // MARK: Drawing in the room

    /// Measured walls turn green.
    private func drawWalls() {
        drawn.children.removeAll()
        let eye = arView.cameraTransform.translation.y
        for wall in survey.walls where !wall.isGuessed {
            var paint = UnlitMaterial(color: .systemGreen)
            paint.blending = .transparent(opacity: .init(floatLiteral: 0.28))
            let panel = ModelEntity(mesh: .generatePlane(width: Float(max(wall.width, 0.05)), height: 2.2), materials: [paint])
            let middle = wall.point + wall.along * ((wall.from + wall.to) / 2) + wall.normal * 0.01
            panel.position = SIMD3(Float(middle.x), eye - 0.2, Float(middle.y))
            panel.orientation = simd_quatf(angle: Float(atan2(wall.normal.x, wall.normal.y)), axis: SIMD3(0, 1, 0))
            drawn.addChild(panel)
        }
    }

    private func drawPlan() {
        drawn.children.removeAll()
        guard let plan = base else { return }
        let up = SIMD3(0, Float(plan.height), 0)
        func add(_ points: [SIMD3<Float>], _ colour: UIColor) {
            for index in points.indices {
                let line = ARInk.line(colour)
                ARInk.stretch(line, from: points[index], to: points[(index + 1) % points.count])
                drawn.addChild(line)
            }
        }
        add(feet, .systemGreen)
        add(feet.map { $0 + up }, .systemGreen)
        func frame(_ box: SurveyNotes.Box, _ colour: UIColor) {
            let wall = plan.walls[box.wall], a = feet[wall.start], b = feet[wall.end], length = max(simd_distance(a, b), 0.001)
            func place(_ along: Double, _ height: Double) -> SIMD3<Float> { a + (b - a) * (Float(along) / length) + SIMD3(0, Float(height), 0) }
            add([place(box.from, box.bottom), place(box.to, box.bottom), place(box.to, box.top), place(box.from, box.top)], colour)
        }
        for note in notes.openings { frame(note.box, note.kind == .window ? .systemBlue : .brown) }
        for note in notes.recesses { frame(note.box, .systemTeal) }
        for note in notes.beams {
            let line = ARInk.line(.systemOrange), level = Float(note.bottom) + (feet.first?.y ?? 0)
            ARInk.stretch(line, from: SIMD3(Float(note.a.x), level, Float(note.a.y)), to: SIMD3(Float(note.b.x), level, Float(note.b.y)))
            drawn.addChild(line)
        }
    }
}

/// Lines and dots drawn into the room.
@MainActor
enum ARInk {
    static func line(_ colour: UIColor = .systemOrange) -> ModelEntity {
        ModelEntity(mesh: .generateBox(size: SIMD3(1, 0.006, 0.006)), materials: [UnlitMaterial(color: colour)])
    }

    static func dot() -> ModelEntity {
        ModelEntity(mesh: .generateSphere(radius: 0.012), materials: [UnlitMaterial(color: .white)])
    }

    static func stretch(_ line: Entity, from: SIMD3<Float>, to: SIMD3<Float>) {
        let delta = to - from, size = simd_length(delta)
        guard size > 0.0001 else { return }
        line.position = (from + to) / 2
        line.orientation = simd_quatf(from: SIMD3(1, 0, 0), to: delta / size)
        line.scale = SIMD3(size, 1, 1)
    }
}

/// Reads depth on its own queue and feeds the survey.
private final class SurveyRecorder: NSObject, ARSessionDelegate {
    struct Result {
        var event: WallSurvey.Event
        var survey: WallSurvey
        var levels: LevelSurvey
        var isSteady: Bool
        /// How far the phone is from where the first wall was measured.
        var moved: Float
    }

    let queue = DispatchQueue(label: "am.skanar.survey", qos: .userInitiated)
    var onResult: ((Result) -> Void)?
    private var survey = WallSurvey()
    private var levels = LevelSurvey()
    private var lastTime: TimeInterval = 0
    private var lastPlace: simd_float4x4?
    private var home: SIMD3<Float>?
    private var paused = false
    private var count = 0

    func change(_ edit: @escaping (inout WallSurvey) -> Void) { queue.async { edit(&self.survey) } }
    func pause() { queue.async { self.paused = true } }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        guard !paused, frame.timestamp - lastTime > 0.1 else { return }
        let passed = Float(frame.timestamp - lastTime), place = frame.camera.transform
        lastTime = frame.timestamp
        var steady = false
        if case .normal = frame.camera.trackingState { steady = true }
        if let last = lastPlace, passed < 0.5 {
            let turned = acos(min(max(simd_dot(place.columns.2, last.columns.2), -1), 1)) / passed
            if turned > 1.4 { steady = false }
        }
        lastPlace = place
        let eye = SIMD3(place.columns.3.x, place.columns.3.y, place.columns.3.z)
        var event = WallSurvey.Event.searching
        if steady, let picture = DepthFrame.read(frame) {
            let spots = picture.surfaces(step: 4)
            levels.add(spots)
            count += 1
            if count % 8 == 0 { levels.settle() }
            if !survey.isClosed { event = survey.feed(picture, spots: spots) }
            if home == nil, !survey.walls.isEmpty { home = eye }
        }
        onResult?(Result(event: event, survey: survey, levels: levels, isSteady: steady, moved: home.map { simd_distance($0, eye) } ?? 0))
    }
}
#endif
