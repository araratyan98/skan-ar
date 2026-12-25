import Foundation

/// Finds the real planes in a scanned cloud and decides which boxes between them are air.
struct SpaceBuilder {
    enum Failure: Error { case tooLittle, noFloor }

    /// Smallest surface that counts as a real face: a 10 cm step along 1.2 m of wall.
    static let smallestFace: Float = 0.12
    /// Faces closer than this cannot be told apart with a phone's sensor.
    static let closest: Float = 0.04
    private static let cover: Float = 0.04

    private struct Point {
        var position: SIMD3<Float>
        var normal: SIMD3<Float>
        var weight: Float
    }

    private struct Plane {
        var offset: Float
        var area: Float
        /// Places on this plane where a surface was seen, by the side it faces: [minus, plus].
        var seen: [Set<Int>]
        /// How far a wall is from square, in degrees, seen from above.
        var lean: Float = 0
    }

    /// Real walls are rarely perfectly square. A face may lean this much and still be one face.
    private static let mostLean: Float = 0.065
    private static let doubt: Float = 0.4

    private let cloud: SpaceCloud
    private var points: [Point] = []
    private var turn: Float = 0
    private var planes: [[Plane]] = [[], [], []]

    static func build(_ cloud: SpaceCloud, name: String) throws -> (model: SpaceModel, dots: SpaceDots) {
        var builder = SpaceBuilder(cloud: cloud)
        return try builder.run(name: name)
    }

    private init(cloud: SpaceCloud) { self.cloud = cloud }

    private mutating func run(name: String) throws -> (SpaceModel, SpaceDots) {
        points = cloud.trusted.map { Point(position: $0.position, normal: $0.normal, weight: $0.weight) }
        guard points.count > 3000 else { throw Failure.tooLittle }
        turn = Self.mainAngle(points)
        for index in points.indices {
            points[index].position = Self.rotate(points[index].position, by: -turn)
            points[index].normal = Self.rotate(points[index].normal, by: -turn)
        }
        for axis in 0..<3 { planes[axis] = findPlanes(axis) }
        guard planes[0].count >= 2, planes[1].count >= 1, planes[2].count >= 2 else { throw Failure.tooLittle }
        let floor = try findFloor()
        planes[1].removeAll { $0.offset < floor.offset - 0.001 }
        addUnseenSides(above: floor.offset)

        // One more box on every side stands for everything outside the scan.
        var grid = planes.map { list in list.map(\.offset) }
        for axis in 0..<3 {
            grid[axis].insert((grid[axis].first ?? 0) - 0.5, at: 0)
            grid[axis].append((grid[axis].last ?? 0) + 0.5)
        }
        var labels = label(grid)
        keepVisited(&labels, grid)
        dropUnproven(&labels, grid)
        let holes = holes()
        markLow(&labels, grid)
        dropUnprovenLow(&labels, grid)

        let origin = SIMD3(grid[0][1], floor.offset, grid[2][1])
        var model = SpaceModel(
            name: name, xs: grid[0].map { Double($0 - origin.x) }, ys: grid[1].map { Double($0 - origin.y) },
            zs: grid[2].map { Double($0 - origin.z) }, cells: labels, agreement: 0,
            leanX: [0] + planes[0].map { Double($0.lean) } + [0], leanZ: [0] + planes[2].map { Double($0.lean) } + [0])
        model.holes = holes.map { hole in
            var hole = hole
            let along = hole.axis == .x ? origin.z : origin.x
            hole.plane -= Double(hole.axis == .x ? origin.x : origin.z)
            hole.from -= Double(along)
            hole.to -= Double(along)
            hole.bottom -= Double(origin.y)
            hole.top -= Double(origin.y)
            return hole
        }
        model.markHung()
        model.removeUnusedPlanes()
        let dots = SpaceDots(points.map { $0.position - origin })
        model.agreement = dots.agreement(with: model)
        return (model, dots)
    }

    // MARK: Direction of the walls

    private static func rotate(_ p: SIMD3<Float>, by angle: Float) -> SIMD3<Float> {
        SIMD3(p.x * cos(angle) - p.z * sin(angle), p.y, p.x * sin(angle) + p.z * cos(angle))
    }

    /// First from the surface directions, then sharpened until walls look thinnest from above.
    private static func mainAngle(_ points: [Point]) -> Float {
        let upright = points.filter { abs($0.normal.y) < 0.25 }
        guard upright.count > 100 else { return 0 }
        var bins = [Float](repeating: 0, count: 180)
        for point in upright {
            var angle = atan2(point.normal.z, point.normal.x) * 180 / .pi
            angle -= (angle / 90).rounded(.down) * 90
            bins[min(Int(angle * 2), 179)] += 1
        }
        var best = 0, most: Float = -1
        for middle in bins.indices {
            var sum: Float = 0
            for near in -6...6 { sum += bins[(middle + near + 180) % 180] }
            if sum > most { (best, most) = (middle, sum) }
        }
        let degrees: Float = (Float(best) + 0.5) / 2
        let rough: Float = degrees * .pi / 180
        let few = stride(from: 0, to: upright.count, by: max(upright.count / 15_000, 1)).map { upright[$0].position }

        func sharpness(_ angle: Float) -> Float {
            var across: [Int: Float] = [:]
            for position in few {
                let p = rotate(position, by: -angle)
                across[Int((p.x * 100).rounded()), default: 0] += 1
                across[1_000_000 + Int((p.z * 100).rounded()), default: 0] += 1
            }
            return across.values.reduce(0) { $0 + $1 * $1 }
        }
        var angle = rough
        for step in [Float(0.4), 0.05] {
            let options: [Float] = (-8...8).map { angle + Float($0) * step * .pi / 180 }
            let scores = options.map(sharpness)
            if let index = scores.indices.max(by: { scores[$0] < scores[$1] }) { angle = options[index] }
        }
        return angle
    }

