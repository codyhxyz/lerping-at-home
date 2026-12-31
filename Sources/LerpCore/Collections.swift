import Foundation
import os

// Collections: named, ordered sets of screensavers, built in or downloaded.
// The contract, shared with the platform Worker, is docs/collections.md.

// MARK: - Ids

/// `owner/slug`. Both halves are lower-case ASCII with no dots or slashes, so
/// the same id is also a folder (`owner.slug`) and a shader-name prefix
/// (`owner.slug.`) that split back into it exactly.
public struct LerpCollectionID: Hashable, Sendable, CustomStringConvertible {
    /// The owner of everything built in. Nobody can publish or download as it.
    public static let builtInOwner = "lerping"

    public let owner: String
    public let slug: String

    public init?(owner: some StringProtocol, slug: some StringProtocol) {
        guard Self.isValid(owner), Self.isValid(slug) else { return nil }
        self.owner = String(owner)
        self.slug = String(slug)
    }

    /// From `owner/slug`.
    public init?(_ text: String) { self.init(text, separator: "/") }

    /// From `owner.slug`, the folder a download is kept in.
    public init?(directoryName: String) { self.init(directoryName, separator: ".") }

    private init?(_ text: String, separator: Character) {
        let parts = text.split(separator: separator, omittingEmptySubsequences: false)
        guard parts.count == 2 else { return nil }
        self.init(owner: parts[0], slug: parts[1])
    }

    /// `^[a-z0-9][a-z0-9-]{0,38}[a-z0-9]$`
    public static func isValid(_ part: some StringProtocol) -> Bool {
        let bytes = Array(part.utf8)
        func isWord(_ byte: UInt8) -> Bool { (97...122).contains(byte) || (48...57).contains(byte) }
        return (2...40).contains(bytes.count) && isWord(bytes[0]) && isWord(bytes[bytes.count - 1])
            && bytes.allSatisfy { isWord($0) || $0 == 45 }
    }

    public var description: String { owner + "/" + slug }
    public var directoryName: String { owner + "." + slug }
    public var isBuiltIn: Bool { owner == Self.builtInOwner }

    /// What a shader this collection brought is called on this Mac. The prefix
    /// is what keeps a download from taking a built-in or personal name.
    public func shaderName(_ short: String) -> String { directoryName + "." + short }

    /// `shaderName` undone; nil for a name with no such prefix.
    public static func split(shaderName name: String) -> (id: LerpCollectionID, short: String)? {
        let parts = name.split(separator: ".", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, !parts[2].isEmpty,
              let id = LerpCollectionID(owner: parts[0], slug: parts[1]) else { return nil }
        return (id, String(parts[2]))
    }
}

extension LerpCollectionID: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let id = LerpCollectionID(try container.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "not an owner/slug id")
        }
        self = id
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

// MARK: - Items

/// One thing in a collection: a look, or every look of a shader.
public struct LerpCollectionItem: Hashable, Sendable {
    public let title: String
    /// `shader` for its declared defaults, `shader/Preset`, or `shader/*` for
    /// every look, under the name the shader has on this Mac.
    public let look: LerpRotationEntry

    public init(title: String, look: LerpRotationEntry) {
        self.title = title
        self.look = look
    }

    /// An item as a listing spells it. One with a `source` brings its own
    /// shader, by its short name; one without names a built-in.
    public init(title: String, shader: String, preset: String?, source: String?, in id: LerpCollectionID) {
        self.init(title: title, look: LerpRotationEntry(shader: source == nil ? shader : id.shaderName(shader),
                                                        preset: preset))
    }

    /// The looks this item means, as `shader` declares them today. Empty when
    /// it names a preset the file no longer has.
    public func looks(of shader: LerpShader) -> [LerpRotationEntry] {
        let all = [shader].rotationEntries()
        if look.isWholeShader { return all }
        if let name = look.preset {
            return shader.preset(named: name).map { [LerpRotationEntry(shader: shader.name, preset: $0.name)] } ?? []
        }
        if all.contains(look) { return [look] }
        // `rotationEntries` lists a preset in place of Defaults when the two
        // are the same picture; that preset is the look this item means.
        let defaults = shader.defaultParameterValues()
        return Array(all.filter { shader.parameterValues(for: $0).rendersSameLook(as: defaults) }.prefix(1))
    }
}

// MARK: - A collection

public struct LerpCollection: Identifiable, Equatable, Sendable {
    /// Which labelled run of the strip a built-in collection sits in.
    public enum Tier: String, Sendable { case recommended, extra }

