#if !targetEnvironment(simulator)
import ARKit

extension DepthFrame {
    /// Set before a scan starts: it must not change its scale halfway.
    nonisolated(unsafe) private(set) static var correction = DepthCalibration.stored.applied

    static func useLatestCorrection() {
        correction = DepthCalibration.stored.applied
    }

    static func read(_ frame: ARFrame) -> DepthFrame? {
        guard let scene = frame.sceneDepth, let sure = scene.confidenceMap else { return nil }
        let map = scene.depthMap
        let width = CVPixelBufferGetWidth(map), height = CVPixelBufferGetHeight(map)
        guard CVPixelBufferGetWidth(sure) == width, CVPixelBufferGetHeight(sure) == height,
              CVPixelBufferGetPixelFormatType(map) == kCVPixelFormatType_DepthFloat32 else { return nil }
        guard let depth: [Float] = rows(map, width, height), let confidence: [UInt8] = rows(sure, width, height) else { return nil }
        let lens = frame.camera.intrinsics, full = frame.camera.imageResolution
        let sx = Float(width) / Float(full.width), sy = Float(height) / Float(full.height)
        let place = frame.camera.transform
        func axis(_ c: SIMD4<Float>) -> SIMD3<Float> { SIMD3(c.x, c.y, c.z) }
        return DepthFrame(
            width: width, height: height, depth: correction.corrected(depth), confidence: confidence,
            focalX: lens.columns.0.x * sx, focalY: lens.columns.1.y * sy,
            centreX: lens.columns.2.x * sx, centreY: lens.columns.2.y * sy,
            axisX: axis(place.columns.0), axisY: axis(place.columns.1), axisZ: axis(place.columns.2),
            position: axis(place.columns.3))
    }

    /// Rows in a picture buffer may have unused bytes at their ends.
    private static func rows<Value>(_ buffer: CVPixelBuffer, _ width: Int, _ height: Int) -> [Value]? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        var result: [Value] = []
        result.reserveCapacity(width * height)
        for row in 0..<height {
            let start = base.advanced(by: row * stride).assumingMemoryBound(to: Value.self)
            result.append(contentsOf: UnsafeBufferPointer(start: start, count: width))
        }
        return result
    }
}
#endif