    // MARK: Planes

    private func sideKey(_ position: SIMD3<Float>, _ axis: Int) -> Int {
        let u = position[(axis + 1) % 3], v = position[(axis + 2) % 3]
        return (Int((u / Self.cover).rounded(.down)) + 5000) * 10_000 + Int((v / Self.cover).rounded(.down)) + 5000
    }

    private func findPlanes(_ axis: Int) -> [Plane] {
        var found: [Plane] = []
        for side in 0..<2 {
            let sign: Float = side == 0 ? -1 : 1
            var rest = points.filter { $0.normal[axis] * sign > 0.85 }
            guard let low = rest.map({ $0.position[axis] }).min(), let high = rest.map({ $0.position[axis] }).max() else { continue }
            let step: Float = 0.01
            var bins = [Float](repeating: 0, count: Int((high - low) / step) + 1)
            for point in rest { bins[Int((point.position[axis] - low) / step)] += 1 }
            let smooth = bins.indices.map { index in
                [(-2, Float(1)), (-1, 2), (0, 3), (1, 2), (2, 1)].reduce(Float(0)) { sum, part in
                    let near = index + part.0
                    return bins.indices.contains(near) ? sum + bins[near] * part.1 : sum
                }
            }
            for index in smooth.indices.sorted(by: { smooth[$0] > smooth[$1] }) {
                guard smooth[index] > 40 else { break }
                let offset = low + (Float(index) + 0.5) * step
                var face = Face(offset: offset, axis: axis)
                guard face.fit(rest.filter { abs($0.position[axis] - offset) < 0.03 }) else { continue }
                // A slightly turned wall crosses the first thin slice at a slant: follow it.
                for _ in 0..<5 { _ = face.fit(rest.filter { abs(face.gap($0.position)) < 0.03 }) }
                let members = rest.filter { abs(face.gap($0.position)) < 0.03 }
                let seen = Set(members.map { sideKey($0.position, axis) })
                let area = Float(seen.count) * Self.cover * Self.cover
                guard area >= Self.smallestFace else { continue }
                rest.removeAll { abs(face.gap($0.position)) < 0.035 }
                var both: [Set<Int>] = [[], []]
                both[side] = seen
                found.append(Plane(offset: face.middle, area: area, seen: both, lean: face.lean))
            }
        }
        found.sort { $0.offset < $1.offset }
        joinGhosts(&found)
        // Two finds of the same face, or of the two sides of something thinner than can be seen.
        var merged: [Plane] = []
        for plane in found {
            if let last = merged.last, plane.offset - last.offset < Self.closest {
                merged[merged.count - 1] = Self.join(last, plane)
            } else {
                merged.append(plane)
            }
        }
        return merged
    }

    /// A column whose side was never in view still ends somewhere: where its front ends.
    /// These edges only offer a place to cut; whether anything is solid there is decided later.
    private mutating func addUnseenSides(above floor: Float) {
        struct Offer { var offset: Float; var length: Int; var from: Int; var forward: Float }
        var offers: [[Offer]] = [[], [], []]
        for axis in 0..<3 {
            for plane in planes[axis] {
                for (number, side) in plane.seen.enumerated() where side.count >= Int(Self.smallestFace / Self.cover / Self.cover) {
                    // How far this face stands forward into the room.
                    let forward = number == 1 ? plane.offset : -plane.offset
                    // A niche or a window is a gap in the face around it, and ends where the
                    // gap does, a little inside the last places that were seen.
                    for gap in Self.gaps(in: side) {
                        for (across, low, high) in [((axis + 1) % 3, gap.lowU, gap.highU), ((axis + 2) % 3, gap.lowV, gap.highV)] {
                            offers[across].append(Offer(offset: Float(low) * Self.cover + 0.03, length: 0, from: axis * 2 + number, forward: forward))
                            offers[across].append(Offer(offset: Float(high + 1) * Self.cover - 0.03, length: 0, from: axis * 2 + number, forward: forward))
                        }
                    }
                    for (part, across) in [(0, (axis + 1) % 3), (1, (axis + 2) % 3)] {
                        var profile: [Int: Int] = [:]
                        for key in side { profile[(part == 0 ? key / 10_000 : key % 10_000) - 5000, default: 0] += 1 }
                        let usual = profile.values.sorted()[profile.count * 3 / 4]
                        let filled = profile.filter { $0.value * 3 >= usual }.keys.sorted()
                        var start = 0
                        for index in filled.indices where index == filled.count - 1 || filled[index + 1] - filled[index] > 3 {
                            let length = index - start + 1
                            if length >= 3, Float(length * usual) * Self.cover * Self.cover >= Self.smallestFace {
                                // Points right at an edge are left out when measuring, so the
                                // true edge lies about 3 cm further.
                                offers[across].append(Offer(offset: Float(filled[start]) * Self.cover - 0.03, length: length, from: axis * 2 + number, forward: forward))
                                offers[across].append(Offer(offset: Float(filled[index] + 1) * Self.cover + 0.03, length: length, from: axis * 2 + number, forward: forward))
                            }
                            start = index + 1
                        }
                    }
                }
            }
        }
        for axis in 0..<3 {
            guard let first = planes[axis].first?.offset, let last = planes[axis].last?.offset else { continue }
            var added = 0
            // A column's front ends where the column does, while the wall behind it only ends
            // where the column hides it. So the face standing further forward decides.
            let trueEdges = offers[axis].filter { offer in
                !offers[axis].contains { $0.from == offer.from && $0.forward > offer.forward + 0.05 && abs($0.offset - offer.offset) < 0.25 }
            }
            for offer in trueEdges.sorted(by: { $0.length < $1.length }) where added < 24 {
                guard offer.offset > first + 0.06, offer.offset < last - 0.06, axis != 1 || offer.offset > floor + 0.06,
                      !planes[axis].contains(where: { abs($0.offset - offer.offset) < 0.08 }) else { continue }
                planes[axis].append(Plane(offset: offer.offset, area: 0, seen: [[], []]))
                added += 1
            }
            planes[axis].sort { $0.offset < $1.offset }
        }
    }

