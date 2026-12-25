import Foundation

/// The true inner shape of a room: planes cut space into boxes, and each box is air or solid.
/// Beams, columns, niches and ceiling steps are simply solid or empty boxes, so nothing
/// has to be guessed or simplified away.
struct SpaceModel: Codable, Equatable, Identifiable {
    /// A door or window opening: the wall is missing there and one can see through.
    struct Hole: Codable, Equatable {
        /// The wall stands across this axis, at this place.
        var axis: Axis
        var plane: Double
        /// Along the wall, in the plan's coordinates.
        var from: Double
        var to: Double
        var bottom: Double
        var top: Double
    }

    enum Cell: UInt8, Codable {
        case solid, air
        /// Something standing on the floor that does not reach the ceiling: furniture, a sill.
        case low
    }

    enum Axis: Int, Codable, CaseIterable { case x, y, z }

    var id = UUID()
    var name: String
    var createdAt = Date()
    /// Positions of the planes in metres; `y` is height above the floor.
    var xs: [Double]
    var ys: [Double]
    var zs: [Double]
    var cells: [Cell]
    /// Share of the measured points that lie within 2 cm of this model.
    var agreement: Double
    /// Degrees by which each wall plane is really turned from square. The model itself is square.
    var leanX: [Double]
    var leanZ: [Double]
    /// Empty houses have no furniture, so whatever stands on the floor belongs to the house.
    var keepsLow = true
    /// Optional: rooms measured with earlier versions have none.
    var holes: [Hole]?
    /// Correction of the sensor that was in use. Optional for the same reason.
    var sensor: DepthCalibration.Applied?

    // MARK: Boxes

    var size: (Int, Int, Int) { (xs.count - 1, ys.count - 1, zs.count - 1) }

    func isAir(_ i: Int, _ j: Int, _ k: Int) -> Bool {
        let (nx, ny, nz) = size
        guard (0..<nx).contains(i), (0..<ny).contains(j), (0..<nz).contains(k) else { return false }
        switch cells[(i * ny + j) * nz + k] {
        case .air: return true
        case .low: return !keepsLow
        case .solid: return false
        }
    }

    func planes(_ axis: Axis) -> [Double] { axis == .x ? xs : axis == .y ? ys : zs }

    /// Highest point of the ceiling above the floor.
    var height: Double {
        let (nx, ny, nz) = size
        for j in stride(from: ny - 1, through: 0, by: -1) {
            for i in 0..<nx { for k in 0..<nz where isAir(i, j, k) { return ys[j + 1] } }
        }
        return 0
    }

    var volume: Double {
        let (nx, ny, nz) = size
        var sum = 0.0
        for i in 0..<nx { for j in 0..<ny { for k in 0..<nz where isAir(i, j, k) {
            sum += (xs[i + 1] - xs[i]) * (ys[j + 1] - ys[j]) * (zs[k + 1] - zs[k])
        } } }
        return sum
    }

    // MARK: Drawings

    private func layer(_ planes: [Double], at value: Double) -> Int {
        let index = planes.lastIndex { $0 <= value } ?? 0
        return min(index, planes.count - 2)
    }

    /// Floor plan cut at a height, with everything that hangs lower than the ceiling above it.
    func plan(at level: Double) -> FloorPlan {
        let (nx, ny, nz) = size
        let j = layer(ys, at: level)
        let shape = GridOutline(columns: nx, rows: nz) { i, k in isAir(i, j, k) }
        var plan = FloorPlan(name: name, corners: [], walls: [], height: height)
        plan.createdAt = createdAt
        plan.isSquared = true
        shape.fill(&plan, across: xs, down: zs)

        // Above every open spot: how low does the ceiling come?
        var lows = [Int?](repeating: nil, count: nx * nz)
        for i in 0..<nx { for k in 0..<nz where isAir(i, j, k) {
            if let block = (j + 1..<max(ny, j + 1)).first(where: { !isAir(i, $0, k) }), ys[block] < height - 0.001 {
                lows[i * nz + k] = block
            }
        } }
        // Everything at one height that hangs together is one beam, whatever its outline.
        var found: [PlanOverhead] = [], passages = Set<Int>()
        for region in Self.regions(lows, rows: nz) {
            guard let beam = overhead(region, block: lows[region[0]] ?? 0, level: j) else { continue }
            if beam.isPassage == true { passages.formUnion(region) }
            found.append(beam)
        }
        plan.recesses = recesses(at: j)
        plan.overheads = found
        plan.rooms = rooms(at: j, without: passages)
        addHoles(to: &plan, level: level)
        return plan
    }

