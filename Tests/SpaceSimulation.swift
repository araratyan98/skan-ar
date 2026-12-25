import Foundation

/// An imaginary room with known measures, seen through an imperfect depth sensor.
struct SimulatedRoom {
    struct Box { var low: SIMD3<Float>; var high: SIMD3<Float> }
    var inside: Box
    var solids: [Box]
    var turn: Float
    /// Extra walls that are not square: the room lies where normal · p < limit.
    var slanted: [(normal: SIMD3<Float>, limit: Float)] = []
    /// Jitter of single pixels, and slow waves over the picture, as shares of the distance.
    var noise: Float = 0.004
    var waves: Float = 0.008
    var drift: Float = 0.01
    /// Places to walk through, (x, z); an oval around the middle when empty.
    var route: [(Float, Float)] = []
    fileprivate var seed: UInt64 = 7

    init(inside: Box, solids: [Box], turn: Float) {
        self.inside = inside
        self.solids = solids
        self.turn = turn
    }

    fileprivate mutating func random() -> Float {
        seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
        return Float(seed % 1_000_000) / 1_000_000
    }

    fileprivate mutating func bell() -> Float { (random() + random() + random() + random() - 2) * 1.7 }

    fileprivate func hit(_ origin: SIMD3<Float>, _ ray: SIMD3<Float>) -> Float {
        var best = Float.infinity
        for axis in 0..<3 where abs(ray[axis]) > 1e-6 {
            let t = ((ray[axis] > 0 ? inside.high : inside.low)[axis] - origin[axis]) / ray[axis]
            if t > 0 { best = min(best, t) }
        }
        for wall in slanted {
            let speed = Vector.dot(wall.normal, ray)
            if speed > 1e-6 { best = min(best, (wall.limit - Vector.dot(wall.normal, origin)) / speed) }
        }
        for box in solids {
            var near = -Float.infinity, far = Float.infinity
            for axis in 0..<3 {
                if abs(ray[axis]) < 1e-6 {
                    if origin[axis] < box.low[axis] || origin[axis] > box.high[axis] { near = .infinity }
                    continue
                }
                let a = (box.low[axis] - origin[axis]) / ray[axis], b = (box.high[axis] - origin[axis]) / ray[axis]
                near = max(near, min(a, b)); far = min(far, max(a, b))
            }
            if near < far, near > 0 { best = min(best, near) }
        }
        return best
    }

    /// Walks once around the room, looking at walls, ceiling and floor in turn.
    mutating func scan(frames: Int, turns: Float = 3) -> SpaceCloud {
        var cloud = SpaceCloud()
        let middle = (inside.low + inside.high) / 2, half = (inside.high - inside.low) / 2
        let world = { [turn] (p: SIMD3<Float>) in
            SIMD3(p.x * cos(turn) - p.z * sin(turn), p.y, p.x * sin(turn) + p.z * cos(turn))
        }
        for number in 0..<frames {
            let share = Float(number) / Float(frames), angle = share * 4 * .pi
            var eye = SIMD3(middle.x + cos(angle) * half.x * 0.35, inside.low.y + 1.45, middle.z + sin(angle) * half.z * 0.35)
            if !route.isEmpty {
                let far = share * Float(route.count - 1), leg = min(Int(far), route.count - 2), part = far - Float(leg)
                eye.x = route[leg].0 + (route[leg + 1].0 - route[leg].0) * part
                eye.z = route[leg].1 + (route[leg + 1].1 - route[leg].1) * part
            }
            let yaw = share * turns * 2 * .pi + 0.7, pitch = [Float(0), 0.75, -0.7, 0.35][number / 3 % 4]
            let back = SIMD3(sin(yaw) * cos(pitch), -sin(pitch), cos(yaw) * cos(pitch))
            let right = SIMD3(cos(yaw), 0, -sin(yaw)), up = Vector.cross(back, right)
            let width = 224, height = 168, focal: Float = 185
            var depth = [Float](repeating: 0, count: width * height)
            let phase = SIMD3(random(), random(), random()) * 6.28, bias = bell() * 0.003
            for row in 0..<height { for column in 0..<width {
                let x = (Float(column) - 112) / focal, y = -(Float(row) - 84) / focal
                let far = hit(eye, right * x + up * y - back)
                let wave = sin(Float(column) * 0.035 + phase.x) * cos(Float(row) * 0.04 + phase.y) * waves
                depth[row * width + column] = far * (1 + bell() * noise + wave + bias)
            } }
            // The phone's idea of its own place wanders a little during the walk.
            let wander = SIMD3(sin(share * 5), sin(share * 3) * 0.4, cos(share * 4) - 1) * drift
            cloud.add(DepthFrame(
                width: width, height: height, depth: depth, confidence: [UInt8](repeating: 2, count: width * height),
                focalX: focal, focalY: focal, centreX: 112, centreY: 84,
                axisX: world(right), axisY: world(up), axisZ: world(back), position: world(eye + wander)))
        }
        return cloud
    }
}

