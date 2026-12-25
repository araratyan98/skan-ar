import Foundation

enum PlanError: Error, Equatable {
    /// The typed length cannot be true together with the other typed lengths.
    case contradiction
    case badLength
}

/// Union-find that also remembers the difference between members: value(a) - value(b).
private struct OffsetGroups {
    private var parent: [Int]
    private var offset: [Double]

    init(count: Int) {
        parent = Array(0..<count)
        offset = Array(repeating: 0, count: count)
    }

    func find(_ node: Int) -> (root: Int, offset: Double) {
        var root = node, total = 0.0
        while parent[root] != root {
            total += offset[root]
            root = parent[root]
        }
        return (root, total)
    }

    /// Requires value(b) - value(a) == difference. False when that contradicts earlier rules.
    mutating func link(_ a: Int, _ b: Int, difference: Double) -> Bool {
        let first = find(a), second = find(b)
        if first.root == second.root {
            return abs(second.offset - first.offset - difference) < 0.0005
        }
        parent[second.root] = first.root
        offset[second.root] = first.offset + difference - second.offset
        return true
    }

    /// Moves every group as a whole to where its members were on average.
    func settle(_ values: [Double]) -> [Double] {
        var sum: [Int: Double] = [:], count: [Int: Double] = [:]
        for node in values.indices {
            let place = find(node)
            sum[place.root, default: 0] += values[node] - place.offset
            count[place.root, default: 0] += 1
        }
        return values.indices.map { node in
            let place = find(node)
            return sum[place.root]! / count[place.root]! + place.offset
        }
    }
}

extension FloorPlan {
    /// Walls closer than this to the main directions are meant to be straight.
    static let squareTolerance = 12.0 * Double.pi / 180

    /// Main direction of the walls, weighted by length, within a quarter turn.
    var mainAngle: Double {
        var sine = 0.0, cosine = 0.0
        for wall in walls {
            let (a, b) = ends(wall)
            let angle = 4 * atan2(b.y - a.y, b.x - a.x)
            sine += sin(angle) * length(wall)
            cosine += cos(angle) * length(wall)
        }
        return atan2(sine, cosine) / 4
    }

    /// The one-button fix: every nearly straight wall becomes exactly straight, so its
    /// corners become exactly 90°. Really slanted walls keep their slant.
    /// Typed lengths stay exact. The drawing ends up parallel to the paper.
    func squared() throws -> FloorPlan {
        guard !walls.isEmpty else { return self }
        let turn = -mainAngle
        let turned = corners.map { $0.rotated(by: turn) }
        var columns = OffsetGroups(count: corners.count), rows = OffsetGroups(count: corners.count)
        var typed: [(wall: PlanWall, horizontal: Bool)] = []

        for wall in walls {
            let delta = turned[wall.end] - turned[wall.start]
            let slope = atan2(abs(delta.y), abs(delta.x))
            if slope < Self.squareTolerance {
                _ = rows.link(wall.start, wall.end, difference: 0)
                if wall.exactLength != nil { typed.append((wall, true)) }
            } else if slope > .pi / 2 - Self.squareTolerance {
                _ = columns.link(wall.start, wall.end, difference: 0)
                if wall.exactLength != nil { typed.append((wall, false)) }
            }
        }
        for (wall, horizontal) in typed {
            let delta = turned[wall.end] - turned[wall.start], size = wall.exactLength ?? 0
            let fits = horizontal
                ? columns.link(wall.start, wall.end, difference: delta.x < 0 ? -size : size)
                : rows.link(wall.start, wall.end, difference: delta.y < 0 ? -size : size)
            guard fits else { throw PlanError.contradiction }
        }

        var result = self
        let xs = columns.settle(turned.map(\.x)), ys = rows.settle(turned.map(\.y))
        result.corners = zip(xs, ys).map { PlanPoint(x: $0, y: $1) }
        result.carry(from: corners, turn: turn)
        result.isSquared = true
        result.clampOpenings()
        // A slanted wall is not covered by the rules above, so check instead of assuming.
        for wall in result.walls {
            if let size = wall.exactLength, abs(result.length(wall) - size) > 0.002 { throw PlanError.contradiction }
        }
        return result
    }

    /// Sets a wall to a hand-measured length and moves the corners to match.
    func settingLength(_ size: Double, of wall: UUID) throws -> FloorPlan {
        guard let index = index(of: wall), size.isFinite, size > 0.01, size < 1000 else { throw PlanError.badLength }
        var changed = self
        changed.walls[index].exactLength = size
        if isSquared, let straight = try? changed.squared() { return straight }

        // Free-form plan: share each correction between both ends until all lengths hold.
        for _ in 0..<2000 {
            var worst = 0.0
            for wall in changed.walls {
                guard let target = wall.exactLength else { continue }
                let (a, b) = changed.ends(wall)
                let error = (b - a).length - target
                worst = max(worst, abs(error))
                let push = (b - a).unit * (error / 2)
                changed.corners[wall.start] = a + push
                changed.corners[wall.end] = b - push
            }
            if worst < 0.0002 {
                changed.carry(from: corners, turn: 0)
                changed.isSquared = false
                changed.clampOpenings()
                return changed
            }
        }
        throw PlanError.contradiction
    }

    /// Corrects the whole room by one well-measured wall. Scanners mostly err by the same
    /// percentage everywhere, so one exact length improves all the others too.
    func scaledToMatch(_ size: Double, wall: UUID) throws -> FloorPlan {
        guard let index = index(of: wall), size.isFinite, size > 0.01, size < 1000, length(walls[index]) > 0.01
        else { throw PlanError.badLength }
        guard !walls.contains(where: { $0.exactLength != nil && $0.id != wall }) else { throw PlanError.contradiction }
        let factor = size / length(walls[index])
        var result = self
        result.corners = corners.map { $0 * factor }
        result.height *= factor
        for position in result.openings.indices {
            result.openings[position].offset *= factor
            result.openings[position].width *= factor
            result.openings[position].height *= factor
            result.openings[position].sill *= factor
        }
        for position in result.items.indices {
            result.items[position].center = items[position].center * factor
            result.items[position].width *= factor
            result.items[position].depth *= factor
            result.items[position].height *= factor
        }
        result.recesses = recesses?.map {
            PlanRecess(isNiche: $0.isNiche, shape: $0.shape.map { $0 * factor }, bottom: $0.bottom * factor, top: $0.top * factor)
        }
        result.overheads = overheads?.map { beam in
            var next = PlanOverhead(shape: beam.corners.map { $0 * factor }, bottom: beam.bottom * factor, ceiling: beam.ceiling * factor)
            next.isPassage = beam.isPassage
            return next
        }
        result.cornerHeights = cornerHeights?.map { $0 * factor }
        result.walls[index].exactLength = size
        return result
    }

    /// The farthest any corner moved between two versions, ignoring a turn of the paper.
    func largestLengthChange(from other: FloorPlan) -> Double {
        zip(walls, other.walls).map { abs(length($0) - other.length($1)) }.max() ?? 0
    }
}
