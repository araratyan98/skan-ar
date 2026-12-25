import Foundation

/// A point on the floor seen from above, in metres. `y` grows downwards, as on paper.
struct PlanPoint: Codable, Hashable {
    var x: Double
    var y: Double

    static func + (a: PlanPoint, b: PlanPoint) -> PlanPoint { PlanPoint(x: a.x + b.x, y: a.y + b.y) }
    static func - (a: PlanPoint, b: PlanPoint) -> PlanPoint { PlanPoint(x: a.x - b.x, y: a.y - b.y) }
    static func * (a: PlanPoint, k: Double) -> PlanPoint { PlanPoint(x: a.x * k, y: a.y * k) }
    var length: Double { (x * x + y * y).squareRoot() }
    var unit: PlanPoint { length > 0 ? self * (1 / length) : PlanPoint(x: 1, y: 0) }
    func dot(_ other: PlanPoint) -> Double { x * other.x + y * other.y }
    func cross(_ other: PlanPoint) -> Double { x * other.y - y * other.x }
    func rotated(by angle: Double) -> PlanPoint {
        PlanPoint(x: x * cos(angle) - y * sin(angle), y: x * sin(angle) + y * cos(angle))
    }
}

struct PlanWall: Codable, Hashable, Identifiable {
    var id = UUID()
    /// Indices into `FloorPlan.corners`.
    var start: Int
    var end: Int
    /// A length typed in by the user (laser meter, tape). Corrections must keep it.
    var exactLength: Double?
    /// Likely error of the measured length, in metres, when it is known.
    var error: Double?
}

struct PlanOpening: Codable, Hashable, Identifiable {
    enum Kind: String, Codable, CaseIterable { case door, window, passage }
    var id = UUID()
    var kind: Kind
    var wall: UUID
    /// Distance from the wall's start corner to the near edge.
    var offset: Double
    var width: Double
    var height: Double
    /// Height of the lower edge above the floor.
    var sill: Double
}

struct PlanItem: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var center: PlanPoint
    var width: Double
    var depth: Double
    var height: Double
    var angle: Double
}

/// One room of a flat, for its number, area and height on the drawing.
struct PlanRoom: Codable, Hashable {
    var number: Int
    var area: Double
    var height: Double
    var place: PlanPoint
}

/// A part of a wall that is deeper or stands out, but not over the whole height, so that a
/// plan cut at one height would miss it or tell only half of it.
struct PlanRecess: Codable, Hashable {
    var isNiche: Bool
    var shape: [PlanPoint]
    var bottom: Double
    var top: Double

    private var sides: (Double, Double) {
        guard shape.count >= 3 else { return (0, 0) }
        // Measured along its own first side, because walls may run at any angle.
        let along: PlanPoint = (shape[1] - shape[0]).unit
        let a = shape.map { ($0 - shape[0]).dot(along) }, b = shape.map { ($0 - shape[0]).cross(along) }
        return ((a.max() ?? 0) - (a.min() ?? 0), (b.max() ?? 0) - (b.min() ?? 0))
    }
    var width: Double { max(sides.0, sides.1) }
    var depth: Double { min(sides.0, sides.1) }
    var height: Double { top - bottom }
    var middle: PlanPoint { shape.reduce(PlanPoint(x: 0, y: 0)) { $0 + $1 } * (1 / Double(max(shape.count, 1))) }

    /// "Խորշ 80×25, h 0.00–1.00": width and depth in centimetres, heights in metres.
    var label: String {
        String(format: "%@ %.0f×%.0f, h %.2f–%.2f", isNiche ? "Խորշ" : "Ելուստ", width * 100, depth * 100, bottom, top)
    }
}

struct PlanLine: Codable, Hashable {
    var from: PlanPoint
    var to: PlanPoint
}

/// A solid part of a wall, left over after cutting out doors and windows.
struct WallPiece: Equatable {
    var offset: Double
    var width: Double
    var bottom: Double
    var height: Double
}

struct FloorPlan: Codable, Hashable, Identifiable {
    var id = UUID()
    var name: String
    var createdAt = Date()
    var corners: [PlanPoint]
    var walls: [PlanWall]
    var openings: [PlanOpening] = []
    var items: [PlanItem] = []
    /// Ceiling height.
    var height: Double
    var isSquared = false
    /// Beams and lower ceilings, and columns. Optional: plans saved earlier have none.
    var overheads: [PlanOverhead]?
    var columns: [PlanOverhead]?
    /// Thin lines on an upright cut: edges seen behind it.
    var details: [PlanLine]?
    /// Low or high niches and ledges.
    var recesses: [PlanRecess]?
    /// Separate rooms when the plan holds more than one.
    var rooms: [PlanRoom]?
    /// Room height at every corner, in the order of `corners`.
    var cornerHeights: [Double]?
    /// Set when the depth sensor measured this plan: only then does a laser reading say
    /// something about the sensor.
    var sensor: DepthCalibration.Applied?

