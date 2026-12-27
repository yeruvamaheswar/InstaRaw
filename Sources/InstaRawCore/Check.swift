import CoreImage
import IOSurface

/// A see-through layer to draw over a photo, to judge it without zooming in.
public enum Check {
    /// Green where the photo is sharp.
    case focus
    /// Red where the brightest color is at its limit, blue where the photo is black.
    case exposure

    /// Looks at every pixel of `photo`, then makes a layer with no side longer than `maxPixels`.
    public func layer(for photo: DecodedPhoto, maxPixels: CGFloat) -> IOSurface? {
        guard let surface = photo.contents as? IOSurface else { return nil }
        // The numbers as stored, so 1 is the brightest a color can be.
        let image = CIImage(ioSurface: surface, options: [.colorSpace: NSNull()]), area = image.extent
        let brightest = image.applyingFilter("CIMaximumComponent")
        let layer: CIImage
        switch self {
        case .focus:
            // Fine detail is what a small blur keeps and a larger one loses. The small one hides noise.
            func blurred(_ radius: Double) -> CIImage { brightest.clampedToExtent().applyingGaussianBlur(sigma: radius) }
            let detail = blurred(0.8).applyingFilter("CIColorAbsoluteDifference", parameters: ["inputImage2": blurred(2)])
            layer = paint(CIColor(red: 0.1, green: 1, blue: 0.2), where: above(0.05, detail).applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: 1]))
        case .exposure:
            let black = above(0.012, brightest).applyingFilter("CIColorInvert")
            layer = paint(CIColor(red: 1, green: 0.1, blue: 0.1), where: above(0.99, brightest))
                .composited(over: paint(CIColor(red: 0.2, green: 0.4, blue: 1), where: black))
        }
        let scale = min(1, maxPixels / max(area.width, area.height))
        let size = CGSize(width: max(1, (area.width * scale).rounded(.down)), height: max(1, (area.height * scale).rounded(.down)))
        let small = layer.cropped(to: area).transformed(by: CGAffineTransform(scaleX: scale, y: scale), highQualityDownsample: true)
        return try? Decoder.render(small.cropped(to: CGRect(origin: .zero, size: size)), name: "")
    }

    private func above(_ limit: Double, _ image: CIImage) -> CIImage { image.applyingFilter("CIColorThreshold", parameters: ["inputThreshold": limit]) }

    private func paint(_ color: CIColor, where mask: CIImage) -> CIImage {
        CIImage(color: color).applyingFilter("CIBlendWithMask", parameters: [kCIInputBackgroundImageKey: CIImage(color: .clear), kCIInputMaskImageKey: mask])
    }
}
