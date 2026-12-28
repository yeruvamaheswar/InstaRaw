import ImageIO
import IOSurface
import XCTest
@testable import InstaRawCore

final class CoreTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try fm.removeItem(at: root) }

    @discardableResult private func write(_ path: String, _ text: String) throws -> URL {
        let url = root.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    func testScanFindsPhotosInSubfoldersInOrder() throws {
        for path in ["card/b/A10.ARW", "card/b/A9.JPG", "card/a/Z.dng", "card/a/z2.heic", "card/a/x.txt", "card/a/x.pdf", "card/a/x.xmp", "card/b/._A9.ARW"] { try write(path, "x") }
        let card = root.appendingPathComponent("card")
        XCTAssertEqual(try Library.scan(card).map(\.name), ["Z.dng", "z2.heic", "A9.JPG", "A10.ARW"])
        XCTAssertEqual(try Library.scan(card, recursive: false).count, 0)
        XCTAssertThrowsError(try Library.scan(root.appendingPathComponent("missing")))
    }

    func testMarksSurviveReload() throws {
        try write("card/A.ARW", "a"); try write("card/B.ARW", "bb")
        let photos = try Library.scan(root.appendingPathComponent("card"))
        let file = root.appendingPathComponent("support/marks.json")
        let marks = try Marks(file: file)
        try marks.set(.keep, for: photos[0]); try marks.set(.reject, for: photos[1]); try marks.set(nil, for: photos[1])
        let reloaded = try Marks(file: file)
        XCTAssertEqual(reloaded[photos[0]], .keep)
        XCTAssertNil(reloaded[photos[1]])
    }

    func testDamagedMarksFileIsReportedNotReplaced() throws {
        let file = try write("marks.json", "not json")
        XCTAssertThrowsError(try Marks(file: file))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "not json")
    }

    func testCopyNeverOverwrites() throws {
        try write("card/1/A.ARW", "first"); try write("card/2/A.ARW", "second")
        let other = try write("out/A.ARW", "someone else's")
        let photos = try Library.scan(root.appendingPathComponent("card")), out = root.appendingPathComponent("out")
        let first = Copier.copy(photos, to: out)
        XCTAssertEqual(first.copied, 2)
        XCTAssertEqual(try String(contentsOf: other, encoding: .utf8), "someone else's")
        XCTAssertEqual(try String(contentsOf: out.appendingPathComponent("A-1.ARW"), encoding: .utf8), "first")
        XCTAssertEqual(try String(contentsOf: out.appendingPathComponent("A-2.ARW"), encoding: .utf8), "second")
        XCTAssertEqual(try String(contentsOf: photos[0].url, encoding: .utf8), "first")
        let again = Copier.copy(photos, to: out)
        XCTAssertEqual(again.copied, 0); XCTAssertEqual(again.alreadyThere, 2)
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: out.path).count, 3)
    }

    func testCopyReportsAMissingPhoto() throws {
        let gone = try write("card/A.ARW", "a")
        let photos = try Library.scan(root.appendingPathComponent("card"))
        try fm.removeItem(at: gone)
        let result = Copier.copy(photos, to: root)
        XCTAssertEqual(result.failed.map(\.name), ["A.ARW"])
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: root.path), ["card"])
    }

    func testBrokenRAWGivesAnError() throws {
        try write("card/A.ARW", "not a photo")
        let loader = Loader(photos: try Library.scan(root.appendingPathComponent("card")))
        let failed = expectation(description: "error")
        loader.onLoad = { _ in if loader.error(0) != nil { failed.fulfill() } }
        loader.focus(0, step: 1)
        wait(for: [failed], timeout: 5)
        XCTAssertNil(loader.best(0))
    }

    /// A Sony-style file: header, directory, photo size, then a JPEG that is red, green / blue, white by quarter.
    private func fakeARW(orientation: UInt32, jpegLength: UInt32? = nil) throws -> URL {
        let canvas = CGContext(data: nil, width: 64, height: 32, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        for (x, y, color) in [(0, 16, (1, 0, 0)), (32, 16, (0, 1, 0)), (0, 0, (0, 0, 1)), (32, 0, (1, 1, 1))] as [(Int, Int, (CGFloat, CGFloat, CGFloat))] {
            canvas.setFillColor(red: color.0, green: color.1, blue: color.2, alpha: 1)
            canvas.fill(CGRect(x: x, y: y, width: 32, height: 16))
        }
        let jpeg = NSMutableData(), writer = CGImageDestinationCreateWithData(jpeg, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(writer, canvas.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(writer))
        var data = Data([0x49, 0x49, 42, 0, 8, 0, 0, 0])
        func directory(_ tags: [(UInt16, UInt32)]) {
            withUnsafeBytes(of: UInt16(tags.count).littleEndian) { data.append(contentsOf: $0) }
            for (tag, value) in tags {
                for part in [tag, 4] { withUnsafeBytes(of: part.littleEndian) { data.append(contentsOf: $0) } }
                for part in [1, value] { withUnsafeBytes(of: part.littleEndian) { data.append(contentsOf: $0) } }
            }
        }
        directory([(0x112, orientation), (0x201, 84), (0x202, jpegLength ?? UInt32(jpeg.length)), (0x8769, 58)]) // 8 + 2 + 4 * 12 = 58
        directory([(0xA002, 6000), (0xA003, 4000)]) // 58 + 2 + 2 * 12 = 84
        let url = root.appendingPathComponent("\(orientation).ARW")
        try (data + (jpeg as Data)).write(to: url)
        return url
    }

    func testSonyPreviewIsUpright() throws {
        // The color expected in the top left corner of the upright photo, as (red, green, blue).
        for (orientation, corner, size) in [(1, [1, 0, 0], CGSize(width: 6000, height: 4000)), (3, [1, 1, 1], CGSize(width: 6000, height: 4000)),
                                            (6, [0, 0, 1], CGSize(width: 4000, height: 6000)), (8, [0, 1, 0], CGSize(width: 4000, height: 6000))] {
            let photo = try XCTUnwrap(Decoder.preview(try fakeARW(orientation: UInt32(orientation)), maxPixels: 1616))
            XCTAssertEqual(photo.fullSize, size)
            let surface = try XCTUnwrap(photo.contents as? IOSurface)
            XCTAssertEqual(surface.width > surface.height, size.width > size.height)
            surface.lock(options: .readOnly, seed: nil)
            let pixel = surface.baseAddress.assumingMemoryBound(to: UInt8.self) + 4 * surface.bytesPerRow + 16
            XCTAssertEqual([pixel[2], pixel[1], pixel[0]].map { $0 > 127 ? 1 : 0 }, corner, "orientation \(orientation)")
            surface.unlock(options: .readOnly, seed: nil)
        }
    }

    func testSonyPreviewRejectsDamagedFiles() throws {
        let good = try Data(contentsOf: fakeARW(orientation: 1))
        XCTAssertNotNil(SonyPreview(try fakeARW(orientation: 1)))
        XCTAssertNil(SonyPreview(try fakeARW(orientation: 2)))
        XCTAssertNil(SonyPreview(try fakeARW(orientation: 1, jpegLength: 5_000_000)))
        let cut = root.appendingPathComponent("cut.ARW")
        for length in 0..<min(good.count, 200) {
            try good.prefix(length).write(to: cut)
            XCTAssertNil(SonyPreview(cut), "cut at \(length)")
        }
    }

    func testTrashAndUndoKeepTheFile() throws {
        try write("card/A.ARW", "a"); try write("card/B.ARW", "b")
        let card = root.appendingPathComponent("card"), photos = try Library.scan(card)
        let result = Trash.move([photos[0]])
        XCTAssertTrue(result.failed.isEmpty, "\(result.failed)")
        XCTAssertEqual(try Library.scan(card), [photos[1]])
        // A new file with the old name is never replaced.
        let other = try write("card/A.ARW", "new")
        XCTAssertEqual(Trash.restore(result.moved).failed.count, 1)
        XCTAssertEqual(try String(contentsOf: other, encoding: .utf8), "new")
        try fm.removeItem(at: other)
        XCTAssertEqual(Trash.restore(result.moved).restored, [photos[0]])
        XCTAssertEqual(try String(contentsOf: photos[0].url, encoding: .utf8), "a")
        XCTAssertEqual(try Library.scan(card), photos)
    }

    func testContainsMatchesWhatScanLists() throws {
        let deep = try write("card/a/A.ARW", "a"), top = try write("card/B.ARW", "b"), other = try write("card2/C.ARW", "c")
        let card = root.appendingPathComponent("card")
        XCTAssertEqual([deep, top, other].map { Library.contains($0, in: card, recursive: true) }, [true, true, false])
        XCTAssertEqual([deep, top, other].map { Library.contains($0, in: card, recursive: false) }, [false, true, false])
    }

    func testTrashRefusesAFileThatChanged() throws {
        try write("card/A.ARW", "a")
        let photos = try Library.scan(root.appendingPathComponent("card"))
        let other = try write("card/A.ARW", "a different photo")
        let result = Trash.move(photos)
        XCTAssertEqual(result.failed.count, 1)
        XCTAssertTrue(fm.fileExists(atPath: other.path))
    }

    func testRemovingAPhotoKeepsTheOthersDecoded() throws {
        for name in ["A", "B", "C"] { try fm.moveItem(at: fakeARW(orientation: 1), to: root.appendingPathComponent("\(name).ARW")) }
        let loader = Loader(photos: try Library.scan(root))
        let ready = expectation(description: "previews")
        ready.assertForOverFulfill = false
        loader.onLoad = { _ in if (0..<3).allSatisfy({ loader.best($0) != nil }) { ready.fulfill() } }
        loader.focus(0, step: 1)
        wait(for: [ready], timeout: 5)
        loader.photos.removeFirst()
        XCTAssertNotNil(loader.best(0))
        XCTAssertNotNil(loader.best(1))
    }

    func testDamagedRAWKeepsItsPreviewWhenRevisited() throws {
        for number in 0..<30 { try fm.copyItem(at: fakeARW(orientation: 1), to: root.appendingPathComponent("P\(number).ARW")); try fm.removeItem(at: root.appendingPathComponent("1.ARW")) }
        let loader = Loader(photos: try Library.scan(root))
        func visit(_ index: Int, until done: @escaping () -> Bool) {
            let ready = expectation(description: "photo \(index)")
            ready.assertForOverFulfill = false
            loader.onLoad = { _ in if done() { ready.fulfill() } }
            loader.focus(index, step: 1)
            wait(for: [ready], timeout: 10)
        }
        visit(0) { loader.error(0) != nil && loader.best(0) != nil }
        visit(29) { loader.best(29) != nil }
        XCTAssertNil(loader.best(0))
        visit(0) { loader.best(0) != nil }
    }

    /// The color near the top left corner of a decoded photo, as (red, green, blue) from 0 to 255.
    private func corner(_ photo: DecodedPhoto) throws -> [Int] {
        let surface = try XCTUnwrap(photo.contents as? IOSurface)
        surface.lock(options: .readOnly, seed: nil)
        defer { surface.unlock(options: .readOnly, seed: nil) }
        let pixel = surface.baseAddress.assumingMemoryBound(to: UInt8.self) + 4 * surface.bytesPerRow + 16
        return [Int(pixel[2]), Int(pixel[1]), Int(pixel[0])]
    }

    /// Quarters: red, green / blue, white. With `clear`, the red quarter is see-through instead.
    private func quarters(_ name: String, _ type: String, orientation: Int = 1, clear: Bool = false, width: Int = 64) throws -> URL {
        let half = width / 2, canvas = CGContext(data: nil, width: width, height: half, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for (x, y, color) in [(0, 1, (1, 0, 0)), (1, 1, (0, 1, 0)), (0, 0, (0, 0, 1)), (1, 0, (1, 1, 1))] as [(Int, Int, (CGFloat, CGFloat, CGFloat))] where !(clear && x == 0 && y == 1) {
            canvas.setFillColor(red: color.0, green: color.1, blue: color.2, alpha: 1)
            canvas.fill(CGRect(x: x * half, y: y * half / 2, width: half, height: half / 2))
        }
        let url = root.appendingPathComponent(name), writer = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, type as CFString, 1, nil), type)
        CGImageDestinationAddImage(writer, canvas.makeImage()!, [kCGImagePropertyOrientation: orientation, kCGImageDestinationLossyCompressionQuality: 1] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(writer), type)
        return url
    }

    func testOtherFormatsAreUprightAtEverySize() throws {
        // Every way a file can be turned or mirrored. `corner` is what belongs in the top left.
        let red = [1, 0, 0], green = [0, 1, 0], blue = [0, 0, 1], white = [1, 1, 1]
        for (name, type) in [("a.jpg", "public.jpeg"), ("a.tif", "public.tiff"), ("a.png", "public.png"), ("a.heic", "public.heic")] {
            for (orientation, expected) in [(1, red), (2, green), (3, white), (4, blue), (5, red), (6, blue), (7, white), (8, green)] {
                let url = try quarters(name, type, orientation: orientation, width: 256), size = orientation >= 5 ? CGSize(width: 128, height: 256) : CGSize(width: 256, height: 128)
                let small = try XCTUnwrap(Decoder.preview(url, maxPixels: 64)), (full, screen) = try Decoder.full(url, screenPixels: 100)
                for (photo, longest) in [(small, 64), (full, 256), (screen, 100)] {
                    XCTAssertEqual(photo.fullSize, size, "\(name) \(orientation)")
                    XCTAssertEqual(try corner(photo).map { $0 > 127 ? 1 : 0 }, expected, "\(name) \(orientation)")
                    let surface = try XCTUnwrap(photo.contents as? IOSurface)
                    XCTAssertEqual(max(surface.width, surface.height), longest, "\(name) \(orientation)")
                }
            }
        }
    }

    func testSeeThroughPhotosGetAGrayBackdrop() throws {
        for (name, type) in [("a.png", "public.png"), ("a.tif", "public.tiff")] {
            let color = try corner(Decoder.full(quarters(name, type, clear: true), screenPixels: 3456).full)
            XCTAssertTrue(color.allSatisfy { abs($0 - 153) <= 3 }, "\(name) \(color)")
        }
    }

    func testAPanoramaIsScaledToWhatTheScreenCanShow() throws {
        let url = root.appendingPathComponent("wide.jpg"), canvas = CGContext(data: nil, width: 20000, height: 100, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let writer = CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(writer, canvas.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(writer))
        let full = try Decoder.full(url, screenPixels: 3456).full
        XCTAssertEqual(full.fullSize, CGSize(width: 20000, height: 100))
        XCTAssertEqual((full.contents as? IOSurface)?.width, 16384)
    }

    func testAPhotoThatIsNotAPhotoGivesAnError() throws {
        for name in ["a.jpg", "a.png", "a.heic", "a.tif"] {
            let url = try write(name, "not a photo")
            XCTAssertNil(Decoder.preview(url, maxPixels: 1616))
            XCTAssertThrowsError(try Decoder.full(url, screenPixels: 3456))
        }
    }

    /// Runs on real photos: INSTARAW_PHOTOS=/path/to/folder swift test
    func testRealPhotosDecode() throws {
        guard let path = ProcessInfo.processInfo.environment["INSTARAW_PHOTOS"] else { throw XCTSkip("INSTARAW_PHOTOS not set") }
        let photos = try Library.scan(URL(fileURLWithPath: path))
        for photo in photos.prefix(12) {
            let start = Date(), preview = try XCTUnwrap(Decoder.preview(photo.url, maxPixels: 1616)), a = Date()
            let raw = try Decoder.full(photo.url, screenPixels: 3456), b = Date()
            XCTAssertEqual(preview.fullSize, raw.full.fullSize)
            print(photo.name, raw.full.fullSize, String(format: "ms: preview %.1f raw %.0f", a.timeIntervalSince(start) * 1000, b.timeIntervalSince(a) * 1000))
        }
    }

    // MARK: Zoom

    private let view = CGSize(width: 1000, height: 800), wide = CGSize(width: 3000, height: 2000)

    /// The part of the photo under a point of the view, 0 to 1.
    private func under(_ point: CGPoint, _ port: Viewport) -> CGPoint {
        let frame = port.frame(wide, in: view)
        return CGPoint(x: (point.x - frame.minX) / frame.width, y: (point.y - frame.minY) / frame.height)
    }

    func testPinchKeepsThePointUnderTheFingers() {
        var port = Viewport()
        port.zoom(by: 4, at: CGPoint(x: 500, y: 400), photo: wide, view: view)
        let finger = CGPoint(x: 620, y: 330), before = under(finger, port)
        for _ in 0..<20 { port.zoom(by: 1.05, at: finger, photo: wide, view: view) }
        for _ in 0..<10 { port.zoom(by: 0.97, at: finger, photo: wide, view: view) }
        XCTAssertEqual(under(finger, port).x, before.x, accuracy: 1e-9)
        XCTAssertEqual(under(finger, port).y, before.y, accuracy: 1e-9)
    }

    func testPinchStopsAtTheWholePhotoAndAtTheLargestScale() {
        var port = Viewport()
        port.zoom(by: 0.5, at: .zero, photo: wide, view: view)
        XCTAssertNil(port.scale)
        for _ in 0..<50 { port.zoom(by: 2, at: .zero, photo: wide, view: view) }
        XCTAssertEqual(port.scale, 8)
        XCTAssertEqual(port.frame(wide, in: view).minX, 0, accuracy: 1e-6)
        port.zoom(by: 0.001, at: CGPoint(x: 900, y: 10), photo: wide, view: view)
        XCTAssertNil(port.scale)
        XCTAssertEqual(port.frame(wide, in: view), Viewport().frame(wide, in: view))
        // A small photo is not enlarged to fit, but a pinch can enlarge it.
        let small = CGSize(width: 100, height: 50)
        port.zoom(by: 1.5, at: .zero, photo: small, view: view)
        XCTAssertEqual(port.scale, 1.5)
    }

    // MARK: Stars

    /// The way Lightroom writes it, with an edit that must survive.
    private let edited = """
    <x:xmpmeta xmlns:x="adobe:ns:meta/">
     <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
      <rdf:Description rdf:about=""
        xmlns:xmp="http://ns.adobe.com/xap/1.0/"
        xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
       xmp:Rating="0"
       crs:Exposure2012="+0.35">
       <crs:Name>a &amp; b</crs:Name>
      </rdf:Description>
     </rdf:RDF>
    </x:xmpmeta>
    """

    func testStarsMakeAnXMPFileAndLeaveThePhotoAlone() throws {
        let raw = try write("card/A.ARW", "raw"), photo = try XCTUnwrap(Library.photo(at: raw)), file = root.appendingPathComponent("card/A.xmp")
        try Sidecar.set(0, for: photo)
        XCTAssertFalse(fm.fileExists(atPath: file.path))
        try Sidecar.set(4, for: photo)
        XCTAssertEqual(Sidecar.stars(for: photo), 4)
        // Apple's own reader finds the rating too.
        let data = try XCTUnwrap(CGImageMetadataCreateFromXMPData(try Data(contentsOf: file) as CFData))
        XCTAssertEqual(CGImageMetadataCopyStringValueWithPath(data, nil, "xmp:Rating" as CFString) as String?, "4")
        try Sidecar.set(0, for: photo)
        XCTAssertEqual(Sidecar.stars(for: photo), 0)
        XCTAssertEqual(Library.photo(at: raw), photo)
        XCTAssertFalse(Sidecar.canRate(Photo(url: root.appendingPathComponent("A.jpg"), key: "")))
        XCTAssertFalse(Sidecar.canRate(Photo(url: root.appendingPathComponent("A.dng"), key: "")))
    }

    func testStarsKeepLightroomEdits() throws {
        let photo = try XCTUnwrap(Library.photo(at: try write("card/A.ARW", "raw"))), file = try write("card/A.xmp", edited)
        try Sidecar.set(5, for: photo)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), edited.replacingOccurrences(of: #"Rating="0""#, with: #"Rating="5""#))
        // No rating yet, a rating as an element, and no xmp namespace.
        let without = edited.replacingOccurrences(of: #"   xmp:Rating="0"\#n"#, with: "")
        XCTAssertEqual(Sidecar.changed(without, to: 3)?.replacingOccurrences(of: #" xmp:Rating="3""#, with: ""), without)
        XCTAssertEqual(Sidecar.changed(without, to: 0), without)
        let element = without.replacingOccurrences(of: "<crs:Name>", with: "<xmp:Rating>2</xmp:Rating><crs:Name>")
        XCTAssertEqual(Sidecar.changed(element, to: 1), element.replacingOccurrences(of: ">2<", with: ">1<"))
        let bare = without.replacingOccurrences(of: #"    xmlns:xmp="http://ns.adobe.com/xap/1.0/"\#n"#, with: "")
        try write("card/A.xmp", bare)
        try Sidecar.set(2, for: photo)
        XCTAssertEqual(Sidecar.stars(for: photo), 2)
        XCTAssertTrue(try String(contentsOf: file, encoding: .utf8).contains(#"crs:Exposure2012="+0.35""#))
    }

    func testACaptionThatLooksLikeARatingIsNotOne() throws {
        let caption = edited.replacingOccurrences(of: "a &amp; b", with: #"use xmp:Rating="2" > here"#).replacingOccurrences(of: #"   xmp:Rating="0"\#n"#, with: "")
        let next = try XCTUnwrap(Sidecar.changed(caption, to: 4))
        XCTAssertEqual(next.replacingOccurrences(of: #" xmp:Rating="4""#, with: ""), caption)
        let tricky = edited.replacingOccurrences(of: "+0.35", with: "a > b xmp:Rating='1'")
        XCTAssertEqual(Sidecar.changed(tricky, to: 5), tricky.replacingOccurrences(of: #"Rating="0""#, with: #"Rating="5""#))
        let photo = try XCTUnwrap(Library.photo(at: try write("card/A.ARW", "raw")))
        for (text, stars) in [("1e40", 5), ("nan", 0), ("-1", 0), ("", 0), ("3.0", 3)] {
            try write("card/A.xmp", edited.replacingOccurrences(of: #"Rating="0""#, with: "Rating='\(text)'"))
            XCTAssertEqual(Sidecar.stars(for: photo), stars, text)
        }
    }

    func testACopyNeverPicksUpAnotherPhotosEdits() throws {
        try write("card/A.ARW", "raw"); try write("out/A.xmp", edited)
        let photos = try Library.scan(root.appendingPathComponent("card")), out = root.appendingPathComponent("out")
        XCTAssertEqual(Copier.copy(photos, to: out).copied, 1)
        XCTAssertTrue(fm.fileExists(atPath: out.appendingPathComponent("A-1.ARW").path))
        XCTAssertEqual(Copier.copy(photos, to: out).alreadyThere, 1)
    }

    func testPinchAfterAResizeStartsFromWhatIsOnScreen() {
        var port = Viewport()
        port.scale = 1; port.center = CGPoint(x: 0.02, y: 0.02)
        var onScreen = port
        onScreen.clamp(wide, in: view)
        let finger = CGPoint(x: 700, y: 500), before = under(finger, onScreen)
        port.zoom(by: 1.1, at: finger, photo: wide, view: view)
        XCTAssertEqual(under(finger, port).x, before.x, accuracy: 1e-9)
    }

    func testADamagedXMPFileIsLeftAlone() throws {
        let photo = try XCTUnwrap(Library.photo(at: try write("card/A.ARW", "raw"))), file = root.appendingPathComponent("card/A.xmp")
        for text in ["not xml", String(edited.prefix(300)), "", "<other/>", edited.replacingOccurrences(of: "a &amp; b", with: "<![CDATA[<xmp:Rating>2</xmp:Rating>]]>")] {
            try write("card/A.xmp", text)
            XCTAssertThrowsError(try Sidecar.set(3, for: photo))
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), text)
        }
        try write("card/A.ARW", "another photo")
        XCTAssertThrowsError(try Sidecar.set(3, for: photo))
    }

    func testCopyTakesTheStarsAlong() throws {
        try write("card/1/A.ARW", "first"); try write("card/1/A.xmp", edited); try write("card/1/A.JPG", "jpeg"); try write("card/2/A.ARW", "second"); try write("card/2/A.xmp", "two")
        let out = root.appendingPathComponent("out"), photos = try Library.scan(root.appendingPathComponent("card"))
        try write("out/note.txt", "")
        XCTAssertEqual(Copier.copy(photos, to: out).failed.count, 0)
        XCTAssertEqual(try String(contentsOf: out.appendingPathComponent("A.xmp"), encoding: .utf8), edited)
        XCTAssertEqual(try String(contentsOf: out.appendingPathComponent("A-1.xmp"), encoding: .utf8), "two")
        // Stars that changed after the copy never replace the file there, and the user hears about it.
        try write("card/2/A.xmp", "new")
        let again = Copier.copy(photos, to: out)
        XCTAssertEqual(again.alreadyThere, 3)
        XCTAssertEqual(again.failed.map(\.name), ["A.xmp"])
        XCTAssertEqual(try String(contentsOf: out.appendingPathComponent("A-1.xmp"), encoding: .utf8), "two")
    }

    // MARK: Checks

    /// 600 by 200: fine stripes, the same stripes out of focus, then white, gray and black.
    private func chart() throws -> DecodedPhoto {
        let canvas = try XCTUnwrap(CGContext(data: nil, width: 600, height: 200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue))
        canvas.setFillColor(gray: 0.4, alpha: 1); canvas.fill(CGRect(x: 0, y: 0, width: 600, height: 200))
        canvas.setFillColor(gray: 0.7, alpha: 1)
        for x in stride(from: 0, to: 200, by: 8) { canvas.fill(CGRect(x: x, y: 0, width: 4, height: 200)) }
        for x in 200..<400 { canvas.setFillColor(gray: 0.55 + 0.15 * sin(CGFloat(x) / 8), alpha: 1); canvas.fill(CGRect(x: x, y: 0, width: 1, height: 200)) }
        canvas.setFillColor(gray: 1, alpha: 1); canvas.fill(CGRect(x: 400, y: 0, width: 60, height: 200))
        canvas.setFillColor(gray: 0, alpha: 1); canvas.fill(CGRect(x: 540, y: 0, width: 60, height: 200))
        let surface = try XCTUnwrap(Decoder.surface(try XCTUnwrap(canvas.makeImage()), orientation: 1))
        return DecodedPhoto(contents: surface, fullSize: CGSize(width: 600, height: 200))
    }

    /// Blue, green, red and alpha.
    private func color(_ surface: IOSurface, _ x: Int, _ y: Int) -> [Int] {
        surface.lock(options: .readOnly, seed: nil); defer { surface.unlock(options: .readOnly, seed: nil) }
        return (0..<4).map { Int(surface.baseAddress.load(fromByteOffset: y * surface.bytesPerRow + x * 4 + $0, as: UInt8.self)) }
    }

    func testFocusCheckMarksOnlySharpParts() throws {
        let layer = try XCTUnwrap(Check.focus.layer(for: try chart(), maxPixels: 1000))
        XCTAssertGreaterThan(color(layer, 100, 100)[3], 200)
        for x in [220, 300, 380, 430, 500, 570] { XCTAssertEqual(color(layer, x, 100)[3], 0, "\(x)") }
        XCTAssertEqual(try XCTUnwrap(Check.focus.layer(for: try chart(), maxPixels: 300)).width, 300)
    }

    func testExposureCheckMarksWhiteAndBlack() throws {
        let layer = try XCTUnwrap(Check.exposure.layer(for: try chart(), maxPixels: 1000))
        let white = color(layer, 430, 100), gray = color(layer, 500, 100), black = color(layer, 570, 100)
        XCTAssertEqual(white[3], 255); XCTAssertGreaterThan(white[2], white[0] + 100)
        XCTAssertEqual(gray[3], 0); XCTAssertEqual(color(layer, 100, 100)[3], 0)
        XCTAssertEqual(black[3], 255); XCTAssertGreaterThan(black[0], black[2] + 100)
    }

    // MARK: Bursts

    func testBurstsAreShotsWithinASecond() {
        func photo(_ path: String) -> Photo { Photo(url: URL(fileURLWithPath: "/card/\(path)"), key: path) }
        let times: [(String, TimeInterval?)] = [("a/1.ARW", 10), ("a/2.ARW", 10.4), ("a/3.ARW", 11.4), ("a/4.ARW", 13), ("a/5.ARW", 20), ("a/5.JPG", 20), ("a/6.ARW", nil), ("a/7.ARW", 30), ("b/8.ARW", 30), ("b/9.ARW", 31)]
        let photos = times.map { photo($0.0) }, known = Dictionary(uniqueKeysWithValues: times.compactMap { pair in pair.1.map { (pair.0, $0) } })
        // 5 is one shot in two files, 6 has no time, and 7 and 8 are in different folders.
        XCTAssertEqual(Bursts.stacks(photos, times: known), [0..<3, 3..<4, 4..<5, 5..<6, 6..<7, 7..<8, 8..<10])
        XCTAssertEqual(Bursts.stacks([], times: [:]), [])
    }

    func testTimeComesFromTheCamera() throws {
        let file = root.appendingPathComponent("a.jpg")
        let canvas = try XCTUnwrap(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let target = try XCTUnwrap(CGImageDestinationCreateWithURL(file as CFURL, "public.jpeg" as CFString, 1, nil))
        let exif: [CFString: Any] = [kCGImagePropertyExifDateTimeOriginal: "2026:10:24 19:08:11", kCGImagePropertyExifSubsecTimeOriginal: "25"]
        CGImageDestinationAddImage(target, try XCTUnwrap(canvas.makeImage()), [kCGImagePropertyExifDictionary: exif] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(target))
        let time = try XCTUnwrap(Bursts.time(of: try XCTUnwrap(Library.photo(at: file))))
        XCTAssertEqual(time.truncatingRemainder(dividingBy: 60), 11.25, accuracy: 0.001)
        XCTAssertNil(Bursts.time(of: try XCTUnwrap(Library.photo(at: try write("b.ARW", "x")))))
    }

    // MARK: Sidebars

    func testFoldersListsOnlyFolders() throws {
        for path in ["a10/x.txt", "a9/x.txt", ".hidden/x.txt", "Some.app/x.txt", "file.jpg"] { try write("top/\(path)", "x") }
        XCTAssertEqual(try Library.folders(in: root.appendingPathComponent("top")).map(\.lastPathComponent), ["a9", "a10"])
        XCTAssertThrowsError(try Library.folders(in: root.appendingPathComponent("missing")))
    }

    func testDetailsAreShortAndNeverFail() throws {
        XCTAssertEqual([1.0 / 250, 1.0 / 3, 0.5, 2, 30, 1e-300].map(Details.shutter), ["1/250 s", "0.3 s", "0.5 s", "2 s", "30 s", "1/1000000 s"])
        XCTAssertEqual(Details.lines(for: try XCTUnwrap(Library.photo(at: try write("b.ARW", "x")))), [])
        XCTAssertEqual(Details.lines(for: Photo(url: root.appendingPathComponent("gone.jpg"), key: "")), [])
    }
}