    private struct Gap { var lowU: Int; var highU: Int; var lowV: Int; var highV: Int }

    /// Box-shaped places in the middle of a face where nothing of it was seen.
    private static func gaps(in seen: Set<Int>) -> [Gap] {
        let us = seen.map { $0 / 10_000 - 5000 }, vs = seen.map { $0 % 10_000 - 5000 }
        guard let u0 = us.min(), let u1 = us.max(), let v0 = vs.min(), let v1 = vs.max() else { return [] }
        var empty = Set<Int>()
        for u in u0...u1 { for v in v0...v1 {
            let key = (u + 5000) * 10_000 + v + 5000
            if !seen.contains(key) { empty.insert(key) }
        } }
        // Single missed spots would join separate gaps; only spots inside a gap count.
        let solid = empty.filter { key in [key - 10_000, key + 10_000, key - 1, key + 1].allSatisfy { empty.contains($0) } }
        return pieces(solid).compactMap { piece in
            let a = piece.map { $0 / 10_000 - 5000 }, b = piece.map { $0 % 10_000 - 5000 }
            guard let a0 = a.min(), let a1 = a.max(), let b0 = b.min(), let b1 = b.max() else { return nil }
            let gap = Gap(lowU: a0 - 1, highU: a1 + 1, lowV: b0 - 1, highV: b1 + 1)
            let wide = Float(a1 - a0 + 3) * cover, tall = Float(b1 - b0 + 3) * cover
            guard wide > 0.25, tall > 0.25, Float(piece.count) > 0.7 * Float((a1 - a0 + 1) * (b1 - b0 + 1)) else { return nil }
            return gap
        }
    }

    private static func join(_ a: Plane, _ b: Plane) -> Plane {
        let area = a.area + b.area
        return Plane(offset: (a.offset * a.area + b.offset * b.area) / area, area: area,
                     seen: [a.seen[0].union(b.seen[0]), a.seen[1].union(b.seen[1])],
                     lean: a.area > b.area ? a.lean : b.lean)
    }

    /// The phone loses its place by a few centimetres while walking, and then sees a wall a
    /// second time beside the first. A real step never covers the same spot of the wall
    /// twice, because the nearer face would hide the other. That tells the two apart.
    private func joinGhosts(_ found: inout [Plane]) {
        var index = 0
        while index < found.count {
            var other = index + 1
            while other < found.count, found[other].offset - found[index].offset < 0.12 {
                let isGhost = (0..<2).contains { side in
                    let a = found[index].seen[side], b = found[other].seen[side]
                    guard !a.isEmpty, !b.isEmpty else { return false }
                    return Float(a.intersection(b).count) > 0.3 * Float(min(a.count, b.count))
                }
                if isGhost {
                    found[index] = Self.join(found[index], found[other])
                    found.remove(at: other)
                } else {
                    other += 1
                }
            }
            index += 1
        }
    }

    /// A nearly axis-parallel face: offset = middle + slopes × place on the face.
    private struct Face {
        var middle: Float
        let axis: Int
        private var slopeU: Float = 0
        private var slopeV: Float = 0
        private var centreU: Float = 0
        private var centreV: Float = 0

        init(offset: Float, axis: Int) {
            middle = offset
            self.axis = axis
        }

        /// Turn seen from above; the horizontal direction on an x face is z, on a z face x.
        var lean: Float { axis == 1 ? 0 : atan(axis == 0 ? slopeV : slopeU) * 180 / .pi }

        func gap(_ p: SIMD3<Float>) -> Float {
            p[axis] - middle - slopeU * (p[(axis + 1) % 3] - centreU) - slopeV * (p[(axis + 2) % 3] - centreV)
        }