    private func outline(_ region: [Int]) -> [PlanPoint] {
        let (nx, _, nz) = size, members = Set(region)
        let shape = GridOutline(columns: nx, rows: nz) { i, k in members.contains(i * nz + k) }
        return (shape.loops.first ?? []).map { PlanPoint(x: xs[$0.0], y: zs[$0.1]) }
    }

    private func overhead(_ region: [Int], block: Int, level j: Int) -> PlanOverhead? {
        var beam = PlanOverhead(shape: outline(region), bottom: ys[block], ceiling: height)
        // Crumbs in corners that were hardly seen are not parts of a building.
        guard beam.area > 0.03, min(beam.width, beam.depth) > 0.045 else { return nil }
        if isPassage(beam, region, j) { beam.isPassage = true }
        return beam
    }

    /// Niches and ledges that do not run from floor to ceiling. Hanging parts are beams.
    private func recesses(at level: Int) -> [PlanRecess] {
        let (nx, ny, nz) = size
        /// Runs of air in one column, as first box and the box after the last.
        func runs(_ i: Int, _ k: Int) -> [(Int, Int)] {
            var result: [(Int, Int)] = [], start: Int?
            for j in 0...ny {
                if j < ny, isAir(i, j, k) { if start == nil { start = j } } else if let first = start {
                    result.append((first, j))
                    start = nil
                }
            }
            return result
        }
        let floor = 1
        var niches = [Int?](repeating: nil, count: nx * nz), ledges = niches
        for i in 0..<nx { for k in 0..<nz {
            let all = runs(i, k)
            if isAir(i, level, k) {
                // Air at the cut, but something stands on the floor below it.
                if let run = all.first(where: { $0.0 <= level && $0.1 > level }), run.0 > floor { ledges[i * nz + k] = run.0 }
            } else if let run = all.first {
                niches[i * nz + k] = run.0 * 1000 + run.1
            }
        } }
        var result: [PlanRecess] = []
        for region in Self.regions(niches, rows: nz) {
            let value = niches[region[0]] ?? 0
            result.append(PlanRecess(isNiche: true, shape: outline(region), bottom: ys[value / 1000], top: ys[value % 1000]))
        }
        for region in Self.regions(ledges, rows: nz) {
            result.append(PlanRecess(isNiche: false, shape: outline(region), bottom: 0, top: ys[ledges[region[0]] ?? 0]))
        }
        return result.filter { $0.shape.count >= 4 && $0.depth > 0.045 && $0.width > 0.08 && $0.height > 0.08 }
            .sorted { $0.width * $0.depth > $1.width * $1.depth }
    }

    /// Boxes, seen from above, of every closed-off space at a level, and of the doorways
    /// and windows between them.
    func spaces(at level: Double) -> (rooms: [[Int]], passages: [[Int]]) {
        let (nx, ny, nz) = size, j = layer(ys, at: level)
        var lows = [Int?](repeating: nil, count: nx * nz)
        for i in 0..<nx { for k in 0..<nz where isAir(i, j, k) {
            lows[i * nz + k] = (j + 1..<max(ny, j + 1)).first { (above: Int) -> Bool in !isAir(i, above, k) }
        } }
        let passages = Self.regions(lows, rows: nz).filter { region in
            let block = lows[region[0]] ?? 0
            return ys[block] < height - 0.001 && overhead(region, block: block, level: j)?.isPassage == true
        }
        let taken = Set(passages.flatMap { $0 })
        let open: [Int?] = (0..<nx * nz).map { isAir($0 / nz, j, $0 % nz) && !taken.contains($0) ? 1 : nil }
        return (Self.regions(open, rows: nz), passages)
    }