    func index(of wall: UUID) -> Int? { walls.firstIndex { $0.id == wall } }
    func ends(_ wall: PlanWall) -> (PlanPoint, PlanPoint) { (corners[wall.start], corners[wall.end]) }
    func length(_ wall: PlanWall) -> Double { (corners[wall.end] - corners[wall.start]).length }

    /// Corner indices in walking order when the walls form exactly one closed outline.
    var loop: [Int]? {
        guard walls.count >= 3, walls.count == corners.count else { return nil }
        var neighbours: [Int: [Int]] = [:]
        for wall in walls {
            neighbours[wall.start, default: []].append(wall.end)
            neighbours[wall.end, default: []].append(wall.start)
        }
        guard neighbours.count == corners.count, neighbours.values.allSatisfy({ $0.count == 2 }) else { return nil }
        var order = [walls[0].start], next = walls[0].end
        while next != order[0] {
            guard let options = neighbours[next], order.count < corners.count else { return nil }
            let previous = order[order.count - 1]
            order.append(next)
            next = options[0] == previous ? options[1] : options[0]
        }
        return order.count == corners.count ? order : nil
    }

    private func signedArea(_ order: [Int]) -> Double {
        var sum = 0.0
        for position in order.indices {
            sum += corners[order[position]].cross(corners[order[(position + 1) % order.count]])
        }
        return sum / 2
    }

    /// Floor area in square metres; nil while the outline is open.
    var area: Double? { loop.map { abs(signedArea($0)) } }
    var perimeter: Double { walls.reduce(0) { $0 + length($1) } }

    /// Interior angle in degrees at each corner of the closed outline.
    var angles: [Int: Double] {
        guard let loop else { return [:] }
        let clockwise = signedArea(loop) > 0
        var result: [Int: Double] = [:]
        for position in loop.indices {
            let here = corners[loop[position]]
            let before = corners[loop[(position + loop.count - 1) % loop.count]] - here
            let after = corners[loop[(position + 1) % loop.count]] - here
            var angle = atan2(after.cross(before), after.dot(before)) * 180 / .pi
            if !clockwise { angle = -angle }
            result[loop[position]] = angle < 0 ? angle + 360 : angle
        }
        return result
    }

    /// The spot inside the room that is farthest from walls and furniture, for the area label.
    var labelPoint: PlanPoint? {
        guard let loop else { return nil }
        let shape = loop.map { corners[$0] }
        let left = shape.map(\.x).min() ?? 0, right = shape.map(\.x).max() ?? 0
        let top = shape.map(\.y).min() ?? 0, bottom = shape.map(\.y).max() ?? 0
        var best: (point: PlanPoint, room: Double)?
        for column in 1..<40 {
            for row in 1..<40 {
                let point = PlanPoint(x: left + (right - left) * Double(column) / 40,
                                      y: top + (bottom - top) * Double(row) / 40)
                guard Self.contains(shape, point) else { continue }
                var room = Double.infinity
                for index in shape.indices {
                    let a = shape[index], side = shape[(index + 1) % shape.count] - a
                    let along = min(max((point - a).dot(side.unit), 0), side.length)
                    room = min(room, (a + side.unit * along - point).length)
                }
                for item in items {
                    room = min(room, (item.center - point).length - min(item.width, item.depth) / 2)
                }
                for beam in overheads ?? [] {
                    let x = max(beam.x - point.x, 0, point.x - beam.x - beam.width)
                    let y = max(beam.y - point.y, 0, point.y - beam.y - beam.depth)
                    room = min(room, (x * x + y * y).squareRoot())
                }
                if room > best?.room ?? -.infinity { best = (point, room) }
            }
        }
        return best?.point
    }

