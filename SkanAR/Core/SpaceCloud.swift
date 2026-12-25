import Foundation

/// One depth picture with the camera's place in the room.
struct DepthFrame {
    var width: Int
    var height: Int
    /// Metres along the view direction, row by row.
    var depth: [Float]
    /// 0…2 as the sensor reports it; only 2 is used.
    var confidence: [UInt8]
    var focalX: Float
    var focalY: Float
    var centreX: Float
    var centreY: Float
    /// Camera axes in the room: x right, y up, z backwards.
    var axisX: SIMD3<Float>
    var axisY: SIMD3<Float>
    var axisZ: SIMD3<Float>
    var position: SIMD3<Float>
}

extension DepthFrame {
    /// Reliable points around the middle of the picture, `share` of its width and height.
    func patch(share: Float, step: Int = 2) -> [SIMD3<Float>] {
        let halfX = Int(Float(width) * share / 2), halfY = Int(Float(height) * share / 2)
        var points: [SIMD3<Float>] = []
        for row in stride(from: height / 2 - halfY, to: height / 2 + halfY, by: step) {
            for column in stride(from: width / 2 - halfX, to: width / 2 + halfX, by: step) {
                let index = row * width + column, far = depth[index]
                guard confidence[index] >= 2, far > 0.25, far < 4.8 else { continue }
                let x = (Float(column) - centreX) / focalX * far, y = -(Float(row) - centreY) / focalY * far
                points.append(position + axisX * x + axisY * y - axisZ * far)
            }
        }
        return points
    }
}

extension DepthFrame {
    /// A measured spot of a smooth surface.
    struct Spot {
        var position: SIMD3<Float>
        /// Points towards the camera.
        var normal: SIMD3<Float>
        var distance: Float
        /// 1 when looked at squarely, near 0 when seen edge-on.
        var facing: Float
    }

    private func point(_ column: Int, _ row: Int) -> SIMD3<Float>? {
        let index = row * width + column
        let middle = depth[index]
        guard confidence[index] >= 2, middle > 0.25, middle < 4.8 else { return nil }
        // Averaging with the neighbours on the same surface calms the sensor's jitter.
        var sum: Float = 0, count: Float = 0
        for near in [index, index - 1, index + 1, index - width, index + width,
                     index - width - 1, index - width + 1, index + width - 1, index + width + 1]
        where depth.indices.contains(near) && abs(depth[near] - middle) < middle * 0.03 {
            sum += depth[near]
            count += 1
        }
        let far = sum / count
        let x = (Float(column) - centreX) / focalX * far
        let y = -(Float(row) - centreY) / focalY * far
        return position + axisX * x + axisY * y - axisZ * far
    }

    /// Spots with their direction, on every `step`-th pixel. Edges are left out.
    func surfaces(step: Int) -> [Spot] {
        let reach = 4
        var result: [Spot] = []
        result.reserveCapacity(width * height / (step * step))
        for row in stride(from: reach, to: height - reach, by: step) {
            for column in stride(from: reach, to: width - reach, by: step) {
                guard let here = point(column, row),
                      let left = point(column - reach, row), let right = point(column + reach, row),
                      let above = point(column, row - reach), let below = point(column, row + reach) else { continue }
                let view = here - position, distance = Vector.length(view)
                // On a flat surface the middle lies halfway between its neighbours. Points at
                // edges do not, and there the sensor blends near and far: leave them out.
                let bend = max(Vector.length(left + right - here * 2), Vector.length(above + below - here * 2))
                guard bend < 0.012 + 0.012 * distance else { continue }
                var normal = Vector.cross(right - left, above - below)
                let size = Vector.length(normal)
                guard size > 0 else { continue }
                normal /= size
                var facing = -Vector.dot(normal, view) / distance
                if facing < 0 {
                    normal = -normal
                    facing = -facing
                }
                guard facing > 0.3 else { continue }
                result.append(Spot(position: here, normal: normal, distance: distance, facing: facing))
            }
        }
        return result
    }
}

