import Foundation

/// A picture taken while walking, with the camera's place in the room.
struct WalkFrame: Codable, Equatable {
    var file: String
    /// Camera axes in the room: x right, y up, z backwards, all for the picture as stored.
    var axisX: SIMD3<Float>
    var axisY: SIMD3<Float>
    var axisZ: SIMD3<Float>
    var position: SIMD3<Float>
    var focalX: Float
    var focalY: Float
    /// Counted from the middle of the first pixel.
    var centreX: Float
    var centreY: Float
    var width: Int
    var height: Int

    var forward: SIMD3<Float> { -axisZ }
}

/// Picks pictures out of the camera's sixty a second: close enough together to belong to
/// each other, far enough apart to show something new, and sharp.
struct WalkPicker {
    enum Choice: Equatable { case wait, take, tooFast }

    static let way: Float = 0.25
    static let turn: Float = 14 * .pi / 180

    private var last: (position: SIMD3<Float>, forward: SIMD3<Float>)?

    /// `blur` in pixels of the stored picture.
    mutating func offer(position: SIMD3<Float>, forward: SIMD3<Float>, blur: Float) -> Choice {
        guard let last else {
            guard blur < 2 else { return .wait }
            self.last = (position, forward)
            return .take
        }
        let moved = Vector.length(position - last.position) / Self.way
        let turned = acos(min(max(Vector.dot(forward, last.forward), -1), 1)) / Self.turn
        let news = max(moved, turned) + min(moved, turned) * 0.5
        // The longer it takes, the less choosy: a slightly soft picture beats a gap.
        let allowed: Float = news < 0.7 ? 0 : news < 1 ? 1 : news < 1.6 ? 2 : news < 2.4 ? 4 : 7
        guard blur < allowed else { return news > 2.4 ? .tooFast : .wait }
        self.last = (position, forward)
        return .take
    }
}

/// Knows for every place of the way in which directions somebody has looked there.
struct WalkCoverage {
    enum Side: String, CaseIterable { case ahead, left, right, behind, up, down }

    private static let near: Float = 1.1
    private var seen: [(position: SIMD3<Float>, forward: SIMD3<Float>)] = []

    var path: [SIMD3<Float>] { seen.map(\.position) }

    mutating func add(position: SIMD3<Float>, forward: SIMD3<Float>) { seen.append((position, forward)) }

    /// Sides not looked at yet around `position`, as somebody sees them who looks along `heading`.
    func missing(at position: SIMD3<Float>, heading: SIMD3<Float>) -> [Side] {
        let ahead = atan2(heading.x, -heading.z)
        var found: Set<Side> = []
        for one in seen {
            let way = one.position - position
            guard Vector.length(SIMD3(way.x, 0, way.z)) < Self.near, abs(way.y) < 1.2 else { continue }
            let rise = asin(min(max(one.forward.y, -1), 1)) * 180 / .pi
            if rise > 22 { found.insert(.up) }
            if rise < -22 { found.insert(.down) }
            guard abs(rise) < 40 else { continue }
            var turn = (atan2(one.forward.x, -one.forward.z) - ahead) * 180 / .pi
            turn -= (turn / 360).rounded() * 360
            // A picture shows about 27 degrees to either side of its middle.
            if abs(turn) < 40 { found.insert(.ahead) }
            if abs(turn) > 140 { found.insert(.behind) }
            if turn > 50, turn < 130 { found.insert(.right) }
            if turn < -50, turn > -130 { found.insert(.left) }
        }
        return Side.allCases.filter { !found.contains($0) }
    }

    /// Share of the way where nothing is missing.
    var share: Float {
        guard !seen.isEmpty else { return 0 }
        let step = max(seen.count / 60, 1), places = stride(from: 0, to: seen.count, by: step)
        let good = places.reduce(Float(0)) { sum, index in
            let flat = SIMD3(seen[index].forward.x, 0, seen[index].forward.z)
            return sum + 1 - Float(missing(at: seen[index].position, heading: flat).count) / 6
        }
        return good / Float(places.underestimatedCount)
    }
}

/// Coloured points on all surfaces, evenly spread. From them the splats start to grow.
struct SeedCloud {
    private struct Spot { var place: SIMD3<Float>, colour: SIMD3<Float>, count: Float }

    private(set) var size: Float = 0.025
    private let most: Int
    private var spots: [SIMD3<Int32>: Spot] = [:]

