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

    func testScanFindsRAWInSubfoldersInOrder() throws {
        for path in ["card/b/A10.ARW", "card/b/A9.ARW", "card/a/Z.dng", "card/a/x.jpg", "card/b/._A9.ARW"] { try write(path, "x") }
        let card = root.appendingPathComponent("card")
        XCTAssertEqual(try Library.scan(card).map(\.name), ["Z.dng", "A9.ARW", "A10.ARW"])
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

    /// Runs on real photos: INSTARAW_PHOTOS=/path/to/folder swift test
    func testRealPhotosDecode() throws {
        guard let path = ProcessInfo.processInfo.environment["INSTARAW_PHOTOS"] else { throw XCTSkip("INSTARAW_PHOTOS not set") }
        let photos = try Library.scan(URL(fileURLWithPath: path))
        for photo in photos.prefix(12) {
            let start = Date(), preview = try XCTUnwrap(Decoder.preview(photo.url, maxPixels: 1616)), a = Date()
            let raw = try Decoder.raw(photo.url, screenPixels: 3456), b = Date()
            XCTAssertEqual(preview.fullSize, raw.full.fullSize)
            print(photo.name, raw.full.fullSize, String(format: "ms: preview %.1f raw %.0f", a.timeIntervalSince(start) * 1000, b.timeIntervalSince(a) * 1000))
        }
    }
}
