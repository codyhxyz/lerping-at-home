import Foundation
import os

/// What an install needs of the app around it, so that the self-test can run
/// one without the app, a Metal device or the user's settings.
struct CommunityWorkspace {
    /// Holds a folder for each download, `ShaderLocations.collectionDirectories()`.
    var folder: URL
    /// `ShaderLibrary.catalog()`: the disk as it is now.
    var catalog: @MainActor () -> LerpCollectionCatalog
    /// What the record says is installed.
    var installed: @MainActor () -> LerpInstalledCollections?
    /// Compiles one shader the way it will be compiled to play, or throws.
    var compile: @Sendable (LerpShader) async throws -> Void
    /// `RotationStore.install`. The second catalog is from before an update.
    var record: @MainActor (LerpCollectionID, LerpCollectionCatalog, _ replacing: LerpCollectionCatalog?) throws -> Void
    /// `RotationStore.remove`.
    var forget: @MainActor (LerpCollectionID, LerpCollectionCatalog) throws -> Void
    /// Shader files changed in a way the record does not show.
    var filesChanged: @MainActor () -> Void
}

/// Puts downloaded collections on this Mac and takes them off it.
///
/// The files and the record cannot change in one step, so the work folder is
/// the note that a change is under way. It is made first and deleted last, and
/// what is in it says how far things got. After a crash `settle` reads it at the
/// next launch, and makes the files agree with what the record says.
@MainActor
final class CommunityInstaller {
    private static let log = Logger(subsystem: LerpDefaults.productionModule, category: "community")
    private static let manager = FileManager.default

    /// Where one collection's files are at each stage. All on one volume, so
    /// every move is a rename.
    private struct Places {
        let installed: URL
        let work: URL
        /// A `Collections` folder in miniature, holding the new version alone.
        var draft: URL { work.appendingPathComponent("new") }
        var new: URL { draft.appendingPathComponent(installed.lastPathComponent) }
        /// The version being replaced, to be put back if the rest fails.
        var old: URL { work.appendingPathComponent("old").appendingPathComponent(installed.lastPathComponent) }
        /// A removed collection, on its way out.
        var removed: URL { work.appendingPathComponent("removed") }

        /// The leading dot keeps it from being read as a collection.
        static func works(in folder: URL) -> URL { folder.appendingPathComponent(".incoming") }

        init(_ id: LerpCollectionID, in folder: URL) {
            installed = folder.appendingPathComponent(id.directoryName)
            work = Self.works(in: folder).appendingPathComponent(id.directoryName)
        }
    }

    private let http: CommunityHTTP
    private let workspace: CommunityWorkspace
    private var busy: [LerpCollectionID: String] = [:]

    init(http: CommunityHTTP, workspace: CommunityWorkspace) {
        self.http = http
        self.workspace = workspace
    }

    // MARK: Installing

