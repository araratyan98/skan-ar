import CoreImage
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Between picture files and plain bytes.
enum TourPictures {
    static func jpeg(_ picture: PixelImage, quality: Double, width: Int? = nil) -> Data? {
        guard let provider = CGDataProvider(data: Data(picture.bytes) as CFData),
              let image = CGImage(width: picture.width, height: picture.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: picture.width * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        let data = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        var options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        if let width { options[kCGImageDestinationImageMaxPixelSize] = width }
        CGImageDestinationAddImage(target, image, options as CFDictionary)
        return CGImageDestinationFinalize(target) ? data as Data : nil
    }

    static func read(_ url: URL) -> PixelImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let width = image.width, height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? PixelImage(width: width, height: height, bytes: bytes) : nil
    }

    private static let context = CIContext(options: [.cacheIntermediates: false])

    /// As fine as the wide lens draws: about sixty pixels for a degree, like a good eye.
    @discardableResult
    static func write(_ buffer: CVPixelBuffer, to url: URL, width: CGFloat = 4032) throws -> (width: Int, height: Int) {
        let full = CIImage(cvPixelBuffer: buffer), scale = min(width / full.extent.width, 1)
        let image = full.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1])
        let size = CGRect(x: 0, y: 0, width: (full.extent.width * scale).rounded(.down), height: (full.extent.height * scale).rounded(.down))
        try context.writeJPEGRepresentation(of: image.cropped(to: size), to: url, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                            options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.93])
        return (Int(size.width), Int(size.height))
    }

    static let width = 16384
    static let tilesAcross = 8

    /// A small upright picture for the list.
    static func thumbnail(_ source: URL, to target: URL) throws {
        guard let image = CIImage(contentsOf: source) else { throw CocoaError(.fileReadCorruptFile) }
        let scale = 700 / max(image.extent.width, image.extent.height)
        let small = image.oriented(.right).transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        try context.writeJPEGRepresentation(of: small, to: target, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!)
    }

    /// Sews one round and leaves it in the tour's website.
    static func finish(_ shots: [PanoramaShot], photos: [URL], point: Int, tour: UUID, library: ScanLibrary, progress: @escaping (Double) -> Void) throws -> Panorama {
        var failure: Error?
        let tiles = PanoramaBuilder.Tiles(size: width / tilesAcross) { column, row, picture in
            guard failure == nil else { return }
            autoreleasepool {
                do {
                    guard let data = jpeg(picture, quality: 0.8) else { throw CocoaError(.fileWriteUnknown) }
                    try library.saveTile(data, column: column, row: row, of: point, in: tour)
                } catch { failure = error }
            }
        }
        guard let result = PanoramaBuilder.build(shots, width: width, parts: 16, tiles: tiles, progress: progress, load: { index in autoreleasepool { read(photos[index]) } })
        else { throw CocoaError(.fileReadCorruptFile) }
        if let failure { throw failure }
        try autoreleasepool {
            guard let large = jpeg(result.picture, quality: 0.75), let small = jpeg(result.picture, quality: 0.75, width: 1024)
            else { throw CocoaError(.fileWriteUnknown) }
            try library.savePhotos(of: point, in: tour, large: large, small: small, depth: result.depth)
        }
        return result
    }
}
