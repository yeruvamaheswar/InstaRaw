import CoreGraphics

/// Which part of a photo is on screen, and how large. It stays the same between photos, to compare focus.
public struct Viewport: Equatable {
    /// 1 is 100%: one photo pixel on one screen pixel. nil fits the photo to the view.
    public var scale: CGFloat?
    /// The point of the photo at the middle of the view, 0 to 1.
    public var center = CGPoint(x: 0.5, y: 0.5)
    public static let largest: CGFloat = 8

    public init() {}

    /// The scale that fits `photo` in `view`. A small photo is not enlarged. `photo` is its size in points at 100%.
    public static func fit(_ photo: CGSize, in view: CGSize) -> CGFloat {
        min(view.width / photo.width, view.height / photo.height, 1)
    }

    /// The scale in use. A photo is never drawn smaller than the view, unless it is a small photo.
    public func shown(_ photo: CGSize, in view: CGSize) -> CGFloat { max(scale ?? 0, Self.fit(photo, in: view)) }

    /// Zooms by `factor` and keeps the part of the photo under `point` in place. Zooming all the way out fits the photo again.
    public mutating func zoom(by factor: CGFloat, at point: CGPoint, photo: CGSize, view: CGSize) {
        clamp(photo, in: view)
        let old = shown(photo, in: view), new = min(max(old * factor, Self.fit(photo, in: view)), Self.largest)
        let from = scale == nil ? CGPoint(x: 0.5, y: 0.5) : center
        let offset = CGPoint(x: point.x - view.width / 2, y: point.y - view.height / 2)
        center = CGPoint(x: from.x + offset.x / photo.width * (1 / old - 1 / new), y: from.y + offset.y / photo.height * (1 / old - 1 / new))
        scale = new > Self.fit(photo, in: view) ? new : nil
        clamp(photo, in: view)
    }

    /// Stops at the photo's edge. A side smaller than the view stays centered.
    public mutating func clamp(_ photo: CGSize, in view: CGSize) {
        let scale = shown(photo, in: view)
        func clamp(_ value: CGFloat, _ view: CGFloat, _ photo: CGFloat) -> CGFloat {
            let half = view / photo / 2
            return half >= 0.5 ? 0.5 : min(max(value, half), 1 - half)
        }
        center = CGPoint(x: clamp(center.x, view.width, photo.width * scale), y: clamp(center.y, view.height, photo.height * scale))
    }

    /// Where the photo is drawn in the view.
    public func frame(_ photo: CGSize, in view: CGSize) -> CGRect {
        let scale = shown(photo, in: view), size = CGSize(width: photo.width * scale, height: photo.height * scale)
        let middle = self.scale == nil ? CGPoint(x: 0.5, y: 0.5) : center
        return CGRect(x: view.width / 2 - middle.x * size.width, y: view.height / 2 - middle.y * size.height, width: size.width, height: size.height)
    }
}