/// Everything the depth sensor has seen: averaged surface points, and space known to be empty.
struct SpaceCloud {
    struct Sample {
        var position = SIMD3<Float>(repeating: 0)
        var normal = SIMD3<Float>(repeating: 0)
        var weight: Float = 0
        var hits: Int32 = 0
    }

    static let voxel: Float = 0.02
    static let airCell: Float = 0.04
    /// The space that can be scanned at once, in air cells: 20 × 6 × 20 m.
    private static let airSize = SIMD3<Int>(500, 150, 500)

    private(set) var samples: [Int: Sample] = [:]
    private(set) var path: [SIMD3<Float>] = []
    private var air: [UInt8] = []
    private var airOrigin = SIMD3<Float>(repeating: 0)

    /// Rough areas in square metres, for telling what has not been shown yet.
    private(set) var ceilingArea: Float = 0
    private(set) var floorArea: Float = 0
    private(set) var wallArea: Float = 0

    init() { samples.reserveCapacity(400_000) }

    mutating func add(_ frame: DepthFrame) {
        guard frame.depth.count == frame.width * frame.height, frame.confidence.count == frame.depth.count else { return }
        if air.isEmpty {
            air = [UInt8](repeating: 0, count: Self.airSize.x * Self.airSize.y * Self.airSize.z)
            airOrigin = frame.position - SIMD3(10, 3, 10)
        }
        path.append(frame.position)

        for (index, spot) in frame.surfaces(step: 3).enumerated() {
            addSample(spot.position, spot.normal, weight: spot.facing / max(spot.distance * spot.distance, 0.25))
            if index % 2 == 1 { clear(from: frame.position, to: spot.position, distance: spot.distance) }
        }
    }

    private mutating func addSample(_ point: SIMD3<Float>, _ normal: SIMD3<Float>, weight: Float) {
        let key = Self.key(point)
        var sample = samples[key] ?? Sample()
        sample.position += point * weight
        sample.normal += normal * weight
        sample.weight += weight
        sample.hits += 1
        samples[key] = sample
        // Counted once, when the spot becomes trustworthy.
        if sample.hits == 3 {
            let area = Self.voxel * Self.voxel
            if normal.y < -0.8 { ceilingArea += area } else if normal.y > 0.8 { floorArea += area } else { wallArea += area }
        }
    }

    static func key(_ point: SIMD3<Float>) -> Int {
        let cell = (point / voxel).rounded(.down)
        return (Int(cell.x) + 100_000) << 40 | (Int(cell.y) + 100_000) << 20 | (Int(cell.z) + 100_000)
    }

    /// Light travelled this way, so nothing stands there.
    private mutating func clear(from start: SIMD3<Float>, to end: SIMD3<Float>, distance: Float) {
        let steps = Int((distance - 0.06) / Self.airCell)
        guard steps > 0 else { return }
        let step = (end - start) / distance * Self.airCell
        var point = start
        for _ in 0..<steps {
            if let index = airIndex(point), air[index] < 255 { air[index] += 1 }
            point += step
        }
    }

    private func airIndex(_ point: SIMD3<Float>) -> Int? {
        let cell = (point - airOrigin) / Self.airCell
        guard cell.min() >= 0 else { return nil }
        let x = Int(cell.x), y = Int(cell.y), z = Int(cell.z)
        guard x < Self.airSize.x, y < Self.airSize.y, z < Self.airSize.z else { return nil }
        return (x * Self.airSize.y + y) * Self.airSize.z + z
    }

    func isAir(_ point: SIMD3<Float>) -> Bool { airIndex(point).map { air[$0] >= 2 } ?? false }

    /// Averaged points seen often enough to be trusted.
    var trusted: [(position: SIMD3<Float>, normal: SIMD3<Float>, weight: Float)] {
        samples.values.compactMap { sample in
            guard sample.hits >= 3 else { return nil }
            let size = Vector.length(sample.normal)
            guard size > 0 else { return nil }
            return (sample.position / sample.weight, sample.normal / size, sample.weight)
        }
    }
}

enum Vector {
    @inline(__always) static func dot(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { (a * b).sum() }
    @inline(__always) static func length(_ a: SIMD3<Float>) -> Float { (a * a).sum().squareRoot() }
    @inline(__always) static func cross(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
    }
}
