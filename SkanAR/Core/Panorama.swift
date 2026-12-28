import Foundation

/// A colour picture in memory, four bytes for every pixel.
struct PixelImage {
    var width: Int
    var height: Int
    var bytes: [UInt8]
}

/// One photo of a round of photos taken on a spot, with the depth seen at the same moment.
struct PanoramaShot {
    /// Depth with its own pose: it is taken a moment before the photo.
    var depth: DepthFrame
    /// Axes of the photo's camera in the room, as in `DepthFrame`, and its place.
    var axisX: SIMD3<Float>
    var axisY: SIMD3<Float>
    var axisZ: SIMD3<Float>
    var position: SIMD3<Float>
    /// Lens of the colour photo, in its pixels.
    var focalX: Float
    var focalY: Float
    var centreX: Float
    var centreY: Float
    var width: Int
    var height: Int
}

/// A full round picture around `eye`, and how far everything in it is.
struct Panorama {
    var eye: SIMD3<Float>
    var picture: PixelImage
    /// Metres from the eye, `depthWidth` × half of that, same layout as the picture.
    var depthWidth: Int
    var depth: [Float]
    /// Share of the ball around the eye that at least one photo shows.
    var covered: Float
    /// Height of the floor in the room, when enough of it was seen.
    var floor: Float?
}

/// Sews photos into one round picture as if all had been taken from exactly one point.
///
/// A phone never turns on its own lens: it swings on an arm's length, and ordinary panoramas
/// break at the seams for that reason. Here the distance of every spot is known, so each
/// photo is first moved to where the single eye would have seen it.
enum PanoramaBuilder {
    static let depthWidth = 512

    /// Direction for a place on the round picture; the middle looks along minus z.
    @inline(__always) static func direction(_ u: Float, _ v: Float) -> SIMD3<Float> {
        let turn = (u - 0.5) * 2 * .pi, rise = (0.5 - v) * .pi
        return SIMD3(sin(turn) * cos(rise), sin(rise), -cos(turn) * cos(rise))
    }

    /// Place on the round picture, from 0 to 1 both ways.
    @inline(__always) static func place(_ way: SIMD3<Float>) -> (u: Float, v: Float) {
        let size = max(Vector.length(way), 1e-6)
        return (atan2(way.x, -way.z) / (2 * .pi) + 0.5, 0.5 - asin(min(max(way.y / size, -1), 1)) / .pi)
    }

    /// `load` hands out the photos one at a time, so that they never all sit in memory.
    /// `parts`: the picture is sewn in that many strips, each needing only its share of memory.
    static func build(
        _ originals: [PanoramaShot], width: Int, parts: Int = 1, align: Bool = true, progress: (Double) -> Void = { _ in }, load: (Int) -> PixelImage?
    ) -> Panorama? {
        guard originals.count >= 3 else { return nil }
        var shots = originals
        let eye = shots.reduce(SIMD3<Float>(repeating: 0)) { $0 + $1.position } / Float(shots.count)
        let depth = roundDepth(shots, eye: eye)
        var small: [SmallPhoto] = []
        for (index, shot) in shots.enumerated() {
            progress(0.25 * Double(index) / Double(shots.count))
            guard let photo = load(index), photo.width == shot.width, photo.height == shot.height else { return nil }
            small.append(SmallPhoto(photo))
        }
        if align { shots = PanoramaAlignment.align(shots, small, eye: eye, depth: depth) }
        progress(0.35)
        let gains = brightness(shots, small, eye: eye, depth: depth)
        small = []

        let height = width / 2, strip = (height + parts - 1) / parts
        var bytes = [UInt8](repeating: 0, count: width * height * 4), seen: Float = 0, all: Float = 0
        for part in 0..<parts {
            let rows = part * strip..<min((part + 1) * strip, height)
            // Red, green, blue and weight of every pixel, summed over the photos.
            var sums = [Float](repeating: 0, count: width * rows.count * 4)
            for (index, shot) in shots.enumerated() {
                progress(0.35 + 0.6 * (Double(part) + Double(index) / Double(shots.count)) / Double(parts))
                guard reaches(shot, rows, height: height), let photo = load(index), photo.width == shot.width, photo.height == shot.height else { continue }
                add(photo, shot, gain: gains[index], eye: eye, depth: depth, width: width, rows: rows, to: &sums)
            }
            for row in rows {
                // Rows near the poles are short in reality and must not count as much.
                let share = sin((Float(row) + 0.5) / Float(height) * .pi)
                for column in 0..<width {
                    let from = ((row - rows.lowerBound) * width + column) * 4, at = (row * width + column) * 4, weight = sums[from + 3]
                    all += share
                    guard weight > 0 else { continue }
                    seen += share
                    for colour in 0..<3 { bytes[at + colour] = UInt8(min(max(sums[from + colour] / weight, 0), 1).squareRoot() * 255 + 0.5) }
                    bytes[at + 3] = 255
                }
            }
        }
        fill(&bytes, width: width, height: height)
        progress(1)
        return Panorama(eye: eye, picture: PixelImage(width: width, height: height, bytes: bytes), depthWidth: depthWidth, depth: depth,
                        covered: seen / max(all, 1), floor: floor(under: eye, depth))
    }

