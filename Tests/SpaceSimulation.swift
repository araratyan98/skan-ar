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
    private var seed: UInt64 = 7

    init(inside: Box, solids: [Box], turn: Float) {
        self.inside = inside
        self.solids = solids
        self.turn = turn
    }

    private mutating func random() -> Float {
        seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
        return Float(seed % 1_000_000) / 1_000_000
    }

    private mutating func bell() -> Float { (random() + random() + random() + random() - 2) * 1.7 }

    private func hit(_ origin: SIMD3<Float>, _ ray: SIMD3<Float>) -> Float {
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
    mutating func scan(frames: Int) -> SpaceCloud {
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
            let yaw = angle * 1.5 + 0.7, pitch = [Float(0), 0.75, -0.7, 0.35][number / 3 % 4]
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
    check(near(model.volume, trueVolume, 0.35), "volume \(model.volume) of \(trueVolume)")
    check(model.agreement > 0.85, "points agree with the model: \(model.agreement)")
    var withTable = model
    withTable.keepsLow = true
    check(near(model.volume - withTable.volume, 0.6 * 1.5 * 0.9, 0.12), "cupboard is found, and hidden unless wanted")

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
    check(halfPlan.corners.count == 8 && halfPlan.walls.contains { near(halfPlan.length($0), 0.3, 0.035) && halfPlan.corners[$0.start].x > 0.2 && halfPlan.corners[$0.end].x > 0.2 }, "a half-seen column is not lost")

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
    let shopPlan = shop.plan(at: 1.6)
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