    /// Neighbouring boxes with equal values, as lists of indices.
    private static func regions(_ values: [Int?], rows: Int) -> [[Int]] {
        var visited = Set<Int>(), result: [[Int]] = []
        for start in values.indices where values[start] != nil && !visited.contains(start) {
            var region = [start], queue = [start]
            visited.insert(start)
            while let here = queue.popLast() {
                let k = here % rows
                for next in [here - rows, here + rows, k > 0 ? here - 1 : -1, k + 1 < rows ? here + 1 : -1]
                where values.indices.contains(next) && values[next] == values[start] {
                    if visited.insert(next).inserted {
                        region.append(next)
                        queue.append(next)
                    }
                }
            }
            result.append(region.sorted())
        }
        return result
    }

    /// The wall above a doorway: short, low, open on both faces and held by walls at both ends.
    private func isPassage(_ beam: PlanOverhead, _ region: [Int], _ j: Int) -> Bool {
        let (_, _, nz) = size
        guard beam.across <= 0.7, max(beam.width, beam.depth) <= 2.2, beam.bottom <= 2.6 else { return false }
        let columns = region.map { $0 / nz }, ks = region.map { $0 % nz }
        guard let i0 = columns.min(), let i1 = columns.max(), let k0 = ks.min(), let k1 = ks.max() else { return false }
        let left = (k0...k1).filter { isAir(i0 - 1, j, $0) }.count, right = (k0...k1).filter { isAir(i1 + 1, j, $0) }.count
        let above = (i0...i1).filter { isAir($0, j, k0 - 1) }.count, below = (i0...i1).filter { isAir($0, j, k1 + 1) }.count
        let crossesX = left > 0 && right > 0 && above == 0 && below == 0
        let crossesZ = above > 0 && below > 0 && left == 0 && right == 0
        return crossesX || crossesZ
    }

    private func rooms(at j: Int, without passages: Set<Int>) -> [PlanRoom] {
        let (nx, ny, nz) = size
        let open: [Int?] = (0..<nx * nz).map { isAir($0 / nz, j, $0 % nz) && !passages.contains($0) ? 1 : nil }
        var result: [PlanRoom] = []
        for region in Self.regions(open, rows: nz) {
            let members = Set(region)
            var area = 0.0, top = 0.0
            for index in region {
                let i = index / nz, k = index % nz
                area += (xs[i + 1] - xs[i]) * (zs[k + 1] - zs[k])
                if let last = (0..<ny).last(where: { isAir(i, $0, k) }) { top = max(top, ys[last + 1]) }
            }
            guard area > 0.8 else { continue }
            // The number goes into the largest free rectangle.
            let pieces = GridOutline.rectangles(columns: nx, rows: nz) { i, k in members.contains(i * nz + k) ? 1 : nil }
            let sizes = pieces.map { min(xs[$0.right] - xs[$0.left], zs[$0.bottom] - zs[$0.top]) }
            guard let best = sizes.indices.max(by: { sizes[$0] < sizes[$1] }) else { continue }
            let piece = pieces[best]
            let place = PlanPoint(x: (xs[piece.left] + xs[piece.right]) / 2, y: (zs[piece.top] + zs[piece.bottom]) / 2)
            result.append(PlanRoom(number: 0, area: area, height: top, place: place))
        }
        result.sort { $0.area > $1.area }
        for index in result.indices { result[index].number = index + 1 }
        return result
    }

    private func addHoles(to plan: inout FloorPlan, level: Double) {
        for hole in holes ?? [] {
            for wall in plan.walls {
                let (a, b) = plan.ends(wall)
                let isAcross = hole.axis == .x ? abs(a.x - b.x) < 0.001 : abs(a.y - b.y) < 0.001
                let place = hole.axis == .x ? a.x : a.y
                guard isAcross, abs(place - hole.plane) < 0.015 else { continue }
                let start = hole.axis == .x ? a.y : a.x, end = hole.axis == .x ? b.y : b.x
                let low = max(hole.from, min(start, end)), high = min(hole.to, max(start, end))
                guard high - low > 0.3 else { continue }
                let isDoor = hole.bottom < 0.12
                plan.openings.append(PlanOpening(
                    kind: isDoor ? .door : .window, wall: wall.id, offset: start < end ? low - start : start - high,
                    width: high - low, height: hole.top - (isDoor ? 0 : hole.bottom), sill: isDoor ? 0 : hole.bottom))
                break
            }
        }
    }

