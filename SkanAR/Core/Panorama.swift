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
    /// A second, much darker photo: only for lamps and windows that are plain white in the first.
    var isDark = false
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
    /// About as fine as the depth sensor itself.
    static let depthWidth = 1024
    /// Enough for walking through the finished picture.
    static let givenDepthWidth = 512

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

    /// Full size in squares, for pictures too large to be kept or shown in one piece.
    struct Tiles {
        var size: Int
        var use: (_ column: Int, _ row: Int, _ picture: PixelImage) -> Void
    }

    /// `load` hands out the photos one at a time, so that they never all sit in memory.
    /// `parts`: the picture is sewn in that many strips, each needing only its share of memory.
    /// With `tiles` the full size goes there, and the result holds a quarter of its width.
    static func build(
        _ originals: [PanoramaShot], width: Int, parts: Int = 1, align: Bool = true, tiles: Tiles? = nil,
        progress: (Double) -> Void = { _ in }, load: (Int) -> PixelImage?
    ) -> Panorama? {
        let main = originals.filter { !$0.isDark }
        guard main.count >= 3 else { return nil }
        var shots = originals
        let eye = main.reduce(SIMD3<Float>(repeating: 0)) { $0 + $1.position } / Float(main.count)
        let depth = roundDepth(main, eye: eye)
        var small: [SmallPhoto] = []
        for (index, shot) in shots.enumerated() {
            progress(0.15 * Double(index) / Double(shots.count))
            guard let photo = load(index), photo.width == shot.width, photo.height == shot.height else { return nil }
            small.append(SmallPhoto(photo))
        }
        if align { shots = PanoramaAlignment.align(shots, small, eye: eye, depth: depth) }
        let gains = brightness(shots, small, eye: eye, depth: depth)
        progress(0.2)

        // A small version first: it tells how bright the brightest spots are and fills the holes.
        let rough = min(width, 1024)
        var sums = [Float](repeating: 0, count: rough * rough / 2 * 4)
        for (index, shot) in shots.enumerated() {
            let photo = small[index].picture, step = Float(small[index].step)
            var less = shot
            less.width = photo.width
            less.height = photo.height
            less.focalX /= step
            less.focalY /= step
            less.centreX /= step
            less.centreY /= step
            add(photo, less, gain: gains[index], eye: eye, depth: depth, width: rough, rows: 0..<rough / 2, to: &sums)
        }
        small = []
        let exposure = Exposure(sums, width: rough)
        var base = [UInt8](repeating: 0, count: rough * rough / 2 * 4), seen: Float = 0, all: Float = 0
        for row in 0..<rough / 2 {
            // Rows near the poles are short in reality and must not count as much.
            let share = sin((Float(row) + 0.5) / Float(rough / 2) * .pi)
            for column in 0..<rough {
                let at = (row * rough + column) * 4
                all += share
                guard let colour = exposure.colour(sums, at, (Float(column) + 0.5) / Float(rough), (Float(row) + 0.5) / Float(rough / 2)) else { continue }
                seen += share
                for part in 0..<3 { base[at + part] = colour[part] }
                base[at + 3] = 255
            }
        }
        fill(&base, width: rough, height: rough / 2)

        let height = width / 2, strip = (height + parts - 1) / parts, shrink = tiles == nil ? 1 : 4
        var result = PixelImage(width: width / shrink, height: height / shrink, bytes: [UInt8](repeating: 255, count: width / shrink * (height / shrink) * 4))
        // Rows wait here until a full row of squares is ready.
        let kept = tiles?.size ?? height
        precondition(kept % strip == 0 || tiles == nil, "a square must hold whole strips")
        var bytes = [UInt8](repeating: 0, count: width * kept * 4)
        for part in 0..<parts {
            let rows = part * strip..<min((part + 1) * strip, height)
            // Red, green, blue and weight of every pixel, summed over the photos.
            sums = [Float](repeating: 0, count: width * rows.count * 4)
            for (index, shot) in shots.enumerated() {
                progress(0.2 + 0.78 * (Double(part) + Double(index) / Double(shots.count)) / Double(parts))
                guard reaches(shot, rows, height: height), let photo = load(index), photo.width == shot.width, photo.height == shot.height else { continue }
                add(photo, shot, gain: gains[index], eye: eye, depth: depth, width: width, rows: rows, to: &sums)
            }
            let top = rows.lowerBound % kept
            finish(sums, exposure, base, rough, rows: rows, width: width, to: &bytes, top: top)
            guard let tiles, top + rows.count == kept || rows.upperBound == height else { continue }
            let first = rows.upperBound - top - rows.count, count = top + rows.count
            for column in 0..<width / tiles.size {
                var square = PixelImage(width: tiles.size, height: count, bytes: [])
                square.bytes.reserveCapacity(tiles.size * count * 4)
                for row in 0..<count {
                    let start = (row * width + column * tiles.size) * 4
                    square.bytes.append(contentsOf: bytes[start..<start + tiles.size * 4])
                }
                tiles.use(column, first / tiles.size, square)
            }
            reduce(bytes, width: width, rows: count, by: shrink, to: &result, top: first / shrink)
        }
        if tiles == nil { result.bytes = bytes }
        progress(1)
        return Panorama(eye: eye, picture: result, depthWidth: givenDepthWidth, depth: given(depth),
                        covered: seen / max(all, 1), floor: floor(under: eye, depth))
    }

    private static func finish(
        _ sums: [Float], _ exposure: Exposure, _ base: [UInt8], _ rough: Int, rows: Range<Int>, width: Int, to bytes: inout [UInt8], top: Int
    ) {
        let height = width / 2
        bytes.withUnsafeMutableBufferPointer { bytes in
            let out = SharedBytes(base: bytes)
            DispatchQueue.concurrentPerform(iterations: rows.count) { line in
                let v = (Float(rows.lowerBound + line) + 0.5) / Float(height)
                for column in 0..<width {
                    let from = (line * width + column) * 4, at = ((top + line) * width + column) * 4
                    let u = (Float(column) + 0.5) / Float(width)
                    if let colour = exposure.colour(sums, from, u, v) {
                        for part in 0..<3 { out.base[at + part] = colour[part] }
                        out.base[at + 3] = 255
                        continue
                    }
                    let x = u * Float(rough) - 0.5, y = min(max(v * Float(rough / 2) - 0.5, 0), Float(rough / 2 - 1))
                    let x0 = Int(x.rounded(.down)), y0 = Int(y), fx = x - Float(x0), fy = y - Float(y0)
                    let a = (x0 + rough) % rough, b = (x0 + 1) % rough, c = y0 * rough, d = min(y0 + 1, rough / 2 - 1) * rough
                    for colour in 0..<3 {
                        let upper = Float(base[(c + a) * 4 + colour]) * (1 - fx) + Float(base[(c + b) * 4 + colour]) * fx
                        let lower = Float(base[(d + a) * 4 + colour]) * (1 - fx) + Float(base[(d + b) * 4 + colour]) * fx
                        out.base[at + colour] = UInt8(upper * (1 - fy) + lower * fy + 0.5)
                    }
                    out.base[at + 3] = 255
                }
            }
        }
    }

    private static func reduce(_ bytes: [UInt8], width: Int, rows: Int, by step: Int, to picture: inout PixelImage, top: Int) {
        for row in 0..<rows / step { for column in 0..<picture.width {
            let at = ((top + row) * picture.width + column) * 4
            for colour in 0..<3 {
                var sum = 0
                for b in 0..<step { for a in 0..<step { sum += Int(bytes[((row * step + b) * width + column * step + a) * 4 + colour]) } }
                picture.bytes[at + colour] = UInt8((sum + step * step / 2) / (step * step))
            }
        } }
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
            // Some photos look behind the table. From the eye the table hides that, so the
            // nearest surface counts, unless a single stray reading is all there is of it.
            let enough = max(2, some.count / 4)
            var first = 0
            while first < some.count {
                let last = some.lastIndex { $0 <= some[first] * 1.08 } ?? first
                if last - first + 1 >= enough { depth[cell] = some[(first + last) / 2]; break }
                first += 1
            }
            if depth[cell] == 0 { depth[cell] = some[some.count / 2] }
        }
        return calmEdges(filled(depth, width: width, height: height), width: width, height: height)
    }

    /// Single cells that jump out of their surroundings at an edge join the majority.
    private static func calmEdges(_ start: [Float], width: Int, height: Int) -> [Float] {
        var depth = start
        for _ in 0..<2 {
            let old = depth
            for row in 1..<height - 1 { for column in 0..<width {
                var least = Float.infinity, most: Float = 0
                var near = SIMD16<Float>(repeating: .infinity), count = 0
                for b in -1...1 { for a in -1...1 {
                    let far = old[(row + b) * width + (column + a + width) % width]
                    least = min(least, far)
                    most = max(most, far)
                    near[count] = far
                    count += 1
                } }
                guard most > least * 1.12 else { continue }
                let list = (0..<9).map { near[$0] }.sorted()
                depth[row * width + column] = list[4]
            } }
        }
        return depth
    }

    /// Half the size; at an edge the nearer side stays.
    private static func given(_ depth: [Float]) -> [Float] {
        let width = givenDepthWidth, height = width / 2, step = depthWidth / width
        var result = [Float](repeating: 0, count: width * height)
        for row in 0..<height { for column in 0..<width {
            var least = Float.infinity, sum: Float = 0
            for b in 0..<step { for a in 0..<step {
                let far = depth[(row * step + b) * depthWidth + column * step + a]
                least = min(least, far)
                sum += far
            } }
            let mean = sum / Float(step * step)
            result[row * width + column] = mean > least * 1.1 ? least : mean
        } }
        return result
    }

    /// Distance at a place of the round picture. Smooth on a surface, but never something
    /// between the edge of a table and the wall behind it: there is nothing there.
    @inline(__always) static func distance(_ depth: UnsafeBufferPointer<Float>, _ u: Float, _ v: Float) -> Float {
        let width = depthWidth, height = width / 2
        let x = u * Float(width) - 0.5, y = min(max(v * Float(height) - 0.5, 0), Float(height - 1))
        let x0 = Int(x.rounded(.down)), y0 = Int(y), fx = x - Float(x0), fy = y - Float(y0), y1 = min(y0 + 1, height - 1)
        let a = (x0 + width) % width, b = (x0 + 1 + width) % width
        let near = SIMD4(depth[y0 * width + a], depth[y0 * width + b], depth[y1 * width + a], depth[y1 * width + b])
        guard near.max() < near.min() * 1.12 else { return near[(fy < 0.5 ? 0 : 2) + (fx < 0.5 ? 0 : 1)] }
        return (near[0] * (1 - fx) + near[1] * fx) * (1 - fy) + (near[2] * (1 - fx) + near[3] * fx) * fy
    }

    static func distance(_ depth: [Float], _ u: Float, _ v: Float) -> Float { depth.withUnsafeBufferPointer { distance($0, u, v) } }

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

    /// What is left of a view's worth when something stands in its way: less than any other
    /// view has, burnt out or not, because it shows the wrong thing.
    static let hidden: Float = 1e-10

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
                                    let far = distance(depth, u, v)
                                    guard let (x, y, worth) = look(eye + SIMD3(sines[column] * flat, level, -cosines[column] * flat) * far, shot, own) else { continue }
                                    let x0 = Int(x), y0 = Int(y), fx = x - Float(x0), fy = y - Float(y0)
                                    let a = (y0 * photo.width + x0) * 4, b = a + photo.width * 4, at = ((row - part.lowerBound) * width + column) * 4
                                    var colour = SIMD3<Float>(repeating: 0)
                                    for part in 0..<3 {
                                        let top = linear[Int(bytes[a + part])] * (1 - fx) + linear[Int(bytes[a + part + 4])] * fx
                                        let bottom = linear[Int(bytes[b + part])] * (1 - fx) + linear[Int(bytes[b + part + 4])] * fx
                                        colour[part] = top * (1 - fy) + bottom * fy
                                    }
                                    // Near its white a photo knows nothing any more; a darker one does.
                                    let burnt = min(max((colour.max() - 0.82) / 0.13, 0), 1)
                                    // Where both are burnt out, the darker one still comes closer.
                                    let weight = shot.isDark ? worth * 0.02 * (1 - burnt * 0.99) : worth * (1 - burnt * 0.999_999)
                                    colour *= gain * weight
                                    out.base[at] += colour.x
                                    out.base[at + 1] += colour.y
                                    out.base[at + 2] += colour.z
                                    out.base[at + 3] += weight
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

    private struct SharedBytes: @unchecked Sendable { let base: UnsafeMutableBufferPointer<UInt8> }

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
                    let point = eye + direction(u, v) * distance(depth, u, v)
                    guard let spot = look(point, shot, own), spot.worth > 1e-5 else { continue }
                    let mean = photo.mean(around: spot.x, spot.y)
                    // Burnt-out and black spots say nothing about brightness.
                    if mean.max() < 0.93, mean.min() > (shot.isDark ? 0.0015 : 0.004) { row[y * width + x] = mean }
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
                // Dark photos are used only where the others end, so they have to match there.
                if shots[a].isDark != shots[b].isDark, max(one.max(), two.max()) < 0.2 { continue }
                for part in 0..<3 { parts[part].append(log(two[part] / one[part])) }
            }
            guard parts[0].count >= 8 else { continue }
            let middle = parts.map { $0.sorted()[$0.count / 2] }
            pairs.append((a, b, SIMD3(middle[0], middle[1], middle[2]), min(Float(parts[0].count), 200)))
        } }
        for _ in 0..<150 {
            var sum = [SIMD3<Float>](repeating: SIMD3(repeating: 0), count: shots.count), weight = shots.map { $0.isDark ? Float(0.01) : 4 }
            for (a, b, difference, count) in pairs {
                sum[a] += (gains[b] + difference) * count
                sum[b] += (gains[a] - difference) * count
                weight[a] += count
                weight[b] += count
            }
            for index in gains.indices { gains[index] = sum[index] / weight[index] }
        }
        // Only differences are known. The room stays as bright as the camera usually showed it.
        var usual = SIMD3<Float>(repeating: 0), count: Float = 0
        for (shot, gain) in zip(shots, gains) where !shot.isDark {
            usual += gain
            count += 1
        }
        usual /= max(count, 1)
        return gains.map { SIMD3(exp($0.x - usual.x), exp($0.y - usual.y), exp($0.z - usual.z)) }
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

