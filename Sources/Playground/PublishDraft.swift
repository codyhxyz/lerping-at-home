import Foundation

// What a listing is made of, and whether the platform would take it. No views,
// no network and nothing rendered, so `LerpPreview --publish-selftest` runs all
// of it. The limits are docs/collections.md's; the Worker checks them again.

struct PublishError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

// MARK: - Shader source

/// What the platform refuses in a `.metal` file, whoever wrote it.
enum PublishSource {
    static let maxBytes = 512 * 1024

    static func problem(in bytes: Data) -> String? {
        guard bytes.count <= maxBytes else { return "Over 512 KB" }
        guard !bytes.contains(0), let source = String(bytes: bytes, encoding: .utf8) else { return "Not plain text" }
        // The compiler joins a line ending in a backslash, or its trigraph, to
        // the next before it looks for a directive, so this does too.
        let joined = replacing(#"\\[ \t\x0B\f]*(?:\r\n|\n\r|\n|\r)"#,
                               in: source.replacingOccurrences(of: "??/", with: "\\", options: .literal))
        if matches(#"(?:#|%:|\?\?=)"# + space + #"*(?:(?:include(?:_next|_macros)?|import|embed)(?![A-Za-z0-9_])|/\*)"#, joined) {
            return "Can’t use #include or #import"
        }
        if matches("__has_include|__has_embed|_Pragma", joined) { return "Can’t use __has_include or _Pragma" }
        if needs("image", source) { return "Needs an image" }
        if needs("splat", source) { return "Needs a capture" }
        return nil
    }

    /// The presets the platform finds in a file. It reads a narrower syntax than
    /// the app does, and refuses an item whose preset it did not find.
    static func presetNames(in source: String) -> Set<String> {
        let line = expression(lineStart + #"//"# + space + "*lerp-preset:" + space + #"*(?:"([^"\r\n]+)"|([^"\s]+))"#
                              + space + #"+\S"#)
        let text = source as NSString
        return Set(line.matches(in: source, range: NSRange(location: 0, length: text.length)).map { match in
            text.substring(with: match.range(at: match.range(at: 1).location == NSNotFound ? 2 : 1))
        })
    }

    /// JavaScript's `\s` without the line ends, which is not ICU's.
    private static let space = #"[\t\x0B\f\p{Z}\x{FEFF}]"#
    private static let lineStart = #"(?<![^\r\n])"# + space + "*"

    private static func needs(_ provider: String, _ source: String) -> Bool {
        matches(lineStart + "//" + space + "*lerp-data:" + space + "*" + provider + "(?![A-Za-z0-9_])",
                source, .caseInsensitive)
    }

    private static func expression(_ pattern: String,
                                   _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: options)
    }

    private static func matches(_ pattern: String, _ text: String,
                                _ options: NSRegularExpression.Options = []) -> Bool {
        expression(pattern, options).firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func replacing(_ pattern: String, in text: String) -> String {
        expression(pattern).stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                                     withTemplate: "")
    }
}

// MARK: - The shaders there are

/// This Mac's shaders as a listing sees them: one that ships with the app is
/// named, and any other goes up as a file.
struct PublishShaders {
    struct File {
        /// What the listing calls it; nil when its name has nothing to make one of.
        let name: String?
        let bytes: Data
        let digest: String
        /// The file's own `// lerp-license:`.
        let license: String?
        let presets: Set<String>
        /// Why it cannot be published, whatever else the listing says.
        let problem: String?
    }

    let all: [LerpShader]
    let looks: [LerpRotationEntry]
    private let byName: [String: LerpShader]
    private let files: [String: File]
    /// The name a shader ships under, by the name it has here.
    private let shippedNames: [String: String]