    /// Upright cut seen from the side. Heights grow upwards on the page.
    func section(across axis: Axis, at value: Double) -> FloorPlan {
        let (nx, ny, nz) = size
        let along = axis == .x ? zs : xs
        let cut = layer(axis == .x ? xs : zs, at: value)
        let shape = GridOutline(columns: along.count - 1, rows: ny) { i, row in
            let j = ny - 1 - row
            return axis == .x ? isAir(cut, j, i) : isAir(i, j, cut)
        }
        _ = (nx, nz)
        var plan = FloorPlan(name: name, corners: [], walls: [], height: height)
        plan.createdAt = createdAt
        plan.isSquared = true
        shape.fill(&plan, across: along, down: ys.reversed().map { -$0 })
        plan.details = behind(axis, cut)
        return plan
    }

    /// Edges of everything that is seen behind the cut. An A-A cut looks to the right of the
    /// plan and a B-B cut looks up it, so that left and right on the drawing are true.
    private func behind(_ axis: Axis, _ cut: Int) -> [PlanLine] {
        let (nx, ny, nz) = size
        let along = axis == .x ? zs : xs, columns = along.count - 1, deep = axis == .x ? nx : nz, way = axis == .x ? 1 : -1
        func open(_ step: Int, _ column: Int, _ j: Int) -> Bool {
            axis == .x ? isAir(step, j, column) : isAir(column, j, step)
        }
        /// How far one can look here; nil where the cut itself goes through something solid.
        func depth(_ column: Int, _ j: Int) -> Int? {
            guard open(cut, column, j) else { return nil }
            var step = cut
            while step >= 0, step < deep, open(step, column, j) { step += way }
            return step
        }
        var lines: [PlanLine] = []
        for column in 0..<columns { for j in 0..<ny {
            guard let here = depth(column, j) else { continue }
            if column + 1 < columns, let next = depth(column + 1, j), next != here {
                let x: Double = along[column + 1]
                lines.append(PlanLine(from: PlanPoint(x: x, y: -ys[j + 1]), to: PlanPoint(x: x, y: -ys[j])))
            }
            if j + 1 < ny, let next = depth(column, j + 1), next != here {
                let y: Double = -ys[j + 1]
                lines.append(PlanLine(from: PlanPoint(x: along[column], y: y), to: PlanPoint(x: along[column + 1], y: y)))
            }
        } }
        return lines
    }

    /// Cupboards, air conditioners and shelves on a wall reach far down from the ceiling;
    /// beams do not. A high wall over a passage does too, but stands free on both sides.
    /// Such hung things are treated like furniture. Safe to repeat on a saved model.
    mutating func markHung() {
        let (nx, ny, nz) = size
        let top = height
        var starts = [Int?](repeating: nil, count: nx * nz)
        for i in 0..<nx { for k in 0..<nz {
            guard let last = (0..<ny).last(where: { (j: Int) -> Bool in cells[(i * ny + j) * nz + k] == .air }), last + 1 < ny, ys[last + 1] > 0.6, top - ys[last + 1] > 0.6 else { continue }
            starts[i * nz + k] = last + 1
        } }
        func isWall(_ i: Int, _ k: Int) -> Bool {
            guard (0..<nx).contains(i), (0..<nz).contains(k) else { return true }
            return !(0..<ny).contains { (j: Int) -> Bool in cells[(i * ny + j) * nz + k] == .air }
        }
        let regions = GridOutline.rectangles(columns: nx, rows: nz) { i, k in starts[i * nz + k] == nil ? nil : 1 }
        for area in regions {
            let width = xs[area.right] - xs[area.left], depth = zs[area.bottom] - zs[area.top]
            // Does one of its long sides stand against a wall?
            let against: Bool
            if width >= depth {
                against = [area.top - 1, area.bottom].contains { row in (area.left..<area.right).allSatisfy { isWall($0, row) } }
            } else {
                against = [area.left - 1, area.right].contains { column in (area.top..<area.bottom).allSatisfy { isWall(column, $0) } }
            }
            guard against, min(width, depth) <= 0.8 else { continue }
            for i in area.left..<area.right { for k in area.top..<area.bottom {
                guard let start = starts[i * nz + k] else { continue }
                // Its part level with a neighbouring beam stays, so the beam runs through.
                for j in start..<ny where ys[j + 1] <= top + 0.001 && !isBeamLevel(i, j, k, starts) { cells[(i * ny + j) * nz + k] = .low }
            } }
        }
    }