/// Brings more light than a screen can show down to its range, the way an eye does: it gets
/// used to the brightness of the surroundings and still sees the differences within them.
/// A room without lamps or windows in view stays exactly as it is.
struct Exposure {
    private static let knee: Float = 0.6
    /// The usual brightness around a spot is `slope` × its own logarithm + `shift`. Beside a
    /// window frame that follows the frame exactly (a guided filter), so no dark halo appears.
    private let slope: [Float]
    private let shift: [Float]
    private let width: Int
    /// Zero when nothing has to be pressed together.
    private let steep: Float

    init(_ sums: [Float], width: Int) {
        let height = width / 2
        self.width = width
        var light = [Float](repeating: 0, count: width * height)
        for index in light.indices where sums[index * 4 + 3] > 0 {
            light[index] = max(sums[index * 4], sums[index * 4 + 1], sums[index * 4 + 2]) / sums[index * 4 + 3]
        }
        var values = light.filter { $0 > 0 }
        values.sort()
        let brightest = values.isEmpty ? 1 : min(values[min(values.count * 998 / 1000, values.count - 1)], 16)
        guard brightest > 1.05 else { (slope, shift, steep) = ([], [], 0); return }
        func calm(_ map: [Float]) -> [Float] { SmallPhoto.blur(map, width, height, width / 64, round: true) }
        let tone: [Float] = light.map { (value: Float) -> Float in log(max(value, 0.02)) }
        let mean = calm(tone), square = calm(tone.map { (value: Float) -> Float in value * value })
        var slopes = tone, shifts = tone
        for index in tone.indices {
            let spread = max(square[index] - mean[index] * mean[index], 0)
            slopes[index] = spread / (spread + 0.25)
            shifts[index] = mean[index] * (1 - slopes[index])
        }
        slope = calm(slopes)
        shift = calm(shifts)
        steep = Self.steepness(over: max(brightest, 1.2) - Self.knee, room: Self.ceiling(brightest) - Self.knee)
    }

