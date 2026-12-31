import Foundation

// The captures and objects that two of the built-in collections are drawn from
// are nine tenths of what the app would weigh, so the app people download leaves
// them out and names them here. A collection's are fetched when it is installed
// and deleted when it is removed. docs/collections.md, "Packs".

/// What a built-in collection draws from that did not come with the app.
public struct LerpPack: Codable, Equatable, Sendable {
    /// One download. A `.tar` is unpacked where it lands, into `unpacked` bytes.
    public struct File: Codable, Equatable, Sendable {
        public let name: String
        public let sha256: String
        public let bytes: Int
        public let unpacked: Int?
        var isArchive: Bool { unpacked != nil }
    }

    public let files: [File]
    public var bytes: Int { files.reduce(0) { $0 + $1.bytes } }
}

public enum LerpPacks {
    static let splats = LerpCollection.builtInID(shelf: "Splats"), simReady = LerpCollection.builtInID(shelf: "SimReady")
    /// Written by `scripts/release-pack.py`. A build that carries everything,
    /// which is any that was not released, has none.
    static let catalogFile = "packs.json"
    /// Keeps a test's packs apart from the user's, and may hold a catalog of its own.
    static let folderVariable = "LERP_PACKS"
    static let manifestFile = "pack.json"

    /// By the collection's slug.
    public static let catalog: [String: LerpPack] = {
        let test = ProcessInfo.processInfo.environment[folderVariable].map { URL(fileURLWithPath: $0) }
        for folder in [test].compactMap({ $0 }) + LerpBundleResources.bundles.compactMap(\.resourceURL) {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(catalogFile)) else { continue }
            do { return try JSONDecoder().decode([String: LerpPack].self, from: data) }
            catch { fatalError("\(catalogFile) does not read: \(error)") }
        }
        return [:]
    }()

    /// `~/Library/Application Support/Lerping/Packs`, sandbox home first. The
    /// screensaver reads what the app put there.
    public static func directories() -> [URL] {
        if let test = ProcessInfo.processInfo.environment[folderVariable] { return [URL(fileURLWithPath: test)] }
        return LerpFileLocations.homeDirectories(appending: "Library/Application Support/Lerping/Packs")
    }

    /// What a collection's pack is, whether or not it is here. Nil when it came with the app.
    public static func pack(of id: LerpCollectionID) -> LerpPack? { id.isBuiltIn ? catalog[id.slug] : nil }

    /// The folders of a collection's pack that are here.
    static func folders(of slug: String) -> [URL] {
        guard catalog[slug] != nil else { return [] }
        return directories().map { $0.appendingPathComponent(slug) }.filter {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent(manifestFile).path)
        }
    }

    public static func isHere(_ id: LerpCollectionID) -> Bool { !folders(of: id.slug).isEmpty }

    /// Whether what is here is what this version of the app would fetch.
    public static func isCurrent(_ id: LerpCollectionID) -> Bool {
        guard let pack = pack(of: id), let folder = folders(of: id.slug).first else { return false }
        return files(in: folder) == pack.files
    }

    /// What a pack's folder says it was made from.
    static func files(in folder: URL) -> [LerpPack.File] {
        (try? JSONDecoder().decode([LerpPack.File].self, from: Data(contentsOf: folder.appendingPathComponent(manifestFile)))) ?? []
    }

    /// Whether a capture in a pack's folder is one the app named, which was
    /// checked against its digest on the way in.
    static func vouches(for file: URL) -> Bool {
        let folder = file.deletingLastPathComponent()
        return folders(of: folder.lastPathComponent).contains { $0.standardizedFileURL == folder.standardizedFileURL }
            && file.resolvingSymlinksInPath().path == file.standardizedFileURL.path
    }

    /// A pack arrived or went: whatever was looked for and not found, or found,
    /// is looked for again.
    public static func changed() {
        LerpSplatAssets.forget()
        LerpSimReady.forget()
    }
}

extension LerpCollectionCatalog {
    /// The built-in collections that this Mac can run and would have to download.
    public func awaits(_ id: LerpCollectionID) -> Bool {
        LerpPacks.pack(of: id) != nil && !LerpPacks.isHere(id)
    }
}

extension LerpShader {
    /// The collection whose pack holds what this is drawn from: its own, or for
    /// a copy the user made the one that was copied.
    var pack: LerpCollectionID? {
        guard !LerpPacks.catalog.isEmpty else { return nil }
        if requirements.contains(LerpSimReady.requirement) { return LerpPacks.simReady }
        guard let parts = dataProviderName?.split(separator: ":"), parts.count >= 3, parts[0] == "splat",
              LerpPacks.pack(of: LerpPacks.splats)?.files.contains(where: { $0.name == parts[2] + ".lsplat" }) == true
        else { return nil }
        return LerpPacks.splats
    }

    /// Whether what it draws has yet to be downloaded.
    public var awaitsPack: Bool { pack.map { !LerpPacks.isHere($0) } ?? false }
}