    /// The usual height of what lies steeply below the eye.
    private static func floor(under eye: SIMD3<Float>, _ depth: [Float]) -> Float? {
        let height = depthWidth / 2
        var levels: [Float] = []
        for row in height * 5 / 6..<height * 15 / 16 { for column in 0..<depthWidth {
            let far = depth[row * depthWidth + column]
            levels.append(eye.y + direction(0, (Float(row) + 0.5) / Float(height)).y * far)
        } }
        levels.sort()
        let middle = levels[levels.count / 2]
        return (0.5...2.6).contains(eye.y - middle) ? middle : nil
    }

    /// Half of the angle that a photo covers from corner to corner.
    private static func reach(_ shot: PanoramaShot) -> Float {
        atan(SIMD2(Float(shot.width) / shot.focalX, Float(shot.height) / shot.focalY).length / 2)
    }

    private static func reaches(_ shot: PanoramaShot, _ rows: Range<Int>, height: Int) -> Bool {
        let rise = asin(min(max(-shot.axisZ.y, -1), 1)), span = reach(shot) + 0.35
        let top = (0.5 - Float(rows.lowerBound) / Float(height)) * .pi, bottom = (0.5 - Float(rows.upperBound) / Float(height)) * .pi
        return rise + span > bottom && rise - span < top
    }

    // MARK: Depth all round

    static func roundDepth(_ shots: [PanoramaShot], eye: SIMD3<Float>) -> [Float] {
        let width = depthWidth, height = width / 2, most = 9
        var samples = [Float](repeating: 0, count: width * height * most), counts = [Int](repeating: 0, count: width * height)
        for shot in shots {
            let frame = shot.depth
            for row in 0..<frame.height { for column in 0..<frame.width {
                let index = row * frame.width + column, far = frame.depth[index]
                guard frame.confidence[index] >= 1, far > 0.2, far < 5.5 else { continue }
                let x = (Float(column) - frame.centreX) / frame.focalX * far, y = -(Float(row) - frame.centreY) / frame.focalY * far
                let way = frame.position + frame.axisX * x + frame.axisY * y - frame.axisZ * far - eye
                let spot = place(way)
                let cell = min(Int(spot.v * Float(height)), height - 1) * width + Int(spot.u * Float(width)) % width
                // Once a cell is full, later readings replace earlier ones in turn.
                samples[cell * most + counts[cell] % most] = Vector.length(way)
                counts[cell] += 1
            } }
        }
        var depth = [Float](repeating: 0, count: width * height)
        for cell in depth.indices where counts[cell] > 0 {
            let some = samples[cell * most..<cell * most + min(counts[cell], most)].sorted()
            depth[cell] = some[some.count / 2]
        }
        return filled(depth, width: width, height: height)
    }