    /// White walls give up a little of their brightness, so that the window can be brighter.
    private static func ceiling(_ brightest: Float) -> Float { 1 - 0.2 * min(max(brightest - 1, 0), 1) }

    /// The curve leaves the straight line without a bend and ends at the top of the room.
    private static func steepness(over: Float, room: Float) -> Float {
        guard over > room * 1.02 else { return 0 }
        var low: Float = 0.001, high: Float = 1000
        for _ in 0..<60 {
            let middle = (low * high).squareRoot()
            if log(1 + over * middle) / middle > room { low = middle } else { high = middle }
        }
        return low
    }

    private func pressed(_ light: Float) -> Float { light > Self.knee ? Self.knee + log(1 + (light - Self.knee) * steep) / steep : light }

    /// Screen colours for a weighted sum at a place of the round picture; nil where no photo looked.
    @inline(__always)
    func colour(_ sums: [Float], _ from: Int, _ u: Float, _ v: Float) -> SIMD3<UInt8>? {
        let weight = sums[from + 3]
        guard weight > 0 else { return nil }
        var light = SIMD3(sums[from], sums[from + 1], sums[from + 2]) / weight
        if steep > 0 {
            let most = light.max()
            let a = PanoramaBuilder.sample(slope, width, width / 2, u, v), b = PanoramaBuilder.sample(shift, width, width / 2, u, v)
            let base = min(max(exp(a * log(max(most, 0.02)) + b), most / 2.5), most * 2.5)
            var factor: Float = base > Self.knee ? pressed(base) / base : 1
            let shown = most * factor
            if shown > 0.8 { factor *= (0.8 + 0.2 * (1 - exp((0.8 - shown) / 0.2))) / shown }
            // The same factor for all three keeps the hue.
            light *= factor
        }
        func screen(_ value: Float) -> UInt8 { UInt8(min(max(value, 0), 1).squareRoot() * 255 + 0.5) }
        return SIMD3(screen(light.x), screen(light.y), screen(light.z))
    }
}