    /// Is a box at this height part of a beam that goes on beside the hung thing?
    private func isBeamLevel(_ i: Int, _ j: Int, _ k: Int, _ starts: [Int?]) -> Bool {
        let (nx, ny, nz) = size
        guard height - ys[j] <= 0.6 else { return false }
        let ways: [(Int, Int)] = [(-1, 0), (1, 0), (0, -1), (0, 1)]
        return ways.contains { (di: Int, dk: Int) -> Bool in
            var a = i + di, b = k + dk
            while (0..<nx).contains(a), (0..<nz).contains(b), starts[a * nz + b] != nil { a += di; b += dk }
            guard (0..<nx).contains(a), (0..<nz).contains(b) else { return false }
            guard let last = (0..<ny).last(where: { (j: Int) -> Bool in cells[(a * ny + j) * nz + b] == .air }), last < j else { return false }
            let hangs: Double = height - ys[last + 1]
            return hangs <= 0.6 && hangs > 0.02
        }
    }

    /// How much of each wall of a plan was really seen: the share of its length with points on it.
    func seen(_ plan: FloorPlan, dots: SpaceDots) -> [UUID: Double] {
        let step = 0.1
        var bins: [[Bool]] = plan.walls.map { Array(repeating: false, count: max(Int((plan.length($0) / step).rounded(.up)), 1)) }
        let ends = plan.walls.map { plan.ends($0) }
        let top = height
        for index in dots.x.indices {
            let y = Double(dots.y[index]) / 1000
            guard y > 0.25, y < top - 0.05 else { continue }
            let point = PlanPoint(x: Double(dots.x[index]) / 1000, y: Double(dots.z[index]) / 1000)
            for (wall, (a, b)) in ends.enumerated() {
                let along: PlanPoint = (b - a).unit
                let way: PlanPoint = point - a
                guard abs(way.cross(along)) < 0.045 else { continue }
                let place = way.dot(along)
                if place >= 0, place < (b - a).length { bins[wall][min(Int(place / step), bins[wall].count - 1)] = true }
            }
        }
        var result: [UUID: Double] = [:]
        for (wall, list) in zip(plan.walls, bins) { result[wall.id] = Double(list.filter { $0 }.count) / Double(list.count) }
        return result
    }

    /// A telling place for a cut: the middle of the widest stretch without a change, so the
    /// cut crosses beams instead of running along inside one.
    func usualCut(across axis: Axis) -> Double {
        let planes = planes(axis)
        guard planes.count >= 4 else { return planes.first ?? 0 }
        var place = planes[1], widest = 0.0
        for index in 1..<planes.count - 2 {
            let gap: Double = planes[index + 1] - planes[index]
            if gap > widest {
                widest = gap
                place = planes[index] + gap / 2
            }
        }
        return place
    }

    // MARK: Hand-measured corrections