        mutating func fit(_ points: [Point]) -> Bool {
            guard points.count > 30 else { return false }
            var w: Float = 0, u: Float = 0, v: Float = 0, o: Float = 0
            for point in points {
                w += point.weight
                u += point.position[(axis + 1) % 3] * point.weight
                v += point.position[(axis + 2) % 3] * point.weight
                o += point.position[axis] * point.weight
            }
            centreU = u / w
            centreV = v / w
            middle = o / w
            var uu: Float = 0, vv: Float = 0, uv: Float = 0, uo: Float = 0, vo: Float = 0
            for point in points {
                let a = point.position[(axis + 1) % 3] - centreU, b = point.position[(axis + 2) % 3] - centreV
                let c = point.position[axis] - middle
                uu += a * a * point.weight; vv += b * b * point.weight; uv += a * b * point.weight
                uo += a * c * point.weight; vo += b * c * point.weight
            }
            // Slopes of narrow faces are guesswork, so they are held near zero.
            uu += w * 0.02
            vv += w * 0.02
            let bottom = uu * vv - uv * uv
            guard bottom > 0 else { return true }
            let most = SpaceBuilder.mostLean
            slopeU = min(max((uo * vv - vo * uv) / bottom, -most), most)
            slopeV = min(max((vo * uu - uo * uv) / bottom, -most), most)
            return true
        }
    }

    /// The largest upward surface near the bottom, well below the phone.
    private func findFloor() throws -> Plane {
        let eye = cloud.path.map(\.y).reduce(0, +) / Float(max(cloud.path.count, 1))
        let options = planes[1].filter { $0.offset < eye - 0.4 && !$0.seen[1].isEmpty }
        guard let lowest = options.map(\.offset).min() else { throw Failure.noFloor }
        let near = options.filter { $0.offset < lowest + 0.35 }
        guard let best = near.max(by: { $0.seen[1].count < $1.seen[1].count }) else { throw Failure.noFloor }
        return best
    }

    // MARK: Air or solid

    private func label(_ grid: [[Float]]) -> [SpaceModel.Cell] {
        let nx = grid[0].count - 1, ny = grid[1].count - 1, nz = grid[2].count - 1
        func index(_ i: Int, _ j: Int, _ k: Int) -> Int { (i * ny + j) * nz + k }
        let limits = [nx, ny, nz]
        var share = [Float](repeating: 0, count: nx * ny * nz)
        var state = [Bool](repeating: false, count: share.count)
        for i in 1..<max(nx - 1, 1) { for j in 1..<max(ny - 1, 1) { for k in 1..<max(nz - 1, 1) {
            let value = airShare(SIMD3(grid[0][i], grid[1][j], grid[2][k]), SIMD3(grid[0][i + 1], grid[1][j + 1], grid[2][k + 1]))
            share[index(i, j, k)] = value
            state[index(i, j, k)] = value > 0.5
        } } }

        // A surface seen between two boxes says that they differ; no surface says they are alike.
        // For every box: the six sides with their area and how much of a surface was seen there.
        // Without a sighting, a border is likelier on a plane that is real elsewhere than on a
        // merely offered one: that carries walls and ceilings into corners nobody looked at.
        struct Side { var other: Int; var area: Float; var facingMe: Float; var facingOther: Float; var unseen: Float }
        var sides = [[Side]](repeating: [], count: share.count)
        for i in 1..<max(nx - 1, 1) { for j in 1..<max(ny - 1, 1) { for k in 1..<max(nz - 1, 1) {
            let cell = [i, j, k]
            for axis in 0..<3 {
                for step in [0, 1] {
                    let plane = planes[axis][cell[axis] + step - 1]
                    var near = cell
                    near[axis] += step == 0 ? -1 : 1
                    let outside = near[axis] <= 0 || near[axis] >= limits[axis] - 1
                    let u = (axis + 1) % 3, v = (axis + 2) % 3
                    let from = SIMD2(grid[u][cell[u]], grid[v][cell[v]]), to = SIMD2(grid[u][cell[u] + 1], grid[v][cell[v] + 1])
                    // The lower side of a box faces it when the normal points up the axis.
                    let mine = seenShare(plane.seen[step == 0 ? 1 : 0], from, to)
                    let theirs = seenShare(plane.seen[step == 0 ? 0 : 1], from, to)
                    sides[index(i, j, k)].append(Side(
                        other: outside ? -1 : index(near[0], near[1], near[2]),
                        area: (to.x - from.x) * (to.y - from.y), facingMe: mine, facingOther: theirs, unseen: plane.area > 0 ? 0.6 : 1.3))
                }
            }
        } } }
        for _ in 0..<12 {
            var changed = false
            for i in 1..<max(nx - 1, 1) { for j in 1..<max(ny - 1, 1) { for k in 1..<max(nz - 1, 1) {
                let me = index(i, j, k)
                let volume = (grid[0][i + 1] - grid[0][i]) * (grid[1][j + 1] - grid[1][j]) * (grid[2][k + 1] - grid[2][k])
                let certain = volume / 0.12
                // Space never looked into is not proof of anything solid: only a surface is.
                var air = certain * (1 - share[me]) * Self.doubt, solid = certain * share[me]
                for side in sides[me] {
                    let otherIsAir = side.other >= 0 && state[side.other]
                    air += side.area * (otherIsAir ? max(side.facingMe, side.facingOther) : (1 - side.facingMe) * side.unseen)
                    solid += side.area * (otherIsAir ? (1 - side.facingOther) * side.unseen : max(side.facingMe, side.facingOther) * 0.5)
                }
                let next = air < solid
                if next != state[me] {
                    state[me] = next
                    changed = true
                }
            } } }
            if !changed { break }
        }
        return state.map { $0 ? .air : .solid }
    }

