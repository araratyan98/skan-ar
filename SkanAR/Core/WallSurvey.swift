import Foundation

/// Measures a room the way it is done with a laser, but by turning on one spot: every wall
/// the phone looks at for a moment is caught by itself, one after another round the room.
///
/// Standing still matters. A phone loses its place while it is carried from wall to wall,
/// which is by far its largest error; turning on the spot hardly loses any.
struct WallSurvey {
    /// Running sums of a line fit, seen from above.
    fileprivate struct Line {
        var count = 0.0, x = 0.0, y = 0.0, xx = 0.0, yy = 0.0, xy = 0.0

        mutating func add(_ p: PlanPoint, weight w: Double = 1) {
            count += w
            x += p.x * w
            y += p.y * w
            xx += p.x * p.x * w
            yy += p.y * p.y * w
            xy += p.x * p.y * w
        }

        var middle: PlanPoint { PlanPoint(x: x / count, y: y / count) }
        var along: PlanPoint {
            let sx = xx / count - middle.x * middle.x, sy = yy / count - middle.y * middle.y
            let angle = atan2(2 * (xy / count - middle.x * middle.y), sx - sy) / 2
            return PlanPoint(x: cos(angle), y: sin(angle))
        }
    }

    struct Wall {
        fileprivate var line = Line()
        /// Middle of every single picture against the wall, to see how much they disagree.
        fileprivate var middles: [PlanPoint] = []
        fileprivate(set) var normal: PlanPoint
        /// Seen part of the wall, in metres along it from `point`.
        fileprivate(set) var from: Double
        fileprivate(set) var to: Double
        /// A narrow face that was never seen, only concluded from its two neighbours.
        fileprivate(set) var isGuessed = false
        fileprivate(set) var point: PlanPoint

        /// Direction to the right when the wall is looked at from inside the room.
        var along: PlanPoint { PlanPoint(x: -normal.y, y: normal.x) }
        var width: Double { to - from }
        var pictures: Int { middles.count }

        /// Likely error of the wall's place, in metres.
        var error: Double {
            guard !isGuessed, middles.count > 1 else { return 0.03 }
            let gaps = middles.map { ($0 - point).dot(normal) }
            let mean = gaps.reduce(0, +) / Double(gaps.count)
            let spread = (gaps.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(gaps.count)).squareRoot()
            return 0.004 + spread
        }

        fileprivate mutating func settle() {
            guard line.count > 0 else { return }
            var direction = line.along
            if direction.dot(along) < 0 { direction = PlanPoint(x: -direction.x, y: -direction.y) }
            let old = point, start = old + along * from, end = old + along * to
            point = line.middle
            normal = PlanPoint(x: direction.y, y: -direction.x)
            from = (start - point).dot(along)
            to = (end - point).dot(along)
        }
    }

    enum Event: Equatable {
        /// Nothing flat enough in the middle of the picture.
        case searching
        /// A wall is being measured; from 0 to 1.
        case holding(Double)
        case added(Int)
        /// The same wall is seen again and becomes more exact.
        case refined(Int)
        /// Back at the first wall: the room is complete.
        case closed
        /// This wall faces the previous one, so at least one between them was passed over.
        case skipped
    }

    static let picturesNeeded = 10

    private(set) var walls: [Wall] = []
    private(set) var isClosed = false
    private var candidate: Wall?
    private var current: Int?

    // MARK: Looking

    mutating func feed(_ frame: DepthFrame, spots: [DepthFrame.Spot]) -> Event {
        guard let seen = Self.wall(in: frame, spots) else {
            candidate = nil
            current = nil
            return .searching
        }
        if let index = current, Self.isSame(walls[index], seen) {
            if walls[index].pictures < 80 { merge(seen, into: index) }
            return .refined(index)
        }
        current = nil
        if var held = candidate, Self.isSame(held, seen) {
            Self.join(&held, seen)
            candidate = held
            guard held.pictures >= Self.picturesNeeded else { return .holding(Double(held.pictures) / Double(Self.picturesNeeded)) }
            candidate = nil
            return take(held)
        }
        candidate = seen
        return .holding(1 / Double(Self.picturesNeeded))
    }

