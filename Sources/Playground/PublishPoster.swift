import CoreGraphics
import Foundation
import ImageIO

/// The poster as the platform takes it: a 2:3 JPEG, at most 1024×1536 and 1 MiB,
/// carrying nothing but its pixels. A photo says where it was taken, so every
/// picture is drawn again and its metadata left behind, the app's own included.
enum PublishPoster {
    static let maxWidth = 1024

    // MARK: The part that is used

    /// A 2:3 rectangle inside an image, in pixels from its top left.
    struct Crop: Equatable {
        let image: CGSize
        private(set) var rect: CGRect

        /// As much of the image as fits, from its middle.
        init(of image: CGSize) {
            self.image = image
            let width = min(image.width, image.height / 1.5)
            rect = CGRect(x: (image.width - width) / 2, y: (image.height - width * 1.5) / 2,
                          width: width, height: width * 1.5)
        }

        private var minWidth: CGFloat { min(image.width, image.height / 1.5, 64) }

        mutating func move(by offset: CGSize) {
            rect.origin.x = min(max(0, rect.minX + offset.width), image.width - rect.width)
            rect.origin.y = min(max(0, rect.minY + offset.height), image.height - rect.height)
        }

        /// Pulls one corner to `point`; the opposite one stays where it is.
        mutating func pull(right: Bool, bottom: Bool, to point: CGPoint) {
            let anchor = CGPoint(x: right ? rect.minX : rect.maxX, y: bottom ? rect.minY : rect.maxY)
            let across = right ? point.x - anchor.x : anchor.x - point.x
            let down = bottom ? point.y - anchor.y : anchor.y - point.y
            let room = min(right ? image.width - anchor.x : anchor.x,
                           (bottom ? image.height - anchor.y : anchor.y) / 1.5)
            let width = min(max(across, down / 1.5, minWidth), room)
            rect = CGRect(x: right ? anchor.x : anchor.x - width, y: bottom ? anchor.y : anchor.y - width * 1.5,
                          width: width, height: width * 1.5)
        }

        /// Larger or smaller about its middle.
        mutating func scale(by factor: CGFloat) {
            let width = min(max(rect.width * factor, minWidth), image.width, image.height / 1.5)
            rect = CGRect(x: rect.midX - width / 2, y: rect.midY - width * 0.75, width: width, height: width * 1.5)
            move(by: .zero)
        }

        /// Whole pixels, and an even width, so that the height is exactly half
        /// as much again.
        var pixels: CGRect {
            let width = CGFloat(Int(rect.width + 0.01) / 2 * 2), height = width * 1.5
            return CGRect(x: min(rect.minX.rounded(), image.width - width),
                          y: min(rect.minY.rounded(), image.height - height), width: width, height: height)
        }
    }

    // MARK: Reading one

    /// The picture in a file or on the pasteboard, turned the right way up. Nil
    /// when it is not one.
    static func image(_ source: CGImageSource?) -> CGImage? {
        source.flatMap {
            CGImageSourceCreateThumbnailAtIndex($0, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 4096,
            ] as CFDictionary)
        }
    }

    // MARK: Writing one

    static func jpeg(_ image: CGImage, crop: Crop) throws -> Data {
        let part = crop.pixels
        let width = min(maxWidth, Int(part.width)), height = width / 2 * 3
        // sRGB, because that is what a JPEG that names no colour space is.
        guard width >= 2, let cut = image.cropping(to: part), let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: sRGB, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw PublishError("Image is too small")
        }
        let frame = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.fill(frame)
        context.interpolationQuality = .high
        context.draw(cut, in: frame)
        guard let drawn = context.makeImage() else { throw PublishError("Could not draw the poster") }
        for quality in [0.9, 0.8, 0.65, 0.5, 0.35, 0.2] {
            let data = NSMutableData()
            guard let file = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { break }
            CGImageDestinationAddImage(file, drawn, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            guard CGImageDestinationFinalize(file), let bare = bare(data as Data) else { break }
            if bare.count <= CommunityHTTP.maxPosterBytes { return bare }
        }
        throw PublishError("Could not write the poster")
    }

    /// Why a finished poster may not be sent. The last thing asked before it is.
    static func problem(in data: Data) -> String? {
        guard data.count <= CommunityHTTP.maxPosterBytes else { return "Poster is over 1 MB" }
        guard let (width, height) = size(of: data), width <= maxWidth, width * 3 == height * 2 else {
            return "Poster is not a 2:3 JPEG"
        }
        return bare(data) == data ? nil : "Poster has metadata"
    }

    // MARK: JPEG segments

    /// Everything before the picture itself is a run of segments, each `FF`, a
    /// marker, and its length. `body` gets each one's marker and range; the
    /// result is where the picture starts, or nil if this is not a JPEG.
    private static func segments(_ bytes: [UInt8], _ body: (UInt8, Range<Int>) -> Void) -> Int? {
        guard bytes.starts(with: [0xFF, 0xD8, 0xFF]) else { return nil }
        var at = 2
        while at + 4 <= bytes.count, bytes[at] == 0xFF {
            let marker = bytes[at + 1]
            if marker == 0xDA { return at }
            let end = at + 2 + Int(bytes[at + 2]) << 8 + Int(bytes[at + 3])
            guard end <= bytes.count, end >= at + 4 else { return nil }
            body(marker, at..<end)
            at = end
        }
        return nil
    }

    /// The same picture without its APP1 to APP15 and comment segments, which is
    /// where EXIF, GPS, IPTC, XMP, thumbnails and colour profiles are kept.
    static func bare(_ data: Data) -> Data? {
        let bytes = [UInt8](data)
        var kept: [UInt8] = [0xFF, 0xD8]
        guard let picture = segments(bytes, { marker, range in
            if !(0xE1...0xEF).contains(marker), marker != 0xFE { kept += bytes[range] }
        }) else { return nil }
        return Data(kept + bytes[picture...])
    }

    static func size(of data: Data) -> (width: Int, height: Int)? {
        let bytes = [UInt8](data)
        var size: (Int, Int)?
        let picture = segments(bytes) { marker, range in
            guard (0xC0...0xCF).contains(marker), ![0xC4, 0xC8, 0xCC].contains(marker), range.count >= 9 else { return }
            let at = range.lowerBound
            size = (Int(bytes[at + 7]) << 8 + Int(bytes[at + 8]), Int(bytes[at + 5]) << 8 + Int(bytes[at + 6]))
        }
        return picture == nil ? nil : size
    }
}