    /// Makes the distance between two planes exact. Everything beyond moves along, so all
    /// corners stay square and no other measure outside this span changes.
    mutating func setDistance(_ axis: Axis, from first: Double, to second: Double, exact: Double) throws {
        guard exact.isFinite, exact > 0.01, exact < 100 else { throw PlanError.badLength }
        var planes = planes(axis)
        func nearest(_ value: Double) -> Int { planes.indices.min { abs(planes[$0] - value) < abs(planes[$1] - value) } ?? 0 }
        let low = nearest(min(first, second)), high = nearest(max(first, second))
        guard high > low else { throw PlanError.badLength }
        let old = planes[high] - planes[low], start = planes[low], factor = exact / old
        for index in planes.indices where index > low {
            planes[index] = index <= high ? start + (planes[index] - start) * factor : planes[index] + exact - old
        }
        // Openings keep their place in the wall.
        func moved(_ value: Double) -> Double {
            if value <= start { return value }
            return value < start + old ? start + (value - start) * factor : value + exact - old
        }
        holes = holes?.map { hole in
            var hole = hole
            if hole.axis == axis { hole.plane = moved(hole.plane) }
            let isAlong = (hole.axis == .x && axis == .z) || (hole.axis == .z && axis == .x)
            if isAlong { (hole.from, hole.to) = (moved(hole.from), moved(hole.to)) }
            if axis == .y { (hole.bottom, hole.top) = (moved(hole.bottom), moved(hole.top)) }
            return hole
        }
        switch axis {
        case .x: xs = planes
        case .y: ys = planes
        case .z: zs = planes
        }
    }

    // MARK: 3D

    enum Part: CaseIterable { case floor, ceiling, wall, beam }

    /// Inner surfaces, facing into the room.
    func mesh(_ part: Part) -> TriangleMesh {
        let (nx, ny, nz) = size
        var mesh = TriangleMesh()
        let top = height
        func add(_ corners: [SIMD3<Double>], facing: SIMD3<Double>) {
            let start = Int32(mesh.points.count)
            let points = corners.map { SIMD3(Float($0.x), Float($0.y), Float($0.z)) }
            mesh.points += points
            let turn = Vector.cross(points[1] - points[0], points[2] - points[0])
            let right = Vector.dot(turn, SIMD3(Float(facing.x), Float(facing.y), Float(facing.z))) > 0
            mesh.triangles += right
                ? [SIMD3(start, start + 1, start + 2), SIMD3(start, start + 2, start + 3)]
                : [SIMD3(start, start + 2, start + 1), SIMD3(start, start + 3, start + 2)]
        }
        /// Solid with open air under it hangs from the ceiling.
        func hangs(_ i: Int, _ j: Int, _ k: Int) -> Bool {
            guard (0..<nx).contains(i), (0..<nz).contains(k) else { return false }
            return (0..<max(j, 0)).contains { isAir(i, $0, k) }
        }
        for i in 0..<nx { for j in 0..<ny { for k in 0..<nz where isAir(i, j, k) {
            let (x0, x1, y0, y1, z0, z1) = (xs[i], xs[i + 1], ys[j], ys[j + 1], zs[k], zs[k + 1])
            if !isAir(i, j - 1, k), part == .floor {
                add([SIMD3(x0, y0, z0), SIMD3(x1, y0, z0), SIMD3(x1, y0, z1), SIMD3(x0, y0, z1)], facing: SIMD3(0, 1, 0))
            }
            if !isAir(i, j + 1, k), part == (y1 < top - 0.001 ? .beam : .ceiling) {
                add([SIMD3(x0, y1, z0), SIMD3(x1, y1, z0), SIMD3(x1, y1, z1), SIMD3(x0, y1, z1)], facing: SIMD3(0, -1, 0))
            }
            for (di, dk) in [(-1, 0), (1, 0), (0, -1), (0, 1)] where !isAir(i + di, j, k + dk) {
                guard part == (hangs(i + di, j, k + dk) ? .beam : .wall) else { continue }
                if di != 0 {
                    let x = di < 0 ? x0 : x1
                    add([SIMD3(x, y0, z0), SIMD3(x, y1, z0), SIMD3(x, y1, z1), SIMD3(x, y0, z1)], facing: SIMD3(-Double(di), 0, 0))
                } else {
                    let z = dk < 0 ? z0 : z1
                    add([SIMD3(x0, y0, z), SIMD3(x0, y1, z), SIMD3(x1, y1, z), SIMD3(x1, y0, z)], facing: SIMD3(0, 0, -Double(dk)))
                }
            }
        } } }
        return mesh
    }
}

/// Outlines of a pattern of filled and empty boxes.
struct GridOutline {
    struct Area: Equatable {
        var left: Int
        var top: Int
        var right: Int
        var bottom: Int
        var value: Int
    }