    /// The wall in the middle of a picture, with everything of it that the picture shows.
    private static func wall(in frame: DepthFrame, _ spots: [DepthFrame.Spot]) -> Wall? {
        // The side of a column fills only a little of the picture, so look closer if need be.
        let patches: [(share: Float, step: Int)] = [(0.16, 2), (0.09, 1), (0.055, 1)]
        guard var mark = patches.lazy.compactMap({ WallMark(points: frame.patch(share: $0.share, step: $0.step)) }).first
        else { return nil }
        let eye = PlanPoint(x: Double(frame.position.x), y: Double(frame.position.z))
        if (eye - mark.point).dot(mark.normal) < 0 { mark.normal = PlanPoint(x: -mark.normal.x, y: -mark.normal.y) }
        var wall = Wall(normal: mark.normal, from: 0, to: 0, point: mark.point)
        for limit in [0.04, 0.025] {
            var bins: [Int: [DepthFrame.Spot]] = [:]
            for spot in spots {
                let place = PlanPoint(x: Double(spot.position.x), y: Double(spot.position.z))
                let way: PlanPoint = place - wall.point
                let facing = Double(spot.normal.x) * wall.normal.x + Double(spot.normal.z) * wall.normal.y
                guard abs(way.dot(wall.normal)) < limit, facing > 0.93 else { continue }
                bins[Int((way.dot(wall.along) / 0.05).rounded(.down)), default: []].append(spot)
            }
            // Only the piece that hangs together with the middle: the same plane may go on
            // behind a column, and that is another wall.
            guard let start = bins.keys.min(by: { abs($0) < abs($1) }), abs(start) <= 6 else { return nil }
            var low = start, high = start
            while let next = (1...3).first(where: { bins[low - $0] != nil }) { low -= next }
            while let next = (1...3).first(where: { bins[high + $0] != nil }) { high += next }
            var line = Line()
            for bin in low...high {
                for spot in bins[bin] ?? [] {
                    line.add(PlanPoint(x: Double(spot.position.x), y: Double(spot.position.z)), weight: Double(spot.facing))
                }
            }
            guard line.count > 12 else { return nil }
            wall.line = line
            wall.from = Double(low) * 0.05
            wall.to = Double(high + 1) * 0.05
            wall.settle()
        }
        wall.middles = [wall.point]
        return wall
    }

    private static func isSame(_ a: Wall, _ b: Wall) -> Bool {
        // The narrower the face, the less its direction can be trusted.
        let limit = min(a.width, b.width) < 0.4 ? 0.94 : 0.985
        guard a.normal.dot(b.normal) > limit, abs((b.point - a.point).dot(a.normal)) < 0.045 else { return false }
        let shift = (b.point - a.point).dot(a.along)
        return b.from + shift < a.to + 0.15 && b.to + shift > a.from - 0.15
    }

    private static func join(_ wall: inout Wall, _ seen: Wall) {
        let shift = (seen.point - wall.point).dot(wall.along)
        wall.from = min(wall.from, seen.from + shift)
        wall.to = max(wall.to, seen.to + shift)
        wall.line.count += seen.line.count
        wall.line.x += seen.line.x
        wall.line.y += seen.line.y
        wall.line.xx += seen.line.xx
        wall.line.yy += seen.line.yy
        wall.line.xy += seen.line.xy
        wall.middles += seen.middles
        wall.settle()
    }

    private mutating func merge(_ seen: Wall, into index: Int) {
        if walls[index].isGuessed {
            walls[index] = seen
        } else {
            Self.join(&walls[index], seen)
        }
    }

    // MARK: Order of the walls

    private mutating func take(_ wall: Wall) -> Event {
        guard let last = walls.last else {
            walls = [wall]
            current = 0
            return .added(0)
        }
        // Coming back to the start closes the room.
        if walls.count >= 3, Self.isSame(walls[0], wall), WallMark(last).corner(with: WallMark(walls[0])) != nil {
            merge(wall, into: 0)
            current = 0
            isClosed = true
            return .closed
        }
        if let known = walls.indices.last(where: { Self.isSame(walls[$0], wall) || isGuess($0, near: wall) }) {
            merge(wall, into: known)
            current = known
            return .refined(known)
        }
        let turn = last.normal.dot(wall.normal)
        if turn < -0.94 { return .skipped }
        if turn > 0.94 {
            let step = (wall.point - last.point).dot(last.normal)
            if abs(step) < 0.025 {
                // The same wall going on after a door or a window.
                merge(wall, into: walls.count - 1)
                current = walls.count - 1
                return .refined(walls.count - 1)
            }
            walls.append(bridge(last, wall, step: step))
        }
        walls.append(wall)
        current = walls.count - 1
        return .added(walls.count - 1)
    }

