import XCTest
@testable import Lerping

/// Every screensaver, drawn here and held against the still the Mac baked for
/// its card: the same source, time and seed, so the same picture. Looks are
/// dealt into four tests so that a failure names a quarter and not the lot.
final class LooksTests: XCTestCase {
    func testLooks1() throws { try compare(quarter: 0) }
    func testLooks2() throws { try compare(quarter: 1) }
    func testLooks3() throws { try compare(quarter: 2) }
    func testLooks4() throws { try compare(quarter: 3) }

    private let limit = 4.0

    private func compare(quarter: Int) throws {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let shaders = ShaderLibrary(device: device).discover()
        XCTAssertGreaterThan(shaders.count, 70)
        let jobs = RotationThumbnails.cards(for: shaders).enumerated()
            .filter { $0.offset % 4 == quarter }.map(\.element)
        let folder = URL.temporaryDirectory.appending(path: "looks-\(quarter)-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let here = RotationThumbnails(searchURLs: [], recipe: .card, directory: folder)
        XCTAssertEqual(here.renderMissing(jobs).failed, [])
        for job in jobs {
            let name = here.fileName(entry: job.entry, source: job.shader.source)
            let mine = folder.appending(path: name)
            let theirs = try XCTUnwrap(RotationThumbnails.bundledDirectories().first).appending(path: name)
            guard let a = RotationThumbnails.decodedImage(at: mine)?.cgImage,
                  let b = RotationThumbnails.decodedImage(at: theirs)?.cgImage else {
                XCTFail("\(job.entry.key): no picture"); continue
            }
            let difference = Self.difference(a, b)
            print(String(format: "LOOK %@ %.2f", job.entry.key, difference))
            if difference >= limit, let shots = ProcessInfo.processInfo.environment["SHOTS"] {
                try? FileManager.default.copyItem(at: mine, to: URL(filePath: shots).appending(path: "here-\(name)"))
                try? FileManager.default.copyItem(at: theirs, to: URL(filePath: shots).appending(path: "mac-\(name)"))
            }
            XCTAssertLessThan(difference, limit, "\(job.entry.key) differs from the Mac's")
        }
    }

    /// Mean difference per channel, out of 255, between pictures shrunk to a
    /// quarter. At full size a halftone's dot edges, which each encoder softens
    /// its own way, count for more than a wrong colour would.
    private static func difference(_ a: CGImage, _ b: CGImage) -> Double {
        guard a.width == b.width, a.height == b.height else { return 255 }
        let x = shrunk(a), y = shrunk(b)
        return Double(zip(x, y).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(x.count)
    }

    private static func shrunk(_ image: CGImage) -> [UInt8] {
        let width = image.width / 4, height = image.height / 4
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { bytes in
            let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                    bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return pixels
    }
}