    private func airShare(_ low: SIMD3<Float>, _ high: SIMD3<Float>) -> Float {
        let size = high - low
        let counts = (0..<3).map { min(max(Int(size[$0] / 0.05), 1), 10) }
        var hits = 0
        for a in 0..<counts[0] { for b in 0..<counts[1] { for c in 0..<counts[2] {
            let part = SIMD3((Float(a) + 0.5) / Float(counts[0]), (Float(b) + 0.5) / Float(counts[1]), (Float(c) + 0.5) / Float(counts[2]))
            if cloud.isAir(Self.rotate(low + size * part, by: turn)) { hits += 1 }
        } } }
        return Float(hits) / Float(counts[0] * counts[1] * counts[2])
    }

    private func seenShare(_ seen: Set<Int>, _ from: SIMD2<Float>, _ to: SIMD2<Float>) -> Float {
        guard !seen.isEmpty else { return 0 }
        let size = to - from
        let nu = min(max(Int(size.x / Self.cover), 1), 24), nv = min(max(Int(size.y / Self.cover), 1), 24)
        var hits = 0
        for a in 0..<nu { for b in 0..<nv {
            let u = from.x + size.x * (Float(a) + 0.5) / Float(nu), v = from.y + size.y * (Float(b) + 0.5) / Float(nv)
            let key = (Int((u / Self.cover).rounded(.down)) + 5000) * 10_000 + Int((v / Self.cover).rounded(.down)) + 5000
            if seen.contains(key) { hits += 1 }
        } }
        return Float(hits) / Float(nu * nv)
    }

    /// An opening that shows what lies beyond, though nobody went through it.
    private struct Barrier { var low: SIMD2<Float>; var high: SIMD2<Float> }

    /// Openings by axis and plane. A niche is no barrier: its back wall can be seen.
    private func barriers() -> [[Int: [Barrier]]] {
        let path = cloud.path.map { Self.rotate($0, by: -turn) }
        var result: [[Int: [Barrier]]] = [[:], [:], [:]]
        for axis in [0, 2] {
            let u = (axis + 1) % 3, v = (axis + 2) % 3
            for (number, plane) in planes[axis].enumerated() {
                for side in 0..<2 where plane.seen[side].count > 150 {
                    let way: Float = side == 1 ? -1 : 1
                    for gap in Self.gaps(in: plane.seen[side]) {
                        let low = SIMD2(Float(gap.lowU), Float(gap.lowV)) * Self.cover, high = SIMD2(Float(gap.highU + 1), Float(gap.highV + 1)) * Self.cover
                        var air = 0, all = 0, backs = 0, front = 0
                        let near = planes[axis].filter { ($0.offset - plane.offset) * way > 0.06 && ($0.offset - plane.offset) * way < 1.2 }
                        for a in 1..<8 { for b in 1..<8 {
                            let place = low + (high - low) * SIMD2(Float(a) / 8, Float(b) / 8)
                            var point = SIMD3<Float>(repeating: 0)
                            point[u] = place.x
                            point[v] = place.y
                            all += 1
                            let isOpen = [Float(0.45), 0.6, 0.75].contains { far in
                                point[axis] = plane.offset + way * far
                                return cloud.isAir(Self.rotate(point, by: turn))
                            }
                            if isOpen { air += 1 }
                            // The end of a beam hides the wall too, but there is no air before it.
                            point[axis] = plane.offset - way * 0.1
                            if cloud.isAir(Self.rotate(point, by: turn)) { front += 1 }
                            let key = sideKey(point, axis)
                            if near.contains(where: { $0.seen[side].contains(key) }) { backs += 1 }
                        } }
                        guard air * 3 > all, backs * 2 < all, front * 2 > all else { continue }
                        let isWalked = zip(path, path.dropFirst()).contains { one, two in
                            guard (one[axis] - plane.offset) * (two[axis] - plane.offset) <= 0, one[axis] != two[axis] else { return false }
                            let place = one + (two - one) * ((plane.offset - one[axis]) / (two[axis] - one[axis]))
                            return place[u] > low.x - 0.1 && place[u] < high.x + 0.1 && place[v] > low.y - 0.1 && place[v] < high.y + 0.1
                        }
                        // In the grid every plane has moved up by one place.
                        if !isWalked { result[axis][number + 1, default: []].append(Barrier(low: low, high: high)) }
                    }
                }
            }
        }
        return result
    }

