import AppKit
import ImageIO

/// A collection or a screensaver with a page of its own, whether it ships with
/// the app, was downloaded, or is only on the platform.
struct DiscoverItem {
    let id: Community.ListingID
    let collection: LerpCollection
    /// What installing it takes. Nil for what ships with the app.
    let listing: Community.Listing?

    init(id: Community.ListingID, collection: LerpCollection, listing: Community.Listing? = nil) {
        self.id = id
        self.collection = collection
        self.listing = listing
    }

    /// Nil for a listing with nothing in it.
    init?(_ listing: Community.Listing) {
        guard let collection = listing.collection else { return nil }
        self.init(id: listing.id, collection: collection, listing: listing)
    }

    /// A built-in screensaver, whose page shows its presets.
    init?(builtIn shader: LerpShader) {
        let looks = [shader].rotationEntries()
        guard let id = Community.ListingID(builtIn: shader), let cover = looks.first else { return nil }
        self.init(id: id, collection: LerpCollection(
            id: id.path, title: shader.cardTitle, summary: "", author: "Lerping@Home", cover: cover,
            items: looks.map { LerpCollectionItem(title: $0.displayName, look: $0) }))
    }
}

extension Community.Listing {
    /// The listing a download was made from, as it was then.
    static func downloaded(_ path: LerpCollectionID) -> Community.Listing? {
        ShaderLocations.collectionDirectories().lazy.compactMap { root in
            let file = root.appendingPathComponent(path.directoryName).appendingPathComponent(LerpCollection.listingFile)
            return (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Community.Listing.self, from: $0) }
        }.first { $0.id.path == path }
    }
}

extension Community.ListingID {
    /// `lerp://collection/ada/neon-nights`, and nothing that merely resembles
    /// it. The bytes are matched, as `PortableLinks.parse` does for
    /// `lerp://open/v1`.
    init?(link: String) {
        let scheme = "lerp://"
        guard link.utf8.starts(with: scheme.utf8) else { return nil }
        self.init(String(decoding: link.utf8.dropFirst(scheme.utf8.count), as: UTF8.self))
    }

    /// Where an open screensaver is voted on. Nil for the user's own, and for
    /// one that came inside a collection: that has a page, and it does not.
    init?(of shader: LerpShader) {
        switch shader.origin {
        case .builtIn: self.init(builtIn: shader)
        case .personal, .downloaded: return nil
        }
    }
}

/// What Discover and the first-launch window know, and the two things they do:
/// which collections there are, which are installed, installing and removing.
@MainActor
final class DiscoverModel {
    /// Posted, with the model as its object, when any of it may have changed.
    static let changed = Notification.Name("LerpDiscoverChanged")

    let community: any CommunityService
    let posters: DiscoverPosters
    /// Open a look in the editor.
    var onOpen: ((LerpRotationEntry) -> Void)?

    private let library: ShaderLibrary
    private let defaults: UserDefaults?
    private var progress: [Community.ListingID: Double] = [:]
    private var problems: [Community.ListingID: String] = [:]
    private var read: (catalog: LerpCollectionCatalog, state: LerpRotationState)?

    init(library: ShaderLibrary, defaults: UserDefaults?, community: any CommunityService) {
        self.library = library
        self.defaults = defaults
        self.community = community
        posters = DiscoverPosters(community: community)
        // Everything that installs or removes ends in this, whoever asked: a
        // button here, a download, or its files alone changing.
        NotificationCenter.default.addObserver(self, selector: #selector(reload),
                                               name: RotationStore.changedElsewhere, object: nil)
    }

    // MARK: What there is

    /// Read once, and again after `reload`.
    private var now: (catalog: LerpCollectionCatalog, state: LerpRotationState) {
        if let read { return read }
        let fresh = (library.catalog(), RotationStore.state(discovered: [], from: defaults))
        read = fresh
        return fresh
    }

    var catalog: LerpCollectionCatalog { now.catalog }

    /// The disk and the record may have changed since they were last read.
    @objc func reload() {
        read = nil
        post()
    }

