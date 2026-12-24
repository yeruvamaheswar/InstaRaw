import CoreImage
import ImageIO
import IOSurface

public struct DecodedPhoto {
    /// A CGImage or an IOSurface. Both can be the contents of a CALayer.
    public let contents: Any
    /// Size of the full photo in pixels, after rotation. Every quality level is drawn at this shape, so a swap never moves the photo.
    public let fullSize: CGSize
}

public enum DecodeError: LocalizedError {
    case unreadable(String)
    public var errorDescription: String? {
        switch self { case .unreadable(let name): return "\(name) cannot be read. The file may be damaged or its camera is not supported." }
    }
}

public enum Decoder {
    private static let context = CIContext(options: [.cacheIntermediates: false])
    private static let displayP3 = CGColorSpace(name: CGColorSpace.displayP3)!

    /// The JPEG the camera stored in the RAW file. nil when the file has none.
    public static func preview(_ url: URL, maxPixels: Int) -> DecodedPhoto? {
        if let sony = SonyPreview(url), let photo = decode(sony, maxPixels: maxPixels) { return photo }
        return applePreview(url, maxPixels: maxPixels)
    }

    private static func decode(_ sony: SonyPreview, maxPixels: Int) -> DecodedPhoto? {
        guard let source = CGImageSourceCreateWithData(sony.jpeg as CFData, nil),
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, let height = info[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let decoded = max(width, height) <= maxPixels
            ? CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary)
            : CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            ] as CFDictionary)
        guard let image = decoded, CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              let surface = surface(image, orientation: sony.orientation) else { return nil }
        let turned = sony.orientation >= 5
        return DecodedPhoto(contents: surface, fullSize: CGSize(width: turned ? sony.height : sony.width, height: turned ? sony.width : sony.height))
    }

    /// Draws the image upright into memory shared with the window server, so showing it copies nothing.
    static func surface(_ image: CGImage, orientation: Int) -> IOSurface? {
        let turned = orientation >= 5
        let width = turned ? image.height : image.width, height = turned ? image.width : image.height
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let surface = makeSurface(width: width, height: height, space: space) else { return nil }
        surface.lock(options: [], seed: nil)
        defer { surface.unlock(options: [], seed: nil) }
        guard let canvas = CGContext(data: surface.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: surface.bytesPerRow, space: space,
                                     bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        switch orientation {
        case 3: canvas.concatenate(CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: CGFloat(width), ty: CGFloat(height)))
        case 6: canvas.concatenate(CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: CGFloat(height)))
        case 8: canvas.concatenate(CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: CGFloat(width), ty: 0))
        default: break
        }
        canvas.interpolationQuality = .none
        canvas.setBlendMode(.copy)
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return surface
    }

    private static func makeSurface(width: Int, height: Int, space: CGColorSpace) -> IOSurface? {
        let surface = IOSurface(properties: [.width: width, .height: height, .bytesPerElement: 4, .pixelFormat: kCVPixelFormatType_32BGRA])
        if let surface, let profile = space.copyPropertyList() { IOSurfaceSetValue(surface, kIOSurfaceColorSpace, profile) }
        return surface
    }

    /// Works for every RAW format macOS knows, but slower.
    private static func applePreview(_ url: URL, maxPixels: Int) -> DecodedPhoto? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageIfAbsent: false,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary) else { return nil }
        let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        var size = CGSize(width: image.width, height: image.height)
        if let w = info?[kCGImagePropertyPixelWidth] as? Double, let h = info?[kCGImagePropertyPixelHeight] as? Double, w > 0, h > 0 {
            let turned = (info?[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
            size = turned ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
        }
        return DecodedPhoto(contents: image, fullSize: size)
    }

    /// The real RAW render: every pixel for zoom, and a copy that fits the screen. The copy adds little time to the render.
    public static func raw(_ url: URL, screenPixels: CGFloat) throws -> (full: DecodedPhoto, screen: DecodedPhoto) {
        guard let filter = CIRAWFilter(imageURL: url), let output = filter.outputImage, !output.extent.isEmpty, !output.extent.isInfinite else {
            throw DecodeError.unreadable(url.lastPathComponent)
        }
        let full = try render(output, name: url.lastPathComponent)
        let size = output.extent.integral.size, scale = screenPixels / max(size.width, size.height)
        let photo = DecodedPhoto(contents: full, fullSize: size)
        guard scale < 1 else { return (photo, photo) }
        let small = CIImage(ioSurface: full, options: [.colorSpace: displayP3])
            .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1])
            .cropped(to: CGRect(x: 0, y: 0, width: (size.width * scale).rounded(.down), height: (size.height * scale).rounded(.down)))
        return (photo, DecodedPhoto(contents: try render(small, name: url.lastPathComponent), fullSize: size))
    }

    private static func render(_ image: CIImage, name: String) throws -> IOSurface {
        let area = image.extent.integral
        guard let surface = makeSurface(width: Int(area.width), height: Int(area.height), space: displayP3) else { throw DecodeError.unreadable(name) }
        let target = CIRenderDestination(ioSurface: surface)
        target.colorSpace = displayP3
        _ = try context.startTask(toRender: image, from: area, to: target, at: .zero).waitUntilCompleted()
        return surface
    }
}