    init(most: Int = 400_000) { self.most = most }

    var count: Int { spots.count }

    /// `colour` gets the place on the picture, from 0 to 1 both ways.
    mutating func add(_ frame: DepthFrame, step: Int = 3, colour: (Float, Float) -> SIMD3<Float>) {
        for row in stride(from: step / 2, to: frame.height, by: step) { for column in stride(from: step / 2, to: frame.width, by: step) {
            let index = row * frame.width + column, far = frame.depth[index]
            guard frame.confidence[index] >= 2, far > 0.2, far < 5 else { continue }
            let x = (Float(column) - frame.centreX) / frame.focalX * far, y = -(Float(row) - frame.centreY) / frame.focalY * far
            let place = frame.position + frame.axisX * x + frame.axisY * y - frame.axisZ * far
            put(Spot(place: place, colour: colour((Float(column) + 0.5) / Float(frame.width), (Float(row) + 0.5) / Float(frame.height)), count: 1))
        } }
        while spots.count > most { coarsen() }
    }

    /// Points as one picture saw them, moved to where that picture is now known to have been taken.
    mutating func add(_ points: WalkPoints, from frame: WalkFrame) {
        for (place, colour) in zip(points.places, points.colours) {
            let there = frame.position + frame.axisX * place.x + frame.axisY * place.y + frame.axisZ * place.z
            put(Spot(place: there, colour: colour, count: 1))
        }
        while spots.count > most { coarsen() }
    }

    private mutating func put(_ spot: Spot) {
        let key = SIMD3<Int32>((spot.place / size).rounded(.down))
        guard var old = spots[key] else { spots[key] = spot; return }
        // Far looks at a spot must not wash out what is already well known.
        guard old.count < 60 else { return }
        let sum = old.count + spot.count
        old.place += (spot.place - old.place) * (spot.count / sum)
        old.colour += (spot.colour - old.colour) * (spot.count / sum)
        old.count = sum
        spots[key] = old
    }

    private mutating func coarsen() {
        let old = spots.values
        size *= 1.25
        spots = [:]
        for spot in old { put(spot) }
    }

    /// Points inside `area`; at most `most` of them, taken evenly.
    func points(in area: WalkArea? = nil, margin: Float = 0, most: Int = .max) -> [(place: SIMD3<Float>, colour: SIMD3<Float>)] {
        // Dictionaries have no order; the same walk should give the same result.
        let all = spots.filter { $0.value.count > 1 && (area?.contains($0.value.place, margin: margin) ?? true) }.sorted {
            ($0.key.x, $0.key.y, $0.key.z) < ($1.key.x, $1.key.y, $1.key.z)
        }
        let step = max(Double(all.count) / Double(max(most, 1)), 1)
        return stride(from: 0, to: Double(all.count), by: step).map { let spot = all[min(Int($0), all.count - 1)].value; return (spot.place, spot.colour) }
    }
}

/// What the depth sensor saw together with one picture, as the camera sees it. Kept apart
/// from the room, because the phone corrects its idea of earlier places while one walks on.
struct WalkPoints: Equatable {
    var places: [SIMD3<Float>] = []
    var colours: [SIMD3<Float>] = []

    init() {}

    init(_ frame: DepthFrame, step: Int = 3, colour: (Float, Float) -> SIMD3<Float>) {
        for row in stride(from: step / 2, to: frame.height, by: step) { for column in stride(from: step / 2, to: frame.width, by: step) {
            let index = row * frame.width + column, far = frame.depth[index]
            guard frame.confidence[index] >= 2, far > 0.2, far < 5 else { continue }
            places.append(SIMD3((Float(column) - frame.centreX) / frame.focalX * far, -(Float(row) - frame.centreY) / frame.focalY * far, -far))
            colours.append(colour((Float(column) + 0.5) / Float(frame.width), (Float(row) + 0.5) / Float(frame.height)))
        } }
    }

    /// Millimetres and bytes: nine bytes a point.
    var data: Data {
        var data = Data(capacity: places.count * 9)
        for (place, colour) in zip(places, colours) {
            for axis in 0..<3 {
                let value = UInt16(bitPattern: Int16(min(max((place[axis] * 1000).rounded(), -32_767), 32_767)))
                data.append(UInt8(value & 255))
                data.append(UInt8(value >> 8))
            }
            for part in 0..<3 { data.append(UInt8(min(max(colour[part], 0), 1) * 255 + 0.5)) }
        }
        return data
    }