/// A photo small enough to be compared with all others, as light.
struct SmallPhoto {
    /// Pixels of the photo in one of these.
    let step: Int
    let width: Int
    let height: Int
    private(set) var light: [SIMD3<Float>]

    init(_ photo: PixelImage) {
        let step = max(photo.width / 672, 1), w = photo.width / step, h = photo.height / step
        self.step = step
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

    var picture: PixelImage {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for (index, colour) in light.enumerated() {
            for part in 0..<3 { bytes[index * 4 + part] = UInt8(min(colour[part].squareRoot() * 255 + 0.5, 255)) }
        }
        return PixelImage(width: width, height: height, bytes: bytes)
    }

    /// `x` and `y` in pixels of the full photo.
    func mean(around x: Float, _ y: Float) -> SIMD3<Float> {
        let column = Int(x) / step, row = Int(y) / step
        var sum = SIMD3<Float>(repeating: 0), count: Float = 0
        for b in max(row - 2, 0)...min(max(row + 2, 0), height - 1) { for a in max(column - 2, 0)...min(max(column + 2, 0), width - 1) {
            sum += light[b * width + a]
            count += 1
        } }
        return sum / max(count, 1)
    }

    /// Fine structure without the overall brightness, so that two exposures can be compared.
    func structure(smooth: Int) -> [Float] {
        let greys: [Float] = light.map { (colour: SIMD3<Float>) -> Float in Vector.dot(colour, SIMD3(0.3, 0.59, 0.11)) }
        let usual = stride(from: 0, to: greys.count, by: 7).map { greys[$0] }.sorted()
        // Whatever the exposure, the middle of the photo counts as the same grey.
        let scale: Float = 0.2 / max(usual[usual.count / 2], 0.002)
        let tone: [Float] = greys.map { (grey: Float) -> Float in log(grey * scale + 0.02) }
        let fine = Self.blur(tone, width, height, smooth), wide = Self.blur(tone, width, height, 14)
        return zip(fine, wide).map { $0 - $1 }
    }

    /// Mean over a square, by running sums; twice, for a soft shape. `round`: left and right edges meet.
    static func blur(_ map: [Float], _ width: Int, _ height: Int, _ radius: Int, round: Bool = false) -> [Float] {
        var from = map, to = map
        for _ in 0..<2 {
            for (lines, length, line, next) in [(height, width, width, 1), (width, height, 1, width)] {
                let meets = round && next == 1
                func inside(_ place: Int) -> Int { meets ? (place + length) % length : min(max(place, 0), length - 1) }
                for index in 0..<lines {
                    let start = index * line
                    var sum: Float = 0
                    for part in -radius...radius { sum += from[start + inside(part) * next] }
                    for place in 0..<length {
                        to[start + place * next] = sum / Float(2 * radius + 1)
                        sum += from[start + inside(place + radius + 1) * next] - from[start + inside(place - radius) * next]
                    }
                }
                swap(&from, &to)
            }
        }
        return from
    }
}

/// Moves the photos by fractions of a degree and by millimetres until what they share lies on
/// top of each other. The phone's own idea of its place would show at every seam.
enum PanoramaAlignment {
    private struct Sample {
        var shot: Int
        var value: Float
        /// Change of the value when the camera turns about, or moves along, each axis of the room.
        var turn: SIMD3<Float>
        var move: SIMD3<Float>