    /// `shipped` is the app's own files. A copy of one in the user's folder is
    /// still that one, under whatever name.
    init(_ all: [LerpShader], shipped: [LerpShader] = []) {
        self.all = all
        looks = all.rotationEntries()
        byName = Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0) })
        let originals = Dictionary(shipped.map { ($0.source, $0.name) }) { first, _ in first }
        var files: [String: File] = [:], names: [String: String] = [:]
        for shader in all {
            if shader.isBuiltIn { names[shader.name] = shader.name }
            else if let name = originals[shader.source] { names[shader.name] = name }
            else { files[shader.name] = Self.file(shader) }
        }
        self.files = files
        shippedNames = names
    }

    private static func file(_ shader: LerpShader) -> File {
        let bytes = Data(shader.source.utf8)
        let name = PublishDraft.slug(from: shader.shortName)
        let metadata = ShaderMetadata.parse(source: shader.source)
        // By its name, which an edited copy of a download keeps.
        let isDownload = LerpCollectionID.split(shaderName: shader.name) != nil
        let problem = PublishSource.problem(in: bytes)
            ?? (shader.parameterErrors.isEmpty ? nil : "Has errors")
            ?? (LerpCollectionID.isValid(name) ? nil : "Its name needs letters, digits or hyphens")
            // Letting the popup answer would overrule what the author wrote.
            ?? (metadata.diagnostics.contains { $0.directive == "lerp-license" } ? "Its lerp-license is not SPDX" : nil)
            ?? (isDownload && metadata.license == nil ? "Its author gave no license" : nil)
        return File(name: LerpCollectionID.isValid(name) ? name : nil, bytes: bytes,
                    digest: PortableReference.digest(bytes), license: metadata.license,
                    presets: PublishSource.presetNames(in: shader.source), problem: problem)
    }

    subscript(name: String) -> LerpShader? { byName[name] }
    /// Nil for a shader that ships with the app, and for one that is not here.
    func file(of name: String) -> File? { files[name] }

    /// The looks a row stands for, as its shader declares them today.
    func looks(of row: LerpRotationEntry) -> [LerpRotationEntry] {
        byName[row.shader].map { LerpCollectionItem(title: "", look: row).looks(of: $0) } ?? []
    }

    func title(of row: LerpRotationEntry) -> String {
        let shader = byName[row.shader] ?? LerpShader(name: row.shader, source: "", isBuiltIn: false, url: nil)
        guard let preset = row.preset, !row.isWholeShader else { return shader.cardTitle }
        return shader.cardTitle + " · " + preset
    }

    func item(for row: LerpRotationEntry) -> Community.Item? {
        guard let name = shippedNames[row.shader] ?? files[row.shader]?.name else { return nil }
        return Community.Item(title: title(of: row), shader: name, preset: row.preset, source: files[row.shader]?.digest)
    }

    /// Why this row could not be published.
    func problem(with row: LerpRotationEntry) -> String? {
        guard !looks(of: row).isEmpty else { return "Not on this Mac" }
        if let problem = files[row.shader]?.problem { return problem }
        if let problem = PublishDraft.problem(in: title(of: row), bytes: 160) { return "Name: " + problem.lowercased() }
        guard let preset = row.preset, !row.isWholeShader else { return nil }
        if let problem = PublishDraft.problem(in: preset, bytes: 120) { return "Preset name: " + problem.lowercased() }
        if let file = files[row.shader], !file.presets.contains(preset) { return "Its lerp-preset line is malformed" }
        return nil
    }

    /// Why the still of this row may not be uploaded. Minecraft's textures are
    /// Mojang's, and the picture in an `image:` look may be the user's own.
    func stillProblem(of row: LerpRotationEntry) -> String? {
        guard let shader = byName[row.shader] else { return nil }
        if shader.requiresMinecraft { return "Minecraft’s textures can’t be uploaded." }
        if shader.dataProviderName?.hasPrefix("image:") == true { return "A photo look can’t be the poster." }
        return nil
    }
}

// MARK: - A listing being written

struct PublishDraft: Equatable {
    /// What a problem is about, and so where it is shown.
    enum Field: Hashable {
        case handle, title, summary, slug, poster, license, items
        case item(LerpRotationEntry)
    }