    public let id: LerpCollectionID
    public let title: String
    public let summary: String
    public let author: String
    /// Nil for a community collection.
    public let tier: Tier?
    /// The look whose still is the poster when there is no `posterURL`.
    public let cover: LerpRotationEntry
    public let items: [LerpCollectionItem]
    public let posterURL: URL?

    public init(id: LerpCollectionID, title: String, summary: String, author: String, tier: Tier? = nil,
                cover: LerpRotationEntry, items: [LerpCollectionItem], posterURL: URL? = nil) {
        self.id = id
        self.title = title
        self.summary = summary
        self.author = author
        self.tier = tier
        self.cover = cover
        self.items = items
        self.posterURL = posterURL
    }

    /// Every shader an item names, once each, in item order.
    public var shaderNames: [String] {
        var seen = Set<String>()
        return items.map(\.look.shader).filter { seen.insert($0).inserted }
    }

    // MARK: Built in

    /// What the shader files cannot say about their shelves. `covers` is in
    /// order of preference: the first of Scenes' is drawn with Minecraft's
    /// textures, so a Mac without the game needs the second.
    static let shelfFacts: [(shelf: String, tier: Tier, summary: String, covers: [String])] = [
        ("Scenes", .recommended, "Places to rest your eyes on.", ["lantern-hill", "dusk-terrain"]),
        ("Splats", .recommended, "Real places and objects, captured in 3D.", ["splat-castle"]),
        ("Simulations", .recommended, "Systems that grow, flow and settle.", ["ink-fluid"]),
        ("Abstract", .recommended, "Light, glass and moving form.", ["prism-caustics"]),
        ("SimReady", .extra, "NVIDIA's robot-training objects, dropped, sorted and taken apart.", ["simready-spill"]),
        ("Fractals", .extra, "Endless detail, slowly explored.", ["mandelbulb"]),
        ("Gradients", .extra, "Slow washes of color.", ["mesh-gradient"]),
        ("Patterns", .extra, "Dots, waves and print textures.", ["halftone-cmyk"]),
        ("Minecraft", .extra, "Worlds drawn with your own copy of the game.", ["overworld"]),
    ]

    /// The collection made of one shelf: `Scenes` is `lerping/scenes`.
    public static func builtInID(shelf: String) -> LerpCollectionID {
        LerpCollectionID(owner: LerpCollectionID.builtInOwner, slug: shelf.lowercased())!
    }

    /// The built-in collection a shader belongs to, by its own
    /// `// lerp-category:`. Nil for one that is not built in, or names no shelf.
    public static func builtInID(of shader: LerpShader) -> LerpCollectionID? {
        guard shader.isBuiltIn else { return nil }
        let category = shader.category
        return category == LerpShaderCategory.other ? nil : builtInID(shelf: category)
    }

    /// The built-in collections that have a shader among `shaders`, the app's own
    /// files, in the order they are shown: recommended first.
    public static func builtIn(from shaders: [LerpShader]) -> [LerpCollection] {
        let shelves = Dictionary(grouping: shaders.filter(\.isBuiltIn), by: \.category)
        return shelfFacts.compactMap { facts in
            guard let members = shelves[facts.shelf], let first = members.first else { return nil }
            let cover = facts.covers.lazy.compactMap(members.named).first ?? first
            return LerpCollection(
                id: builtInID(shelf: facts.shelf), title: facts.shelf, summary: facts.summary,
                author: "Lerping@Home", tier: facts.tier,
                cover: coverLook(of: cover),
                items: members.map { LerpCollectionItem(title: $0.cardTitle, look: .wholeShader($0.name)) })
        }
    }

    /// The look a shader is a poster in: as its author left it.
    private static func coverLook(of shader: LerpShader) -> LerpRotationEntry {
        LerpCollectionItem(title: shader.cardTitle, look: LerpRotationEntry(shader: shader.name)).looks(of: shader)[0]
    }

    /// Every still one of these collections' posters may be, here or on a Mac
    /// that can run less of them: what is baked into a bundle for both.
    static func posters(from shaders: [LerpShader]) -> [RotationThumbnails.Job] {
        let shown = Set(builtIn(from: shaders).map(\.cover.shader))
        let others = Set(shelfFacts.flatMap(\.covers))
        return shaders.filter { shown.contains($0.name) || others.contains($0.name) }
            .map { RotationThumbnails.Job(entry: coverLook(of: $0), shader: $0) }
    }

    // MARK: Downloaded

    static let listingFile = "collection.json"
    static let posterFile = "poster"
    static let shadersFolder = "Shaders"

    /// The parts of a saved listing this side of the app needs. The full model
    /// is `Community.Listing`, in the playground.
    private struct SavedListing: Decodable {
        struct Item: Decodable { let title, shader: String; let preset, source: String? }
        let owner, slug, title, summary: String
        let items: [Item]
    }