    /// Keeps the space the person walked through. What shows through a window or an open door
    /// is not measured well enough to draw; the opening itself stays, as an opening.
    private func keepVisited(_ cells: inout [SpaceModel.Cell], _ grid: [[Float]]) {
        let limits = grid.map { $0.count - 1 }, ny = limits[1], nz = limits[2]
        let closed = barriers()
        func place(_ value: Float, _ list: [Float]) -> Int { list.lastIndex { $0 <= value } ?? -1 }
        var queue: [[Int]] = [], reached = Set<Int>()
        func visit(_ cell: [Int]) {
            guard (0..<3).allSatisfy({ cell[$0] >= 0 && cell[$0] < limits[$0] }) else { return }
            let index = (cell[0] * ny + cell[1]) * nz + cell[2]
            if cells[index] == .air, reached.insert(index).inserted { queue.append(cell) }
        }
        for eye in cloud.path {
            let p = Self.rotate(eye, by: -turn)
            visit([place(p.x, grid[0]), place(p.y, grid[1]), place(p.z, grid[2])])
        }
        while let cell = queue.popLast() {
            for axis in 0..<3 {
                let u = (axis + 1) % 3, v = (axis + 2) % 3
                let middle = SIMD2((grid[u][cell[u]] + grid[u][cell[u] + 1]) / 2, (grid[v][cell[v]] + grid[v][cell[v] + 1]) / 2)
                for step in [-1, 1] {
                    let plane = step < 0 ? cell[axis] : cell[axis] + 1
                    let isClosed = closed[axis][plane]?.contains { gap in
                        middle.x > gap.low.x && middle.x < gap.high.x && middle.y > gap.low.y && middle.y < gap.high.y
                    } ?? false
                    guard !isClosed else { continue }
                    var next = cell
                    next[axis] += step
                    visit(next)
                }
            }
        }
        for index in cells.indices where cells[index] == .air && !reached.contains(index) { cells[index] = .solid }
    }

    /// Whatever hangs from the ceiling must have been seen from below or from a side.
    /// Corners under the ceiling that nobody looked into would otherwise pass for beams.
    private func dropUnproven(_ cells: inout [SpaceModel.Cell], _ grid: [[Float]]) {
        let nx = grid[0].count - 1, ny = grid[1].count - 1, nz = grid[2].count - 1
        func index(_ i: Int, _ j: Int, _ k: Int) -> Int { (i * ny + j) * nz + k }
        guard let ceiling = (0..<ny).last(where: { j in
            (0..<nx).contains { i in (0..<nz).contains { cells[index(i, j, $0)] == .air } }
        }) else { return }
        var bottoms = [Int?](repeating: nil, count: nx * nz)
        for i in 0..<nx { for k in 0..<nz {
            if let last = (0..<ny).last(where: { cells[index(i, $0, k)] == .air }), last < ceiling { bottoms[i * nz + k] = last + 1 }
        } }
        var visited = Set<Int>()
        for start in bottoms.indices where bottoms[start] != nil && !visited.contains(start) {
            var region = [start], queue = [start]
            visited.insert(start)
            while let here = queue.popLast() {
                let i = here / nz, k = here % nz
                for (a, b) in [(i - 1, k), (i + 1, k), (i, k - 1), (i, k + 1)] where (0..<nx).contains(a) && (0..<nz).contains(b) {
                    let next = a * nz + b
                    if bottoms[next] == bottoms[start], visited.insert(next).inserted {
                        region.append(next)
                        queue.append(next)
                    }
                }
            }
            var exposed: Float = 0, proven: Float = 0
            func count(_ axis: Int, _ plane: Int, _ side: Int, _ i: Int, _ j: Int, _ k: Int) {
                let cell = [i, j, k], u = (axis + 1) % 3, v = (axis + 2) % 3
                guard plane >= 1, plane - 1 < planes[axis].count else { return }
                let from = SIMD2(grid[u][cell[u]], grid[v][cell[v]]), to = SIMD2(grid[u][cell[u] + 1], grid[v][cell[v] + 1])
                let area = (to.x - from.x) * (to.y - from.y)
                exposed += area
                proven += area * seenShare(planes[axis][plane - 1].seen[side], from, to)
            }
            for place in region {
                let i = place / nz, k = place % nz, bottom = bottoms[place] ?? 0
                count(1, bottom, 0, i, bottom, k)
                for j in bottom...ceiling {
                    if i > 0, cells[index(i - 1, j, k)] == .air { count(0, i, 0, i, j, k) }
                    if i + 1 < nx, cells[index(i + 1, j, k)] == .air { count(0, i + 1, 1, i, j, k) }
                    if k > 0, cells[index(i, j, k - 1)] == .air { count(2, k, 0, i, j, k) }
                    if k + 1 < nz, cells[index(i, j, k + 1)] == .air { count(2, k + 1, 1, i, j, k) }
                }
            }
            guard proven < 0.2 * exposed else { continue }
            for place in region { for j in (bottoms[place] ?? 0)...ceiling { cells[index(place / nz, j, place % nz)] = .air } }
        }
    }

    /// Openings nobody went through, as doors and windows for the drawing. The seen part of a
    /// wall stops about three centimetres before every edge.
    private func holes() -> [SpaceModel.Hole] {
        let closed = barriers()
        var result: [SpaceModel.Hole] = []
        for axis in [0, 2] {
            for (number, gaps) in closed[axis] {
                let plane = Double(planes[axis][number - 1].offset)
                for gap in gaps {
                    let exact = trueEdges(gap, axis: axis, plane: planes[axis][number - 1])
                    let low = SIMD2(Double(exact.low.x), Double(exact.low.y)), high = SIMD2(Double(exact.high.x), Double(exact.high.y))
                    // On an x wall the first side is the height and the second runs along; on a z wall the reverse.
                    result.append(axis == 0
                        ? SpaceModel.Hole(axis: .x, plane: plane, from: low.y, to: high.y, bottom: low.x, top: high.x)
                        : SpaceModel.Hole(axis: .z, plane: plane, from: low.x, to: high.x, bottom: low.y, top: high.y))
                }
            }
        }
        return result
    }