    init(data: Data) {
        let bytes = [UInt8](data)
        for at in stride(from: 0, to: bytes.count - 8, by: 9) {
            var place = SIMD3<Float>(repeating: 0)
            for axis in 0..<3 { place[axis] = Float(Int16(bitPattern: UInt16(bytes[at + axis * 2]) | UInt16(bytes[at + axis * 2 + 1]) << 8)) / 1000 }
            places.append(place)
            colours.append(SIMD3(Float(bytes[at + 6]), Float(bytes[at + 7]), Float(bytes[at + 8])) / 255)
        }
    }
}

/// Part of the ground plan. Open towards the outside, so that together all areas cover everything.
struct WalkArea: Equatable, Codable {
    var lowX = -Float.greatestFiniteMagnitude
    var highX = Float.greatestFiniteMagnitude
    var lowZ = -Float.greatestFiniteMagnitude
    var highZ = Float.greatestFiniteMagnitude

    func contains(_ place: SIMD3<Float>, margin: Float = 0) -> Bool {
        place.x >= lowX - margin && place.x < highX + margin && place.z >= lowZ - margin && place.z < highZ + margin
    }

    /// A phone can hold only so many splats at a time. A home is therefore worked on in
    /// parts about as large as a room, each as finely as a single room would be.
    static func parts(of path: [SIMD3<Float>], size: Float = 7, frames: Int = 380) -> [WalkArea] {
        split(WalkArea(), path, size, frames)
    }

    private static func split(_ area: WalkArea, _ path: [SIMD3<Float>], _ size: Float, _ frames: Int) -> [WalkArea] {
        let inside = path.filter { area.contains($0) }
        guard inside.count >= 60 else { return [area] }
        let xs = inside.map(\.x).sorted(), zs = inside.map(\.z).sorted()
        let wide = xs[xs.count - 1] - xs[0], deep = zs[zs.count - 1] - zs[0]
        guard max(wide, deep) > size || (inside.count > frames && max(wide, deep) > 2.5) else { return [area] }
        var one = area, two = area
        if wide > deep {
            let cut = xs[xs.count / 2]
            (one.highX, two.lowX) = (cut, cut)
        } else {
            let cut = zs[zs.count / 2]
            (one.highZ, two.lowZ) = (cut, cut)
        }
        return split(one, path, size, frames) + split(two, path, size, frames)
    }
}

/// Files that the trainer reads: `transforms.json` and `points3D.ply` beside the pictures.
enum WalkDataset {
    static func transforms(_ frames: [WalkFrame], folder: String = "") throws -> Data {
        struct Page: Encodable {
            struct Frame: Encodable {
                var file_path: String, transform_matrix: [[Float]], fl_x: Float, fl_y: Float, cx: Float, cy: Float, w: Int, h: Int
            }
            var camera_model = "PINHOLE", ply_file_path = "points3D.ply", frames: [Frame]
        }
        let list = frames.map { frame -> Page.Frame in
            var rows: [[Float]] = []
            for row in 0..<3 { rows.append([frame.axisX[row], frame.axisY[row], frame.axisZ[row], frame.position[row]]) }
            rows.append([0, 0, 0, 1])
            // The trainer counts from the corner of the first pixel, the camera from its middle.
            return Page.Frame(file_path: folder + frame.file, transform_matrix: rows, fl_x: frame.focalX, fl_y: frame.focalY,
                              cx: frame.centreX + 0.5, cy: frame.centreY + 0.5, w: frame.width, h: frame.height)
        }
        return try JSONEncoder().encode(Page(frames: list))
    }

    static func ply(_ points: [(place: SIMD3<Float>, colour: SIMD3<Float>)]) -> Data {
        var data = Data("""
        ply\nformat binary_little_endian 1.0\nelement vertex \(points.count)\nproperty float x\nproperty float y\nproperty float z
        property uchar red\nproperty uchar green\nproperty uchar blue\nend_header\n
        """.utf8)
        data.reserveCapacity(data.count + points.count * 15)
        for point in points {
            for axis in 0..<3 { withUnsafeBytes(of: point.place[axis].bitPattern.littleEndian) { data.append(contentsOf: $0) } }
            for part in 0..<3 { data.append(UInt8(min(max(point.colour[part], 0), 1) * 255 + 0.5)) }
        }
        return data
    }
}