    /// The download in `folder`, whose name must be the id of the listing inside.
    init(downloadedTo folder: URL) throws {
        let data = try Data(contentsOf: folder.appendingPathComponent(Self.listingFile))
        let saved = try JSONDecoder().decode(SavedListing.self, from: data)
        guard let id = LerpCollectionID(directoryName: folder.lastPathComponent), !id.isBuiltIn,
              id == LerpCollectionID(owner: saved.owner, slug: saved.slug), !saved.items.isEmpty else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let items = saved.items.map {
            LerpCollectionItem(title: $0.title, shader: $0.shader, preset: $0.preset, source: $0.source, in: id)
        }
        let poster = folder.appendingPathComponent(Self.posterFile)
        self.init(id: id, title: saved.title, summary: saved.summary, author: saved.owner,
                  cover: items[0].look, items: items,
                  posterURL: FileManager.default.fileExists(atPath: poster.path) ? poster : nil)
    }
}

// MARK: - What is installed

/// The `collections` field of the rotation record: which collections are in
/// this Mac's workspace, and the shaders each downloaded one brings.
///
/// Held as an optional everywhere, and the nil matters: nobody has chosen yet,
/// so everything on disk is installed. That is a different thing from an empty
/// value, which installs only what belongs to no collection.
public struct LerpInstalledCollections: Equatable, Sendable {
    /// By id. Empty for a built-in collection, whose shaders say so themselves.
    /// Keys are kept as found, so nothing is lost to a rule about their shape.
    public let brings: [String: [String]]
    private let named: Set<String>

    public init(_ brings: [String: [String]] = [:]) {
        self.brings = brings
        named = Set(brings.values.joined())
    }

    /// Every shelf this build knows — including one with nothing on it today,
    /// such as Minecraft before the game is there — and every download.
    /// Not one that is still to be downloaded: that is not on disk.
    static func everything(in catalog: LerpCollectionCatalog) -> LerpInstalledCollections {
        catalog.downloads.reduce(LerpInstalledCollections(Dictionary(
            uniqueKeysWithValues: LerpShaderCategory.shelves.map(LerpCollection.builtInID(shelf:))
                .filter { !catalog.awaits($0) }.map { ($0.description, []) }
        ))) { $0.adding($1) }
    }

    public func contains(_ id: LerpCollectionID) -> Bool { brings[id.description] != nil }

    public func isInstalled(_ shader: LerpShader) -> Bool {
        switch shader.origin {
        case .personal: return true
        case .downloaded: return named.contains(shader.name)
        case .builtIn:
            guard let home = LerpCollection.builtInID(of: shader) else { return true }
            return contains(home) || named.contains(shader.name)
        }
    }

    /// Whether a download's list names it.
    func names(_ shader: String) -> Bool { named.contains(shader) }

    /// Built in, and here only because a download lists looks of it.
    func borrows(_ shader: LerpShader) -> Bool {
        guard names(shader.name), let home = LerpCollection.builtInID(of: shader) else { return false }
        return !contains(home)
    }

    func adding(_ collection: LerpCollection) -> LerpInstalledCollections {
        LerpInstalledCollections(brings.merging(
            [collection.id.description: collection.id.isBuiltIn ? [] : collection.shaderNames]) { _, new in new })
    }

    func removing(_ id: LerpCollectionID) -> LerpInstalledCollections {
        LerpInstalledCollections(brings.filter { $0.key != id.description })
    }
}

extension Array where Element == LerpShader {
    /// Those in the workspace, in the same order. A nil value is everything.
    func installed(in collections: LerpInstalledCollections?) -> [LerpShader] {
        guard let collections else { return self }
        return filter(collections.isInstalled)
    }
}

// MARK: - What there is

/// Everything on this Mac that could be installed, installed or not: what the
/// Collections UI shows and what installing and removing are worked out from.
/// `ShaderLibrary.catalog()` makes one.
public struct LerpCollectionCatalog: Sendable {
    /// `ShaderLibrary.discoverAll()`: what opens and plays.
    public let shaders: [LerpShader]
    /// The app's own files, one the user has saved over included. What is in a
    /// built-in collection, what is voted on and what posters are drawn from go
    /// by these: an edited Water is still the Water everyone else has.
    public let shipped: [LerpShader]
    /// Every download on disk, including one with nothing this Mac can run.
    public let downloads: [LerpCollection]
    /// Built-in, recommended first, then downloaded by title. One with no look
    /// this Mac can run is left out.
    public let collections: [LerpCollection]