    /// Unknown places take over from their surroundings, coarse to fine.
    private static func filled(_ start: [Float], width: Int, height: Int) -> [Float] {
        guard width > 4, height > 2 else {
            let known = start.filter { $0 > 0 }, mean = known.isEmpty ? 3 : known.reduce(0, +) / Float(known.count)
            return start.map { $0 > 0 ? $0 : mean }
        }
        let w = width / 2, h = height / 2
        var small = [Float](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w {
            var sum: Float = 0, count: Float = 0
            for (a, b) in [(0, 0), (1, 0), (0, 1), (1, 1)] where start[(2 * y + b) * width + 2 * x + a] > 0 {
                sum += start[(2 * y + b) * width + 2 * x + a]
                count += 1
            }
            if count > 0 { small[y * w + x] = sum / count }
        } }
        let coarse = filled(small, width: w, height: h)
        var result = start
        for y in 0..<height { for x in 0..<width where start[y * width + x] == 0 {
            result[y * width + x] = sample(coarse, w, h, (Float(x) + 0.5) / Float(width), (Float(y) + 0.5) / Float(height))
        } }
        return result
    }

    /// Smooth reading from a round map; left and right edges meet.
    @inline(__always) static func sample(_ map: [Float], _ width: Int, _ height: Int, _ u: Float, _ v: Float) -> Float {
        map.withUnsafeBufferPointer { sample($0, width, height, u, v) }
    }

    @inline(__always) private static func sample(_ map: UnsafeBufferPointer<Float>, _ width: Int, _ height: Int, _ u: Float, _ v: Float) -> Float {
        let x = u * Float(width) - 0.5, y = min(max(v * Float(height) - 0.5, 0), Float(height - 1))
        let x0 = Int(x.rounded(.down)), y0 = Int(y), fx = x - Float(x0), fy = y - Float(y0), y1 = min(y0 + 1, height - 1)
        let a = (x0 + width) % width, b = (x0 + 1 + width) % width
        let top = map[y0 * width + a] * (1 - fx) + map[y0 * width + b] * fx
        let bottom = map[y1 * width + a] * (1 - fx) + map[y1 * width + b] * fx
        return top * (1 - fy) + bottom * fy
    }

    // MARK: Colour

    /// What is left of a view's worth when something stands in its way.
    static let hidden: Float = 0.002

    /// Where a point in the room lies on a photo, and how much that view is worth.
    @inline(__always)
    static func look(_ point: SIMD3<Float>, _ shot: PanoramaShot, _ depth: UnsafeBufferPointer<Float>) -> (x: Float, y: Float, worth: Float)? {
        let way = point - shot.position
        let far = -Vector.dot(way, shot.axisZ)
        guard far > 0.05 else { return nil }
        let x = Vector.dot(way, shot.axisX) / far, y = -Vector.dot(way, shot.axisY) / far
        let px = x * shot.focalX + shot.centreX, py = y * shot.focalY + shot.centreY
        guard px >= 1, py >= 1, px < Float(shot.width - 2), py < Float(shot.height - 2) else { return nil }
        // The middle of a photo is sharpest and least distorted. A high power lets one photo
        // win almost everywhere, so slight mismatches show as narrow seams, not as blur.
        let edge = min(1 - abs(px / Float(shot.width) * 2 - 1), 1 - abs(py / Float(shot.height) * 2 - 1))
        var worth = edge * edge
        worth = worth * worth * worth + 1e-7
        // Something nearer stands between this photo's lens and the point.
        let frame = shot.depth, own = point - frame.position, deep = -Vector.dot(own, frame.axisZ)
        if deep > 0.05 {
            let dx = Int(Vector.dot(own, frame.axisX) / deep * frame.focalX + frame.centreX)
            let dy = Int(-Vector.dot(own, frame.axisY) / deep * frame.focalY + frame.centreY)
            if dx >= 0, dy >= 0, dx < frame.width, dy < frame.height {
                let there = depth[dy * frame.width + dx]
                if there > 0.2, there < 5.5, abs(there - deep) > 0.06 + 0.07 * deep { worth *= hidden }
            }
        }
        return (px, py, worth)
    }