    /// The narrow face between two parallel walls. The wall standing further forward ends
    /// exactly there; the one behind is partly hidden, so its end says nothing.
    private func bridge(_ last: Wall, _ next: Wall, step: Double) -> Wall {
        let along = last.along, shift = (next.point - last.point).dot(along)
        let goesRight = shift + (next.from + next.to) / 2 > (last.from + last.to) / 2
        // Spots right at an edge are left out while measuring, hence the three centimetres.
        let front = step < 0
            ? (goesRight ? last.to + 0.03 : last.from - 0.03)
            : (goesRight ? next.from + shift - 0.03 : next.to + shift + 0.03)
        let place = last.point + along * front
        // It faces away from the wall that stands forward.
        let looksRight = (step < 0) == goesRight
        let normal = looksRight ? along : PlanPoint(x: -along.x, y: -along.y)
        var wall = Wall(normal: normal, from: -abs(step) / 2, to: abs(step) / 2, point: place + last.normal * (step / 2))
        wall.isGuessed = true
        return wall
    }

    private func isGuess(_ index: Int, near wall: Wall) -> Bool {
        walls[index].isGuessed && walls[index].normal.dot(wall.normal) > 0.9 && (walls[index].point - wall.point).length < 0.35
    }

    mutating func removeLast() {
        isClosed = false
        current = nil
        candidate = nil
        _ = walls.popLast()
        if walls.last?.isGuessed == true { walls.removeLast() }
    }

    mutating func close() -> Bool {
        guard corners(closed: true) != nil else { return false }
        isClosed = true
        return true
    }

    // MARK: Result

    /// Walls as lines. Directions of narrow faces follow the long walls, unless clearly different.
    private var marks: [WallMark] {
        guard let main = walls.max(by: { $0.width < $1.width }) else { return [] }
        return walls.map { wall in
            var normal = wall.normal
            if wall.width < 0.7 {
                for side in [main.normal, main.along, PlanPoint(x: -main.normal.x, y: -main.normal.y), PlanPoint(x: -main.along.x, y: -main.along.y)]
                where side.dot(normal) > (wall.width < 0.3 ? 0.97 : 0.99) { normal = side }
            }
            return WallMark(point: wall.point, normal: normal)
        }
    }

    /// Corner after every wall. While the room is open, only between the walls already found.
    func corners(closed: Bool) -> [PlanPoint]? {
        let lines = marks
        guard lines.count >= (closed ? 3 : 2) else { return nil }
        var result: [PlanPoint] = []
        for index in lines.indices where closed || index + 1 < lines.count {
            guard let corner = lines[index].corner(with: lines[(index + 1) % lines.count]) else { return nil }
            result.append(corner)
        }
        return result
    }

    /// Corners that were not really seen: both walls end well before they would meet, so a
    /// column or a step may stand there. Numbered like `corners(closed:)`.
    func doubtfulCorners() -> [Int] {
        guard let corners = corners(closed: true) else { return [] }
        return corners.indices.filter { index in
            let one = walls[index], two = walls[(index + 1) % walls.count]
            guard !one.isGuessed, !two.isGuessed else { return false }
            return [one, two].allSatisfy { wall in
                let place = (corners[index] - wall.point).dot(wall.along)
                return max(wall.from - place, place - wall.to, 0) > 0.16
            }
        }
    }

    /// The finished room. Wall `n` of the plan is wall `n + 1` of the survey.
    func plan(name: String, levels: LevelSurvey) -> FloorPlan? {
        guard let corners = corners(closed: true) else { return nil }
        let heights = levels.heights(at: corners)
        let height = heights.map { $0.reduce(0, +) / Double($0.count) } ?? 2.7
        var plan = PlanBuilder.outline(name: name, points: corners, closed: true, height: height)
        plan.cornerHeights = heights
        for index in plan.walls.indices {
            // A length depends on the walls at both of its ends.
            let before = walls[index].error, after = walls[(index + 2) % walls.count].error
            plan.walls[index].error = (before * before + after * after).squareRoot()
        }
        return plan
    }
}

