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

    /// Half of a 48 or 12 megapixel photo is already finer than the finished round picture.
    static func write(_ buffer: CVPixelBuffer, to url: URL, width: CGFloat = 2016) throws -> (width: Int, height: Int) {
        let full = CIImage(cvPixelBuffer: buffer), scale = min(width / full.extent.width, 1)
        let image = full.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1])
        let size = CGRect(x: 0, y: 0, width: (full.extent.width * scale).rounded(.down), height: (full.extent.height * scale).rounded(.down))
        try context.writeJPEGRepresentation(of: image.cropped(to: size), to: url, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                            options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.92])
        return (Int(size.width), Int(size.height))
    }

    /// Sews one round and leaves it in the tour's website.
    static func finish(_ shots: [PanoramaShot], photos: [URL], point: Int, tour: UUID, library: ScanLibrary, progress: @escaping (Double) -> Void) throws -> Panorama {
        guard let result = PanoramaBuilder.build(shots, width: 8192, parts: 4, progress: progress, load: { index in autoreleasepool { read(photos[index]) } })
        else { throw CocoaError(.fileReadCorruptFile) }
        try autoreleasepool {
            guard let large = jpeg(result.picture, quality: 0.75), let small = jpeg(result.picture, quality: 0.75, width: 1024)
            else { throw CocoaError(.fileWriteUnknown) }
            try library.savePhotos(of: point, in: tour, large: large, small: small, depth: result.depth)
        }
        return result
    }
}