    static func contains(_ shape: [PlanPoint], _ point: PlanPoint) -> Bool {
        var inside = false
        for index in shape.indices {
            let a = shape[index], b = shape[(index + 1) % shape.count]
            if (a.y > point.y) != (b.y > point.y),
               point.x < (b.x - a.x) * (point.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
        }
        return inside
    }

    /// Unit vector that points out of the room, for wall thickness and dimension lines.
    func outward(_ wall: PlanWall) -> PlanPoint {
        let (a, b) = ends(wall)
        let along = (b - a).unit
        let normal = PlanPoint(x: along.y, y: -along.x)
        if let loop, let position = loop.firstIndex(of: wall.start) {
            let forward = loop[(position + 1) % loop.count] == wall.end
            return (signedArea(loop) > 0) == forward ? normal : normal * -1
        }
        let middle = (a + b) * 0.5
        let centre = corners.reduce(PlanPoint(x: 0, y: 0), +) * (1 / Double(max(corners.count, 1)))
        return (middle - centre).dot(normal) >= 0 ? normal : normal * -1
    }

    /// The closed outline moved outwards by a wall thickness, with sharp corners.
    func outerOutline(thickness: Double) -> [PlanPoint]? {
        guard let loop else { return nil }
        let clockwise = signedArea(loop) > 0
        return loop.indices.map { position in
            let here = corners[loop[position]]
            let before = (here - corners[loop[(position + loop.count - 1) % loop.count]]).unit
            let after = (corners[loop[(position + 1) % loop.count]] - here).unit
            let side = clockwise ? 1.0 : -1.0
            let first = PlanPoint(x: before.y, y: -before.x) * side
            let second = PlanPoint(x: after.y, y: -after.x) * side
            let sum = first + second
            // Limits the spike on very sharp corners.
            let stretch = max(sum.dot(sum) / 2, 0.25)
            return here + sum * (thickness / stretch)
        }
    }

    /// Lines from corner to corner inside the room. Checking them with a tape shows at once
    /// whether the angles are right, which wall lengths alone never do.
    var diagonals: [(from: Int, to: Int, length: Double)] {
        guard let loop, loop.count >= 4 else { return [] }
        let shape = loop.map { corners[$0] }, count = shape.count
        var all: [(from: Int, to: Int, length: Double)] = []
        for a in 0..<count {
            for b in a + 2..<max(count, a + 2) where !(a == 0 && b == count - 1) {
                let way: PlanPoint = shape[b] - shape[a]
                let isInside = (1..<40).allSatisfy { Self.contains(shape, shape[a] + way * (Double($0) / 40)) }
                if isInside { all.append((loop[a], loop[b], way.length)) }
            }
        }
        // The long ones say most, and each corner needs to be checked only once or twice.
        var used: [Int: Int] = [:], result: [(from: Int, to: Int, length: Double)] = []
        for line in all.sorted(by: { $0.length > $1.length }) where result.count < 4 {
            guard used[line.from, default: 0] < 1, used[line.to, default: 0] < 1 else { continue }
            used[line.from, default: 0] += 1
            used[line.to, default: 0] += 1
            result.append(line)
        }
        return result
    }

    func openings(on wall: UUID) -> [PlanOpening] {
        openings.filter { $0.wall == wall }.sorted { $0.offset < $1.offset }
    }

    /// Short marks for the drawing and its table: Դ1, Դ2 for doors, Պ1 for windows, Բ1 for passages.
    var openingMarks: [(mark: String, opening: PlanOpening)] {
        var counts: [PlanOpening.Kind: Int] = [:]
        return walls.flatMap { openings(on: $0.id) }.map { opening in
            counts[opening.kind, default: 0] += 1
            let letter = switch opening.kind {
            case .door: "Դ"
            case .window: "Պ"
            case .passage: "Բ"
            }
            return ("\(letter)\(counts[opening.kind] ?? 0)", opening)
        }
    }

    /// Խ1, Խ2 for niches and Ե1, Ե2 for ledges, largest first.
    var recessMarks: [(mark: String, recess: PlanRecess)] {
        var niches = 0, ledges = 0
        return (recesses ?? []).map { recess in
            if recess.isNiche {
                niches += 1
                return ("Խ\(niches)", recess)
            }
            ledges += 1
            return ("Ե\(ledges)", recess)
        }
    }

    func pieces(of wall: PlanWall) -> [WallPiece] {
        let total = length(wall)
        var result: [WallPiece] = []
        var cursor = 0.0
        for opening in openings(on: wall.id) {
            let from = max(opening.offset, cursor), to = min(opening.offset + opening.width, total)
            guard to > from else { continue }
            if from > cursor { result.append(WallPiece(offset: cursor, width: from - cursor, bottom: 0, height: height)) }
            let sill = min(max(opening.sill, 0), height), top = min(sill + opening.height, height)
            if sill > 0 { result.append(WallPiece(offset: from, width: to - from, bottom: 0, height: sill)) }
            if top < height { result.append(WallPiece(offset: from, width: to - from, bottom: top, height: height - top)) }
            cursor = to
        }
        if cursor < total { result.append(WallPiece(offset: cursor, width: total - cursor, bottom: 0, height: height)) }
        return result
    }

    /// Doors and windows never hang over the end of their wall.
    mutating func clampOpenings() {
        for index in openings.indices {
            guard let wall = walls.first(where: { $0.id == openings[index].wall }) else { continue }
            let total = length(wall)
            openings[index].width = min(openings[index].width, total)
            openings[index].offset = min(max(openings[index].offset, 0), total - openings[index].width)
        }
    }
}