extension WallMark {
    init(_ wall: WallSurvey.Wall) { self.init(point: wall.point, normal: wall.normal) }
}

/// Floor and ceiling as they really are, slopes included, so every corner gets its own height.
struct LevelSurvey {
    private struct Cell {
        var height = 0.0
        var count = 0.0
    }

    /// height = level + slopeX · x + slopeY · y
    struct Plane: Equatable {
        var level: Double
        var slopeX: Double
        var slopeY: Double
        func height(at p: PlanPoint) -> Double { level + slopeX * p.x + slopeY * p.y }
    }

    private var up: [Int: Cell] = [:]
    private var down: [Int: Cell] = [:]
    private static let size = 0.05

    private(set) var floor: Plane?
    private(set) var ceiling: Plane?

    mutating func add(_ spots: [DepthFrame.Spot]) {
        for spot in spots where abs(spot.normal.y) > 0.95 {
            let i = Int((Double(spot.position.x) / Self.size).rounded(.down)) + 5000
            let k = Int((Double(spot.position.z) / Self.size).rounded(.down)) + 5000
            let j = Int((Double(spot.position.y) / 0.1).rounded(.down)) + 500
            let key = (i * 10_000 + k) * 1000 + j
            if spot.normal.y > 0 {
                up[key, default: Cell()].height += Double(spot.position.y)
                up[key, default: Cell()].count += 1
            } else {
                down[key, default: Cell()].height += Double(spot.position.y)
                down[key, default: Cell()].count += 1
            }
        }
    }

    mutating func settle() {
        floor = Self.plane(up, highest: false)
        ceiling = Self.plane(down, highest: true)
    }

    /// The lowest large floor or the highest large ceiling; tables and beams lie between.
    private static func plane(_ cells: [Int: Cell], highest: Bool) -> Plane? {
        var places: [(PlanPoint, Double)] = []
        for (key, cell) in cells where cell.count >= 2 {
            let i = key / 1000 / 10_000 - 5000, k = key / 1000 % 10_000 - 5000
            places.append((PlanPoint(x: (Double(i) + 0.5) * size, y: (Double(k) + 0.5) * size), cell.height / cell.count))
        }
        var bins: [Int: Int] = [:]
        for place in places { bins[Int((place.1 / 0.04).rounded(.down)), default: 0] += 1 }
        let enough = Int(0.5 / (size * size))
        let order = bins.keys.sorted(by: highest ? { $0 > $1 } : { $0 < $1 })
        guard let bin = order.first(where: { (bins[$0] ?? 0) + (bins[$0 + 1] ?? 0) + (bins[$0 - 1] ?? 0) >= enough }) else { return nil }
        var plane = Plane(level: (Double(bin) + 0.5) * 0.04, slopeX: 0, slopeY: 0)
        for limit in [0.08, 0.04, 0.03] {
            let near = places.filter { abs($0.1 - plane.height(at: $0.0)) < limit }
            guard near.count >= enough / 2 else { return plane }
            let count = Double(near.count)
            let mx = near.reduce(0) { $0 + $1.0.x } / count, my = near.reduce(0) { $0 + $1.0.y } / count
            let mh = near.reduce(0) { $0 + $1.1 } / count
            // A small patch cannot tell a slope, so slopes are held near zero.
            var xx = count * 0.05, yy = count * 0.05, xy = 0.0, xh = 0.0, yh = 0.0
            for (p, h) in near {
                let a: Double = p.x - mx, b: Double = p.y - my, c: Double = h - mh
                xx += a * a
                yy += b * b
                xy += a * b
                xh += a * c
                yh += b * c
            }
            let bottom = xx * yy - xy * xy
            let sx = (xh * yy - yh * xy) / bottom, sy = (yh * xx - xh * xy) / bottom
            plane = Plane(level: mh - sx * mx - sy * my, slopeX: sx, slopeY: sy)
        }
        return plane
    }

    func heights(at points: [PlanPoint]) -> [Double]? {
        guard let floor, let ceiling else { return nil }
        return points.map { ceiling.height(at: $0) - floor.height(at: $0) }
    }
}