    /// Returns the items left out because this app lacks what they name.
    func install(_ id: Community.ListingID, title: String,
                 progress: @escaping @MainActor (Double) -> Void) async throws -> [Community.Item] {
        guard id.kind == .collection, !id.path.isBuiltIn else { throw CommunityError.notACollection }
        if let title = busy[id.path] { throw CommunityError.busy(title) }
        busy[id.path] = title
        defer { busy[id.path] = nil }

        progress(0)
        var listing = try await http.listing(id)
        let leftOut = listing.missing(from: workspace.catalog())
        listing.items.removeAll(where: leftOut.contains)
        guard !listing.items.isEmpty else { throw CommunityError.nothingToInstall(listing.title) }

        let digests = Dictionary(listing.items.compactMap { item in item.source.map { (item.shader, $0) } }) { first, _ in first }
        // A file under two names is fetched once and compiled once for each.
        let files = Dictionary(grouping: digests.keys.sorted()) { digests[$0]! }
        let steps = Double(1 + files.count + (listing.poster == nil ? 0 : 1) + digests.count + 1)
        var done = 0.0
        func step() {
            done += 1
            progress(done / steps)
        }
        step()

        var sources: [String: Data] = [:]
        try await Self.each(Array(files.keys)) { [http] digest in
            let name = Self.title(of: files[digest]![0])
            guard let data = try await http.blob(digest, limit: CommunityHTTP.maxSourceBytes) else {
                throw CommunityError.shader(name, "does not match its listing")
            }
            if let problem = Community.problem(withSource: data) { throw CommunityError.shader(name, problem) }
            return (digest, data)
        } then: { digest, data in
            sources[digest] = data
            step()
        }
        var poster: Data?
        if let path = listing.poster {
            let data = try await http.poster(path)
            guard Community.poster(from: data) != nil else { throw CommunityError.poster }
            poster = data
            step()
        }

        // Nothing has touched the disk until here.
        let places = Places(id.path, in: workspace.folder)
        try Self.settle(id.path, places, installed: workspace.installed())
        do {
            let shaders = try write(listing, sources: digests.mapValues { sources[$0]! }, poster: poster, to: places)
            try await Self.each(shaders, workspace.compile) { step() }
            try Task.checkCancellation()
        } catch {
            try Self.clear(places)
            throw error
        }
        try commit(id.path, places)
        step()
        return leftOut
    }

    /// Writes the new version and reads it back as the library will. The
    /// listing is saved as it was checked and less what was left out, so that a
    /// later app that does have those does not find them installed unasked.
    private func write(_ listing: Community.Listing, sources: [String: Data], poster: Data?,
                       to places: Places) throws -> [LerpShader] {
        let folder = places.new.appendingPathComponent(LerpCollection.shadersFolder)
        try Self.manager.createDirectory(at: folder, withIntermediateDirectories: true)
        for (name, data) in sources {
            try data.write(to: folder.appendingPathComponent(listing.id.path.shaderName(name) + ".metal"))
        }
        try poster?.write(to: places.new.appendingPathComponent(LerpCollection.posterFile))
        try JSONEncoder().encode(listing).write(to: places.new.appendingPathComponent(LerpCollection.listingFile))

        let draft = LerpShaderFolders(collections: [places.draft])
        let shaders = draft.shaders()
        guard let collection = draft.downloads().first, collection.items == listing.collection?.items,
              Set(shaders.map(\.name)) == Set(sources.keys.map(listing.id.path.shaderName)) else {
            throw CommunityError.unreadable
        }
        for item in collection.items {
            guard let shader = shaders.named(item.look.shader) else { continue }
            guard !item.looks(of: shader).isEmpty else {
                throw CommunityError.shader(shader.displayName, "has no preset called \(item.look.displayName)")
            }
        }
        return shaders
    }

    /// Moves the new version into place and records it, in one go on the main
    /// thread: nothing else in the app sees the state in between.
    private func commit(_ id: LerpCollectionID, _ places: Places) throws {
        let updates = Self.exists(places.installed)
        let before = updates ? workspace.catalog() : nil
        do {
            if updates {
                try Self.manager.createDirectory(at: places.old.deletingLastPathComponent(), withIntermediateDirectories: false)
                try Self.manager.moveItem(at: places.installed, to: places.old)
            }
            try Self.manager.moveItem(at: places.new, to: places.installed)
            try workspace.record(id, workspace.catalog(), before)
        } catch {
            // Should putting back fail as well, the work folder stays for the
            // next launch to try again.
            try Self.putBack(places)
            try Self.clear(places)
            throw error
        }
        Self.clearUp(places)
        if updates { workspace.filesChanged() }
    }

    // MARK: Removing