    private func post() { NotificationCenter.default.post(name: Self.changed, object: self) }

    /// The collections on this Mac, recommended first and downloaded last.
    var collections: [DiscoverItem] {
        catalog.collections.map { collection in
            DiscoverItem(id: Community.ListingID(.collection, collection.id), collection: collection,
                         listing: collection.id.isBuiltIn ? nil : Community.Listing.downloaded(collection.id))
        }
    }

    /// The page of something that is on this Mac, which needs no network.
    func local(_ id: Community.ListingID) -> DiscoverItem? {
        if id.kind == .screensaver, id.path.isBuiltIn {
            return catalog.shaders.named(id.path.slug).flatMap(DiscoverItem.init(builtIn:))
        }
        return collections.first { $0.id == id }
    }

    /// The page of anything.
    func item(_ id: Community.ListingID) async throws -> DiscoverItem {
        if let item = local(id) { return item }
        guard !id.path.isBuiltIn else { throw RotationProfileError.unknownCollection(id.path.slug) }
        guard let item = DiscoverItem(try await community.listing(id)) else {
            throw RotationProfileError.unknownCollection(id.path.description)
        }
        return item
    }

    func isInstalled(_ item: DiscoverItem) -> Bool {
        item.id.kind == .collection && now.state.hasInstalled(item.id.path, in: catalog)
    }

    func isInWorkspace(_ shader: LerpShader) -> Bool { now.state.collections?.isInstalled(shader) ?? true }

    // MARK: The one button

    private enum Step {
        case install(LerpCollectionID, title: String?), download(Community.Listing), remove, open(LerpRotationEntry), none
    }

    private func step(for item: DiscoverItem) -> Step {
        // A built-in screensaver comes and goes with its collection, so its own
        // button opens it, or installs that.
        if item.id.kind == .screensaver, item.id.path.isBuiltIn {
            guard let shader = catalog.shaders.named(item.id.path.slug) else { return .none }
            if isInWorkspace(shader) { return .open(item.collection.cover) }
            guard let home = LerpCollection.builtInID(of: shader).flatMap(catalog.collection) else { return .none }
            return .install(home.id, title: home.title)
        }
        // Somebody else's screensaver can be voted on and not installed: only a
        // collection can be.
        guard item.id.kind == .collection else { return .none }
        if isInstalled(item) { return .remove }
        if item.id.path.isBuiltIn { return .install(item.id.path, title: nil) }
        return item.listing.map(Step.download) ?? .none
    }

    func control(for item: DiscoverItem) -> CollectionControlView.Value {
        if let done = progress[item.id] { return .progress(done) }
        switch step(for: item) {
        case .install(_, let title?): return .button("Install " + title, prominent: true)
        case .install, .download: return .button("Install", prominent: true)
        case .remove: return .button("Remove", prominent: false)
        case .open: return .button("Open", prominent: true)
        case .none: return .none
        }
    }

    /// Why the last press came to nothing.
    func problem(with id: Community.ListingID) -> String? { problems[id] }

    /// Discover was opened again: what was refused last time is old news.
    func forgetProblems() { problems = [:] }

    func press(_ item: DiscoverItem) {
        guard progress[item.id] == nil else { return }
        problems[item.id] = nil
        switch step(for: item) {
        case .none: break
        case .open(let look): onOpen?(look)
        case .install(let path, _): attempt(item.id) { try RotationStore.install(path, catalog: library.catalog(), defaults: defaults) }
        case .remove:
            attempt(item.id) {
                if item.id.path.isBuiltIn {
                    try RotationStore.remove(item.id.path, catalog: library.catalog(), defaults: defaults)
                } else {
                    try community.remove(item.id.path)
                }
            }
        case .download(let listing): download(listing)
        }
    }

    private func attempt(_ id: Community.ListingID, _ change: () throws -> Void) {
        do { try change() } catch { problems[id] = error.localizedDescription }
        post()
    }