        @inline(__always) subscript(part: Int) -> Double { Double(part < 3 ? turn[part] : move[part - 3]) }
    }

    /// Turn in radians and way in metres.
    private struct Step {
        var turn = SIMD3<Float>(repeating: 0)
        var move = SIMD3<Float>(repeating: 0)
    }

    static func align(_ originals: [PanoramaShot], _ photos: [SmallPhoto], eye: SIMD3<Float>, depth: [Float]) -> [PanoramaShot] {
        var shots = originals, total = [Step](repeating: Step(), count: shots.count)
        // Rough shapes first: they fit together from farther away.
        for (smooth, rounds) in [(4, 4), (1, 4)] {
            let maps = photos.map { $0.structure(smooth: smooth) }
            for _ in 0..<rounds {
                guard let steps = steps(shots, photos, maps, total, eye: eye, depth: depth) else { return originals }
                for (index, step) in steps.enumerated() {
                    shots[index].turn(by: step.turn)
                    shots[index].position += step.move
                    total[index].turn += step.turn
                    total[index].move += step.move
                }
            }
        }
        // Photos say how they lie to each other, not where the room is. What all have in
        // common is noise, and the phone is right on average: undo it.
        var turn = SIMD3<Float>(repeating: 0), move = turn
        for (shot, original) in zip(shots, originals) {
            let x = Vector.cross(original.axisX, shot.axisX), y = Vector.cross(original.axisY, shot.axisY), z = Vector.cross(original.axisZ, shot.axisZ)
            turn += (x + y + z) / (2 * Float(shots.count))
            move += (shot.position - original.position) / Float(shots.count)
        }
        for index in shots.indices {
            shots[index].turn(by: -turn)
            shots[index].position -= move
        }
        // More than two degrees or five centimetres means that the overlap showed nothing usable.
        let worst = zip(shots, originals).map { Vector.dot($0.axisZ, $1.axisZ) }.min() ?? 1
        let farthest = zip(shots, originals).map { Vector.length($0.position - $1.position) }.max() ?? 0
        return worst > cos(2 * Float.pi / 180) && farthest < 0.05 ? shots : originals
    }

