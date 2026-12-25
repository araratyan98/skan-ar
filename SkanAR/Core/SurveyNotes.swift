import Foundation

/// What is marked on the walls and the ceiling after the walls themselves have been measured.
struct SurveyNotes {
    /// A box on a wall: where along it, and how high.
    struct Box: Equatable {
        var wall: Int
        var from: Double
        var to: Double
        var bottom: Double
        var top: Double

        /// From two opposite corners, whichever way they were pointed at. Parts that end
        /// just above the floor stand on it.
        init(wall: Int, _ a: (along: Double, height: Double), _ b: (along: Double, height: Double)) {
            self.wall = wall
            from = min(a.along, b.along)
            to = max(a.along, b.along)
            let low = min(a.height, b.height)
            bottom = low < 0.06 ? 0 : low
            top = max(a.height, b.height)
        }
    }

    var openings: [(kind: PlanOpening.Kind, box: Box)] = []
    /// Depth counts into the wall; a ledge stands out into the room.
    var recesses: [(isNiche: Bool, box: Box, depth: Double)] = []
    /// Two opposite corners of a beam's lower side, and its height above the floor.
    var beams: [(a: PlanPoint, b: PlanPoint, bottom: Double)] = []

    var count: Int { openings.count + recesses.count + beams.count }

    /// Puts everything on the plan and turns the sheet so that the longest wall lies level.
    func finish(_ start: FloorPlan) -> FloorPlan {
        var plan = start
        let shapes = recesses.compactMap { note -> PlanRecess? in
            guard plan.walls.indices.contains(note.box.wall) else { return nil }
            let wall = plan.walls[note.box.wall], (a, b) = plan.ends(wall)
            let along: PlanPoint = (b - a).unit
            let way: PlanPoint = plan.outward(wall) * (note.isNiche ? note.depth : -note.depth)
            let first = a + along * note.box.from, second = a + along * note.box.to
            return PlanRecess(isNiche: note.isNiche, shape: [first, second, second + way, first + way], bottom: note.box.bottom, top: note.box.top)
        }
        plan.openings = openings.compactMap { note in
            guard plan.walls.indices.contains(note.box.wall) else { return nil }
            let sill = note.kind == .door ? 0 : note.box.bottom
            return PlanOpening(kind: note.kind, wall: plan.walls[note.box.wall].id, offset: note.box.from,
                               width: note.box.to - note.box.from, height: note.box.top - sill, sill: sill)
        }
        plan.clampOpenings()
        var turn = 0.0
        if let longest = plan.walls.max(by: { plan.length($0) < plan.length($1) }) {
            let (a, b) = plan.ends(longest)
            turn = -atan2(b.y - a.y, b.x - a.x)
            // Lying down either way round is level; the smaller turn keeps the sheet familiar.
            if turn > .pi / 2 { turn -= .pi } else if turn < -.pi / 2 { turn += .pi }
        }
        plan.corners = plan.corners.map { $0.rotated(by: turn) }
        plan.recesses = shapes.map { recess in
            var recess = recess
            recess.shape = recess.shape.map { $0.rotated(by: turn) }
            return recess
        }
        plan.overheads = beams.map { note in
            let a = note.a.rotated(by: turn), b = note.b.rotated(by: turn)
            return PlanOverhead(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), depth: abs(a.y - b.y), bottom: note.bottom, ceiling: plan.height)
        }
        return plan
    }
}

extension FloorPlan {
    /// Moves everything that is not a wall along with the corners nearest to it.
    mutating func carry(from old: [PlanPoint], turn: Double) {
        guard old.count == corners.count, !old.isEmpty else { return }
        let turned = old.map { $0.rotated(by: turn) }
        func moved(_ point: PlanPoint) -> PlanPoint {
            let place = point.rotated(by: turn)
            var nearest = 0, distance = Double.infinity
            for index in turned.indices where (turned[index] - place).length < distance {
                (nearest, distance) = (index, (turned[index] - place).length)
            }
            return place + (corners[nearest] - turned[nearest])
        }
        for index in items.indices {
            items[index].center = moved(items[index].center)
            items[index].angle += turn
        }
        recesses = recesses?.map { recess in
            var recess = recess
            recess.shape = recess.shape.map(moved)
            return recess
        }
        rooms = rooms?.map { room in
            var room = room
            room.place = moved(room.place)
            return room
        }
        overheads = overheads?.map { beam in
            var next = PlanOverhead(shape: beam.corners.map(moved), bottom: beam.bottom, ceiling: beam.ceiling)
            next.isPassage = beam.isPassage
            return next
        }
        columns = columns?.map { PlanOverhead(shape: $0.corners.map(moved), bottom: $0.bottom, ceiling: $0.ceiling) }
    }
}
