import CoreImage
import ImageIO
import IOSurface
import UniformTypeIdentifiers

public struct DecodedPhoto {
    /// A CGImage or an IOSurface. Both can be the contents of a CALayer.
    public let contents: Any
    /// Size of the full photo in pixels, after rotation. Every quality level is drawn at this shape, so a swap never moves the photo.
    public let fullSize: CGSize
    /// The longest side of this copy, in pixels.
    var pixels: CGFloat { (contents as? IOSurface).map { CGFloat(max($0.width, $0.height)) } ?? 0 }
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

    /// Core Image keeps memory for the next photo. This gives it back.
    public static func freeMemory() { context.clearCaches() }

    /// A quick, small picture. For RAW it is the JPEG the camera stored in the file, and nil when there is none.
    public static func preview(_ url: URL, maxPixels: Int) -> DecodedPhoto? {
        guard Library.isRAW(url) else { return photo(url, maxPixels: maxPixels) }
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

    /// The real picture: every pixel for zoom, and a copy that fits the screen. The copy adds little time.
    public static func full(_ url: URL, screenPixels: CGFloat) throws -> (full: DecodedPhoto, screen: DecodedPhoto) {
        let name = url.lastPathComponent
        let photo: DecodedPhoto
        if Library.isRAW(url) {
            guard let output = CIRAWFilter(imageURL: url)?.outputImage, !output.extent.isEmpty, !output.extent.isInfinite else { throw DecodeError.unreadable(name) }
            photo = DecodedPhoto(contents: try render(output, name: name), fullSize: output.extent.integral.size)
        } else {
            guard let decoded = self.photo(url, maxPixels: largestSide) else { throw DecodeError.unreadable(name) }
            photo = decoded
        }
        guard let surface = photo.contents as? IOSurface else { throw DecodeError.unreadable(name) }
        let size = CGSize(width: surface.width, height: surface.height), scale = screenPixels / max(size.width, size.height)
        guard scale < 1 else { return (photo, photo) }
        let small = CIImage(ioSurface: surface, options: [.colorSpace: displayP3])
            .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1])
            .cropped(to: CGRect(origin: .zero, size: fitted(size, scale)))
        return (photo, DecodedPhoto(contents: try render(small, name: name), fullSize: photo.fullSize))
    }

    /// The longest side the graphics chip can show as one picture. A longer panorama is scaled down to it.
    private static let largestSide = 16384
    /// Behind see-through pictures. Black and white logos both show on it.
    private static let backdrop = CGColor(srgbRed: 0.6, green: 0.6, blue: 0.6, alpha: 1)

    private static func fitted(_ size: CGSize, _ scale: CGFloat) -> CGSize {
        CGSize(width: max(1, (size.width * scale).rounded(.down)), height: max(1, (size.height * scale).rounded(.down)))
    }

    /// Any photo that is not RAW, upright, with no side longer than `maxPixels`.
    private static func photo(_ url: URL, maxPixels: Int) -> DecodedPhoto? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        guard let info = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Double, let height = info[kCGImagePropertyPixelHeight] as? Double, width > 0, height > 0 else { return nil }
        let turned = (info[kCGImagePropertyOrientation] as? Int ?? 1) >= 5
        let size = turned ? CGSize(width: height, height: width) : CGSize(width: width, height: height)
        let type = (CGImageSourceGetType(source) as String?).flatMap { UTType($0) }
        // Core Image decodes on the graphics chip, 2 to 7 times faster. It is far slower for compressed TIFF (12 s, not 0.5 s) and for huge files.
        let surface = type?.conforms(to: .tiff) == true || width * height > 80_000_000
            ? plain(source, index, maxPixels: maxPixels)
            : fast(url, scale: min(1, CGFloat(maxPixels) / max(width, height)))
        return surface.map { DecodedPhoto(contents: $0, fullSize: size) }
    }

    private static func fast(_ url: URL, scale: CGFloat) -> IOSurface? {
        guard let image = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]), !image.extent.isEmpty, !image.extent.isInfinite else { return nil }
        let upright = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        let sized = scale < 1 ? upright.transformed(by: CGAffineTransform(scaleX: scale, y: scale), highQualityDownsample: true) : upright
        let area = CGRect(origin: .zero, size: fitted(image.extent.size, scale))
        return try? render(sized.composited(over: CIImage(color: CIColor(cgColor: backdrop))).cropped(to: area), name: url.lastPathComponent)
    }

    private static func plain(_ source: CGImageSource, _ index: Int, maxPixels: Int) -> IOSurface? {
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ] as CFDictionary), let surface = makeSurface(width: image.width, height: image.height, space: displayP3) else { return nil }
        surface.lock(options: [], seed: nil)
        defer { surface.unlock(options: [], seed: nil) }
        guard let canvas = CGContext(data: surface.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: surface.bytesPerRow,
                                     space: displayP3, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        let area = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        canvas.setFillColor(backdrop)
        canvas.fill(area)
        canvas.interpolationQuality = .none
        canvas.draw(image, in: area)
        return surface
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