    var kind: Community.Kind
    /// The listing this will be a new version of.
    var updating: Community.ListingID?
    var title = ""
    var summary = ""
    var slug = ""
    /// For the files that do not say. SPDX.
    var license: String?
    /// In order, the first being the cover: a look, or `shader/*` for all of one.
    var items: [LerpRotationEntry] = []
    /// The poster is an image of the user's, not the cover's still.
    var hasImage = false

    init(_ kind: Community.Kind) { self.kind = kind }

    // MARK: Limits

    static let maxItems = 100
    static let maxTitle = 80
    static let maxSummary = 160
    /// All the files together. The platform takes 9 MiB of JSON, which is these
    /// in base 64 and the slashes in it escaped.
    static let maxFiles = 6 * 1024 * 1024
    static let nameRule = "2 to 40: a–z, 0–9, -"

    static let licenses: [(title: String, spdx: String)] = [
        ("CC0", "CC0-1.0"), ("CC BY 4.0", "CC-BY-4.0"), ("CC BY-SA 4.0", "CC-BY-SA-4.0"),
        ("MIT", "MIT"), ("AGPL 3.0", "AGPL-3.0-only"),
    ]
    /// A list of what the app ships has nothing in it to license, and the
    /// platform wants an SPDX expression in every submission.
    static let noLicense = "LicenseRef-None"

