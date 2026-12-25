import Foundation

/// Lays one plan over another and compares them wall by wall, for example a room measured
/// by hand against the same room scanned.
struct PlanComparison {
    struct Row: Equatable {
        /// Wall number in the first plan.
        var wall: Int
        var first: Double
        /// Nil when the second plan has no matching corners near this wall's ends.
        var second: Double?
        var difference: Double? { second.map { $0 - first } }
    }

    let first: FloorPlan
    /// The second plan, turned and moved onto the first.
    let second: FloorPlan
    let rows: [Row]
    /// Usual distance between the two outlines.
    let gap: Double

    init?(_ first: FloorPlan, _ second: FloorPlan) {
        guard first.walls.count >= 3, second.walls.count >= 3 else { return nil }
        let start = first.mainAngle - second.mainAngle
        var best: (plan: FloorPlan, gap: Double)?
        for quarter in 0..<4 {
            let turned = Self.moved(second, turn: start + Double(quarter) * .pi / 2, shift: nil, onto: first)
            let fitted = Self.fit(turned, to: first)
            if fitted.gap < best?.gap ?? .infinity { best = fitted }
        }
        guard let best else { return nil }
        self.first = first
        self.second = best.plan
        gap = best.gap
        let fitted = best.plan
        rows = first.walls.indices.map { Self.row($0, first, fitted) }
    }

    private static func row(_ index: Int, _ first: FloorPlan, _ second: FloorPlan) -> Row {
        let wall = first.walls[index]
        let (a, b) = first.ends(wall)
        let along: PlanPoint = (b - a).unit
        let across = PlanPoint(x: -along.y, y: along.x)
        var length: Double?
        if let from = corner(near: a, across: across, in: second), let to = corner(near: b, across: across, in: second), from != to {
            length = (second.corners[to] - second.corners[from]).length
        }
        return Row(wall: index, first: first.length(wall), second: length)
    }

    /// The corner has to lie on this wall's line; the far corner of a column does not count.
    private static func corner(near point: PlanPoint, across: PlanPoint, in plan: FloorPlan) -> Int? {
        var best: Int?, distance = 0.3
        for index in plan.corners.indices {
            let way: PlanPoint = plan.corners[index] - point
            if way.length < distance, abs(way.dot(across)) < 0.12 {
                best = index
                distance = way.length
            }
        }
        return best
    }

    /// The largest difference among walls that could be compared.
    var worst: Double? { rows.compactMap { $0.difference.map(abs) }.max() }

    private static func moved(_ plan: FloorPlan, turn: Double, shift: PlanPoint?, onto target: FloorPlan) -> FloorPlan {
        var result = plan
        result.corners = plan.corners.map { $0.rotated(by: turn) }
        let move = shift ?? (middle(target.corners) - middle(result.corners))
        result.corners = result.corners.map { $0 + move }
        result.items = []
        result.overheads = nil
        result.columns = nil
        return result
    }

    private static func middle(_ points: [PlanPoint]) -> PlanPoint {
        let xs = points.map(\.x), ys = points.map(\.y)
        return PlanPoint(x: ((xs.min() ?? 0) + (xs.max() ?? 0)) / 2, y: ((ys.min() ?? 0) + (ys.max() ?? 0)) / 2)
    }

    private static func outline(_ plan: FloorPlan) -> [PlanPoint] {
        plan.walls.flatMap { wall -> [PlanPoint] in
            let (a, b) = plan.ends(wall)
            let count = max(Int((b - a).length / 0.1), 1)
            return (0..<count).map { a + (b - a) * (Double($0) / Double(count)) }
        }
    }

    private static func nearest(_ point: PlanPoint, on plan: FloorPlan) -> PlanPoint {
        var best = point, distance = Double.infinity
        for wall in plan.walls {
            let (a, b) = plan.ends(wall)
            let along = min(max((point - a).dot((b - a).unit), 0), (b - a).length)
            let place = a + (b - a).unit * along
            if (place - point).length < distance { (best, distance) = (place, (place - point).length) }
        }
        return best
    }

    /// Slides and turns the plan until the outlines lie on each other. The worst quarter is
    /// ignored: a niche that only one of the plans has must not pull everything aside.
    private static func fit(_ start: FloorPlan, to target: FloorPlan) -> (plan: FloorPlan, gap: Double) {
        var plan = start, gap = Double.infinity
        for _ in 0..<25 {
            let pairs = outline(plan).map { ($0, nearest($0, on: target)) }.sorted { ($0.0 - $0.1).length < ($1.0 - $1.1).length }
            let good = pairs.prefix(max(pairs.count * 3 / 4, 1)), count = Double(good.count)
            gap = good.reduce(0) { $0 + ($1.0 - $1.1).length } / count
            let from = good.reduce(PlanPoint(x: 0, y: 0)) { $0 + $1.0 } * (1 / count)
            let to = good.reduce(PlanPoint(x: 0, y: 0)) { $0 + $1.1 } * (1 / count)
            var sine = 0.0, cosine = 0.0
            for (a, b) in good {
                sine += (a - from).cross(b - to)
                cosine += (a - from).dot(b - to)
            }
            let turn = atan2(sine, cosine)
            plan.corners = plan.corners.map { ($0 - from).rotated(by: turn) + to }
        }
        return (plan, gap)
    }
}
