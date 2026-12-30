import AppKit

/// `--collections-snapshot`: the strip of built-in collections as Discover
/// draws it, to a PNG at Retina scale. No window, no Metal device and nothing
/// rendered: a poster that is not already on disk is its title.
enum CollectionsSnapshot {
    static func run(_ args: [String]) {
        guard let path = PreviewMain.flagValue(args, "--collections-snapshot"), !path.hasPrefix("--") else {
            PreviewMain.fail("--collections-snapshot needs a path")
        }
        guard let directory = ShaderLocations.repoShaderDirectory() else { PreviewMain.fail("no Sources/Shaders here") }
        let catalog = LerpCollectionCatalog(shaders: LerpShaderFolders(builtIn: [directory]).shaders(), downloads: [])
        let (width, height) = PreviewMain.size(args, default: (960, 780))
        let folder = PreviewMain.flagValue(args, "--posters").map { URL(fileURLWithPath: $0, isDirectory: true) }
        let installed = Set((PreviewMain.flagValue(args, "--installed") ?? "").split(separator: ",").map(String.init))

        // Buttons and labels want an application to have been made. It never runs.
        _ = NSApplication.shared
        let backdrop = Backdrop(frame: NSRect(x: 0, y: 0, width: width, height: height))
        backdrop.appearance = NSAppearance(named: .darkAqua)
        let strip = CollectionStripView(frame: backdrop.bounds)
        backdrop.addSubview(strip)

        let stills = RotationThumbnails(searchURLs: [directory], recipe: .poster,
                                        readOnlyDirectories: [folder].compactMap { $0 }
                                            + RotationThumbnails.installedSaverDirectories())
        var found: [String] = [], missing: [String] = []
        strip.onNeedPoster = { slug in
            guard let collection = catalog.collections.first(where: { $0.id.slug == slug }) else { return }
            let file = folder.flatMap { named(slug, in: $0) } ?? catalog.cover(of: collection)
                .flatMap { stills.existingURL(entry: $0.entry, source: $0.shader.source) }
            let image = file.flatMap(RotationThumbnails.decodedImage(at:))
            strip.setPoster(image.map(CollectionPoster.image) ?? .missing(nil), for: slug)
            if image == nil { missing.append(slug) } else { found.append(slug) }
        }
        let tiers: [(String, LerpCollection.Tier)] = [("Recommended", .recommended), ("Extras", .extra)]
        strip.show(tiers.map { title, tier in
            .init(title: title, cards: catalog.collections.filter { $0.tier == tier }.map { collection in
                let isInstalled = installed.contains(collection.id.slug)
                return .init(id: collection.id.slug, title: collection.title, summary: collection.summary,
                             control: .button(isInstalled ? "Remove" : "Install", prominent: !isInstalled))
            })
        })
        backdrop.layoutSubtreeIfNeeded()
        if let slug = PreviewMain.flagValue(args, "--card") {
            guard catalog.collections.contains(where: { $0.id.slug == slug }) else { PreviewMain.fail("no collection \(slug)") }
            strip.reveal(slug)
            backdrop.layoutSubtreeIfNeeded()
        }

        guard let picture = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width * 2, pixelsHigh: height * 2,
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { PreviewMain.fail("no room for \(width)x\(height)") }
        picture.size = backdrop.bounds.size
        backdrop.cacheDisplay(in: backdrop.bounds, to: picture)
        guard let png = picture.representation(using: .png, properties: [:]) else { PreviewMain.fail("could not make a PNG") }
        do { try png.write(to: URL(fileURLWithPath: path)) } catch { PreviewMain.fail(error.localizedDescription) }
        print("wrote \(path)")
        print("posters: \(found.isEmpty ? "none" : found.joined(separator: " "))")
        if !missing.isEmpty { print("no poster on disk: \(missing.joined(separator: " "))") }
    }

    /// `scenes.png`, or any other image called after the collection.
    private static func named(_ slug: String, in folder: URL) -> URL? {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .first { $0.deletingPathExtension().lastPathComponent == slug }
    }

    private final class Backdrop: NSView {
        override func draw(_ dirtyRect: NSRect) {
            NSColor.windowBackgroundColor.setFill()
            bounds.fill()
        }
    }
}
