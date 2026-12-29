import Foundation

/// Walks through the shop as a person with a phone would.
struct WalkSimulation {
    typealias V = SIMD3<Float>

    struct Shot { var told: WalkFrame, real: WalkFrame, light: Float, depth: DepthFrame }

    let shop: Shop
    let width = 1440, height = 1080
    private let focal: Float = 1095
    private var seed: UInt64 = 77

    init(shop: Shop) { self.shop = shop }

    private mutating func random() -> Float {
        seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
        return Float(seed % 100_000) / 50_000 - 1
    }
    private mutating func shake() -> V { V(random(), random(), random()) }

    /// Ways through the shop, walked several times with the phone turned differently.
    static let corners: [SIMD2<Float>] = [SIMD2(1.6, 3.9), SIMD2(1.6, 1.4), SIMD2(5.7, 1.4), SIMD2(5.9, 4.4), SIMD2(7.8, 4.0), SIMD2(7.8, 1.2), SIMD2(7.8, 4.0), SIMD2(5.9, 4.4), SIMD2(2.0, 4.4)]

    static func place(_ share: Float) -> SIMD2<Float> {
        let sides = zip(corners, corners.dropFirst()).map { a, b -> Float in let way = b - a; return (way * way).sum().squareRoot() }
        var left = share * sides.reduce(0, +)
        for (index, side) in sides.enumerated() {
            if left <= side { return corners[index] + (corners[index + 1] - corners[index]) * (left / side) }
            left -= side
        }
        return corners[corners.count - 1]
    }

    /// Camera at `eye`, held upright, looking along `turn` and `rise` in degrees.
    func camera(_ eye: V, turn: Float, rise: Float) -> WalkFrame {
        let ahead = PanoramaGuide.direction((turn: turn, rise: rise)), back = -ahead
        let side = Vector.cross(V(0, 1, 0), back), right = side / Vector.length(side), up = Vector.cross(back, right)
        return WalkFrame(file: "", axisX: -up, axisY: right, axisZ: back, position: eye, focalX: focal, focalY: focal,
                         centreX: Float(width) / 2 - 0.5, centreY: Float(height) / 2 - 0.5, width: width, height: height)
    }

    /// Runs the real picker over sixty pictures a second.
    mutating func walk() -> [Shot] {
        var picker = WalkPicker(), shots: [Shot] = []
        // The same way four times: ahead, looking left, looking right, slowly up and down.
        for lap in 0..<4 {
            let count = 2400
            for step in 0..<count {
                let share = Float(step) / Float(count - 1), spot = Self.place(share), next = Self.place(min(share + 0.03, 1)), way = next - spot
                let along = (way * way).sum() > 1e-6 ? atan2(way.x, -way.y) * 180 / .pi : 90
                let swing = sin(share * 40) * [25, 20, 20, 30][lap], turn = along + [0, -90, 90, 180][lap] + swing
                let rise = [-8, -5, -5, 0][lap] + sin(share * 23 + Float(lap)) * [22, 28, 28, 45][lap]
                let eye = V(spot.x + sin(share * 90) * 0.06, 1.45 + sin(share * 200) * 0.03, spot.y + cos(share * 70) * 0.06)
                let frame = camera(eye, turn: turn, rise: rise)
                guard picker.offer(position: eye, forward: frame.forward, blur: 0.8 + abs(random()) * 1.5) == .take else { continue }
                var told = frame
                told.file = String(format: "%04d.jpg", shots.count)
                told.position += shake() * 0.004
                let nudge = shake() * 0.0025
                for axis in [\WalkFrame.axisX, \.axisY, \.axisZ] {
                    let moved = told[keyPath: axis] + Vector.cross(nudge, told[keyPath: axis])
                    told[keyPath: axis] = moved / Vector.length(moved)
                }
                shots.append(Shot(told: told, real: frame, light: 1 + random() * 0.08, depth: depth(frame, told)))
            }
        }
        return shots
    }

    private mutating func depth(_ real: WalkFrame, _ told: WalkFrame) -> DepthFrame {
        let dw = 256, dh = 192, scale = Float(dw) / Float(width), f = focal * scale
        var depth = [Float](repeating: 0, count: dw * dh)
        for row in 0..<dh { for column in 0..<dw {
            let way = real.axisX * ((Float(column) + 0.5 - 128) / f) - real.axisY * ((Float(row) + 0.5 - 96) / f) - real.axisZ
            let far = shop.trace(real.position, way).far
            depth[row * dw + column] = far < 5 ? far * (1 + random() * 0.008) : 0
        } }
        return DepthFrame(width: dw, height: dh, depth: depth, confidence: [UInt8](repeating: 2, count: dw * dh), focalX: f, focalY: f,
                          centreX: 127.5, centreY: 95.5, axisX: told.axisX, axisY: told.axisY, axisZ: told.axisZ, position: told.position)
    }

    /// The picture that a camera sees; `light` is its exposure.
    func picture(_ camera: WalkFrame, light: Float = 1) -> PixelImage {
        var bytes = [UInt8](repeating: 255, count: camera.width * camera.height * 4)
        bytes.withUnsafeMutableBufferPointer { buffer in
            nonisolated(unsafe) let out = buffer
            DispatchQueue.concurrentPerform(iterations: camera.height) { row in
                for column in 0..<camera.width {
                    let x = (Float(column) - camera.centreX) / camera.focalX, y = (Float(row) - camera.centreY) / camera.focalY
                    let seen = shop.trace(camera.position, camera.axisX * x - camera.axisY * y - camera.axisZ).colour * light
                    for part in 0..<3 { out[(row * camera.width + column) * 4 + part] = UInt8(min(max(seen[part], 0), 1).squareRoot() * 255 + 0.5) }
                }
            }
        }
        return PixelImage(width: camera.width, height: camera.height, bytes: bytes)
    }
}
