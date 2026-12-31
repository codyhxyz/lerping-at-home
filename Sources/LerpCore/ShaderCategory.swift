import Foundation

/// The shelf a shader sits on in the selector, declared in its own file:
///
///     // lerp-category: Scenes
///
/// A hundred cards in one undivided grid is a wall; a handful of named shelves
/// is something you can scan. The category is the file's to say, like its
/// caption and its data provider, so a look moved or added keeps its place
/// without a table somewhere else to update.
///
/// Every shipped shader names one of `shelves` (`LerpPreview
/// --rotation-selftest` checks). A shader that names none — one the user just
/// made — or a word not on the list sits on the last shelf, `other`, rather
/// than vanishing or inventing a shelf for one typo.
public enum LerpShaderCategory {
    /// In selector order.
    public static let shelves = ["Scenes", "Minecraft", "Splats", "SimReady", "Fractals",
                                 "Simulations", "Abstract", "Gradients", "Patterns"]
    public static let other = "Other"

    public static let directive = "lerp-category:"

    /// Where `name` sits among the shelves; `other` and anything unknown last.
    static func rank(_ name: String) -> Int {
        shelves.firstIndex(of: name) ?? shelves.count
    }
}

/// A heading in the Library: a category, or the downloaded collection its
/// shaders came with. The key tells two collections with one title apart.
public struct LerpShelf: Hashable, Sendable {
    public let key: String
    public let title: String

    public static let other = LerpShelf(key: LerpShaderCategory.other, title: LerpShaderCategory.other)
}

extension LerpShader {
    /// The shelf this shader declares, as one of `LerpShaderCategory.shelves`,
    /// or `LerpShaderCategory.other`.
    public var category: String {
        // A line at a time, stopping at the directive: `discover()` asks this
        // of every shader once the user has chosen collections.
        var rest = source[...]
        while !rest.isEmpty {
            let raw = rest.prefix { $0 != "\n" }
            rest = rest[raw.endIndex...].dropFirst()
            guard let value = LerpParamParser.directiveBody(raw, LerpShaderCategory.directive) else { continue }
            return LerpShaderCategory.shelves.first {
                $0.caseInsensitiveCompare(value) == .orderedSame
            } ?? LerpShaderCategory.other
        }
        return LerpShaderCategory.other
    }

    /// The shelf its card sits on. A downloaded shader's own category is its
    /// author's word about it, and does not put it among the built-in ones.
    public var shelf: LerpShelf {
        if case let .downloaded(id, title) = origin { return LerpShelf(key: id.description, title: title) }
        let category = category
        return LerpShelf(key: category, title: category)
    }

    /// The name on its card. The `splat-` and `simready-` prefixes say where
    /// the subject comes from, not what it is, so leave them off the card.
    public var cardTitle: String {
        guard ["splat-", "simready-"].contains(where: { name.hasPrefix($0) && name.count > $0.count }) else { return displayName }
        return displayName.split(separator: " ").dropFirst().joined(separator: " ")
    }
}

extension Array where Element == LerpShader {
    /// Shelf by shelf, keeping the library's own order within each: the order
    /// the selector draws cards in, and so the order ‹ › steps through. The
    /// categories, then downloaded collections by title, then Other.
    public func inShelfOrder() -> [LerpShader] {
        // Placed once each: `category` reads the file.
        enumerated()
            .map { index, shader -> (rank: Int, title: String, key: String, index: Int, shader: LerpShader) in
                let shelf = shader.shelf
                if case .downloaded = shader.origin {
                    return (LerpShaderCategory.shelves.count, shelf.title, shelf.key, index, shader)
                }
                let rank = LerpShaderCategory.rank(shelf.key)
                return (rank < LerpShaderCategory.shelves.count ? rank : rank + 1, "", "", index, shader)
            }
            .sorted { ($0.rank, $0.title, $0.key, $0.index) < ($1.rank, $1.title, $1.key, $1.index) }
            .map(\.shader)
    }
}
