import Foundation

/// Finds the clean base of a scanned object. Scans end in a ragged edge where the
/// object met the table; everything under the returned height can be hidden.
enum ObjectBase {
    /// More than this share of the height is part of the object, not a ragged edge.
    static let limit: Float = 0.15

    static func ragged(_ points: [SIMD3<Float>]) -> Float {
        guard points.count > 50, let low = points.map(\.y).min(), let high = points.map(\.y).max(), high > low
        else { return 0 }
        let sum = points.reduce(SIMD3<Float>(repeating: 0), +) / Float(points.count)
        let sectors = 60
        var reach = [Float](repeating: 0, count: sectors)
        let polar = points.map { point -> (Int, Float, Float) in
            let x = point.x - sum.x, z = point.z - sum.z
            let turn = (atan2(z, x) / (2 * .pi) + 1).truncatingRemainder(dividingBy: 1)
            return (min(Int(turn * Float(sectors)), sectors - 1), (x * x + z * z).squareRoot(), point.y)
        }
        for (sector, radius, _) in polar { reach[sector] = max(reach[sector], radius) }
        var rim = [Float](repeating: .infinity, count: sectors)
        for (sector, radius, y) in polar where radius > reach[sector] * 0.6 { rim[sector] = min(rim[sector], y) }
        let edges = rim.filter(\.isFinite).sorted()
        guard edges.count >= sectors / 2 else { return 0 }
        let cut = edges[Int(Float(edges.count - 1) * 0.8)] - low
        // Legs, wheels and handles leave high gaps between them: do not cut those off.
        return cut <= (high - low) * limit ? cut : 0
    }

    /// Soft shadow under the object, `side` × `side` opacities (0…255), drawn over a
    /// square that is `spread` times the object's larger footprint side.
    static func shadow(_ points: [SIMD3<Float>], side: Int, spread: Float) -> [UInt8] {
        var grid = [Float](repeating: 0, count: side * side)
        guard let low = points.map(\.y).min(), let high = points.map(\.y).max() else { return grid.map { _ in 0 } }
        let xs = points.map(\.x), zs = points.map(\.z)
        let centre = ((xs.min()! + xs.max()!) / 2, (zs.min()! + zs.max()!) / 2)
        let extent = max(max(xs.max()! - xs.min()!, zs.max()! - zs.min()!) * spread, 0.001)
        let reach = max((high - low) * 0.35, 0.001)
        for point in points where point.y - low < reach {
            let column = Int(((point.x - centre.0) / extent + 0.5) * Float(side))
            let row = Int(((point.z - centre.1) / extent + 0.5) * Float(side))
            if (0..<side).contains(column), (0..<side).contains(row) { grid[row * side + column] = 1 }
        }
        fillRows(&grid, side: side)
        for _ in 0..<3 { blur(&grid, side: side, radius: max(side / 24, 1)) }
        return grid.map { UInt8(min(max($0, 0), 1) * 150) }
    }

    /// Only the shell of the object has points, so fill between its outer cells.
    private static func fillRows(_ grid: inout [Float], side: Int) {
        for row in 0..<side {
            let filled = (0..<side).filter { grid[row * side + $0] > 0 }
            if let first = filled.first, let last = filled.last {
                for column in first...last { grid[row * side + column] = 1 }
            }
        }
    }

    private static func blur(_ grid: inout [Float], side: Int, radius: Int) {
        for step in [1, side] {
            let source = grid
            for line in 0..<side {
                let start = step == 1 ? line * side : line
                for cell in 0..<side {
                    var sum: Float = 0
                    for near in max(cell - radius, 0)...min(cell + radius, side - 1) { sum += source[start + near * step] }
                    grid[start + cell * step] = sum / Float(2 * radius + 1)
                }
            }
        }
    }
}

enum Rays {
    /// Where a ray from the camera meets a horizontal plane.
    static func floor(origin: SIMD3<Float>, direction: SIMD3<Float>, height: Float) -> SIMD3<Float>? {
        guard abs(direction.y) > 0.01 else { return nil }
        let distance = (height - origin.y) / direction.y
        return distance > 0 && distance < 30 ? origin + direction * distance : nil
    }

    struct WallHit: Equatable {
        /// Distance from the wall's first corner, and height above the floor.
        var along: Float
        var height: Float
        var distance: Float
    }

    /// Where a ray meets the upright wall above two floor corners.
    static func wall(
        origin: SIMD3<Float>, direction: SIMD3<Float>, from a: SIMD3<Float>, to b: SIMD3<Float>
    ) -> WallHit? {
        let x = b.x - a.x, z = b.z - a.z, length = (x * x + z * z).squareRoot()
        guard length > 0.01 else { return nil }
        let across = direction.x * z - direction.z * x
        guard abs(across) > 0.02 * length else { return nil }
        let distance = ((a.x - origin.x) * z - (a.z - origin.z) * x) / across
        guard distance > 0, distance < 30 else { return nil }
        let point = origin + direction * distance
        let along = ((point.x - a.x) * x + (point.z - a.z) * z) / length
        return WallHit(along: along, height: point.y - a.y, distance: distance)
    }

    /// Height at which a ray passes closest to the vertical line through a floor corner.
    static func height(origin: SIMD3<Float>, direction: SIMD3<Float>, above corner: SIMD3<Float>) -> Float? {
        let flat = direction.x * direction.x + direction.z * direction.z
        guard flat > 0.0001 else { return nil }
        let distance = ((corner.x - origin.x) * direction.x + (corner.z - origin.z) * direction.z) / flat
        guard distance > 0 else { return nil }
        return origin.y + direction.y * distance - corner.y
    }
}
