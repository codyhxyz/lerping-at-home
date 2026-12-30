import Foundation

struct ImportReviewMatch: Hashable {
    let entry: LerpRotationEntry
    let sourceDigest: String

    /// Recheck on the explicit action: disk can change while the sheet is up.
    func matches(_ shader: LerpShader) -> Bool {
        guard shader.name == entry.shader else { return false }
        return PortableReference.digest(Data(shader.source.utf8)) == sourceDigest
    }
}

struct ImportReviewSummary {
    struct Item {
        var title: String
        var detail: String
        var match: ImportReviewMatch?
        /// Where it is, when it is in the app and that collection is not installed.
        var home: LerpCollection?
    }

    var title: String
    var authors: [String] = []
    var lineage: String?
    var license: String?
    var items: [Item]

    var matches: [ImportReviewMatch] {
        var seen = Set<ImportReviewMatch>()
        return items.compactMap(\.match).filter { seen.insert($0).inserted }
    }
    var homes: [LerpCollection] {
        var seen = Set<LerpCollectionID>()
        return items.compactMap(\.home).filter { seen.insert($0.id).inserted }
    }
}

/// Review never fetches, installs, or runs incoming content. Safe actions only
/// refer to exact looks already in the installed catalog.
enum ImportReviewRequest {
    enum ReviewError: LocalizedError {
        case invalidLink, unsupportedFile, invalidArchive, noLongerAvailable, rotationNotSaved

        var errorDescription: String? {
            switch self {
            case .invalidLink: return "This is not a valid Lerping v1 share link."
            case .unsupportedFile: return "Choose a .lerplook, .lerpplaylist, or .lerppiece file."
            case .invalidArchive: return "The Piece archive does not match its source or asset references."
            case .noLongerAvailable: return "An installed look changed or disappeared. Reopen the review to check it again."
            case .rotationNotSaved: return "The rotation could not be saved."
            }
        }
    }

    static let extensions = ["lerplook", "lerpplaylist", "lerppiece"]

    private static func reference(for url: URL) -> PortableReference? {
        PortableLinks.parse(url.absoluteString) ?? PortableLinks.parsePostcard(url.absoluteString)
    }

    static func accepts(_ url: URL) -> Bool {
        if url.isFileURL { return extensions.contains(url.pathExtension.lowercased()) }
        return url.scheme?.lowercased() == "lerp" || reference(for: url) != nil
    }

    static func review(_ url: URL, in catalog: LerpCollectionCatalog,
                       installed: LerpInstalledCollections?) throws -> ImportReviewSummary {
        let index = LocalIndex(catalog, installed)
        if !url.isFileURL {
            guard let ref = reference(for: url) else { throw ReviewError.invalidLink }
            switch index.records[ref] {
            case .piece(let piece): return index.summary(piece)
            case .look(let look): return index.summary(look)
            case nil: return ImportReviewSummary(title: "Review Share Link", items: [index.unavailable(ref)])
            }
        }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        switch url.pathExtension.lowercased() {
        case "lerplook":
            return index.summary(try PortableLook.decode(AssetSafety.readFile(url, limit: 1_048_576)))
        case "lerpplaylist":
            let playlist = try PortablePlaylist.decode(AssetSafety.readFile(url, limit: 1_048_576))
            return ImportReviewSummary(title: playlist.title, items: playlist.looks.map { ref in
                if case .look(let look) = index.records[ref] { return index.lookItem(look) }
                return index.unavailable(ref)
            })
        case "lerppiece":
            let archive = try AssetSafety.preflightPieceArchive(at: url)
            guard let json = try archive.decodedMember("piece.json", limit: 1_048_576),
                  let source = try archive.decodedMember("piece.metal", limit: 2_097_152) else { throw ReviewError.invalidArchive }
            let piece = try PortablePiece.decode(json)
            guard piece.source == "blob:sha256:\(PortableReference.digest(source))",
                  Set(piece.assets.keys) == archive.paths.subtracting(["piece.json", "piece.metal"]) else {
                throw ReviewError.invalidArchive
            }
            for (path, asset) in piece.assets {
                guard let bytes = try archive.decodedMember(path),
                      PortableReference.digest(bytes) == asset.sha256 else { throw ReviewError.invalidArchive }
            }
            return index.summary(piece)
        default: throw ReviewError.unsupportedFile
        }
    }

