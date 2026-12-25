import Foundation

extension FloorPlan {
    /// The outline cut into triangles by clipping ears; works for rooms of any shape.
    var floorTriangles: [(Int, Int, Int)] {
        guard let loop else { return [] }
        var rest = loop, result: [(Int, Int, Int)] = []
        let total = rest.indices.reduce(0.0) { $0 + corners[rest[$1]].cross(corners[rest[($1 + 1) % rest.count]]) }
        if total < 0 { rest.reverse() }
        while rest.count > 3 {
            let found = rest.indices.first { place in
                let a = corners[rest[(place + rest.count - 1) % rest.count]], b = corners[rest[place]]
                let c = corners[rest[(place + 1) % rest.count]]
                guard (b - a).cross(c - b) > 1e-9 else { return false }
                return !rest.contains { index in
                    let point = corners[index]
                    guard point != a, point != b, point != c else { return false }
                    return (b - a).cross(point - a) >= 0 && (c - b).cross(point - b) >= 0 && (a - c).cross(point - c) >= 0
                }
            }
            // Only corners on one straight line are left.
            guard let place = found else { break }
            result.append((rest[(place + rest.count - 1) % rest.count], rest[place], rest[(place + 1) % rest.count]))
            rest.remove(at: place)
        }
        if rest.count == 3 { result.append((rest[0], rest[1], rest[2])) }
        return result
    }

    /// Closed floor plate with its top at height zero, measured from `middle`.
    func floorSlab(thickness: Double, middle: PlanPoint) -> TriangleMesh {
        let top = corners.map { SIMD3(Float($0.x - middle.x), 0, Float($0.y - middle.y)) }
        let count = Int32(corners.count)
        var mesh = TriangleMesh(points: top + top.map { SIMD3($0.x, -Float(thickness), $0.z) })
        var edges: Set<[Int32]> = []
        for (a, b, c) in floorTriangles.map({ (Int32($0.0), Int32($0.1), Int32($0.2)) }) {
            mesh.triangles += [SIMD3(a, c, b), SIMD3(a + count, b + count, c + count)]
            edges.formUnion([[a, b], [b, c], [c, a]])
        }
        for edge in edges where !edges.contains([edge[1], edge[0]]) {
            let a = edge[0], b = edge[1]
            mesh.triangles += [SIMD3(a, b, b + count), SIMD3(a, b + count, a + count)]
        }
        return mesh
    }
}
