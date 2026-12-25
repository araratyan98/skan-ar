import Foundation

struct RawWall {
    var start: PlanPoint
    var end: PlanPoint
    var height: Double
}

struct RawOpening {
    var kind: PlanOpening.Kind
    var center: PlanPoint
    var width: Double
    var height: Double
    var sill: Double
}

/// Turns loose measured walls into one connected plan.
enum PlanBuilder {
    /// Wall ends closer than this are the same corner.
    static let joinDistance = 0.35

    static func build(name: String, walls raw: [RawWall], openings: [RawOpening], items: [PlanItem]) -> FloorPlan {
        // Ends are numbered 2n (start) and 2n+1 (end).
        let ends = raw.flatMap { [$0.start, $0.end] }
        var group = Array(ends.indices)
        var pairs: [(Int, Int, Double)] = []
        for a in ends.indices {
            for b in ends.indices where b > a && a / 2 != b / 2 {
                let distance = (ends[a] - ends[b]).length
                if distance < joinDistance { pairs.append((a, b, distance)) }
            }
        }
        for (a, b, _) in pairs.sorted(by: { $0.2 < $1.2 }) where group[a] != group[b] {
            // Never glue both ends of one wall together.
            let members = group.indices.filter { group[$0] == group[a] || group[$0] == group[b] }
            guard Set(members.map { $0 / 2 }).count == members.count else { continue }
            let old = group[b]
            for index in group.indices where group[index] == old { group[index] = group[a] }
        }

        var number: [Int: Int] = [:]
        var corners: [PlanPoint] = []
        for index in ends.indices where number[group[index]] == nil {
            number[group[index]] = corners.count
            corners.append(corner(of: group.indices.filter { group[$0] == group[index] }, ends: ends, raw: raw))
        }
        let walls = raw.indices.map { index in
            PlanWall(start: number[group[2 * index]]!, end: number[group[2 * index + 1]]!)
        }
        let height = raw.map(\.height).max() ?? 2.7
        var plan = FloorPlan(name: name, corners: corners, walls: walls, items: items, height: height)
        plan.openings = openings.compactMap { place($0, in: plan) }
        plan.clampOpenings()
        return plan
    }

    /// Two walls meet where their lines cross, which is more exact than averaging loose ends.
    private static func corner(of members: [Int], ends: [PlanPoint], raw: [RawWall]) -> PlanPoint {
        let mean = members.reduce(PlanPoint(x: 0, y: 0)) { $0 + ends[$1] } * (1 / Double(members.count))
        guard members.count == 2 else { return mean }
        let first = raw[members[0] / 2], second = raw[members[1] / 2]
        let u = (first.end - first.start).unit, v = (second.end - second.start).unit
        let sine = u.cross(v)
        guard abs(sine) > 0.26 else { return mean }
        let crossing = first.start + u * ((second.start - first.start).cross(v) / sine)
        return (crossing - mean).length < joinDistance ? crossing : mean
    }

    private static func place(_ opening: RawOpening, in plan: FloorPlan) -> PlanOpening? {
        var best: (wall: PlanWall, along: Double, distance: Double)?
        for wall in plan.walls {
            let (a, b) = plan.ends(wall)
            let direction = (b - a).unit
            let along = min(max((opening.center - a).dot(direction), 0), (b - a).length)
            let distance = (a + direction * along - opening.center).length
            if distance < best?.distance ?? 0.5 { best = (wall, along, distance) }
        }
        return best.map {
            PlanOpening(kind: opening.kind, wall: $0.wall.id, offset: $0.along - opening.width / 2,
                        width: opening.width, height: opening.height, sill: opening.sill)
        }
    }

    /// Plan from corners tapped one after another.
    static func outline(name: String, points: [PlanPoint], closed: Bool, height: Double) -> FloorPlan {
        var walls = points.indices.dropFirst().map { PlanWall(start: $0 - 1, end: $0) }
        if closed, points.count > 2 { walls.append(PlanWall(start: points.count - 1, end: 0)) }
        return FloorPlan(name: name, corners: points, walls: walls, height: height)
    }
}