    /// Closed outlines as (column, row) corners, largest first. Later ones are holes or islands.
    private(set) var loops: [[(Int, Int)]] = []
    private let columns: Int
    private let rows: Int
    private let isOpen: (Int, Int) -> Bool

    init(columns: Int, rows: Int, isOpen: @escaping (Int, Int) -> Bool) {
        self.columns = columns
        self.rows = rows
        self.isOpen = { $0 >= 0 && $0 < columns && $1 >= 0 && $1 < rows && isOpen($0, $1) }
        trace()
    }

    private mutating func trace() {
        // Edges with the open side on their right, keyed by where they start.
        var edges: [Int: [(Int, Int)]] = [:]
        func add(_ from: (Int, Int), _ to: (Int, Int)) { edges[from.0 * 10_000 + from.1, default: []].append(to) }
        for c in 0..<columns { for r in 0..<rows where isOpen(c, r) {
            if !isOpen(c, r - 1) { add((c, r), (c + 1, r)) }
            if !isOpen(c + 1, r) { add((c + 1, r), (c + 1, r + 1)) }
            if !isOpen(c, r + 1) { add((c + 1, r + 1), (c, r + 1)) }
            if !isOpen(c - 1, r) { add((c, r + 1), (c, r)) }
        } }
        while let first = edges.keys.min() {
            let start = (first / 10_000, first % 10_000)
            var loop = [start], here = start, heading = (0, 0)
            repeat {
                let key = here.0 * 10_000 + here.1
                guard var options = edges[key], !options.isEmpty else { break }
                // Where two rooms touch at one point, turn right to stay in the same one.
                let pick = options.firstIndex { ($0.0 - here.0, $0.1 - here.1) == (-heading.1, heading.0) } ?? 0
                let next = options.remove(at: pick)
                edges[key] = options.isEmpty ? nil : options
                heading = (next.0 - here.0, next.1 - here.1)
                here = next
                loop.append(here)
            } while here != start
            if loop.count > 4, let last = loop.last, last == start { loops.append(Self.simplified(Array(loop.dropLast()))) }
        }
        loops.sort { abs(Self.area($0)) > abs(Self.area($1)) }
    }

    static func area(_ loop: [(Int, Int)]) -> Int {
        var sum = 0
        for index in loop.indices {
            let a = loop[index], b = loop[(index + 1) % loop.count]
            sum += a.0 * b.1 - a.1 * b.0
        }
        return sum
    }

    /// Drops corners in the middle of straight runs.
    private static func simplified(_ loop: [(Int, Int)]) -> [(Int, Int)] {
        loop.indices.filter { index in
            let before = loop[(index + loop.count - 1) % loop.count], here = loop[index], after = loop[(index + 1) % loop.count]
            return (here.0 - before.0) * (after.1 - here.1) != (here.1 - before.1) * (after.0 - here.0)
        }.map { loop[$0] }
    }

    /// Puts the largest outline into a plan; solid islands inside it become columns.
    func fill(_ plan: inout FloorPlan, across: [Double], down: [Double]) {
        guard let outline = loops.max(by: { abs(Self.realArea($0, across, down)) < abs(Self.realArea($1, across, down)) }) else { return }
        plan.corners = outline.map { PlanPoint(x: across[$0.0], y: down[$0.1]) }
        plan.walls = outline.indices.map { PlanWall(id: Self.wallID($0), start: $0, end: ($0 + 1) % outline.count) }
        plan.columns = Self.rectangles(columns: columns, rows: rows) { c, r in
            guard !isOpen(c, r) else { return nil }
            let centre = PlanPoint(x: (across[c] + across[c + 1]) / 2, y: (down[r] + down[r + 1]) / 2)
            return FloorPlan.contains(plan.corners, centre) ? 0 : nil
        }.map { area in
            PlanOverhead(x: across[area.left], y: down[area.top], width: across[area.right] - across[area.left],
                         depth: down[area.bottom] - down[area.top], bottom: 0, ceiling: plan.height)
        }
    }

    /// The same wall keeps its identity when the drawing is made again.
    private static func wallID(_ index: Int) -> UUID {
        UUID(uuidString: String(format: "00000000-0000-4000-8000-%012d", index)) ?? UUID()
    }