    /// `Neon Nights!` to `neon-nights`. Not always a valid slug: a title in
    /// another script leaves nothing.
    static func slug(from text: String) -> String {
        let plain = text.folding(options: [.diacriticInsensitive, .widthInsensitive, .caseInsensitive],
                                 locale: Locale(identifier: "en_US_POSIX"))
        let words = plain.utf8.split { !((97...122).contains($0) || (48...57).contains($0)) }
        let joined = words.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "-")
        return joined.prefix(40).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    /// One line, however it was pasted.
    private static func line(_ text: String) -> String {
        text.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    static func problem(in text: String, bytes limit: Int) -> String? {
        if text.utf8.count > limit { return "Too long" }
        // They reorder or break the line of whoever's page the text is shown on.
        let isHidden = text.unicodeScalars.contains {
            $0.properties.isBidiControl
                || [.control, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory)
        }
        if isHidden { return "Has hidden characters" }
        return text.allSatisfy(\.isWhitespace) ? "Empty" : nil
    }

    // MARK: Rows

    /// The rows for the looks that are on: a shader with every look on is one
    /// `shader/*`. A row keeps the place it had in `before`, a shader that
    /// gains or loses looks keeps its shader's place, and what is new goes last.
    static func rows(_ on: Set<LerpRotationEntry>, keeping before: [LerpRotationEntry],
                     in looks: [LerpRotationEntry]) -> [LerpRotationEntry] {
        let all = Dictionary(grouping: looks, by: \.shader)
        func rows(of shader: String) -> [LerpRotationEntry] {
            let looks = all[shader] ?? [], chosen = looks.filter(on.contains)
            return !looks.isEmpty && chosen.count == looks.count ? [.wholeShader(shader)] : chosen
        }
        var out: [LerpRotationEntry] = [], placed = Set<LerpRotationEntry>()
        func place(_ rows: [LerpRotationEntry]) { out += rows.filter { placed.insert($0).inserted } }
        for row in before {
            let now = rows(of: row.shader)
            if now.contains(row) { place([row]) }
            else if row.isWholeShader ? all[row.shader] == nil : all[row.shader]?.contains(row) != true {
                place([row])     // Not on this Mac. The user's to remove.
            } else if row.isWholeShader || now.first?.isWholeShader == true { place(now) }
        }
        var seen = Set<String>()
        for look in looks where seen.insert(look.shader).inserted { place(rows(of: look.shader)) }
        return out
    }

    /// The same for a list from elsewhere — the rotation, a listing — in which
    /// a shader's defaults may go by the name of the preset that equals them.
    static func rows(from list: [LerpRotationEntry], in shaders: PublishShaders) -> [LerpRotationEntry] {
        let looks = list.flatMap { row -> [LerpRotationEntry] in
            let looks = shaders.looks(of: row)
            return looks.isEmpty ? [row] : looks
        }
        return rows(Set(looks), keeping: looks, in: shaders.looks)
    }

    /// A rotation of exactly these rows, for the picker. It belongs to no
    /// profile and is never saved.
    static func selection(of rows: [LerpRotationEntry], in shaders: PublishShaders) -> LerpRotationSelection {
        LerpRotationSelection(discovered: shaders.looks,
                              disabled: Set(shaders.looks).subtracting(rows.flatMap(shaders.looks(of:))))
    }

    // MARK: Files and license

    /// The shaders whose files go up, once each.
    func uploads(in shaders: PublishShaders) -> [(shader: LerpShader, file: PublishShaders.File)] {
        var seen = Set<String>()
        return items.compactMap { row in
            guard seen.insert(row.shader).inserted, let shader = shaders[row.shader],
                  let file = shaders.file(of: row.shader) else { return nil }
            return (shader, file)
        }
    }

    /// Whether the user has to choose one.
    func asksLicense(in shaders: PublishShaders) -> Bool {
        uploads(in: shaders).contains { $0.file.license == nil && $0.file.problem == nil }
    }

    /// One expression for everything uploaded; nil while a file has none.
    func licenseExpression(in shaders: PublishShaders) -> String? {
        var terms: [String] = []
        for upload in uploads(in: shaders) {
            guard let term = upload.file.license ?? license else { return nil }
            if !terms.contains(term) { terms.append(term) }
        }
        guard terms.count > 1 else { return terms.first ?? Self.noLicense }
        return terms.map { $0.contains(" OR ") ? "(\($0))" : $0 }.joined(separator: " AND ")
    }

    // MARK: Checking

    /// Everything the platform would refuse that can be known here. `listed` is
    /// what the user has sent before.
    func problems(in shaders: PublishShaders, handle: String,
                  listed: some Sequence<Community.ListingID> = []) -> [Field: String] {
        var found: [Field: String] = [:]
        if !LerpCollectionID.isValid(handle) { found[.handle] = Self.nameRule }
        else if handle == LerpCollectionID.builtInOwner { found[.handle] = "Taken" }

        found[.title] = Self.problem(in: Self.line(title), bytes: Self.maxTitle)
        let summary = Self.line(summary)
        if !summary.isEmpty { found[.summary] = Self.problem(in: summary, bytes: Self.maxSummary) }

        if let path = LerpCollectionID(owner: handle, slug: slug) {
            // Sending to a link that is taken would replace what is there.
            let id = Community.ListingID(kind, path)
            if id != updating, listed.contains(id) { found[.slug] = "Already used" }
        } else if !LerpCollectionID.isValid(slug) { found[.slug] = Self.nameRule }

        for row in items { found[.item(row)] = shaders.problem(with: row) }
        found[.items] = itemsProblem(in: shaders)
        if kind == .screensaver, let row = items.first, let shader = shaders[row.shader], found[.item(row)] == nil {
            if shaders.file(of: shader.name) == nil { found[.item(row)] = "Built-in screensavers can’t be published" }
            else if shader.origin != .personal { found[.item(row)] = "Not yours to publish" }
        }

        if asksLicense(in: shaders), license == nil { found[.license] = "Choose one" }
        else if let license = licenseExpression(in: shaders), !SPDXExpression.isValid(license) {
            found[.license] = "Not SPDX"
        }

        if !hasImage, let cover = items.first, let problem = shaders.stillProblem(of: cover) {
            found[.poster] = problem + (kind == .collection ? " Choose another cover or an image." : " Choose an image.")
        }
        return found
    }

    private func itemsProblem(in shaders: PublishShaders) -> String? {
        if items.isEmpty { return "Empty" }
        if kind == .screensaver, items.count != 1 || !items[0].isWholeShader { return "A screensaver is one shader" }
        if items.count > Self.maxItems { return "\(Self.maxItems) at most" }
        // Two files here can come to one name there.
        var owners: [String: String] = [:]
        for row in items {
            guard let item = shaders.item(for: row) else { continue }
            let key = (item.source == nil ? "" : "/") + item.shader
            if let other = owners[key], other != row.shader { return "Two are named \(item.shader)" }
            owners[key] = row.shader
        }
        if uploads(in: shaders).reduce(PublishPoster.maxBytes, { $0 + $1.file.bytes.count }) > Self.maxFiles {
            return "Over 5 MB together"
        }
        return nil
    }

    /// The finished thing, or an error if anything in it would be refused: the
    /// only way to a `Submission`, so nothing with a problem is ever sent.
    func submission(in shaders: PublishShaders, handle: String, poster: Data,
                    listed: some Sequence<Community.ListingID> = []) throws -> Community.Submission {
        if let problem = problems(in: shaders, handle: handle, listed: listed).values.first { throw PublishError(problem) }
        if let problem = PublishPoster.problem(in: poster) { throw PublishError(problem) }
        guard let license = licenseExpression(in: shaders) else { throw PublishError("Choose a license") }
        let picture = PortableReference.digest(poster)
        var uploads = [picture: poster.base64EncodedString()]
        for upload in self.uploads(in: shaders) { uploads[upload.file.digest] = upload.file.bytes.base64EncodedString() }
        return Community.Submission(kind: kind, slug: slug, title: Self.line(title), summary: Self.line(summary),
                                    license: license, items: items.compactMap(shaders.item(for:)),
                                    poster: picture, uploads: uploads)
    }

    // MARK: Updating

    /// A listing as it stands, to be changed. A shader of the user's own goes up
    /// again as its file is now.
    init(updating id: Community.ListingID, title: String, summary: String, license: String? = nil,
         items: [Community.Item], in shaders: PublishShaders) {
        self.init(id.kind)
        updating = id
        self.title = title
        self.summary = summary
        slug = id.path.slug
        self.license = Self.licenses.first { $0.spdx == license }?.spdx
        let files = shaders.all.filter { shaders.file(of: $0.name) != nil }
        self.items = Self.rows(from: items.map { item in
            guard let source = item.source else { return LerpRotationEntry(shader: item.shader, preset: item.preset) }
            let mine = files.first { $0.origin == .personal && shaders.file(of: $0.name)?.name == item.shader }
                ?? files.first { shaders.file(of: $0.name)?.digest == source }
            // Gone from this Mac. Its bare name could be a built-in shader's.
            return LerpRotationEntry(shader: mine?.name ?? id.path.shaderName(item.shader), preset: item.preset)
        }, in: shaders)
    }

    /// What people are sent. Only an approved listing has a page.
    static func link(to id: Community.ListingID) -> URL {
        PortableLinks.origin.appending(path: linkPrefix(id.kind) + id.path.description)
    }

    static func linkPrefix(_ kind: Community.Kind) -> String { kind == .collection ? "c/" : "s/" }
}

// MARK: - What was sent

/// The last submission of each listing, kept on this Mac. The platform tells an
/// author that a listing is waiting or was rejected but serves its contents
/// only once approved, and a rejected one is just the one that needs changing.
struct PublishSent {
    let folder: URL

    static let standard = PublishSent(folder: LerpFileLocations.homeDirectories(
        appending: "Library/Application Support/Lerping/Submissions")[0])

    private func file(_ id: Community.ListingID) -> URL {
        folder.appendingPathComponent("\(id.kind.rawValue).\(id.path.directoryName).json")
    }

    func save(_ submission: Community.Submission, as id: Community.ListingID) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(submission).write(to: file(id), options: .atomic)
    }

    /// Nil when it was not sent from this Mac.
    func submission(of id: Community.ListingID) throws -> Community.Submission? {
        guard FileManager.default.fileExists(atPath: file(id).path) else { return nil }
        return try JSONDecoder().decode(Community.Submission.self, from: Data(contentsOf: file(id)))
    }
}