extension SimulatedRoom {
    /// Stands near one spot and turns, stopping at every given direction as a person would.
    /// Between the stops the view sweeps on; the hand is never quite still.
    mutating func turnAround(at spot: SIMD2<Float>, looks: [(yaw: Float, pitch: Float)], hold: Int = 14, sweep: Int = 6,
                             use: (DepthFrame) -> Void) {
        let world = { [turn] (p: SIMD3<Float>) in
            SIMD3(p.x * cos(turn) - p.z * sin(turn), p.y, p.x * sin(turn) + p.z * cos(turn))
        }
        var number = 0
        for (index, look) in looks.enumerated() {
            let before = index == 0 ? look : looks[index - 1]
            for step in 0..<(hold + (index == 0 ? 0 : sweep)) {
                let part = index == 0 ? 1 : min(Float(step + 1) / Float(sweep), 1)
                let shake = bell() * 0.012
                let yaw = before.yaw + (look.yaw - before.yaw) * part + shake
                let pitch = before.pitch + (look.pitch - before.pitch) * part + bell() * 0.01
                let eye = SIMD3(spot.x + sin(yaw) * 0.25, inside.low.y + 1.5 + bell() * 0.01, spot.y + cos(yaw) * 0.25)
                let back = SIMD3(sin(yaw) * cos(pitch), -sin(pitch), cos(yaw) * cos(pitch))
                let right = SIMD3(cos(yaw), 0, -sin(yaw)), up = Vector.cross(back, right)
                let width = 224, height = 168, focal: Float = 185
                var depth = [Float](repeating: 0, count: width * height)
                let phase = SIMD3(random(), random(), random()) * 6.28, bias = bell() * 0.003
                for row in 0..<height { for column in 0..<width {
                    let x = (Float(column) - 112) / focal, y = -(Float(row) - 84) / focal
                    let far = hit(eye, right * x + up * y - back)
                    let wave = sin(Float(column) * 0.035 + phase.x) * cos(Float(row) * 0.04 + phase.y) * waves
                    depth[row * width + column] = far * (1 + bell() * noise + wave + bias)
                } }
                let share = Float(number) * 0.002
                let wander = SIMD3(sin(share * 5), sin(share * 3) * 0.4, cos(share * 4) - 1) * drift
                number += 1
                use(DepthFrame(
                    width: width, height: height, depth: depth, confidence: [UInt8](repeating: 2, count: width * height),
                    focalX: focal, focalY: focal, centreX: 112, centreY: 84,
                    axisX: world(right), axisY: world(up), axisZ: world(back), position: world(eye + wander)))
            }
        }
    }
}