/// Finished splats: soft coloured spots that together look like the place from everywhere.
struct SplatCloud {
    struct Splat {
        var place: SIMD3<Float>
        /// Natural logarithm of the size along each own axis, in metres.
        var size: SIMD3<Float>
        /// x, y, z, w.
        var turn: SIMD4<Float>
        /// Before the usual S-curve.
        var opacity: Float
        var colour: SIMD3<Float>
        /// How the colour changes with the direction one looks from: for each of 0, 3, 8… terms red, green, blue.
        var shine: [Float]
    }

    enum Failure: Error { case unreadable }

    var splats: [Splat] = []

    init() {}

    /// The usual `.ply` of splat programs, floats only.
    init(ply: Data) throws {
        guard let end = ply.range(of: Data("end_header\n".utf8)), let header = String(data: ply[ply.startIndex..<end.lowerBound], encoding: .ascii),
              header.hasPrefix("ply"), header.contains("binary_little_endian") else { throw Failure.unreadable }
        var names: [String] = [], count = 0
        for line in header.split(separator: "\n") {
            let words = line.split(separator: " ")
            if words.count == 3, words[0] == "element", words[1] == "vertex" { count = Int(words[2]) ?? 0 }
            if words.first == "property" {
                guard words.count == 3, words[1] == "float" else { throw Failure.unreadable }
                names.append(String(words[2]))
            }
        }
        var column: [String: Int] = [:]
        for (index, name) in names.enumerated() { column[name] = index }
        func at(_ name: String) throws -> Int {
            guard let index = column[name] else { throw Failure.unreadable }
            return index
        }
        let place = try ["x", "y", "z"].map(at), size = try ["scale_0", "scale_1", "scale_2"].map(at), turn = try ["rot_1", "rot_2", "rot_3", "rot_0"].map(at)
        let colour = try ["f_dc_0", "f_dc_1", "f_dc_2"].map(at), opacity = try at("opacity")
        let rest = names.filter { $0.hasPrefix("f_rest_") }.count / 3
        let shine = try (0..<rest).flatMap { term in try (0..<3).map { try at("f_rest_\($0 * rest + term)") } }
        let body = ply[end.upperBound...], wide = names.count
        guard count >= 0, body.count >= count * wide * 4 else { throw Failure.unreadable }
        splats.reserveCapacity(count)
        body.withUnsafeBytes { raw in
            func value(_ row: Int, _ column: Int) -> Float {
                Float(bitPattern: UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: (row * wide + column) * 4, as: UInt32.self)))
            }
            for row in 0..<count {
                let splat = Splat(
                    place: SIMD3(value(row, place[0]), value(row, place[1]), value(row, place[2])),
                    size: SIMD3(value(row, size[0]), value(row, size[1]), value(row, size[2])),
                    turn: SIMD4(value(row, turn[0]), value(row, turn[1]), value(row, turn[2]), value(row, turn[3])),
                    opacity: value(row, opacity), colour: SIMD3(value(row, colour[0]), value(row, colour[1]), value(row, colour[2])),
                    shine: shine.map { value(row, $0) })
                guard splat.place.x.isFinite, splat.place.y.isFinite, splat.place.z.isFinite, splat.size.sum().isFinite, splat.opacity.isFinite else { continue }
                splats.append(splat)
            }
        }
    }

    /// Leaves out what belongs to another part, what nobody sees, and fog far from where anybody walked.
    mutating func keep(_ area: WalkArea, near path: [SIMD3<Float>]) {
        let xs = path.map(\.x), zs = path.map(\.z), far: Float = 14
        let low = SIMD2((xs.min() ?? 0) - far, (zs.min() ?? 0) - far), high = SIMD2((xs.max() ?? 0) + far, (zs.max() ?? 0) + far)
        splats.removeAll { splat in
            let place = splat.place
            return !area.contains(place) || splat.opacity < -3.9 || splat.size.max() > 1.1
                || place.x < low.x || place.x > high.x || place.z < low.y || place.z > high.y
        }
    }

    /// The `.spz` format, a tenth of the size of `.ply`. `deflate` packs without any header.
    func spz(deflate: (Data) throws -> Data) throws -> Data {
        let terms = (splats.first?.shine.count ?? 0) / 3, degree = terms >= 15 ? 3 : terms >= 8 ? 2 : terms >= 3 ? 1 : 0, used = [0, 3, 8, 15][degree]
        var data = Data()
        func put(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func byte(_ value: Float) -> UInt8 { UInt8(min(max(value.isFinite ? value.rounded() : 0, 0), 255)) }
        put(0x5053_474e); put(2); put(UInt32(splats.count))
        data.append(contentsOf: [UInt8(degree), 12, 0, 0])
        data.reserveCapacity(16 + splats.count * (19 + used * 3))
        for splat in splats { for axis in 0..<3 {
            let fixed = Int32(min(max((splat.place[axis] * 4096).rounded(), -8_388_607), 8_388_607)), bits = UInt32(bitPattern: fixed)
            data.append(contentsOf: [UInt8(bits & 255), UInt8(bits >> 8 & 255), UInt8(bits >> 16 & 255)])
        } }
        for splat in splats { data.append(byte(255 / (1 + exp(-splat.opacity)))) }
        for splat in splats { for part in 0..<3 { data.append(byte(splat.colour[part] * 0.15 * 255 + 127.5)) } }
        for splat in splats { for axis in 0..<3 { data.append(byte((splat.size[axis] + 10) * 16)) } }
        for splat in splats {
            let long = (splat.turn * splat.turn).sum().squareRoot(), sign: Float = splat.turn.w < 0 ? -1 : 1
            let turn = long > 1e-6 ? splat.turn * (sign / long) : SIMD4(0, 0, 0, 1)
            for axis in 0..<3 { data.append(byte(turn[axis] * 127.5 + 127.5)) }
        }
        for splat in splats { for term in 0..<used {
            // Coarser steps for what matters less make a smaller file.
            let step: Float = term < 3 ? 8 : 16
            for part in 0..<3 {
                let value = (splat.shine[term * 3 + part] * 128).rounded() + 128
                data.append(byte(((value + step / 2) / step).rounded(.down) * step))
            }
        } }
        var file = Data([0x1f, 0x8b, 8, 0, 0, 0, 0, 0, 0, 255])
        file.append(try deflate(data))
        for value in [Self.checksum(data), UInt32(truncatingIfNeeded: data.count)] { withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) } }
        return file
    }

    private static let table: [UInt32] = (0..<256).map { (number: UInt32) -> UInt32 in
        (0..<8).reduce(number) { value, _ in value & 1 == 1 ? value >> 1 ^ 0xedb8_8320 : value >> 1 }
    }

    /// CRC-32, as gzip wants it.
    static func checksum(_ data: Data) -> UInt32 {
        ~data.reduce(UInt32.max) { sum, byte in sum >> 8 ^ table[Int((sum ^ UInt32(byte)) & 255)] }
    }
}