    /// The wall was last seen a little outside an edge, and light went through a little
    /// inside it. The edge lies halfway.
    private func trueEdges(_ gap: Barrier, axis: Int, plane: Plane) -> Barrier {
        let u = (axis + 1) % 3, v = (axis + 2) % 3, step: Float = 0.02
        let way: Float = plane.seen[1].count > plane.seen[0].count ? -1 : 1
        func isOpen(_ a: Float, _ b: Float) -> Bool {
            var point = SIMD3<Float>(repeating: 0)
            point[u] = a
            point[v] = b
            return [Float(0.05), 0.09].contains { far in
                point[axis] = plane.offset + way * far
                return cloud.isAir(Self.rotate(point, by: turn))
            }
        }
        /// Share of a line across the opening, parallel to one of its edges, that is open.
        func share(_ value: Float, alongV: Bool) -> Float {
            let from = alongV ? gap.low.y : gap.low.x, size = alongV ? gap.high.y - gap.low.y : gap.high.x - gap.low.x
            var open = 0
            for part in 2..<9 {
                let other = from + size * Float(part) / 10
                if alongV ? isOpen(value, other) : isOpen(other, value) { open += 1 }
            }
            return Float(open) / 7
        }
        func edge(_ start: Float, _ direction: Float, alongV: Bool) -> Float {
            for count in 0..<12 {
                let place = start + direction * step * Float(count)
                if share(place, alongV: alongV) >= 0.5 { return (start + place) / 2 }
            }
            return start + direction * 0.03
        }
        return Barrier(low: SIMD2(edge(gap.low.x, 1, alongV: true), edge(gap.low.y, 1, alongV: false)),
                       high: SIMD2(edge(gap.high.x, -1, alongV: true), edge(gap.high.y, -1, alongV: false)))
    }

    /// Things on the floor, like things under the ceiling, must have been seen to exist.
    private func dropUnprovenLow(_ cells: inout [SpaceModel.Cell], _ grid: [[Float]]) {
        let limits = grid.map { $0.count - 1 }, ny = limits[1], nz = limits[2]
        func index(_ cell: [Int]) -> Int { (cell[0] * ny + cell[1]) * nz + cell[2] }
        var visited = Set<Int>()
        for i in 0..<limits[0] { for j in 0..<ny { for k in 0..<nz {
            guard cells[index([i, j, k])] == .low, visited.insert(index([i, j, k])).inserted else { continue }
            var region = [[i, j, k]], queue = region
            var exposed: Float = 0, proven: Float = 0
            while let cell = queue.popLast() {
                for axis in 0..<3 {
                    let u = (axis + 1) % 3, v = (axis + 2) % 3
                    for step in [-1, 1] {
                        var next = cell
                        next[axis] += step
                        guard next[axis] >= 0, next[axis] < limits[axis] else { continue }
                        if cells[index(next)] == .low {
                            if visited.insert(index(next)).inserted {
                                region.append(next)
                                queue.append(next)
                            }
                        } else if cells[index(next)] == .air {
                            let plane = step < 0 ? cell[axis] : cell[axis] + 1
                            guard plane >= 1, plane - 1 < planes[axis].count else { continue }
                            let from = SIMD2(grid[u][cell[u]], grid[v][cell[v]]), to = SIMD2(grid[u][cell[u] + 1], grid[v][cell[v] + 1])
                            let area = (to.x - from.x) * (to.y - from.y)
                            exposed += area
                            proven += area * seenShare(planes[axis][plane - 1].seen[step < 0 ? 0 : 1], from, to)
                        }
                    }
                }
            }
            if proven < 0.2 * exposed { for cell in region { cells[index(cell)] = .air } }
        } } }
    }

    private static func pieces(_ cells: Set<Int>) -> [[Int]] {
        var left = cells, result: [[Int]] = []
        while let start = left.popFirst() {
            var piece = [start], queue = [start]
            while let here = queue.popLast() {
                for next in [here - 10_000, here + 10_000, here - 1, here + 1] where left.remove(next) != nil {
                    piece.append(next)
                    queue.append(next)
                }
            }
            result.append(piece)
        }
        return result
    }

    /// Solid boxes with air above them, down to the floor, are furniture or low parts.
    private func markLow(_ cells: inout [SpaceModel.Cell], _ grid: [[Float]]) {
        let nx = grid[0].count - 1, ny = grid[1].count - 1, nz = grid[2].count - 1
        for i in 0..<nx { for k in 0..<nz {
            guard let top = (0..<ny).last(where: { cells[(i * ny + $0) * nz + k] == .air }) else { continue }
            for j in 1..<max(top, 1) where cells[(i * ny + j) * nz + k] == .solid { cells[(i * ny + j) * nz + k] = .low }
        } }
    }
}

extension SpaceModel {
    /// Planes that separate nothing (a table top, a dropped window) would only add clutter.
    mutating func removeUnusedPlanes() {
        for axis in Axis.allCases {
            var index = 1
            while index < planes(axis).count - 1 {
                if differs(axis, index) { index += 1 } else { drop(axis, index) }
            }
        }
    }