    func remove(_ id: LerpCollectionID) throws {
        if let title = busy[id] { throw CommunityError.busy(title) }
        let places = Places(id, in: workspace.folder)
        try Self.settle(id, places, installed: workspace.installed())
        try Self.manager.createDirectory(at: places.work, withIntermediateDirectories: true)
        do { try workspace.forget(id, workspace.catalog()) } catch {
            try Self.clear(places)
            throw error
        }
        if Self.exists(places.installed) {
            try Self.manager.moveItem(at: places.installed, to: places.removed)
        }
        Self.clearUp(places)
        workspace.filesChanged()
    }

    // MARK: After a crash

    /// Clears up whatever the last launch left under way. Called before the
    /// first look at the disk, with the record's word on what is installed.
    static func settle(in folder: URL, installed: LerpInstalledCollections?) {
        let works = (try? manager.contentsOfDirectory(at: Places.works(in: folder), includingPropertiesForKeys: nil)) ?? []
        for work in works {
            do {
                if let id = LerpCollectionID(directoryName: work.lastPathComponent) {
                    try settle(id, Places(id, in: folder), installed: installed)
                } else {
                    try manager.removeItem(at: work)
                }
                log.notice("cleared up after \(work.lastPathComponent, privacy: .public)")
            } catch {
                log.error("""
                    could not clear up after \(work.lastPathComponent, privacy: .public): \
                    \(error.localizedDescription, privacy: .public)
                    """)
            }
        }
        rmdir(Places.works(in: folder).path)
    }

    private static func settle(_ id: LerpCollectionID, _ places: Places, installed: LerpInstalledCollections?) throws {
        guard exists(places.work) else { return }
        func isRecorded(_ version: URL) -> Bool {
            (try? LerpCollection(downloadedTo: version))?.shaderNames == installed?.brings[id.description] ?? []
        }
        // Of two versions that would both fit the record, the old one: it is
        // the one the picks were made in.
        if !isRecorded(places.installed) || isRecorded(places.old) { try putBack(places) }
        try clear(places)
    }

    /// The files as they were before the change the work folder is about.
    private static func putBack(_ places: Places) throws {
        // Still in the work folder, so it never replaced anything.
        let untouched = exists(places.new) && !exists(places.old)
        if untouched { return }
        if exists(places.installed) { try manager.removeItem(at: places.installed) }
        if exists(places.old) { try manager.moveItem(at: places.old, to: places.installed) }
    }

    private static func clear(_ places: Places) throws {
        let works = places.work.deletingLastPathComponent()
        if exists(places.work) {
            // Half deleted, it would still be read, and tell the wrong story.
            // So first it gets a name that is no collection's.
            let rubbish = works.appendingPathComponent(UUID().uuidString)
            try manager.moveItem(at: places.work, to: rubbish)
            try manager.removeItem(at: rubbish)
        }
        // Goes only when it is empty: another collection may be on its way.
        rmdir(works.path)
    }

    /// `clear` once the change is made. What it cannot delete is out of the
    /// library's sight, and the next launch tries again.
    private static func clearUp(_ places: Places) {
        do { try clear(places) } catch {
            log.error("could not delete \(places.work.path, privacy: .private): \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Small things

    private static func exists(_ url: URL) -> Bool { manager.fileExists(atPath: url.path) }

    private nonisolated static func title(of shortName: String) -> String {
        LerpShader(name: shortName, source: "", isBuiltIn: false, url: nil).displayName
    }

    /// `work` on every input, four at a time, and `then` with each result as it
    /// comes. The first failure cancels the rest.
    private static func each<Input: Sendable, Output: Sendable>(
        _ inputs: [Input], _ work: @escaping @Sendable (Input) async throws -> Output, then: (Output) -> Void
    ) async throws {
        try await withThrowingTaskGroup(of: Output.self) { group in
            var waiting = inputs.makeIterator()
            for _ in 0..<4 {
                if let input = waiting.next() { group.addTask { try await work(input) } }
            }
            while let output = try await group.next() {
                then(output)
                if let input = waiting.next() { group.addTask { try await work(input) } }
            }
        }
    }
}
