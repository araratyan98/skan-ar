import Foundation
import SceneKit

/// Reads the triangles out of a loaded 3D file.
enum SceneMesh {
    static func read(_ root: SCNNode) -> TriangleMesh {
        var mesh = TriangleMesh()
        root.enumerateHierarchy { node, _ in
            guard let geometry = node.geometry, var part = read(geometry) else { return }
            part.points = part.points.map { point in
                let moved = node.simdWorldTransform * SIMD4(point, 1)
                return SIMD3(moved.x, moved.y, moved.z)
            }
            mesh.append(part)
        }
        return mesh
    }

    private static func read(_ geometry: SCNGeometry) -> TriangleMesh? {
        guard let position = geometry.sources.firstIndex(where: { $0.semantic == .vertex }) else { return nil }
        let source = geometry.sources[position]
        guard source.usesFloatComponents, source.bytesPerComponent == 4, source.componentsPerVector >= 3 else { return nil }
        var mesh = TriangleMesh()
        source.data.withUnsafeBytes { bytes in
            mesh.points = (0..<source.vectorCount).map { index in
                let start = source.dataOffset + index * source.dataStride
                return SIMD3(bytes.loadUnaligned(fromByteOffset: start, as: Float.self),
                             bytes.loadUnaligned(fromByteOffset: start + 4, as: Float.self),
                             bytes.loadUnaligned(fromByteOffset: start + 8, as: Float.self))
            }
        }
        // Built-in shapes (box, sphere) hold a mesh of size one and are stretched only when
        // drawn. Meshes from files are plain geometry with true positions: left untouched.
        if type(of: geometry) != SCNGeometry.self { fit(&mesh.points, to: geometry.boundingBox) }
        let channel = geometry.geometrySourceChannels.flatMap { position < $0.count ? $0[position].intValue : nil } ?? 0
        for element in geometry.elements { mesh.triangles += triangles(element, channel: channel) }
        let limit = Int32(mesh.points.count)
        mesh.triangles.removeAll { $0.max() >= limit || $0.min() < 0 }
        return mesh
    }

    /// The same shape as plain triangles. Built-in shapes must be turned into this before a
    /// scene is saved: the system writes them to files at size one, whatever their real size.
    static func plain(_ geometry: SCNGeometry) -> SCNGeometry {
        guard type(of: geometry) != SCNGeometry.self, let mesh = read(geometry) else { return geometry }
        let result = make(mesh)
        result.materials = geometry.materials
        return result
    }

    static func make(_ mesh: TriangleMesh) -> SCNGeometry {
        var points: [SCNVector3] = [], normals: [SCNVector3] = []
        for triangle in mesh.triangles {
            let corners = [triangle.x, triangle.y, triangle.z].map { mesh.points[Int($0)] }
            let normal = simd_cross(corners[1] - corners[0], corners[2] - corners[0])
            guard simd_length(normal) > 0 else { continue }
            points += corners.map { SCNVector3($0) }
            normals += Array(repeating: SCNVector3(simd_normalize(normal)), count: 3)
        }
        return SCNGeometry(
            sources: [SCNGeometrySource(vertices: points), SCNGeometrySource(normals: normals)],
            elements: [SCNGeometryElement(indices: Array(0..<Int32(points.count)), primitiveType: .triangles)])
    }

    private static func fit(_ points: inout [SIMD3<Float>], to box: (min: SCNVector3, max: SCNVector3)) {
        guard let first = points.first else { return }
        let low = points.reduce(first, pointwiseMin), size = points.reduce(first, pointwiseMax) - low
        let target = SIMD3(Float(box.min.x), Float(box.min.y), Float(box.min.z))
        let targetSize = SIMD3(Float(box.max.x), Float(box.max.y), Float(box.max.z)) - target
        for axis in 0..<3 where size[axis] > 0 {
            for index in points.indices {
                points[index][axis] = target[axis] + (points[index][axis] - low[axis]) / size[axis] * targetSize[axis]
            }
        }
    }

    private static func triangles(_ element: SCNGeometryElement, channel: Int) -> [SIMD3<Int32>] {
        let size = element.bytesPerIndex
        let numbers: [Int32] = element.data.withUnsafeBytes { bytes in
            (0..<bytes.count / max(size, 1)).map { index in
                switch size {
                case 1: Int32(bytes[index])
                case 2: Int32(bytes.loadUnaligned(fromByteOffset: index * 2, as: UInt16.self))
                default: Int32(truncatingIfNeeded: bytes.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self))
                }
            }
        }
        // Files may number positions and texture points separately.
        let channels = max(element.indicesChannelCount, 1)
        func pick(_ list: [Int32], total: Int) -> [Int32] {
            guard channels > 1 else { return Array(list.prefix(total)) }
            return (0..<total).compactMap { index in
                let place = element.hasInterleavedIndicesChannels ? index * channels + channel : channel * total + index
                return place < list.count ? list[place] : nil
            }
        }
        switch element.primitiveType {
        case .triangles:
            let list = pick(numbers, total: element.primitiveCount * 3)
            return stride(from: 0, to: list.count - list.count % 3, by: 3).map { SIMD3(list[$0], list[$0 + 1], list[$0 + 2]) }
        case .triangleStrip:
            let list = pick(numbers, total: element.primitiveCount + 2)
            guard list.count >= 3 else { return [] }
            return (0..<list.count - 2).map {
                $0 % 2 == 0 ? SIMD3(list[$0], list[$0 + 1], list[$0 + 2]) : SIMD3(list[$0 + 1], list[$0], list[$0 + 2])
            }
        case .polygon:
            // First the corner count of every polygon, then all corners.
            let counts = numbers.prefix(element.primitiveCount).map(Int.init)
            let list = pick(Array(numbers.dropFirst(counts.count)), total: counts.reduce(0, +))
            var result: [SIMD3<Int32>] = [], start = 0
            for count in counts {
                guard count >= 3, start + count <= list.count else { break }
                for corner in 1..<count - 1 { result.append(SIMD3(list[start], list[start + corner], list[start + corner + 1])) }
                start += count
            }
            return result
        default:
            return []
        }
    }
}