    private func cell(_ i: Int, _ j: Int, _ k: Int) -> Cell { cells[(i * size.1 + j) * size.2 + k] }

    private func differs(_ axis: Axis, _ plane: Int) -> Bool {
        let (nx, ny, nz) = size
        switch axis {
        case .x: return (0..<ny).contains { j in (0..<nz).contains { cell(plane - 1, j, $0) != cell(plane, j, $0) } }
        case .y: return (0..<nx).contains { i in (0..<nz).contains { cell(i, plane - 1, $0) != cell(i, plane, $0) } }
        case .z: return (0..<nx).contains { i in (0..<ny).contains { cell(i, $0, plane - 1) != cell(i, $0, plane) } }
        }
    }

    private mutating func drop(_ axis: Axis, _ plane: Int) {
        let (nx, ny, nz) = size
        var next: [Cell] = []
        for i in 0..<nx where !(axis == .x && i == plane) {
            for j in 0..<ny where !(axis == .y && j == plane) {
                for k in 0..<nz where !(axis == .z && k == plane) { next.append(cell(i, j, k)) }
            }
        }
        cells = next
        switch axis {
        case .x:
            xs.remove(at: plane)
            leanX.remove(at: plane)
        case .y: ys.remove(at: plane)
        case .z:
            zs.remove(at: plane)
            leanZ.remove(at: plane)
        }
    }

    /// Distance from a point to the nearest inner surface.
    func distance(to point: SIMD3<Double>, limit: Double = 0.1) -> Double {
        let (nx, ny, nz) = size
        let lists = [xs, ys, zs]
        var best = limit
        for axis in 0..<3 {
            for (plane, offset) in lists[axis].enumerated() where abs(offset - point[axis]) < best {
                guard plane > 0, plane < lists[axis].count - 1 else { continue }
                // Is there really a surface at this spot of the plane, or within 3 cm of it?
                let u = (axis + 1) % 3, v = (axis + 2) % 3
                let real = [(0.0, 0.0), (0.03, 0), (-0.03, 0), (0, 0.03), (0, -0.03)].contains { shift in
                    guard let a = lists[u].lastIndex(where: { $0 <= point[u] + shift.0 }),
                          let b = lists[v].lastIndex(where: { $0 <= point[v] + shift.1 }) else { return false }
                    var one = [0, 0, 0], two = [0, 0, 0]
                    one[axis] = plane - 1; one[u] = a; one[v] = b
                    two[axis] = plane; two[u] = a; two[v] = b
                    guard one[0] < nx, one[1] < ny, one[2] < nz, two[0] < nx, two[1] < ny, two[2] < nz else { return false }
                    return cell(one[0], one[1], one[2]) != cell(two[0], two[1], two[2])
                }
                if real { best = abs(offset - point[axis]) }
            }
        }
        return best
    }
}

/// The measured points themselves, in millimetres, kept small for storing and drawing.
struct SpaceDots: Codable, Equatable {
    var x: [Int16] = []
    var y: [Int16] = []
    var z: [Int16] = []

    init(_ points: [SIMD3<Float>], most: Int = 80_000) {
        for index in stride(from: 0, to: points.count, by: max(points.count / most, 1)) {
            let point = points[index] * 1000
            guard point.max() < 32_000, point.min() > -32_000 else { continue }
            x.append(Int16(point.x))
            y.append(Int16(point.y))
            z.append(Int16(point.z))
        }
    }

    /// Six bytes for every point.
    var data: Data { [x, y, z].reduce(into: Data()) { all, list in list.withUnsafeBytes { all.append(contentsOf: $0) } } }

    init(data: Data) {
        let numbers = data.withUnsafeBytes { bytes in
            (0..<bytes.count / 2).map { bytes.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self) }
        }
        let count = numbers.count / 3
        x = Array(numbers[0..<count])
        y = Array(numbers[count..<2 * count])
        z = Array(numbers[2 * count..<3 * count])
    }

    func point(_ index: Int) -> SIMD3<Double> {
        SIMD3(Double(x[index]), Double(y[index]), Double(z[index])) / 1000
    }

    /// Share of points within 2 cm of the model.
    func agreement(with model: SpaceModel) -> Double {
        var near = 0, all = 0
        for index in stride(from: 0, to: x.count, by: max(x.count / 6000, 1)) {
            all += 1
            if model.distance(to: point(index)) <= 0.02 { near += 1 }
        }
        return all > 0 ? Double(near) / Double(all) : 0
    }

    /// Points close to a horizontal cut, as places on the plan.
    func slice(level: Double, half: Double = 0.04) -> [PlanPoint] {
        x.indices.compactMap { abs(Double(y[$0]) / 1000 - level) < half ? PlanPoint(x: Double(x[$0]) / 1000, y: Double(z[$0]) / 1000) : nil }
    }

    /// Points close to an upright cut, as places on the section drawing.
    func slice(across axis: SpaceModel.Axis, at value: Double, half: Double = 0.06) -> [PlanPoint] {
        x.indices.compactMap { index in
            let p = point(index)
            return axis == .x
                ? (abs(p.x - value) < half ? PlanPoint(x: p.z, y: -p.y) : nil)
                : (abs(p.z - value) < half ? PlanPoint(x: p.x, y: -p.y) : nil)
        }
    }
}