func testSurvey(_ check: (Bool, String) -> Void) {
    func box(_ x0: Float, _ x1: Float, _ y0: Float, _ y1: Float, _ z0: Float, _ z1: Float) -> SimulatedRoom.Box {
        .init(low: SIMD3(x0, y0, z0), high: SIMD3(x1, y1, z1))
    }
    func near(_ a: Double, _ b: Double, _ limit: Double) -> Bool { abs(a - b) < limit }
    /// The camera looks along minus its back axis, so to look at a point the yaw is this.
    func look(_ spot: SIMD2<Float>, _ x: Float, _ z: Float, pitch: Float = 0) -> (yaw: Float, pitch: Float) {
        (atan2(-(x - spot.x), -(z - spot.y)), pitch)
    }
    func unwrapped(_ looks: [(yaw: Float, pitch: Float)]) -> [(yaw: Float, pitch: Float)] {
        var result: [(yaw: Float, pitch: Float)] = []
        for look in looks {
            var yaw = look.yaw
            if let last = result.last {
                while yaw - last.yaw > .pi { yaw -= 2 * .pi }
                while yaw - last.yaw < -.pi { yaw += 2 * .pi }
            }
            result.append((yaw, look.pitch))
        }
        return result
    }
    func survey(_ room: inout SimulatedRoom, _ spot: SIMD2<Float>, _ looks: [(yaw: Float, pitch: Float)]) -> (WallSurvey, LevelSurvey, [WallSurvey.Event]) {
        var walls = WallSurvey(), levels = LevelSurvey(), events: [WallSurvey.Event] = []
        room.turnAround(at: spot, looks: unwrapped(looks)) { frame in
            let spots = frame.surfaces(step: 4)
            levels.add(spots)
            let event = walls.feed(frame, spots: spots)
            if event != events.last {
                switch event {
                case .holding, .searching: break
                default: events.append(event)
                }
            }
        }
        levels.settle()
        return (walls, levels, events)
    }

    // An empty new room with a column in one corner, floor 2 cm lower on one side is not simulated.
    let height: Float = 2.8
    var room = SimulatedRoom(inside: box(0, 5.2, 0, height, 0, 4.1), solids: [box(4.8, 5.2, 0, height, 3.75, 4.1)], turn: 0.35)
    let spot = SIMD2<Float>(2.4, 2)
    let round = [look(spot, 2.4, 0), look(spot, 5.2, 1.9), look(spot, 5.0, 3.75), look(spot, 4.8, 3.92), look(spot, 2.5, 4.1), look(spot, 0, 2), look(spot, 2.4, 0)]
    let (walls, levels, events) = survey(&room, spot, round + [look(spot, 2.4, 0, pitch: 0.9), look(spot, 2.4, 0, pitch: -0.9)])
    print("     survey", events, walls.walls.map { "\(Int($0.width * 1000))±\(Int($0.error * 1000))\($0.isGuessed ? "?" : "")" })
    let plan = walls.plan(name: "", levels: levels)
    let sides = (plan.map { p in p.walls.map { p.length($0) } } ?? []).sorted(by: >)
    print("     sides", sides.map { ($0 * 1000).rounded() }, "heights", (plan?.cornerHeights ?? []).map { ($0 * 1000).rounded() }, "angles", (plan?.angles.values.sorted() ?? []).map { ($0 * 10).rounded() / 10 })
    check(walls.isClosed, "turning once round closes the room by itself")
    check(sides.count == 6 && zip(sides, [5.2, 4.8, 4.1, 3.75, 0.4, 0.35]).allSatisfy { near($0, $1, 0.02) }, "every wall of the turned-round room")
    check((plan?.cornerHeights ?? []).allSatisfy { near($0, 2.8, 0.015) } && plan?.cornerHeights != nil, "height at every corner")
    check((plan?.diagonals.count ?? 0) >= 2, "diagonals to check with a tape")
    check(walls.doubtfulCorners().isEmpty, "no doubts when everything was seen: \(walls.doubtfulCorners())")

    // Marking things on the measured walls.
    var notes = SurveyNotes()
    let longest = plan!.walls.indices.max { plan!.length(plan!.walls[$0]) < plan!.length(plan!.walls[$1]) }!
    notes.openings = [(.window, .init(wall: longest, (1.0, 0.9), (2.4, 2.3))), (.door, .init(wall: 4, (0.5, 2.1), (1.4, 0.03)))]
    notes.recesses = [(true, .init(wall: longest, (3.0, 0.02), (3.8, 1.0)), 0.25), (false, .init(wall: 4, (2, 0.01), (3, 0.9)), 0.2)]
    notes.beams = [(plan!.corners[0], plan!.corners[0] + (plan!.corners[longest] - plan!.corners[0]) * 0 + PlanPoint(x: 1, y: 1), 2.5)]
    let done = notes.finish(plan!)
    let (left, right) = done.ends(done.walls[longest])
    check(abs(left.y - right.y) < 1e-9, "the longest wall lies level on the sheet")
    let marks = done.recesses ?? []
    check(marks.count == 2 && near(marks[0].width, 0.8, 1e-6) && near(marks[0].depth, 0.25, 1e-6) && marks[0].bottom == 0 && near(marks[1].depth, 0.2, 1e-6), "niche and ledge sizes: \(marks.map(\.label))")
    let inside = done.loop!.map { done.corners[$0] }
    check(!FloorPlan.contains(inside, marks[0].middle) && FloorPlan.contains(inside, marks[1].middle), "a niche lies in the wall, a ledge in the room")
    check(done.openings.count == 2 && done.openings[1].sill == 0, "openings are on the plan")
    let made = try? done.squared()
    check(made != nil && near(made!.recesses![0].width, 0.8, 0.03) && !FloorPlan.contains(made!.loop!.map { made!.corners[$0] }, made!.recesses![0].middle), "straightening carries niches along")

    // The same room, but the column was passed over.
    var hasty = room
    let (rushed, _, _) = survey(&hasty, spot, [round[0], round[1], round[4], round[5], round[6]])
    check(rushed.doubtfulCorners() == [1], "a passed-over column is reported, not hidden: \(rushed.doubtfulCorners())")

    // Skipping a whole wall is refused.
    var skipping = room
    let (_, _, jumped) = survey(&skipping, spot, [round[0], look(spot, 2.5, 4.1)])
    check(jumped.contains(.skipped), "a wall that faces the last one is refused")

    // A bay whose narrow sides were not aimed at, and a door gap in the first wall.
    var bay = SimulatedRoom(inside: box(-0.2, 4.6, 0, height, -2, 3.2), solids: [
        box(-0.2, 1.2, 0, height, -2, 0), box(2.1, 4.6, 0, height, -2, 0), box(1.2, 2.1, 2.1, height, -2, 0),
        box(-0.2, 0, 0, height, -2, 3.2), box(3, 4.6, 0, height, 2.9, 3.2)], turn: -0.6)
    let centre = SIMD2<Float>(2.2, 1.6)
    let (stepped, _, steps) = survey(&bay, centre, [
        look(centre, 0.6, 0), look(centre, 3.4, 0), look(centre, 4.6, 1.5), look(centre, 3.8, 2.9), look(centre, 1.5, 3.2), look(centre, 0, 1.5), look(centre, 0.6, 0)])
    let bayPlan = stepped.plan(name: "", levels: LevelSurvey())
    let baySides = (bayPlan.map { p in p.walls.map { p.length($0) } } ?? []).sorted(by: >)
    print("     bay", steps.count, baySides.map { ($0 * 1000).rounded() }, stepped.walls.map(\.isGuessed))
    check(baySides.count == 6 && zip(baySides, [4.6, 3.2, 3.0, 2.9, 1.6, 0.3]).allSatisfy { near($0, $1, 0.07) }, "a narrow step is concluded from its neighbours, a door gap is not a new wall")

    // A room with a slanted wall, 118 degrees, which no 90-degree method can draw.
    var skew = SimulatedRoom(inside: box(0, 6, 0, height, 0, 4), solids: [], turn: 0.2)
    let tilt: Float = 28 * .pi / 180
    skew.slanted = [(SIMD3(cos(tilt), 0, sin(tilt)), 4.6 * cos(tilt) + 2 * sin(tilt))]
    let (slant, _, _) = survey(&skew, spot, [look(spot, 2.4, 0), look(spot, 4.6, 2), look(spot, 2, 4), look(spot, 0, 2), look(spot, 2.4, 0)])
    let slantPlan = slant.plan(name: "", levels: LevelSurvey())
    let turns = slantPlan?.angles.values.sorted() ?? []
    print("     slant", turns.map { ($0 * 10).rounded() / 10 }, slantPlan?.area ?? 0)
    check(turns.count == 4 && near(turns[0], 62, 0.7) && near(turns[3], 118, 0.7) && near(turns[1], 90, 0.7), "true angles of a slanted room")
    check(near(slantPlan?.area ?? 0, 18.4, 0.15), "area of the slanted room")
}