    private let byName: [String: LerpShader]

    public init(shaders: [LerpShader], shipped: [LerpShader], downloads: [LerpCollection] = []) {
        self.shaders = shaders
        self.shipped = shipped
        self.downloads = downloads.sorted { ($0.title, $0.id.description) < ($1.title, $1.id.description) }
        let byName = Dictionary(uniqueKeysWithValues: shaders.map { ($0.name, $0) })
        self.byName = byName
        collections = LerpCollection.builtIn(from: shipped)
            + self.downloads.filter { !Self.looks(of: $0, among: byName).isEmpty }
    }

    public func collection(_ id: LerpCollectionID) -> LerpCollection? { collections.first { $0.id == id } }

    /// The shaders of a collection that this Mac has.
    public func shaders(of collection: LerpCollection) -> [LerpShader] {
        collection.shaderNames.compactMap { byName[$0] }
    }

    /// The looks a collection lists, once each, in its order.
    public func looks(of collection: LerpCollection) -> [LerpRotationEntry] {
        Self.looks(of: collection, among: byName)
    }

    /// What to draw the poster from when the collection has no image.
    public func cover(of collection: LerpCollection) -> RotationThumbnails.Job? {
        guard let shader = shipped.named(collection.cover.shader) ?? byName[collection.cover.shader],
              let look = LerpCollectionItem(title: collection.title, look: collection.cover).looks(of: shader).first
        else { return nil }
        return RotationThumbnails.Job(entry: look, shader: shader)
    }

    private static func looks(of collection: LerpCollection,
                              among shaders: [String: LerpShader]) -> [LerpRotationEntry] {
        var seen = Set<LerpRotationEntry>()
        return collection.items
            .flatMap { item in shaders[item.look.shader].map(item.looks(of:)) ?? [] }
            .filter { seen.insert($0).inserted }
    }
}

// MARK: - On disk

/// The folders shaders are read from. A file found in a later group replaces
/// one of the same name from an earlier one, so a download can never shadow a
/// built-in shader, and the user's own file shadows anything.
public struct LerpShaderFolders: Sendable {
    /// Each holds a folder per download, named `<owner>.<slug>`.
    public var collections: [URL]
    public var builtIn: [URL]
    public var personal: [URL]

    public init(collections: [URL] = [], builtIn: [URL] = [], personal: [URL] = []) {
        self.collections = collections
        self.builtIn = builtIn
        self.personal = personal
    }

    /// The downloads, with the folder each is in. A folder that is not named
    /// like a collection is somebody's half-finished download, and is not one.
    private func downloadFolders() -> [(folder: URL, collection: LerpCollection)] {
        var found: [LerpCollectionID: (folder: URL, collection: LerpCollection)] = [:]
        for root in collections {
            for folder in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            where LerpCollectionID(directoryName: folder.lastPathComponent)?.isBuiltIn == false {
                do {
                    let collection = try LerpCollection(downloadedTo: folder)
                    found[collection.id] = (folder, collection)
                } catch {
                    LerpRotation.log.error("""
                        unreadable collection \(folder.lastPathComponent, privacy: .public): \
                        \(error.localizedDescription, privacy: .public)
                        """)
                }
            }
        }
        return Array(found.values)
    }

    public func downloads() -> [LerpCollection] { downloadFolders().map(\.collection) }

    /// Every shader in these folders, one per name, by name.
    public func shaders() -> [LerpShader] {
        var byName: [String: LerpShader] = [:]
        func add(_ folder: URL, _ origin: LerpShaderOrigin, where accepts: (String) -> Bool = { _ in true }) {
            for url in ShaderLocations.metalFiles(in: folder) {
                guard let shader = LerpShader(contentsOf: url, origin: origin), accepts(shader.name) else { continue }
                byName[shader.name] = shader
            }
        }
        for (folder, collection) in downloadFolders() {
            add(folder.appendingPathComponent(LerpCollection.shadersFolder),
                .downloaded(from: collection.id, title: collection.title)) {
                LerpCollectionID.split(shaderName: $0)?.id == collection.id
            }
        }
        builtIn.forEach { add($0, .builtIn) }
        personal.forEach { add($0, .personal) }
        return byName.values.sorted { $0.name < $1.name }
    }

    /// What there is to install, of the shaders this Mac `runs`.
    public func catalog(runs: (LerpShader) -> Bool = { _ in true }) -> LerpCollectionCatalog {
        LerpCollectionCatalog(shaders: shaders().filter(runs), shipped: LerpShaderFolders(builtIn: builtIn).shaders().filter(runs),
                              downloads: downloads())
    }
}
