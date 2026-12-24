// Draws the InstaRaw logo: a camera aperture with a lightning bolt in its opening.
// Run: swift assets/make-icon.swift assets
import AppKit
import SwiftUI

let folder = CommandLine.arguments[1]

func color(_ hex: Int) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1)
}

func draw(size: Int) -> CGImage {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let canvas = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    canvas.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    func gradient(_ colors: [Int], from: CGPoint, to: CGPoint) {
        let gradient = CGGradient(colorsSpace: space, colors: colors.map(color) as CFArray, locations: nil)!
        canvas.drawLinearGradient(gradient, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    let tile = RoundedRectangle(cornerRadius: 186, style: .continuous).path(in: CGRect(x: 100, y: 100, width: 824, height: 824)).cgPath
    canvas.addPath(tile)
    canvas.clip()
    gradient([0x2B2F3A, 0x111319], from: CGPoint(x: 512, y: 924), to: CGPoint(x: 512, y: 100))

    // Each blade runs from one corner of the six-sided opening out to the rim.
    let center = CGPoint(x: 512, y: 512), rim: CGFloat = 322, opening: CGFloat = 178
    func corner(_ index: Int) -> CGPoint {
        let angle = CGFloat(index) * .pi / 3 + .pi / 2
        return CGPoint(x: center.x + opening * cos(angle), y: center.y + opening * sin(angle))
    }
    func onRim(_ index: Int) -> CGPoint {
        let a = corner(index), b = corner(index + 1)
        let dx = (b.x - a.x) / opening, dy = (b.y - a.y) / opening // the side of a hexagon equals its radius
        let along = (a.x - center.x) * dx + (a.y - center.y) * dy
        let distance = -along + (along * along - opening * opening + rim * rim).squareRoot()
        return CGPoint(x: a.x + dx * distance, y: a.y + dy * distance)
    }
    let shades = [(0xFFD15C, 0xFFB13D), (0xFFB847, 0xFF9433), (0xFF9A3C, 0xFF7433), (0xFF7F3B, 0xFF5A3A), (0xFF9A3C, 0xFF7433), (0xFFB847, 0xFF9433)]
    for index in 0..<6 {
        let start = onRim(index), end = onRim(index + 1)
        let blade = CGMutablePath()
        blade.move(to: corner(index + 1))
        blade.addLine(to: start)
        blade.addArc(center: center, radius: rim, startAngle: atan2(start.y - center.y, start.x - center.x), endAngle: atan2(end.y - center.y, end.x - center.x), clockwise: false)
        blade.closeSubpath()
        canvas.saveGState()
        canvas.addPath(blade)
        canvas.clip()
        gradient([shades[index].0, shades[index].1], from: start, to: end)
        canvas.restoreGState()
        canvas.addPath(blade)
        canvas.setStrokeColor(color(0x1B1E26))
        canvas.setLineWidth(14)
        canvas.setLineJoin(.round)
        canvas.strokePath()
    }

    let bolt = CGMutablePath()
    bolt.addLines(between: [(548, 652), (424, 494), (504, 494), (476, 372), (600, 530), (520, 530)].map { CGPoint(x: $0.0, y: $0.1) })
    bolt.closeSubpath()
    canvas.addPath(bolt)
    canvas.setFillColor(color(0xFFFFFF))
    canvas.setStrokeColor(color(0xFFFFFF))
    canvas.setLineWidth(14)
    canvas.setLineJoin(.round)
    canvas.drawPath(using: .fillStroke)
    return canvas.makeImage()!
}

func save(_ size: Int, _ path: String) throws {
    try NSBitmapImageRep(cgImage: draw(size: size)).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: path))
}

let set = NSTemporaryDirectory() + "InstaRaw.iconset"
try FileManager.default.createDirectory(atPath: set, withIntermediateDirectories: true)
for points in [16, 32, 128, 256, 512] {
    try save(points, "\(set)/icon_\(points)x\(points).png")
    try save(points * 2, "\(set)/icon_\(points)x\(points)@2x.png")
}
try save(512, folder + "/logo.png")
let pack = try Process.run(URL(fileURLWithPath: "/usr/bin/iconutil"), arguments: ["-c", "icns", set, "-o", folder + "/InstaRaw.icns"])
pack.waitUntilExit()
exit(pack.terminationStatus)