    private func download(_ listing: Community.Listing) {
        progress[listing.id] = 0
        post()
        Task {
            do {
                try await community.install(listing) { [weak self] done in
                    self?.progress[listing.id] = done
                    self?.post()
                }
                let missing = community.leftOut(of: listing.id.path).map(\.title)
                if !missing.isEmpty { problems[listing.id] = "Not in this version: " + missing.formatted() }
            } catch { problems[listing.id] = error.localizedDescription }
            progress[listing.id] = nil
            post()
        }
    }

    func card(for item: DiscoverItem) -> CollectionStripView.Card {
        CollectionStripView.Card(id: item.id.description, title: item.collection.title, summary: item.collection.summary,
                                 control: control(for: item), problem: problems[item.id])
    }

    // MARK: Recommended

    private var recommended: [DiscoverItem] { collections.filter { $0.collection.tier == .recommended } }

    var hasInstalledAny: Bool { collections.contains(where: isInstalled) }

    func installRecommended() { recommended.filter { !isInstalled($0) }.forEach(press) }
}

/// Finds a collection's picture: the image it supplies, or else the still of a
/// look it holds that this Mac has.
@MainActor
final class DiscoverPosters {
    typealias Answer = (CollectionPoster) -> Void

    private let community: any CommunityService
    private lazy var stills = RotationThumbnails(
        searchURLs: RepoLocation.searchURLs, recipe: .poster,
        readOnlyDirectories: RotationThumbnails.bundledDirectories() + RotationThumbnails.installedSaverDirectories())
    /// The stills asked for and not yet here.
    private var wanted: [(job: RotationThumbnails.Job, answer: Answer)] = []
    private var isStarting = false

    init(community: any CommunityService) { self.community = community }

    func find(for item: DiscoverItem, in catalog: LerpCollectionCatalog, then answer: @escaping Answer) {
        if let file = item.collection.posterURL {
            DispatchQueue.global(qos: .userInitiated).async {
                let image = Self.decode(file)
                DispatchQueue.main.async { answer(image.map(CollectionPoster.image) ?? .missing("The poster cannot be read.")) }
            }
        } else if let listing = item.listing, listing.poster != nil {
            Task {
                do {
                    if let image = try await community.poster(for: listing) { answer(.image(image)) }
                    else { findStill(for: item.collection, in: catalog, then: answer) }
                } catch { answer(.missing(error.localizedDescription)) }
            }
        } else {
            findStill(for: item.collection, in: catalog, then: answer)
        }
    }

    private func findStill(for collection: LerpCollection, in catalog: LerpCollectionCatalog, then answer: @escaping Answer) {
        let job = catalog.cover(of: collection) ?? catalog.looks(of: collection).first.flatMap { look in
            catalog.shaders.named(look.shader).map { RotationThumbnails.Job(entry: look, shader: $0) }
        }
        // Nothing of it is on this Mac, and a page is no reason to compile it.
        guard let job else { return answer(.missing(nil)) }
        if let image = stills.image(entry: job.entry, source: job.shader.source) { return answer(.image(image)) }
        wanted.append((job, answer))
        guard !isStarting else { return }
        isStarting = true
        DispatchQueue.main.async { [weak self] in self?.start() }
    }

    /// One run for everything still wanted: a new run takes the place of the
    /// one before, so it has to carry on with what that had left.
    private func start() {
        isStarting = false
        let jobs = wanted.map(\.job)
        stills.start(jobs, onImage: { [weak self] entry, image in self?.deliver(entry, .image(image)) },
                     onProgress: { _, _ in }, onFinished: { [weak self] in
            for job in jobs { self?.deliver(job.entry, .missing("The poster could not be drawn.")) }
        })
    }

    private func deliver(_ entry: LerpRotationEntry, _ poster: CollectionPoster) {
        let answers = wanted.filter { $0.job.entry == entry }.map(\.answer)
        wanted.removeAll { $0.job.entry == entry }
        answers.forEach { $0(poster) }
    }

    /// No bigger than a card can show, whatever the file says it is.
    private nonisolated static func decode(_ file: URL) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2048, kCGImageSourceShouldCacheImmediately: true,
              ] as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }
}
