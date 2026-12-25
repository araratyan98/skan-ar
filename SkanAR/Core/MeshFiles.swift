import Foundation

/// Triangles in metres, y up, as the scanner gives them.
struct TriangleMesh: Equatable {
    var points: [SIMD3<Float>] = []
    var triangles: [SIMD3<Int32>] = []

    mutating func append(_ other: TriangleMesh) {
        let shift = Int32(points.count)
        points += other.points
        triangles += other.triangles.map { $0 &+ SIMD3(repeating: shift) }
    }
}

/// Files for CAD and 3D printing: millimetres, z up, true size.
enum MeshFiles {
    /// CAD programs and printers count z upwards. This is a turn, not a mirror.
    static func cad(_ point: SIMD3<Float>, scale: Float) -> SIMD3<Float> {
        SIMD3(point.x, -point.z, point.y) * (1000 * scale)
    }

    /// Binary STL.
    static func stl(_ mesh: TriangleMesh, scale: Float) -> Data {
        let points = mesh.points.map { cad($0, scale: scale) }
        var body = Data(capacity: mesh.triangles.count * 50)
        var count: UInt32 = 0
        func put(_ value: SIMD3<Float>) {
            for part in [value.x, value.y, value.z] {
                withUnsafeBytes(of: part.bitPattern.littleEndian) { body.append(contentsOf: $0) }
            }
        }
        for triangle in mesh.triangles {
            let a = points[Int(triangle.x)], b = points[Int(triangle.y)], c = points[Int(triangle.z)]
            let normal = cross(b - a, c - a), size = (normal * normal).sum().squareRoot()
            guard size > 0 else { continue }
            put(normal / size)
            put(a)
            put(b)
            put(c)
            body.append(contentsOf: [0, 0])
            count += 1
        }
        var file = Data("Skan AR, millimetres".utf8)
        file.append(Data(repeating: 32, count: 80 - file.count))
        withUnsafeBytes(of: count.littleEndian) { file.append(contentsOf: $0) }
        return file + body
    }

    static func obj(_ mesh: TriangleMesh, scale: Float) -> Data {
        var text = "# Skan AR, millimetres, z up\n"
        text.reserveCapacity(mesh.points.count * 32 + mesh.triangles.count * 20)
        for point in mesh.points {
            let place = cad(point, scale: scale)
            text += "v \(rounded(place.x)) \(rounded(place.y)) \(rounded(place.z))\n"
        }
        for triangle in mesh.triangles { text += "f \(triangle.x + 1) \(triangle.y + 1) \(triangle.z + 1)\n" }
        return Data(text.utf8)
    }

    /// Outlines of the object cut every `step` millimetres across its longer horizontal
    /// side, as 3D lines. These are the curves a new part is drawn along.
    static func sections(_ mesh: TriangleMesh, scale: Float, step: Float) -> Data {
        let points = mesh.points.map { cad($0, scale: scale) }
        var out = ["0", "SECTION", "2", "HEADER", "9", "$ACADVER", "1", "AC1009", "0", "ENDSEC",
                   "0", "SECTION", "2", "ENTITIES"]
        guard let first = points.first else { return Data() }
        let low = points.reduce(first) { SIMD3(min($0.x, $1.x), min($0.y, $1.y), min($0.z, $1.z)) }
        let high = points.reduce(first) { SIMD3(max($0.x, $1.x), max($0.y, $1.y), max($0.z, $1.z)) }
        let axis = high.x - low.x >= high.y - low.y ? 0 : 1
        for triangle in mesh.triangles {
            let corners = [points[Int(triangle.x)], points[Int(triangle.y)], points[Int(triangle.z)]]
            let values = corners.map { $0[axis] }
            guard let from = values.min(), let to = values.max(), to > from else { continue }
            // Cuts sit on whole multiples of the step, slightly off so none runs exactly through a corner.
            for index in Int((from / step).rounded(.down))...Int((to / step).rounded(.up)) {
                let level = Float(index) * step + 0.0037
                guard level > from, level < to else { continue }
                var ends: [SIMD3<Float>] = []
                for (a, b) in [(0, 1), (1, 2), (2, 0)] where (values[a] < level) != (values[b] < level) {
                    ends.append(corners[a] + (corners[b] - corners[a]) * ((level - values[a]) / (values[b] - values[a])))
                }
                guard ends.count == 2 else { continue }
                out += ["0", "LINE", "8", "CUT_\(Int((Float(index) * step).rounded()))",
                        "10", rounded(ends[0].x), "20", rounded(ends[0].y), "30", rounded(ends[0].z),
                        "11", rounded(ends[1].x), "21", rounded(ends[1].y), "31", rounded(ends[1].z)]
            }
        }
        out += ["0", "ENDSEC", "0", "EOF", ""]
        return Data(out.joined(separator: "\r\n").utf8)
    }

    private static func rounded(_ value: Float) -> String { String(format: "%.3f", value) }

    private static func cross(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> {
        SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
    }
}

/// A distance on the model whose real length the user measured by hand.
struct ScaleReference: Codable, Hashable, Identifiable {
    var id = UUID()
    /// Metres on the untouched model.
    var onModel: Float
    /// Metres in reality.
    var real: Float
}

enum ScaleFit {
    /// The one scale that suits all references best.
    static func factor(_ references: [ScaleReference]) -> Float? {
        let good = references.filter { $0.onModel > 0 && $0.real > 0 }
        let bottom = good.reduce(0) { $0 + $1.onModel * $1.onModel }
        guard bottom > 0 else { return nil }
        return good.reduce(0) { $0 + $1.onModel * $1.real } / bottom
    }

    /// The largest disagreement left after scaling, in metres. With a single reference
    /// there is nothing to compare with, so the error is unknown.
    static func error(_ references: [ScaleReference]) -> Float? {
        guard references.count > 1, let factor = factor(references) else { return nil }
        return references.map { abs($0.onModel * factor - $0.real) }.max()
    }
}