    private struct LocalIndex {
        let bySource: [String: PortableInstalledPiece]
        let byReference: [PortableReference: PortableInstalledPiece]
        let records: [PortableReference: PortableLineage.Record]
        /// The collections of those not installed, by shader.
        let homes: [String: LerpCollection]

        init(_ catalog: LerpCollectionCatalog, _ installed: LerpInstalledCollections?) {
            let away = catalog.shaders.filter { installed?.isInstalled($0) == false }
            let homes = Dictionary(uniqueKeysWithValues: away.compactMap { shader in
                LerpCollection.builtInID(of: shader).flatMap(catalog.collection).map { (shader.name, $0) }
            })
            let pieces = catalog.shaders.compactMap { try? PortableInstalledPiece($0) }
            var sources: [String: PortableInstalledPiece] = [:]
            var refs: [PortableReference: PortableInstalledPiece] = [:]
            var records: [PortableReference: PortableLineage.Record] = [:]
            // A portable source alone does not distinguish two installed copies.
            // One that is installed is the one that is meant.
            for group in Dictionary(grouping: pieces, by: { $0.piece.source }).values {
                let here = group.filter { homes[$0.shader.name] == nil }, choice = here.isEmpty ? group : here
                guard choice.count == 1 else { continue }
                let local = choice[0]
                sources[local.piece.source] = local
                refs[local.reference] = local
                records[local.reference] = .piece(local.piece)
                for entry in [local.shader].rotationEntries() {
                    guard let look = try? local.look(for: entry), let ref = try? look.reference() else { continue }
                    records[ref] = .look(look)
                }
            }
            bySource = sources
            byReference = refs
            self.records = records
            self.homes = homes
        }

        func summary(_ piece: PortablePiece) -> ImportReviewSummary {
            let local = piece.assets.isEmpty ? bySource[piece.source] : nil
            let title = piece.title ?? local?.shader.displayName ?? "Piece"
            let match = local.map { ImportReviewMatch(entry: LerpRotationEntry(shader: $0.shader.name, preset: nil),
                                                     sourceDigest: $0.sourceDigest) }
            return ImportReviewSummary(title: title, authors: piece.authors ?? local?.metadata.authors ?? [],
                                       lineage: lineage(piece.remixedFrom ?? local?.metadata.remixedFrom),
                                       license: piece.license ?? local?.metadata.license,
                                       items: [item(title, match, missing: "No exact installed source-only Piece.")])
        }

        func summary(_ look: PortableLook) -> ImportReviewSummary {
            ImportReviewSummary(title: look.title, authors: look.authors, lineage: lineage(look.remixedFrom),
                                license: look.license, items: [lookItem(look)])
        }

        func lookItem(_ look: PortableLook) -> ImportReviewSummary.Item {
            guard let local = byReference[look.piece] else {
                return item(look.title, nil, missing: "The exact Piece is not installed.")
            }
            guard let entry = try? local.entry(matching: look) else {
                return item(look.title, nil, missing: "The tuning or preset does not match a saved look.")
            }
            return item(look.title, ImportReviewMatch(entry: entry, sourceDigest: local.sourceDigest))
        }

        func unavailable(_ ref: PortableReference) -> ImportReviewSummary.Item {
            item("\(ref.kind.rawValue.capitalized) · \(ref.sha256.prefix(12))…", nil,
                 missing: "Missing locally. No download or installation was attempted.")
        }

        private func item(_ title: String, _ match: ImportReviewMatch?, missing: String = "") -> ImportReviewSummary.Item {
            guard let match else { return .init(title: title, detail: missing) }
            if let home = homes[match.entry.shader] { return .init(title: title, detail: "In \(home.title)", home: home) }
            return .init(title: title, detail: "Installed · \(match.entry.key)", match: match)
        }

        private func lineage(_ parent: PortableReference?) -> String? {
            guard let parent else { return nil }
            let resolution = PortableLineage.resolve(from: parent) { records[$0] }
            var trail = resolution.credits.map { credit in
                let who = credit.authors.isEmpty ? "uncredited" : credit.authors.joined(separator: ", ")
                return "\(credit.reference.kind.rawValue) \(credit.reference.sha256.prefix(12))… (\(who))"
            }
            switch resolution.end {
            case .root: break
            case .missing(let ref): trail.append("\(ref.kind.rawValue) \(ref.sha256.prefix(12))… (not installed)")
            case .cycle: trail.append("cycle detected")
            case .hopLimit: trail.append("more ancestors not shown")
            }
            return "Remixed from " + trail.joined(separator: " → ")
        }
    }
}
