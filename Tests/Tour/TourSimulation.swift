import Foundation

/// A shop with goods on its shelves, where the true colour of every spot is known.
struct Shop {
    typealias V = SIMD3<Float>
    let low = V(0, 0, 0), high = V(9, 3, 6)
    let solids: [(low: V, high: V, colour: V)] = [
        (V(3.0, 0, 2.6), V(5.6, 0.95, 3.3), V(0.45, 0.3, 0.18)), (V(0, 0, 5.4), V(6, 2.1, 6), V(0.75, 0.72, 0.66)),
        (V(6.6, 0, 0), V(6.8, 3, 3.6), V(0.86, 0.84, 0.8)), (V(7.4, 0, 4.6), V(8.2, 0.75, 5.4), V(0.15, 0.32, 0.45)),
        (V(0.2, 0, 0.2), V(0.7, 1.8, 1.6), V(0.2, 0.42, 0.28))
    ]

    func trace(_ from: V, _ way: V) -> (far: Float, colour: V) {
        var best = Float.infinity, colour = V(0, 0, 0), face = 0, isSolid = false
        for axis in 0..<3 where abs(way[axis]) > 1e-6 {
            let wall = way[axis] > 0 ? high[axis] : low[axis], far = (wall - from[axis]) / way[axis]
            if far > 0, far < best { best = far; face = axis }
        }
        if face == 1 { colour = way.y < 0 ? V(0.55, 0.4, 0.27) : V(0.93, 0.93, 0.92) } else { colour = face == 0 ? V(0.82, 0.8, 0.75) : V(0.7, 0.76, 0.8) }
        for solid in solids {
            var enter = -Float.infinity, leave = Float.infinity, side = 0
            for axis in 0..<3 {
                let slope = abs(way[axis]) < 1e-6 ? 1e-6 : way[axis]
                let a = (solid.low[axis] - from[axis]) / slope, b = (solid.high[axis] - from[axis]) / slope
                if min(a, b) > enter { enter = min(a, b); side = axis }
                leave = min(leave, max(a, b))
            }
            if enter < leave, enter > 0.01, enter < best { best = enter; colour = solid.colour; face = side; isSolid = true }
        }
        let point = from + way * best
        let across = face == 0 ? point.z : point.x, up = face == 1 ? point.z : point.y
        if isSolid, face == 2, point.y > 0.2 {
            let column = (across * 8).rounded(.down), row = (up * 5).rounded(.down)
            let shade = Float((Int(column) * 37 + Int(row) * 91) % 100) / 100
            if across * 8 - column > 0.15, up * 5 - row > 0.2 { return (best, V(0.3 + 0.6 * shade, 0.85 - 0.6 * shade, 0.3 + 0.5 * abs(shade - 0.5))) }
        }
        let column = (across * 2).rounded(.down), row = (up * 2).rounded(.down)
        let isJoint = across * 2 - column < 0.03 || up * 2 - row < 0.03, isDark = (Int(column) + Int(row)) % 2 == 0
        return (best, colour * (isJoint ? 0.55 : isDark ? 0.86 : 1))
    }

    struct Round { var shots: [PanoramaShot] = [], truth: [PanoramaShot] = [], photos: [PixelImage] = [] }

    /// Photos as a hand would take them: on an arm, never quite aimed, with changing exposure,
    /// and a phone that knows its direction only to a third of a degree.
    func round(at spot: V) -> Round {
        var seed: UInt64 = 5, result = Round()
        func random() -> Float {
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            return Float(seed % 100_000) / 50_000 - 1
        }
        func shake() -> V { V(random(), random(), random()) }
        let width = 756, height = 567, focal: Float = 575, dw = 128, dh = 96, deepFocal: Float = 575 * 128 / 756
        for look in PanoramaGuide.looks {
            let ahead = PanoramaGuide.direction((turn: look.turn + random() * 3, rise: look.rise + random() * 2)), back = -ahead
            let side = Vector.cross(V(0, 1, 0), back), right = side / Vector.length(side), up = Vector.cross(back, right)
            // Held upright, the long side of the sensor points down.
            let axisX = -up, axisY = right, position = spot + V(ahead.x, 0, ahead.z) * 0.28 + shake() * 0.03, light = 1 + random() * 0.25
            var bytes = [UInt8](repeating: 255, count: width * height * 4), depth = [Float](repeating: 0, count: dw * dh)
            for row in 0..<height { for column in 0..<width {
                let way = axisX * ((Float(column) - 378) / focal) - axisY * ((Float(row) - 283.5) / focal) - back
                let seen = trace(position, way).colour * light
                for part in 0..<3 { bytes[(row * width + column) * 4 + part] = UInt8(min(max(seen[part], 0), 1).squareRoot() * 255) }
            } }
            for row in 0..<dh { for column in 0..<dw {
                let way = axisX * ((Float(column) - 64) / deepFocal) - axisY * ((Float(row) - 48) / deepFocal) - back, far = trace(position, way).far
                depth[row * dw + column] = far < 5 ? far * (1 + random() * 0.006) : 0
            } }
            let frame = DepthFrame(width: dw, height: dh, depth: depth, confidence: [UInt8](repeating: 2, count: dw * dh), focalX: deepFocal, focalY: deepFocal,
                                   centreX: 64, centreY: 48, axisX: axisX, axisY: axisY, axisZ: back, position: position)
            var shot = PanoramaShot(depth: frame, axisX: axisX, axisY: axisY, axisZ: back, position: position + shake() * 0.004,
                                    focalX: focal, focalY: focal, centreX: 378, centreY: 283.5, width: width, height: height)
            result.truth.append(shot)
            shot.turn(by: shake() * 0.006)
            result.shots.append(shot)
            result.photos.append(PixelImage(width: width, height: height, bytes: bytes))
        }
        return result
    }

    /// Usual turn in degrees between photos and truth, apart from what all have in common.
    static func gap(_ shots: [PanoramaShot], _ truth: [PanoramaShot]) -> Float {
        let turns = zip(shots, truth).map { shot, real -> V in
            let x = Vector.cross(real.axisX, shot.axisX), y = Vector.cross(real.axisY, shot.axisY), z = Vector.cross(real.axisZ, shot.axisZ)
            return (x + y + z) / 2
        }
        let common = turns.reduce(V(repeating: 0), +) / Float(turns.count)
        var sum: Float = 0
        for turn in turns { let size = Vector.length(turn - common); sum += size * size }
        return (sum / Float(turns.count)).squareRoot() * 180 / .pi
    }

    /// Mean error of colour against what a single eye would have seen.
    func error(_ picture: Panorama) -> Float {
        let width = picture.picture.width, height = width / 2
        var pairs: [(real: V, got: V)] = [], real: Float = 0, got: Float = 0
        for row in stride(from: height / 5, to: height * 4 / 5, by: 4) { for column in stride(from: 0, to: width, by: 4) {
            let way = PanoramaBuilder.direction((Float(column) + 0.5) / Float(width), (Float(row) + 0.5) / Float(height)), at = (row * width + column) * 4
            var seen = V(repeating: 0)
            for part in 0..<3 { let value = Float(picture.picture.bytes[at + part]) / 255; seen[part] = value * value }
            pairs.append((trace(picture.eye, way).colour, seen))
            real += pairs[pairs.count - 1].real.sum()
            got += seen.sum()
        } }
        // Only the common brightness is unknown.
        return pairs.reduce(Float(0)) { $0 + Vector.length($1.real - $1.got * (real / got)) } / Float(pairs.count)
    }
}
