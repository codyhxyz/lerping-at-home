import AppKit
import ImageIO

// What a listing or a file has to be before anything is done with it. The
// Worker checks the same things on the way in; this side does not rely on it.

extension Community {

    // MARK: Text

    /// `scalar` as it may be shown, or nil to leave it out. Controls and line
    /// ends are a space. Everything invisible goes, the marks that reorder the
    /// text around them among it, except the two joiners that letters and emoji
    /// are spelled with. One newer than this system stays, as the box it is drawn
    /// as: the Worker may know it.
    private static func shown(_ scalar: Unicode.Scalar) -> Unicode.Scalar? {
        switch scalar.properties.generalCategory {
        case .control, .lineSeparator, .paragraphSeparator: return " "
        case .format: return scalar == "\u{200C}" || scalar == "\u{200D}" ? scalar : nil
        case .privateUse, .surrogate: return nil
        default: return scalar
        }
    }

    /// A stranger's words on one line. Empty when there is nothing in them to see.
    static func plainText(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.append(contentsOf: text.unicodeScalars.lazy.compactMap(shown))
        guard scalars.contains(where: { !$0.properties.isWhitespace && $0.properties.generalCategory != .format }) else { return "" }
        return String(scalars).split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Whether a preset may be called this. A preset is found by its name, so a
    /// bad one is refused rather than tidied.
    static func isPresetName(_ name: String) -> Bool {
        (1...120).contains(name.utf8.count) && name.unicodeScalars.allSatisfy { shown($0) == $0 }
            && LerpPresetWriter.problem(withName: name) == nil
            && !name.hasPrefix("/") && !name.split(separator: "/").contains { $0 == "." || $0 == ".." }
    }

    // MARK: Files

    /// What stops a file from being a shared shader, or nil. `name` is not in it.
    static func problem(withSource data: Data) -> String? {
        guard data.count <= CommunityHTTP.maxSourceBytes else { return "is larger than 512 KiB" }
        guard let source = String(data: data, encoding: .utf8) else { return "is not UTF-8 text" }
        guard !source.unicodeScalars.contains("\0") else { return "has a NUL in it" }
        if let word = bannedWord(in: source) { return "uses \(word)" }
        let whole = NSRange(location: 0, length: (source as NSString).length)
        if asset.firstMatch(in: source, range: whole) != nil { return "needs an image or a capture" }
        return nil
    }

    /// Every space but a line end that Clang, this app or the Worker would skip.
    private static let space = #"[ \t\x0B\f\x{85}\x{180E}\x{200B}\x{FEFF}\p{Z}]*"#
    /// The compiler joins a line that ends in a backslash, or its trigraph, to
    /// the next before it looks for a directive.
    private static let splice = try! NSRegularExpression(
        pattern: #"(?:\\|\?\?/)[ \t\x0B\f]*(?:\r\n|\n\r|\n|\r)"#)
    /// A `#`, or either older spelling of it, then a word that reads another
    /// file. A comment between them is refused outright. This does not try to
    /// tell code from comments and strings: a rule that has to understand those
    /// has a way round it.
    private static let directive = try! NSRegularExpression(
        pattern: "(?:#|%:|\\?\\?=)" + space + #"(?:(include(?:_next|_macros)?|import|embed)(?![A-Za-z0-9_])|/\*)"#)
    private static let word = try! NSRegularExpression(pattern: "__has_include|__has_embed|_Pragma")
    /// A look drawn from a file that a listing cannot carry.
    private static let asset = try! NSRegularExpression(
        pattern: #"(?<![^\r\n])"# + space + "//" + space + "lerp-data:" + space + "(?:image|splat)(?![A-Za-z0-9_])",
        options: .caseInsensitive)

    private static func bannedWord(in source: String) -> String? {
        let text = NSMutableString(string: source)
        splice.replaceMatches(in: text, range: NSRange(location: 0, length: text.length), withTemplate: "")
        let whole = NSRange(location: 0, length: text.length)
        if let match = directive.firstMatch(in: text as String, range: whole) {
            let name = match.range(at: 1)
            return "#" + (name.location == NSNotFound ? "/*" : text.substring(with: name))
        }
        return word.firstMatch(in: text as String, range: whole).map { text.substring(with: $0.range) }
    }

    /// A poster decoded, or nil. A megabyte of JPEG can unfold to gigabytes, so
    /// its size is read before its pixels are.
    static func poster(from data: Data) -> CGImage? {
        guard data.count <= CommunityHTTP.maxPosterBytes, data.starts(with: [0xFF, 0xD8, 0xFF]),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == "public.jpeg",
              let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = facts[kCGImagePropertyPixelWidth] as? Int, let height = facts[kCGImagePropertyPixelHeight] as? Int,
              (1...4096).contains(width), (1...4096).contains(height) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
}

// MARK: - Listings

extension Community.Listing {
    /// This listing with its text fit to show, or an error when it is not
    /// consistent with itself and with the id it was asked for by. Afterwards
    /// every name in it is safe to build a path from.
    func checked(as expected: Community.ListingID? = nil) throws -> Community.Listing {
        var listing = self
        listing.title = Community.plainText(title)
        listing.summary = Community.plainText(summary)
        listing.updatedAt = Community.plainText(updatedAt)
        guard id == expected ?? id, id.kind == kind, id.path == LerpCollectionID(owner: owner, slug: slug),
              builtIn == id.path.isBuiltIn, (1...80).contains(listing.title.utf8.count),
              listing.summary.utf8.count <= 160, (1...100).contains(items.count) else { throw CommunityError.unreadable }

        var sources: [String: String] = [:], looks = Set<Community.Item>()
        for index in items.indices {
            let item = items[index]
            listing.items[index].title = Community.plainText(item.title)
            guard (1...160).contains(listing.items[index].title.utf8.count), LerpCollectionID.isValid(item.shader),
                  item.preset.map({ $0 == LerpRotationEntry.wholeShaderPreset || Community.isPresetName($0) }) ?? true,
                  looks.insert(Community.Item(title: "", shader: item.shader, preset: item.preset, source: item.source)).inserted
            else { throw CommunityError.unreadable }
            guard let source = item.source else { continue }
            // Two files cannot both be the shader of one name.
            guard !builtIn, PortableReference.isDigest(source), sources[item.shader] ?? source == source else {
                throw CommunityError.unreadable
            }
            sources[item.shader] = source
        }
        guard kind == .collection || items.allSatisfy({ $0.shader == items[0].shader && $0.source == items[0].source }) else {
            throw CommunityError.unreadable
        }
        return listing
    }

    /// The items naming a built-in screensaver, or a preset of one, that this
    /// app does not have: made in a newer version, or not for this Mac.
    func missing(from catalog: LerpCollectionCatalog) -> [Community.Item] {
        items.filter { item in
            guard item.source == nil else { return false }
            guard let shader = catalog.shaders.named(item.shader) else { return true }
            return LerpCollectionItem(title: item.title, shader: item.shader, preset: item.preset, source: nil, in: id.path)
                .looks(of: shader).isEmpty
        }
    }
}