/// A home that was walked through, and what has been made of it so far.
struct Walk: Codable, Identifiable, Equatable {
    struct Part: Codable, Equatable {
        var area: WalkArea
        var pictures: Int
        /// Zero until it has been worked on.
        var splats = 0
    }

    var id = UUID()
    var name: String
    var createdAt = Date()
    var pictures: Int
    var width: Int
    var height: Int
    /// Places of the camera, x, y, z, one after the other.
    var path: [[Float]]
    var heading: Float
    var parts: [Part]
    var accent = "#f5c518"

    var isReady: Bool { !parts.isEmpty && parts.allSatisfy { $0.splats > 0 } }
    var splats: Int { parts.reduce(0) { $0 + $1.splats } }

    var length: Float {
        zip(path, path.dropFirst()).reduce(Float(0)) { sum, pair in
            let x = pair.1[0] - pair.0[0], z = pair.1[2] - pair.0[2]
            return sum + (x * x + z * z).squareRoot()
        }
    }

    /// `scene.js` of the website: finished parts only.
    func script() throws -> Data {
        struct Page: Encodable {
            struct Piece: Encodable { var name: String, x: Float, z: Float }
            var title: String, accent: String, path: [[Float]], heading: Float, start = 0, parts: [Piece]
        }
        let pieces = parts.enumerated().filter { $0.element.splats > 0 }.map { index, part -> Page.Piece in
            let inside = path.filter { part.area.contains(SIMD3($0[0], $0[1], $0[2])) }, count = Float(max(inside.count, 1))
            return Page.Piece(name: "\(index)", x: inside.reduce(0) { $0 + $1[0] } / count, z: inside.reduce(0) { $0 + $1[2] } / count)
        }
        return try Data("window.WALK=".utf8) + JSONEncoder().encode(Page(title: name, accent: accent, path: path, heading: heading, parts: pieces))
    }
}