    private static func realArea(_ loop: [(Int, Int)], _ across: [Double], _ down: [Double]) -> Double {
        loop.indices.reduce(0) { sum, index in
            let a = loop[index], b = loop[(index + 1) % loop.count]
            return sum + across[a.0] * down[b.1] - down[a.1] * across[b.0]
        }
    }

    /// Joins neighbouring boxes with the same value into as few rectangles as is simple.
    static func rectangles(columns: Int, rows: Int, value: (Int, Int) -> Int?) -> [Area] {
        var left = [Int?](repeating: nil, count: columns * rows)
        for c in 0..<columns { for r in 0..<rows { left[c * rows + r] = value(c, r) } }
        var result: [Area] = []
        for c in 0..<columns { for r in 0..<rows {
            guard let kind = left[c * rows + r] else { continue }
            func grown(columnsFirst: Bool) -> Area {
                var area = Area(left: c, top: r, right: c + 1, bottom: r + 1, value: kind)
                func fits(_ cs: Range<Int>, _ rs: Range<Int>) -> Bool {
                    cs.allSatisfy { x in rs.allSatisfy { left[x * rows + $0] == kind } }
                }
                for step in columnsFirst ? [0, 1] : [1, 0] {
                    if step == 0 {
                        while area.right < columns, fits(area.right..<area.right + 1, area.top..<area.bottom) { area.right += 1 }
                    } else {
                        while area.bottom < rows, fits(area.left..<area.right, area.bottom..<area.bottom + 1) { area.bottom += 1 }
                    }
                }
                return area
            }
            let one = grown(columnsFirst: true), two = grown(columnsFirst: false)
            let count = { (a: Area) in (a.right - a.left) * (a.bottom - a.top) }
            let best = count(one) >= count(two) ? one : two
            for x in best.left..<best.right { for y in best.top..<best.bottom { left[x * rows + y] = nil } }
            result.append(best)
        } }
        return result
    }
}

/// A beam, a lower ceiling or a column on a plan.
struct PlanOverhead: Codable, Hashable {
    var x: Double
    var y: Double
    var width: Double
    var depth: Double
    /// Height of its lower side above the floor.
    var bottom: Double
    var ceiling: Double
    /// Its true outline when that is not a plain rectangle.
    var shape: [PlanPoint]?
    /// The wall over a doorway, not a beam.
    var isPassage: Bool?

    init(x: Double, y: Double, width: Double, depth: Double, bottom: Double, ceiling: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.depth = depth
        self.bottom = bottom
        self.ceiling = ceiling
    }

    init(shape: [PlanPoint], bottom: Double, ceiling: Double) {
        let xs = shape.map(\.x), ys = shape.map(\.y)
        let left = xs.min() ?? 0, top = ys.min() ?? 0
        self.init(x: left, y: top, width: (xs.max() ?? 0) - left, depth: (ys.max() ?? 0) - top, bottom: bottom, ceiling: ceiling)
        if shape.count != 4 { self.shape = shape }
    }

    var area: Double {
        let outline = corners
        var sum = 0.0
        for index in outline.indices { sum += outline[index].cross(outline[(index + 1) % outline.count]) }
        return abs(sum) / 2
    }

    /// Width across its run. A small corner cut out of a beam does not make it thinner.
    var across: Double { min(width, depth) }

    var drop: Double { ceiling - bottom }
    /// Narrow ones are beams; a wide one is a lower part of the ceiling.
    var isBeam: Bool { across <= 0.8 && isPassage != true }
    var middle: PlanPoint { PlanPoint(x: x + width / 2, y: y + depth / 2) }
    var corners: [PlanPoint] {
        shape ?? [PlanPoint(x: x, y: y), PlanPoint(x: x + width, y: y),
         PlanPoint(x: x + width, y: y + depth), PlanPoint(x: x, y: y + depth)]
    }

    func moved(by shift: PlanPoint) -> PlanOverhead {
        var result = self
        result.x += shift.x
        result.y += shift.y
        result.shape = shape?.map { $0 + shift }
        return result
    }
}