    private static func add(
        _ photo: PixelImage, _ shot: PanoramaShot, gain: SIMD3<Float>, eye: SIMD3<Float>, depth: [Float], width: Int, rows part: Range<Int>, to sums: inout [Float]
    ) {
        let height = width / 2, tile = 32
        // How far a pixel may lie from the middle of the photo at most.
        let limit = cos(min(reach(shot) + 0.35 + Float(tile) / Float(width) * 5, .pi))
        let ahead = -shot.axisZ
        let turns: [Float] = (0..<width).map { column in
            let u = (Float(column) + 0.5) / Float(width)
            return (u - 0.5) * 2 * Float.pi
        }
        let sines = turns.map { sin($0) }, cosines = turns.map { cos($0) }
        sums.withUnsafeMutableBufferPointer { sums in
            depth.withUnsafeBufferPointer { depth in
                photo.bytes.withUnsafeBufferPointer { bytes in
                    shot.depth.depth.withUnsafeBufferPointer { own in
                        let out = Shared(sums), linear = Self.linear
                        DispatchQueue.concurrentPerform(iterations: (part.count + tile - 1) / tile) { band in
                            let rows = part.lowerBound + band * tile..<min(part.lowerBound + (band + 1) * tile, part.upperBound)
                            for start in stride(from: 0, to: width, by: tile) {
                                let middle = direction((Float(start) + Float(tile) / 2) / Float(width), (Float(rows.lowerBound) + Float(tile) / 2) / Float(height))
                                guard Vector.dot(middle, ahead) > limit else { continue }
                                for row in rows {
                                  let v = (Float(row) + 0.5) / Float(height), level = sin((0.5 - v) * .pi), flat = cos((0.5 - v) * .pi)
                                  for column in start..<min(start + tile, width) {
                                    let u = (Float(column) + 0.5) / Float(width)
                                    let far = sample(depth, depthWidth, depthWidth / 2, u, v)
                                    guard let (x, y, worth) = look(eye + SIMD3(sines[column] * flat, level, -cosines[column] * flat) * far, shot, own) else { continue }
                                    let x0 = Int(x), y0 = Int(y), fx = x - Float(x0), fy = y - Float(y0)
                                    let a = (y0 * photo.width + x0) * 4, b = a + photo.width * 4, at = ((row - part.lowerBound) * width + column) * 4
                                    for part in 0..<3 {
                                        let top = linear[Int(bytes[a + part])] * (1 - fx) + linear[Int(bytes[a + part + 4])] * fx
                                        let bottom = linear[Int(bytes[b + part])] * (1 - fx) + linear[Int(bytes[b + part + 4])] * fx
                                        out.base[at + part] += (top * (1 - fy) + bottom * fy) * gain[part] * worth
                                    }
                                    out.base[at + 3] += worth
                                  }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    /// Bands never touch each other's rows, so they may write at the same time.
    private struct Shared: @unchecked Sendable {
        let base: UnsafeMutableBufferPointer<Float>
        init(_ base: UnsafeMutableBufferPointer<Float>) { self.base = base }
    }

    /// Light rather than screen values: only light may be averaged and multiplied.
    fileprivate static let linear: [Float] = (0..<256).map { let v = Float($0) / 255; return v * v }

    /// The camera brightens dark corners and darkens windows. Where photos overlap they
    /// show the same spots, and that tells how much each one has to be turned back.
    private static func brightness(_ shots: [PanoramaShot], _ photos: [SmallPhoto], eye: SIMD3<Float>, depth: [Float]) -> [SIMD3<Float>] {
        let width = 128, height = 64
        var light = [[SIMD3<Float>?]](repeating: [], count: shots.count)
        for (index, shot) in shots.enumerated() {
            var row = [SIMD3<Float>?](repeating: nil, count: width * height)
            let photo = photos[index]
            shot.depth.depth.withUnsafeBufferPointer { own in
                for y in 0..<height { for x in 0..<width {
                    let u = (Float(x) + 0.5) / Float(width), v = (Float(y) + 0.5) / Float(height)
                    let point = eye + direction(u, v) * sample(depth, depthWidth, depthWidth / 2, u, v)
                    guard let spot = look(point, shot, own), spot.worth > 1e-5 else { continue }
                    let mean = photo.mean(around: spot.x, spot.y)
                    // Burnt-out and black spots say nothing about brightness.
                    if mean.max() < 0.85, mean.min() > 0.004 { row[y * width + x] = mean }
                } }
            }
            light[index] = row
        }
        var gains = [SIMD3<Float>](repeating: SIMD3(repeating: 0), count: shots.count)
        // Pairs of photos with the usual difference of their light, as logarithms.
        var pairs: [(Int, Int, SIMD3<Float>, Float)] = []
        for a in shots.indices { for b in shots.indices where b > a {
            var parts: [[Float]] = [[], [], []]
            for cell in 0..<width * height {
                guard let one = light[a][cell], let two = light[b][cell] else { continue }
                for part in 0..<3 { parts[part].append(log(two[part] / one[part])) }
            }
            guard parts[0].count >= 12 else { continue }
            let middle = parts.map { $0.sorted()[$0.count / 2] }
            pairs.append((a, b, SIMD3(middle[0], middle[1], middle[2]), min(Float(parts[0].count), 200)))
        } }
        for _ in 0..<150 {
            var sum = [SIMD3<Float>](repeating: SIMD3(repeating: 0), count: shots.count), weight = [Float](repeating: 4, count: shots.count)
            for (a, b, difference, count) in pairs {
                sum[a] += (gains[b] + difference) * count
                sum[b] += (gains[a] - difference) * count
                weight[a] += count
                weight[b] += count
            }
            for index in gains.indices { gains[index] = sum[index] / weight[index] }
        }
        return gains.map { SIMD3(exp($0.x), exp($0.y), exp($0.z)) }
    }

    /// The few spots no photo shows, mostly under the feet, take the colours around them.
    private static func fill(_ bytes: inout [UInt8], width: Int, height: Int) {
        var row = 0
        while row < height {
            for column in 0..<width where bytes[(row * width + column) * 4 + 3] == 0 {
                // The nearest coloured pixel towards the horizon, softened by its neighbours.
                let step = row < height / 2 ? 1 : -1
                var near = row
                while near >= 0, near < height, bytes[(near * width + column) * 4 + 3] != 255 { near += step }
                guard near >= 0, near < height else { continue }
                var sum = SIMD3<Int>(repeating: 0), count = 0
                let spread = min(abs(near - row) * 2 + 1, width / 8)
                for part in -4...4 {
                    let at = (near * width + (column + part * spread / 4 + width) % width) * 4
                    guard bytes[at + 3] == 255 else { continue }
                    sum &+= SIMD3(Int(bytes[at]), Int(bytes[at + 1]), Int(bytes[at + 2]))
                    count += 1
                }
                let at = (row * width + column) * 4
                guard count > 0 else { continue }
                bytes[at] = UInt8(sum.x / count); bytes[at + 1] = UInt8(sum.y / count); bytes[at + 2] = UInt8(sum.z / count)
                bytes[at + 3] = 254
            }
            row += 1
        }
        for index in stride(from: 3, to: bytes.count, by: 4) { bytes[index] = 255 }
    }
}

/// A photo at a third of its size, as light.
struct SmallPhoto {
    static let step = 3
    let width: Int
    let height: Int
    private(set) var light: [SIMD3<Float>]

    init(_ photo: PixelImage) {
        let step = Self.step, w = photo.width / step, h = photo.height / step
        (width, height) = (w, h)
        light = [SIMD3<Float>](repeating: SIMD3(repeating: 0), count: w * h)
        let linear = PanoramaBuilder.linear
        photo.bytes.withUnsafeBufferPointer { bytes in
            for y in 0..<h { for x in 0..<w {
                var sum = SIMD3<Float>(repeating: 0)
                for b in 0..<step { for a in 0..<step {
                    let at = ((y * step + b) * photo.width + x * step + a) * 4
                    sum += SIMD3(linear[Int(bytes[at])], linear[Int(bytes[at + 1])], linear[Int(bytes[at + 2])])
                } }
                light[y * w + x] = sum / Float(step * step)
            } }
        }
    }

    /// `x` and `y` in pixels of the full photo.
    func mean(around x: Float, _ y: Float) -> SIMD3<Float> {
        let column = Int(x) / Self.step, row = Int(y) / Self.step
        var sum = SIMD3<Float>(repeating: 0), count: Float = 0
        for b in max(row - 2, 0)...min(max(row + 2, 0), height - 1) { for a in max(column - 2, 0)...min(max(column + 2, 0), width - 1) {
            sum += light[b * width + a]
            count += 1
        } }
        return sum / max(count, 1)
    }

    /// Fine structure without the overall brightness, so that two exposures can be compared.
    func structure(smooth: Int) -> [Float] {
        let tone: [Float] = light.map { (colour: SIMD3<Float>) -> Float in
            let grey: Float = Vector.dot(colour, SIMD3(0.3, 0.59, 0.11))
            return log(grey + 0.02)
        }
        let fine = Self.blur(tone, width, height, smooth), wide = Self.blur(tone, width, height, 14)
        return zip(fine, wide).map { $0 - $1 }
    }

    /// Mean over a square, by running sums; twice, for a round shape.
    private static func blur(_ map: [Float], _ width: Int, _ height: Int, _ radius: Int) -> [Float] {
        var from = map, to = map
        for _ in 0..<2 {
            for (lines, length, line, next) in [(height, width, width, 1), (width, height, 1, width)] {
                for index in 0..<lines {
                    let start = index * line
                    var sum: Float = 0
                    for part in -radius...radius { sum += from[start + min(max(part, 0), length - 1) * next] }
                    for place in 0..<length {
                        to[start + place * next] = sum / Float(2 * radius + 1)
                        sum += from[start + min(place + radius + 1, length - 1) * next] - from[start + max(place - radius, 0) * next]
                    }
                }
                swap(&from, &to)
            }
        }
        return from
    }
}

/// Turns the photos by fractions of a degree until what they share lies on top of each other.
/// The phone knows its direction to about a third of a degree, which would show at every seam.
enum PanoramaAlignment {
    private struct Sample {
        var shot: Int
        var value: Float
        /// Change of the value for a small turn of the camera about each axis of the room.
        var slope: SIMD3<Float>
    }

    static func align(_ originals: [PanoramaShot], _ photos: [SmallPhoto], eye: SIMD3<Float>, depth: [Float]) -> [PanoramaShot] {
        var shots = originals
        // Rough shapes first: they fit together from farther away.
        for (smooth, rounds) in [(4, 4), (1, 4)] {
            let maps = photos.map { $0.structure(smooth: smooth) }
            for _ in 0..<rounds {
                guard let turns = turns(shots, photos, maps, eye: eye, depth: depth) else { return originals }
                for (index, turn) in turns.enumerated() { shots[index].turn(by: turn) }
            }
        }
        // Photos say how they lie to each other, not where the room is. The turn that all have
        // in common is noise, and the phone's own directions are right on average: undo it.
        var common = SIMD3<Float>(repeating: 0)
        for (shot, original) in zip(shots, originals) {
            let x = Vector.cross(original.axisX, shot.axisX), y = Vector.cross(original.axisY, shot.axisY), z = Vector.cross(original.axisZ, shot.axisZ)
            common += (x + y + z) / (2 * Float(shots.count))
        }
        for index in shots.indices { shots[index].turn(by: -common) }
        // More than two degrees means that the overlap showed nothing usable.
        let worst = zip(shots, originals).map { Vector.dot($0.axisZ, $1.axisZ) }.min() ?? 1
        return worst > cos(2 * Float.pi / 180) ? shots : originals
    }

    private static func turns(
        _ shots: [PanoramaShot], _ photos: [SmallPhoto], _ maps: [[Float]], eye: SIMD3<Float>, depth: [Float]
    ) -> [SIMD3<Float>]? {
        let width = 720, height = 360, size = shots.count * 3
        var cells = [[Sample]](repeating: [], count: width * height)
        for (index, shot) in shots.enumerated() {
            let map = maps[index], w = photos[index].width, h = photos[index].height, step = Float(SmallPhoto.step)
            shot.depth.depth.withUnsafeBufferPointer { own in
                for y in 0..<height { for x in 0..<width {
                    let u = (Float(x) + 0.5) / Float(width), v = (Float(y) + 0.5) / Float(height), way = PanoramaBuilder.direction(u, v)
                    guard Vector.dot(way, shot.axisZ) < -0.5 else { continue }
                    let point = eye + way * PanoramaBuilder.sample(depth, PanoramaBuilder.depthWidth, PanoramaBuilder.depthWidth / 2, u, v)
                    guard let spot = PanoramaBuilder.look(point, shot, own), spot.worth > 5e-7 else { continue }
                    let px = spot.x / step - 0.5, py = spot.y / step - 0.5, x0 = Int(px), y0 = Int(py)
                    guard x0 >= 1, y0 >= 1, x0 < w - 2, y0 < h - 2 else { continue }
                    let fx = px - Float(x0), fy = py - Float(y0), at = y0 * w + x0
                    let top = map[at] * (1 - fx) + map[at + 1] * fx, bottom = map[at + w] * (1 - fx) + map[at + w + 1] * fx
                    let gx = ((map[at + 1] - map[at - 1]) * (1 - fx) + (map[at + 2] - map[at]) * fx) / 2 * shot.focalX / step
                    let gy = ((map[at + w] - map[at - w]) * (1 - fy) + (map[at + 2 * w] - map[at]) * fy) / 2 * shot.focalY / step
                    // How the value changes when the seen point moves in the room.
                    let line = point - shot.position, far = -Vector.dot(line, shot.axisZ)
                    let nx = (spot.x - shot.centreX) / shot.focalX, ny = (spot.y - shot.centreY) / shot.focalY
                    let alongX = (shot.axisX + shot.axisZ * nx) / far, alongY = (shot.axisZ * ny - shot.axisY) / far
                    let change = alongX * gx + alongY * gy
                    cells[y * width + x].append(Sample(shot: index, value: top * (1 - fy) + bottom * fy, slope: Vector.cross(change, line)))
                } }
            }
        }
        var matrix = [Double](repeating: 0, count: size * size), side = [Double](repeating: 0, count: size)
        for y in 0..<height {
            let share = sin((Float(y) + 0.5) / Float(height) * .pi)
            for x in 0..<width {
                let some = cells[y * width + x]
                for i in some.indices { for j in some.indices where j > i {
                    let a = some[i], b = some[j], gap = a.value - b.value, doubt = 1 + (gap / 0.12) * (gap / 0.12)
                    let weight = Double(share / (doubt * doubt))
                    for p in 0..<3 {
                        let ap = Double(a.slope[p]), bp = Double(b.slope[p])
                        side[a.shot * 3 + p] -= weight * ap * Double(gap)
                        side[b.shot * 3 + p] += weight * bp * Double(gap)
                        for q in 0..<3 {
                            let aq = Double(a.slope[q]), bq = Double(b.slope[q])
                            matrix[(a.shot * 3 + p) * size + a.shot * 3 + q] += weight * ap * aq
                            matrix[(b.shot * 3 + p) * size + b.shot * 3 + q] += weight * bp * bq
                            matrix[(a.shot * 3 + p) * size + b.shot * 3 + q] -= weight * ap * bq
                            matrix[(b.shot * 3 + p) * size + a.shot * 3 + q] -= weight * bp * aq
                        }
                    }
                } }
            }
        }
        // White walls say nothing: there the phone's own direction stays.
        var mean: Double = 0
        for index in 0..<size { mean += matrix[index * size + index] }
        mean /= Double(size)
        guard mean > 0 else { return nil }
        for index in 0..<size { matrix[index * size + index] += mean * 0.01 + 1 }
        guard let result = solve(&matrix, side, size) else { return nil }
        return (0..<shots.count).map { (index: Int) -> SIMD3<Float> in
            let turn = SIMD3<Float>(Float(result[index * 3]), Float(result[index * 3 + 1]), Float(result[index * 3 + 2]))
            let angle: Float = Vector.length(turn)
            return angle > 0.01 ? turn * (0.01 / angle) : turn
        }
    }

    /// Cholesky; the matrix is symmetric and positive.
    private static func solve(_ m: inout [Double], _ side: [Double], _ n: Int) -> [Double]? {
        for column in 0..<n {
            for row in column..<n {
                var sum = m[row * n + column]
                for k in 0..<column { sum -= m[row * n + k] * m[column * n + k] }
                if row == column {
                    guard sum > 0 else { return nil }
                    m[row * n + column] = sum.squareRoot()
                } else { m[row * n + column] = sum / m[column * n + column] }
            }
        }
        var x = side
        for row in 0..<n {
            for k in 0..<row { x[row] -= m[row * n + k] * x[k] }
            x[row] /= m[row * n + row]
        }
        for row in stride(from: n - 1, through: 0, by: -1) {
            for k in row + 1..<n { x[row] -= m[k * n + row] * x[k] }
            x[row] /= m[row * n + row]
        }
        return x
    }
}

extension PanoramaShot {
    /// A small turn about the axes of the room, in radians.
    mutating func turn(by turn: SIMD3<Float>) {
        func turned(_ axis: SIMD3<Float>) -> SIMD3<Float> {
            let moved = axis + Vector.cross(turn, axis)
            return moved / Vector.length(moved)
        }
        axisZ = turned(axisZ)
        let x = turned(axisX), square = x - axisZ * Vector.dot(x, axisZ)
        axisX = square / Vector.length(square)
        axisY = Vector.cross(axisZ, axisX)
    }
}

private extension SIMD2 where Scalar == Float {
    var length: Float { (self * self).sum().squareRoot() }
}

/// Where the camera has to look for one round: three rings and straight up.
/// Not straight down, where only the photographer's shoes are.
enum PanoramaGuide {
    static let looks: [(turn: Float, rise: Float)] = {
        var list: [(turn: Float, rise: Float)] = []
        for index in 0..<10 { list.append((Float(index) * 36, 0)) }
        for index in 0..<8 { list.append((Float(index) * 45 + 18, 48)) }
        for index in 0..<8 { list.append((Float(index) * 45 + 18, -48)) }
        return list + [(0, 86)]
    }()

    static func direction(_ look: (turn: Float, rise: Float)) -> SIMD3<Float> {
        let turn = look.turn * .pi / 180, rise = look.rise * .pi / 180
        return SIMD3(sin(turn) * cos(rise), sin(rise), -cos(turn) * cos(rise))
    }
}
