import RealityKit
import UIKit

/// A loaded scan with everything needed to make it look real on a surface.
@MainActor
final class ObjectTemplate {
    let model: ModelEntity
    let low: SIMD3<Float>
    let high: SIMD3<Float>
    /// Height of the ragged edge at the bottom.
    let ragged: Float
    let shadow: TextureResource?
    static let shadowSpread: Float = 1.7

    init(model: ModelEntity) async {
        self.model = model
        let holder = Entity()
        holder.addChild(model)
        let points = Self.points(of: model, in: holder)
        let bounds = model.visualBounds(relativeTo: holder)
        low = bounds.min
        high = bounds.max
        ragged = ObjectBase.ragged(points)
        let side = 128
        if let image = Self.image(ObjectBase.shadow(points, side: side, spread: Self.shadowSpread), side: side) {
            shadow = try? await TextureResource(image: image, options: .init(semantic: .color))
        } else {
            shadow = nil
        }
        model.removeFromParent()
    }

    private static func points(of entity: Entity, in holder: Entity) -> [SIMD3<Float>] {
        var result: [SIMD3<Float>] = []
        if let mesh = entity.components[ModelComponent.self]?.mesh {
            let contents = mesh.contents
            let toHolder = entity.transformMatrix(relativeTo: holder)
            for instance in contents.instances {
                guard let model = contents.models[instance.model] else { continue }
                let matrix = toHolder * instance.transform
                for part in model.parts {
                    for point in part.positions.elements {
                        let moved = matrix * SIMD4(point, 1)
                        result.append(SIMD3(moved.x, moved.y, moved.z))
                    }
                }
            }
        }
        for child in entity.children { result += points(of: child, in: holder) }
        return result
    }

    /// Black picture whose transparency is the shadow.
    private static func image(_ opacity: [UInt8], side: Int) -> CGImage? {
        var pixels = [UInt8](repeating: 0, count: opacity.count * 4)
        for (index, value) in opacity.enumerated() { pixels[index * 4 + 3] = value }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(
            width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

/// One placed object. The origin is the middle of its base, so it stands on
/// surfaces and grows upwards from the floor when it is enlarged.
@MainActor
final class PlacedObject {
    let item: ScanItem
    let root = Entity()
    let baseSize: ModelSize
    private let marker: ModelEntity

    /// 1 = real size.
    var scale: Float = 1 {
        didSet { root.scale = SIMD3(repeating: scale) }
    }

    init(item: ScanItem, template: ObjectTemplate) {
        self.item = item
        let fix = item.correction
        let low = template.low * fix, high = template.high * fix
        let hidden = item.cleanBase ?? true ? template.ragged * fix : 0
        let size = high - low
        baseSize = ModelSize(width: size.x, height: size.y - hidden, depth: size.z)
        let footprint = max(size.x, size.z)

        let holder = Entity()
        let model = template.model.clone(recursive: true)
        model.generateCollisionShapes(recursive: true)
        holder.addChild(model)
        holder.scale = SIMD3(repeating: fix)
        holder.position = SIMD3(-(low.x + high.x) / 2, -low.y - hidden, -(low.z + high.z) / 2)
        root.addChild(holder)

        if hidden > 0 {
            // An invisible sheet at table height covers the ragged edge below it.
            let sheet = ModelEntity(
                mesh: .generatePlane(width: footprint * 2, depth: footprint * 2), materials: [OcclusionMaterial()])
            root.addChild(sheet)
        }
        if let texture = template.shadow {
            var material = UnlitMaterial(applyPostProcessToneMap: false)
            material.color = .init(tint: .white, texture: .init(texture))
            material.blending = .transparent(opacity: .init(floatLiteral: 1))
            let side = footprint * ObjectTemplate.shadowSpread
            let shade = ModelEntity(mesh: .generatePlane(width: side, depth: side), materials: [material])
            shade.position.y = 0.001
            root.addChild(shade)
        }
        let side = footprint * 1.25
        marker = ModelEntity(
            mesh: .generatePlane(width: side, depth: side, cornerRadius: side / 2),
            materials: [UnlitMaterial(color: UIColor.systemOrange.withAlphaComponent(0.35))])
        marker.position.y = 0.002
        marker.isEnabled = false
        root.addChild(marker)
    }

    func setSelected(_ selected: Bool) { marker.isEnabled = selected }

    func contains(_ entity: Entity) -> Bool {
        var current: Entity? = entity
        while let step = current {
            if step === root { return true }
            current = step.parent
        }
        return false
    }
}