    private static func samples(
        _ shots: [PanoramaShot], _ photos: [SmallPhoto], _ maps: [[Float]], eye: SIMD3<Float>, depth: [Float], width: Int, height: Int
    ) -> [[Sample]] {
        var cells = [[Sample]](repeating: [], count: width * height)
        for (index, shot) in shots.enumerated() {
            let map = maps[index], w = photos[index].width, h = photos[index].height, step = Float(photos[index].step)
            shot.depth.depth.withUnsafeBufferPointer { own in
                for y in 0..<height { for x in 0..<width {
                    let u = (Float(x) + 0.5) / Float(width), v = (Float(y) + 0.5) / Float(height), way = PanoramaBuilder.direction(u, v)
                    guard Vector.dot(way, shot.axisZ) < -0.5 else { continue }
                    let point = eye + way * PanoramaBuilder.distance(depth, u, v)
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
                    cells[y * width + x].append(Sample(shot: index, value: top * (1 - fy) + bottom * fy, turn: Vector.cross(change, line), move: -change))
                } }
            }
        }
        return cells
    }

    private static func steps(
        _ shots: [PanoramaShot], _ photos: [SmallPhoto], _ maps: [[Float]], _ total: [Step], eye: SIMD3<Float>, depth: [Float]
    ) -> [Step]? {
        let width = 720, height = 360, size = shots.count * 6
        let cells = samples(shots, photos, maps, eye: eye, depth: depth, width: width, height: height)
        var matrix = [Double](repeating: 0, count: size * size), side = [Double](repeating: 0, count: size)
        for y in 0..<height {
            let share = sin((Float(y) + 0.5) / Float(height) * .pi)
            for x in 0..<width {
                let some = cells[y * width + x]
                for i in some.indices { for j in some.indices where j > i {
                    let a = some[i], b = some[j], gap = a.value - b.value, doubt = 1 + (gap / 0.12) * (gap / 0.12)
                    let weight = Double(share / (doubt * doubt)), atA = a.shot * 6, atB = b.shot * 6
                    for p in 0..<6 {
                        let ap = weight * a[p], bp = weight * b[p]
                        side[atA + p] -= ap * Double(gap)
                        side[atB + p] += bp * Double(gap)
                        for q in 0..<6 {
                            let aq = a[q], bq = b[q]
                            matrix[(atA + p) * size + atA + q] += ap * aq
                            matrix[(atB + p) * size + atB + q] += bp * bq
                            matrix[(atA + p) * size + atB + q] -= ap * bq
                            matrix[(atB + p) * size + atA + q] -= bp * aq
                        }
                    }
                } }
            }
        }
        // White walls say nothing: there the phone's own idea stays. It errs by some thousandths
        // of a radian and by some thousandths of a metre, so one number does for both.
        var mean: Double = 0
        for index in 0..<size { mean += matrix[index * size + index] }
        mean /= Double(size)
        guard mean > 0 else { return nil }
        let trust = mean * 0.01 + 1
        for index in 0..<size {
            let part = index % 6, so = total[index / 6]
            matrix[index * size + index] += trust
            side[index] -= trust * Double(part < 3 ? so.turn[part] : so.move[part - 3])
        }
        guard let result = solve(&matrix, side, size) else { return nil }
        func limited(_ at: Int) -> SIMD3<Float> {
            let step = SIMD3<Float>(Float(result[at]), Float(result[at + 1]), Float(result[at + 2])), long: Float = Vector.length(step)
            return long > 0.01 ? step * (0.01 / long) : step
        }
        return shots.indices.map { Step(turn: limited($0 * 6), move: limited($0 * 6 + 3)) }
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
