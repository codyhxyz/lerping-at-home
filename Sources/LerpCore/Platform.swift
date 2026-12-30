/// The few names that differ between AppKit and UIKit, so the engine is one
/// copy of the code on the Mac and on iPad and iPhone.
///
/// Only what the renderer needs. The gallery, the collections strip and the
/// rest of the Mac's windows are AppKit's alone and are left out of the iOS
/// build (`ios/project.yml`); the iOS app has its own.
#if os(macOS)
import AppKit

public typealias LerpColor = NSColor
public typealias LerpFont = NSFont
public typealias LerpFontDescriptor = NSFontDescriptor
public typealias LerpImage = NSImage
public typealias LerpScreen = NSScreen
#else
import UIKit

public typealias LerpColor = UIColor
public typealias LerpFont = UIFont
public typealias LerpFontDescriptor = UIFontDescriptor
public typealias LerpImage = UIImage
public typealias LerpScreen = UIScreen
#endif

extension LerpFontDescriptor.FeatureKey {
    #if os(macOS)
    static let lerpType = typeIdentifier, lerpSelector = selectorIdentifier
    #else
    static let lerpType = type, lerpSelector = selector
    #endif
}

extension LerpColor {
    convenience init(lerpSRGBRed red: CGFloat, green: CGFloat, blue: CGFloat, alpha: CGFloat) {
        #if os(macOS)
        self.init(srgbRed: red, green: green, blue: blue, alpha: alpha)
        #else
        self.init(red: red, green: green, blue: blue, alpha: alpha)
        #endif
    }
}

extension LerpImage {
    /// One point to the pixel, as every still is laid out.
    static func lerp(_ image: CGImage) -> LerpImage {
        #if os(macOS)
        LerpImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        #else
        LerpImage(cgImage: image)
        #endif
    }
}