func testSpaces(_ check: (Bool, String) -> Void) throws {
    func box(_ x0: Float, _ x1: Float, _ y0: Float, _ y1: Float, _ z0: Float, _ z1: Float) -> SimulatedRoom.Box {
        .init(low: SIMD3(x0, y0, z0), high: SIMD3(x1, y1, z1))
    }
    // 5.20 × 4.10 × 2.75 m. A beam lies in the corner of wall and ceiling, as in the user's
    // room, another crosses the middle; a column stands in a corner; a table stands free.
    let height: Float = 2.75
    var room = SimulatedRoom(inside: box(0, 5.2, 0, height, 0, 4.1), solids: [
        box(0, 5.2, height - 0.25, height, 0, 0.3),
        box(2.4, 2.65, height - 0.35, height, 0, 4.1),
        box(4.8, 5.2, 0, height, 3.75, 4.1),
        box(0, 0.6, 0, 0.9, 2.6, 4.1)
    ], turn: 0.41)
    let start = Date()
    let cloud = room.scan(frames: 420)
    let scanned = Date()
    let (model, dots) = try SpaceBuilder.build(cloud, name: "Փորձ")
    print("     \(cloud.samples.count) spots, seeing \(scanned.timeIntervalSince(start)) s, building \(Date().timeIntervalSince(scanned)) s")
    print("     x", model.xs.map { ($0 * 1000).rounded() }, "y", model.ys.map { ($0 * 1000).rounded() }, "z", model.zs.map { ($0 * 1000).rounded() })

    func near(_ a: Double, _ b: Double, _ limit: Double) -> Bool { abs(a - b) < limit }
    check(near(model.height, 2.75, 0.012), "ceiling height \(model.height)")
    let plan = model.plan(at: 1.2)
    let sides = plan.walls.map { plan.length($0) }.sorted(by: >)
    print("     plan", plan.corners.map { "(\(Int($0.x * 1000)), \(Int($0.y * 1000)))" }.joined(separator: " "), "overheads", plan.overheads ?? [])
    check(plan.corners.count == 6, "outline has the column corner: \(plan.corners.count) corners")
    check(sides.count == 6 && zip(sides, [5.2, 4.8, 4.1, 3.75, 0.4, 0.35]).allSatisfy { near($0, $1, 0.015) }, "every wall within 15 mm: \(sides.map { ($0 * 1000).rounded() })")
    let trueArea = 5.2 * 4.1 - 0.4 * 0.35
    check(near(plan.area ?? 0, trueArea, 0.12), "floor area \(plan.area ?? 0) of \(trueArea)")
    let beams = (plan.overheads ?? []).filter(\.isBeam)
    check(beams.contains { near(min($0.width, $0.depth), 0.3, 0.015) && near($0.drop, 0.25, 0.015) }, "beam in the wall corner is 30 × 25")
    check(beams.contains { near(min($0.width, $0.depth), 0.25, 0.015) && near($0.drop, 0.35, 0.015) }, "middle beam is 25 × 35")
    let trueVolume = 5.2 * 4.1 * 2.75 - 0.4 * 0.35 * 2.75 - (5.2 * 0.3 * 0.25 + 0.25 * 4.1 * 0.35 - 0.25 * 0.3 * 0.25)
    check(near(model.volume, trueVolume - 0.81, 0.35), "volume \(model.volume) of \(trueVolume)")
    check(model.agreement > 0.85, "points agree with the model: \(model.agreement)")
    var withTable = model
    withTable.keepsLow = false
    check(near(withTable.volume - model.volume, 0.6 * 1.5 * 0.9, 0.12), "cupboard is kept, and hidden when asked")

    let label = plan.labelPoint!
    check(!(plan.overheads ?? []).contains { label.x > $0.x && label.x < $0.x + $0.width && label.y > $0.y && label.y < $0.y + $0.depth }, "area label keeps clear of beams")
    let cut = model.usualCut(across: .x)
    check(cut < 2.4 || cut > 2.65, "the usual cut does not run inside a beam: \(cut)")

    // By hand, with a tape: 1 cm off here and there, drawn the other way round, no column.
    let byHand = PlanBuilder.outline(name: "hand", points: [(0.0, 0.0), (4.09, 0.0), (4.09, 5.21), (0.0, 5.21)].map {
        PlanPoint(x: $0.0, y: $0.1).rotated(by: 0.7) + PlanPoint(x: 30, y: -4) }, closed: true, height: 2.7)
    let compared = PlanComparison(byHand, plan)!
    print("     compare", compared.rows.map { "\(($0.first * 1000).rounded()) \((($0.second ?? 0) * 1000).rounded())" }, "gap", compared.gap)
    check(compared.gap < 0.02 && compared.rows.filter { $0.second != nil }.count >= 2, "hand and scan plans lie on each other")
    check((compared.worst ?? 1) < 0.02, "wall differences are the real ones: \(compared.worst ?? -1)")

    // What an architect gets.
    let sheet = PlanDXF.sheet([("Plan", plan), ("Section A-A", model.section(across: .x, at: 1.0)), ("Section B-B", model.section(across: .z, at: 2.0))])
    try sheet.write(toFile: NSTemporaryDirectory() + "skanar-sheet.dxf", atomically: true, encoding: .utf8)
    try PlanDXF.solid(model).write(toFile: NSTemporaryDirectory() + "skanar-solid.dxf", atomically: true, encoding: .utf8)

    let side = model.section(across: .x, at: 1.0)
    check(side.corners.count == 6 && side.walls.contains { near(side.length($0), 0.25, 0.015) }, "side section shows the corner beam")
    check(!dots.slice(level: 1.2).isEmpty && !dots.slice(across: .x, at: 1.0).isEmpty, "measured points for both cuts")

    // The surface must close completely: its volume equals the counted one.
    var whole = TriangleMesh()
    for part in SpaceModel.Part.allCases { whole.append(model.mesh(part)) }
    let enclosed = -whole.triangles.reduce(0.0) { sum, t in
        sum + Double(Vector.dot(whole.points[Int(t.x)], Vector.cross(whole.points[Int(t.y)], whole.points[Int(t.z)]))) / 6
    }
    check(near(enclosed, model.volume, 0.01), "3D surface is closed: \(enclosed)")
    check(model.mesh(.beam).triangles.count >= 8, "beams are a separate part in 3D")

    var typed = model
    try typed.setDistance(.x, from: plan.corners.map(\.x).min()!, to: plan.corners.map(\.x).max()!, exact: 5.2)
    let fixed = typed.plan(at: 1.2)
    check(fixed.walls.contains { near(fixed.length($0), 5.2, 1e-6) }, "typed wall length is exact")
    let copy = try JSONDecoder().decode(SpaceModel.self, from: JSONEncoder().encode(model))
    check(copy == model, "model survives saving")
    check(SpaceDots(data: dots.data) == dots && SpaceDots(data: Data()).x.isEmpty, "points survive saving")

    // An old house: one wall is 1.5° off square, so 10 cm over its length.
    let lean: Float = 1.5 * .pi / 180
    var old = SimulatedRoom(inside: box(0, 6, 0, 2.7, 0, 4), solids: [box(0, 6, 2.45, 2.7, 0, 0.3)], turn: 0.3)
    old.slanted = [(SIMD3(cos(lean), 0, sin(lean)), 5 * cos(lean) + 2 * sin(lean))]
    let house = try SpaceBuilder.build(old.scan(frames: 420), name: "").model, housePlan = house.plan(at: 1.2)
    print("     old house", housePlan.corners.map { "(\(Int($0.x * 1000)), \(Int($0.y * 1000)))" }.joined(separator: " "), "lean", house.leanX.map { ($0 * 10).rounded() / 10 })
    check(housePlan.corners.count == 4 && near(housePlan.area ?? 0, 20, 0.15), "a wall that is not square stays one wall")
    check(house.leanX.contains { near(abs($0), 1.5, 0.5) }, "and its true angle is reported")

    // A column of which only the front and one side were ever in view.
    var half = SimulatedRoom(inside: box(0, 5.2, 0, 2.75, 0, 4.1), solids: [box(0, 0.3, 0, 2.75, 1.0, 1.3)], turn: 0)
    let halfPlan = try SpaceBuilder.build(half.scan(frames: 420), name: "").model.plan(at: 1.2)
    print("     half-seen column", halfPlan.corners.map { "(\(Int($0.x * 1000)), \(Int($0.y * 1000)))" }.joined(separator: " "))
    check(halfPlan.corners.count == 8 && halfPlan.walls.contains { near(halfPlan.length($0), 0.3, 0.13) && halfPlan.corners[$0.start].x > 0.2 && halfPlan.corners[$0.end].x > 0.2 }, "a half-seen column is not lost")

    // A shop's store room like the user's: two parts with piers between them, a beam along
    // one wall, goods everywhere and an air conditioner on the wall under the beam.
    let tall: Float = 2.9
    var store = SimulatedRoom(inside: box(0, 5.83, 0, tall, 0, 3.78), solids: [
        box(3.55, 4.22, 0, tall, 0, 0.61), box(3.71, 4.34, 0, tall, 2.01, 3.78), box(4.34, 5.83, 0, tall, 2.29, 3.78),
        box(0, 1.48, 0, tall, 3.33, 3.78), box(0, 5.83, tall - 0.22, tall, 0, 0.23),
        box(0.5, 1.5, 1.95, tall, 0, 0.21),
        box(1.6, 3.0, 0, 1.3, 3.4, 3.78), box(0, 0.45, 0, 1.0, 0.8, 2.2), box(4.6, 5.5, 0, 0.9, 1.9, 2.29), box(2.0, 2.5, 0, 0.6, 1.4, 1.9)
    ], turn: 0.55)
    store.drift = 0.015
    store.waves = 0.01
    store.route = [(1, 1.2), (3, 1), (4.9, 1.2), (4.7, 1.6), (3.1, 1.4), (2.9, 2.9), (1.2, 2.6), (1, 1.2), (3, 1.2), (5, 1.1)]
    let (shop, shopDots) = try SpaceBuilder.build(store.scan(frames: 520), name: "")
    var tidy = shop
    tidy.keepsLow = false
    let shopPlan = tidy.plan(at: 1.6)
    print("     store", shopPlan.corners.map { "(\(Int($0.x * 1000)), \(Int($0.y * 1000)))" }.joined(separator: " "))
    print("     store beams", (shopPlan.overheads ?? []).map { "\(Int($0.width * 1000))x\(Int($0.depth * 1000)) drop \(Int($0.drop * 1000)) corners \($0.corners.count)" })
    check(shopPlan.corners.count == 14, "store room outline: \(shopPlan.corners.count) corners")
    check(near(shopPlan.area ?? 0, 5.83 * 3.78 - 0.67 * 0.61 - 0.63 * 1.77 - 1.49 * 1.49 - 1.48 * 0.45, 0.25), "store room area \(shopPlan.area ?? 0)")
    let shopBeams = shopPlan.overheads ?? []
    check(shopBeams.count <= 2 && shopBeams.allSatisfy { near($0.drop, 0.22, 0.015) && near($0.across, 0.23, 0.02) }, "one beam stays one beam, and the air conditioner is not a beam")
    let known = shop.seen(shopPlan, dots: shopDots)
    check(known.values.filter { $0 > 0.5 }.count >= 11, "most walls are confirmed by points: \(known.values.map { Int($0 * 100) })")
    let long = shop.section(across: .z, at: 1.2)
    check((long.details ?? []).count > 3, "a cut shows what stands behind it: \((long.details ?? []).count) lines")
    var again = shop
    again.markHung()
    check(again == shop, "sorting hung things twice changes nothing")

    // Walls marked by hand over the goods, 1 cm noise, in a room that is not square.
    func mark(_ a: (Double, Double), _ b: (Double, Double), _ seed: Int) -> WallMark {
        var points: [SIMD3<Float>] = []
        for step in 0..<200 {
            let t = 0.4 + 0.2 * Double(step % 20) / 20, wobble = 0.01 * sin(Double(step * 37 + seed))
            let x = a.0 + (b.0 - a.0) * t, z = a.1 + (b.1 - a.1) * t
            points.append(SIMD3(Float(x + wobble), Float(step / 20) * 0.05, Float(z + wobble)))
        }
        return WallMark(points: points)!
    }
    let shape = [(0.0, 0.0), (4.0, 0.1), (4.1, 3.0), (0.05, 3.1)]
    let marks = shape.indices.map { mark(shape[$0], shape[($0 + 1) % 4], $0) }
    let found = WallMark.corners(marks)!
    check(zip(found, [shape[1], shape[2], shape[3], shape[0]]).allSatisfy { near($0.x, $1.0, 0.03) && near($0.y, $1.1, 0.03) }, "corners come from the walls, though never seen")
    check(marks[0].corner(with: marks[2]) == nil && WallMark(points: []) == nil, "parallel walls and empty marks are refused")

    // An empty new flat: three rooms, two doorways without doors, windows still open.
    let lofty: Float = 2.85
    var flat = SimulatedRoom(inside: box(-3, 11, 0, lofty, -3, 9), solids: [
        // outer walls, 30 cm, with a window in the first and one in the last
        box(-0.3, 1.0, 0, lofty, -0.3, 0), box(2.6, 8.3, 0, lofty, -0.3, 0), box(1.0, 2.6, 0, 0.9, -0.3, 0), box(1.0, 2.6, 2.35, lofty, -0.3, 0),
        box(-0.3, 0, 0, lofty, -0.3, 6.3), box(-0.3, 8.3, 0, lofty, 6, 6.3),
        box(8, 8.3, 0, lofty, -0.3, 0.9), box(8, 8.3, 0, lofty, 2.3, 6.3), box(8, 8.3, 0, 0.9, 0.9, 2.3), box(8, 8.3, 2.35, lofty, 0.9, 2.3),
        // inner walls, 12 cm, doorways 90 × 210
        box(4.5, 4.62, 0, lofty, 0, 1.2), box(4.5, 4.62, 0, lofty, 2.1, 4.2), box(4.5, 4.62, 0, lofty, 5.1, 6), box(4.5, 4.62, 2.1, lofty, 1.2, 2.1), box(4.5, 4.62, 2.1, lofty, 4.2, 5.1),
        box(4.62, 8, 0, lofty, 3.2, 3.32),
        // a beam in the large room
        box(0, 4.5, lofty - 0.3, lofty, 2.8, 3.1)
    ], turn: 0.25)
    flat.drift = 0.012
    flat.route = [(1, 1.2), (3, 1.2), (3.4, 4.4), (1.2, 4.8), (1.5, 2.2), (3.8, 1.65), (5.2, 1.65), (6.8, 1.2), (6.9, 2.3), (5.4, 1.65), (3.8, 1.65), (3.6, 4.65), (5.2, 4.65), (6.9, 4.2), (6.8, 5.3), (5.3, 4.65), (3.4, 4.65)]
    let begin = Date()
    let (home, _) = try SpaceBuilder.build(flat.scan(frames: 1300, turns: 14), name: "")
    let homePlan = home.plan(at: 1.3), rooms = homePlan.rooms ?? []
    print("     flat", Date().timeIntervalSince(begin), "s", rooms.map { "\($0.number): \(($0.area * 100).rounded() / 100) h \(($0.height * 1000).rounded())" }, "corners", homePlan.corners.count)
    print("     flat openings", homePlan.openings.map { "\($0.kind) \(Int($0.width * 1000))x\(Int($0.height * 1000)) sill \(Int($0.sill * 1000))" }, "overheads", (homePlan.overheads ?? []).map { "\(Int($0.width * 1000))x\(Int($0.depth * 1000)) h \(Int($0.bottom * 1000)) \($0.isPassage == true ? "passage" : "beam")" })
    check(rooms.count == 3 && zip(rooms.map(\.area), [27, 10.816, 9.058]).allSatisfy { near($0, $1, 0.25) }, "three rooms with their own areas")
    check((homePlan.overheads ?? []).filter { $0.isPassage == true }.count == 2, "two doorways between the rooms")
    check((homePlan.overheads ?? []).filter(\.isBeam).count == 1, "the beam in the large room")
    let windows = homePlan.openings.filter { $0.kind == .window }
    check(windows.count == 2 && windows.allSatisfy { near($0.height, 1.45, 0.09) && near($0.sill, 0.9, 0.08) } && windows.contains { near($0.width, 1.6, 0.06) } && windows.contains { near($0.width, 1.4, 0.06) }, "two window openings with their sizes")

    // What real houses are like: a niche from the floor up to 1 m, another high in the wall,
    // a ledge 1 m high, and a narrow pier 12 cm deep that ends under a beam.
    var odd = SimulatedRoom(inside: box(0, 5, 0, 2.8, 0, 4), solids: [
        box(0, 1.2, 0, 2.8, 0, 0.3), box(2.0, 5, 0, 2.8, 0, 0.3), box(1.2, 2.0, 1.0, 2.8, 0, 0.3),
        box(0, 5, 0, 1.4, 3.75, 4), box(0, 3.0, 1.4, 2.8, 3.75, 4), box(3.9, 5, 1.4, 2.8, 3.75, 4), box(3.0, 3.9, 2.1, 2.8, 3.75, 4),
        box(4.8, 5, 0, 1.0, 1.2, 2.9), box(0, 0.12, 0, 2.5, 1.9, 2.35), box(0, 5, 2.5, 2.8, 1.9, 2.15)], turn: 0.3)
    odd.route = [(1.2, 1.2), (3.6, 1.2), (3.8, 2.9), (1.4, 2.9), (1.2, 1.3), (2.6, 2.2), (3.6, 1.6), (1.6, 2.8)]
    let oddModel = try SpaceBuilder.build(odd.scan(frames: 700, turns: 7), name: "").model, oddPlan = oddModel.plan(at: 1.2)
    print("     odd", (oddPlan.recesses ?? []).map(\.label), (oddPlan.overheads ?? []).map { "\(Int($0.width * 1000))x\(Int($0.depth * 1000)) h \(Int($0.bottom * 1000))" }, oddPlan.corners.map { "(\(Int($0.x * 1000)), \(Int($0.y * 1000)))" }.joined(separator: " "))
    func has(_ isNiche: Bool, _ width: Double, _ depth: Double, _ bottom: Double, _ top: Double) -> Bool {
        (oddPlan.recesses ?? []).contains {
            $0.isNiche == isNiche && near($0.width, width, 0.05) && near($0.depth, depth, 0.03) && near($0.bottom, bottom, 0.03) && near($0.top, top, 0.03)
        }
    }
    check(has(true, 0.8, 0.3, 0, 1), "niche from the floor to 1 m")
    check(has(true, 0.9, 0.25, 1.4, 2.1), "niche high in the wall")
    check(has(false, 1.7, 0.2, 0, 1), "ledge 1 m high")
    check(oddPlan.walls.contains { near(oddPlan.length($0), 0.12, 0.02) }, "narrow pier under the beam")
    check(has(true, 0.2, 0.12, 2.5, 2.8), "open corner above the pier, beside the beam")
    check((oddPlan.recesses ?? []).count == 4, "and nothing invented")

    // Correcting the sensor: this phone measures 0.6 % and 4 mm short.
    var sensor = DepthCalibration()
    for real in [3.1, 4.25, 5.6, 2.4] { _ = sensor.add(measured: (real - 0.008) / 1.006 + (real > 4 ? 0.002 : -0.002), real: real) }
    check(!sensor.add(measured: 3, real: 30) && !sensor.add(measured: 3, real: 3.4), "slips are not taken for sensor errors")
    check(abs(sensor.change(at: 5) - 0.038) < 0.006, "sensor error is found: \(sensor.change(at: 5))")
    check((sensor.usualError?.after ?? 1) < (sensor.usualError?.before ?? 0) / 4, "and mostly removed")
    let fixedDepth = sensor.corrected([2.0, 0])
    check(abs(fixedDepth[0] - 2.016) < 0.004 && fixedDepth[1] == 0, "depth itself is corrected")
    var later = sensor
    _ = later.add(measured: 4 + sensor.change(at: 4), real: 4 + sensor.change(at: 4), with: sensor.applied)
    check(abs(later.change(at: 5) - sensor.change(at: 5)) < 0.002, "a corrected drawing that is right teaches nothing new")
    sensor.isOn = false
    check(sensor.corrected([2.0]) == [2.0], "can be switched off")

    // A poor scan: the phone wandered 3 cm.
    var poor = room
    poor.drift = 0.03
    poor.waves = 0.012
    let wandered = try SpaceBuilder.build(poor.scan(frames: 420), name: "").model.plan(at: 1.2)
    check(wandered.corners.count == 6, "wandering makes no false steps: \(wandered.corners.count) corners")

    // A plain room, and one with a 6 cm ceiling step and a niche.
    var plain = SimulatedRoom(inside: box(0, 3.3, 0, 2.6, 0, 2.9), solids: [], turn: -0.2)
    let empty = try SpaceBuilder.build(plain.scan(frames: 260), name: "").model
    check(empty.plan(at: 1.2).corners.count == 4 && (empty.plan(at: 1.2).overheads ?? []).isEmpty, "a plain room gets no invented beams")
    var fine = SimulatedRoom(inside: box(0, 4.4, 0, 2.7, 0, 3.6), solids: [
        box(0, 4.4, 2.64, 2.7, 0, 0.9), box(0, 1.5, 0, 2.7, 3.35, 3.6), box(2.7, 4.4, 0, 2.7, 3.35, 3.6)], turn: 0.1)
    let detail = try SpaceBuilder.build(fine.scan(frames: 420), name: "").model, detailPlan = detail.plan(at: 1.2)
    print("     fine y", detail.ys.map { ($0 * 1000).rounded() }, "plan", detailPlan.corners.map { "(\(Int($0.x * 1000)), \(Int($0.y * 1000)))" }.joined(separator: " "))
    check(detailPlan.corners.count == 8 && detailPlan.walls.contains { near(detailPlan.length($0), 0.25, 0.015) }, "niche 25 cm deep")
    check((detailPlan.overheads ?? []).contains { near($0.drop, 0.06, 0.012) }, "ceiling step of 6 cm")
}
