import AppKit

/// `LerpPreview --collections-selftest`: what installing and removing a
/// collection does to the rotation. CPU only.
///
/// Each check is a sequence of the operations the app performs — the store's
/// locked read-modify-write, the Library's own view and its save, playlist
/// switches, files arriving on disk — against shader files and a defaults domain
/// in a temporary folder. What plays is then read the way the saver
/// reads it, from the saved property list, and compared with a list written out
/// here by hand.
enum CollectionsSelfTest {

    private typealias Check = (Bool, @autoclosure () -> String) -> Void

    static func run() {
        var failures: [String] = []
        func check(_ ok: Bool, _ what: @autoclosure () -> String) {
            if !ok { failures.append(what()) }
        }
        func test(_ name: String, _ body: (World, Check) throws -> Void) {
            do {
                let world = try World()
                defer { world.tearDown() }
                try body(world) { ok, what in check(ok, name + ": " + what()) }
            } catch { check(false, "\(name): unexpected error: \(error)") }
        }

        RotationSelfTest.model(check)
        ids(check)
        builtInFacts(check)
        test("untouched record", untouchedRecord)
        test("older record", olderRecord)
        test("first choice", firstChoice)
        test("nothing chosen", nothingChosen)
        test("first change", firstChange)
        test("removing never forgets", removingNeverForgets)
        test("stale gallery", staleGallery)
        test("renamed while away", renamedWhileAway)
        test("files arriving", filesArriving)
        test("last collection", lastCollection)
        test("nothing left on", nothingLeftOn)
        test("closed playlist", closedPlaylist)
        test("download", download)
        test("download over installed", downloadOverInstalled)
        test("reinstalled download", reinstalledDownload)
        test("borrowed", borrowed)
        test("two borrowed", borrowedTogether)
        test("borrowed in a playlist", borrowedInPlaylists)
        test("picked while borrowed", pickedWhileBorrowed)
        test("renamed while borrowed", renamedWhileBorrowed)
        test("update with all of it off", updateAllOff)
        test("saved over", savedOver)
        test("precedence", precedence)
        test("every write", everyWrite)
        test("unreadable record", unreadableRecord)
        test("shelves", shelves)
        test("stills", stills)

        guard failures.isEmpty else {
            for failure in failures { FileHandle.standardError.write(Data(("FAIL  " + failure + "\n").utf8)) }
            PreviewMain.fail("collections self-test: \(failures.count) check\(failures.count == 1 ? "" : "s") failed")
        }
        print("OK    collections: ids, first choice, choosing nothing, install and remove, picks kept across removal, "
              + "last collection, closed playlists, downloads play only what they list, shadow nothing and leave the "
              + "user's picks as they were, updates that turn nothing on, built-ins the user saved over, "
              + "the field survives every write, unreadable records untouched, shelves, posters beside stills; "
              + "and the rotation model as before")
    }

    // MARK: - A Mac

    /// Shader folders and a defaults domain of its own.
    private final class World {
        let root: URL
        let suite: String
        let defaults: UserDefaults
        let folders: LerpShaderFolders

        /// Eight files: shaders on four shelves, one on none, and one personal.
        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("lerp-collections-\(UUID().uuidString)")
            // A domain named by a path is a file at that path, so it goes when the
            // folder does and leaves nothing in ~/Library/Preferences.
            suite = root.appendingPathComponent("rotation").path
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            guard let defaults = UserDefaults(suiteName: suite) else { throw CocoaError(.fileNoSuchFile) }
            self.defaults = defaults
            folders = LerpShaderFolders(collections: [root.appendingPathComponent("Collections")],
                                        builtIn: [root.appendingPathComponent("BuiltIn")],
                                        personal: [root.appendingPathComponent("Personal")])
            try add("calm", "Scenes", ["Day", "Night"])
            try add("hill", "Scenes")
            try add("julia", "Fractals", ["Red", "Blue"])
            try add("sponge", "Fractals")
            try add("water", "Simulations", ["Calm", "Deep", "Storm"])
            try add("dots", "Patterns")
            try add("loose", nil)
            try write(Self.metal(nil), to: folders.personal[0], as: "mine")
        }

        func tearDown() { try? FileManager.default.removeItem(at: root) }

        static func metal(_ category: String?, _ presets: [String] = []) -> String {
            ((category.map { ["// lerp-category: \($0)"] } ?? [])
                + ["// lerp-param: level float 0 10 = 0"]
                + presets.enumerated().map { "// lerp-preset: \($1) level=\($0 + 1)" }).joined(separator: "\n")
        }

        func write(_ source: String, to folder: URL, as name: String) throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try source.write(to: folder.appendingPathComponent(name + ".metal"), atomically: true, encoding: .utf8)
        }

        func add(_ name: String, _ category: String?, _ presets: [String] = []) throws {
            try write(Self.metal(category, presets), to: folders.builtIn[0], as: name)
        }

        /// `ada/neon-nights` as the installer leaves it: `water` in one preset,
        /// and a shader of its own in one of three looks.
        func download(title: String = "Neon Nights", slug: String = "neon-nights",
                      items: [[String: Any]] = [
                        ["title": "Water · Deep", "shader": "water", "preset": "Deep", "source": NSNull()],
                        ["title": "Sign · Pink", "shader": "sign", "preset": "Pink", "source": "00"],
                      ]) throws {
            let folder = folders.collections[0].appendingPathComponent("ada." + slug)
            try write(Self.metal("Scenes", ["Pink", "Green"]), to: folder.appendingPathComponent("Shaders"),
                      as: "ada.\(slug).sign")
            let listing: [String: Any] = [
                "id": "collection/ada/" + slug, "kind": "collection", "owner": "ada", "slug": slug, "title": title,
                "summary": "Signs over water.", "poster": NSNull(), "builtIn": false, "version": 1,
                "updatedAt": "2026-12-01T00:00:00Z", "counts": ["likes": 0, "favorites": 0, "installs": 0],
                "items": items,
            ]
            try JSONSerialization.data(withJSONObject: listing)
                .write(to: folder.appendingPathComponent("collection.json"))
        }

        // MARK: Reading

        var catalog: LerpCollectionCatalog { folders.catalog() }
        var state: LerpRotationState { LerpRotation.read(defaults) }
        var record: [String: Any]? { defaults.dictionary(forKey: LerpRotation.stateKey) }
        var field: [String: [String]]? { record?["collections"] as? [String: [String]] }

        /// What the saver would find and shuffle, from the saved property list
        /// and the disk, in the order it does it.
        var saver: (shaders: [LerpShader], playing: [String]) {
            let state = LerpRotation.read(plist: defaults.persistentDomain(forName: suite), discovered: [])
            let shaders = folders.shaders().installed(in: state.collections)
            let entries = shaders.rotationEntries()
            let chosen = LerpRotation.enabled(discovered: entries, in: state)
            return (shaders, LerpMetalView.Config.rotation(of: chosen, from: entries).map(\.key).sorted())
        }
        var playing: [String] { saver.playing }
        var workspace: [String] { saver.shaders.map(\.name) }

        func playing(of shader: String) -> [String] {
            playing.filter { LerpRotationEntry(key: $0).shader == shader }
        }

        // MARK: Writing

        /// `RotationStore.update`, less the lock and the notification.
        func update<Result>(_ change: (inout LerpRotationState) throws -> Result) throws -> Result {
            let before = LerpRotation.read(defaults)
            var next = before
            let result = try change(&next)
            guard next != before else { return result }
            guard LerpRotation.persist(&next, writer: "selftest", to: defaults) else {
                throw RotationProfileError.notSaved
            }
            return result
        }

        /// `previous` is the catalog from before a newer version was put in place.
        func install(_ id: String, replacing previous: LerpCollectionCatalog? = nil) throws {
            let catalog = catalog
            try update { try $0.installCollection(LerpCollectionID(id)!, catalog: catalog, replacing: previous) }
        }

        func add(_ look: String, to playlist: UUID) throws {
            let entries = saver.shaders.rotationEntries()
            try update { try $0.addExactLook(LerpRotationEntry(key: look), toProfile: playlist, catalog: entries) }
        }

        func activate(_ playlist: UUID) throws {
            let entries = saver.shaders.rotationEntries()
            try update { try $0.setActiveProfile(id: playlist, catalog: entries) }
        }

        func playlist(_ admission: RotationProfile.Admission, _ looks: [String]) throws -> UUID {
            let entries = saver.shaders.rotationEntries()
            return try update {
                try $0.createProfile(name: "Evening", admission: admission,
                                     initialLooks: looks.map(LerpRotationEntry.init(key:)), catalog: entries).id
            }
        }

        func remove(_ id: String) throws {
            let catalog = catalog
            try update { try $0.removeCollection(LerpCollectionID(id)!, catalog: catalog) }
        }

        /// The Library as it opens: its view, saving what it publishes.
        func library() -> RotationGalleryView {
            let view = RotationGalleryView(frame: NSRect(x: 0, y: 0, width: 900, height: 600),
                                           tileSize: RotationTile.size)
            view.onChange = { [defaults] in LerpRotation.write($0, writer: "selftest", to: defaults) }
            show(in: view, shaders: saver.shaders)
            return view
        }

        func show(in view: RotationGalleryView, shaders: [LerpShader]) {
            view.show(shaders: shaders,
                      selection: LerpRotation.selection(discovered: saver.shaders.rotationEntries(), in: state))
        }

        /// Presses a shader's badge in an open Library. Needs a shader with one
        /// look, whose badge is a switch rather than a menu.
        func press(_ shader: String, in view: RotationGalleryView) {
            let card: RotationTile? = RotationSelfTest.find("card:" + shader, in: view)
            _ = card?.accessibilityPerformShowMenu()
        }

        /// One edit in a freshly opened Library, through the same save.
        func pick(_ edit: (inout LerpRotationSelection) -> Void) {
            let selection = LerpRotation.selection(discovered: saver.shaders.rotationEntries(), in: state)
            LerpRotation.write(selection.applying(edit), writer: "selftest", to: defaults)
        }
    }

    private static func look(_ key: String) -> LerpRotationEntry { LerpRotationEntry(key: key) }

    private static let everything = [
        "calm", "calm/Day", "calm/Night", "dots", "hill", "julia", "julia/Blue", "julia/Red", "loose", "mine",
        "sponge", "water", "water/Calm", "water/Deep", "water/Storm",
    ]

    // MARK: - Ids and the built-in table

    private static func ids(_ check: Check) {
        for good in ["a1", "ada", "neon-nights", "0x", String(repeating: "a", count: 40)] {
            check(LerpCollectionID.isValid(good), "ids: \(good) is valid")
        }
        for bad in ["", "a", "-ada", "ada-", "Ada", "a.b", "a/b", "ad a", "adá", "ada\n", String(repeating: "a", count: 41)] {
            check(!LerpCollectionID.isValid(bad), "ids: \(bad.debugDescription) is not valid")
        }
        let id = LerpCollectionID("ada/neon-nights")!
        check(LerpCollectionID(directoryName: id.directoryName) == id && id.directoryName == "ada.neon-nights",
              "ids: the folder name round trips")
        for bad in ["ada", "ada/neon/nights", "ada/", "ada.neon-nights", "../neon", ".tmp/x1"] {
            check(LerpCollectionID(bad) == nil, "ids: \(bad) is not an id")
        }

        let split = LerpCollectionID.split(shaderName: id.shaderName("night-sign"))
        check(split?.id == id && split?.short == "night-sign", "ids: the shader prefix round trips")
        let shader = LerpShader(name: id.shaderName("night-sign"), source: "",
                                origin: .downloaded(from: id, title: "Neon Nights"), url: nil)
        check(shader.displayName == "Night Sign" && shader.cardTitle == "Night Sign", "ids: names leave the prefix off")
        let plain = LerpShader(name: "splat-coke-can", source: "", isBuiltIn: true, url: nil)
        check(plain.displayName == "Splat Coke Can" && plain.cardTitle == "Coke Can", "ids: built-in names are as before")
    }

    private static func builtInFacts(_ check: Check) {
        check(Set(LerpCollection.shelfFacts.map(\.shelf)) == Set(LerpShaderCategory.shelves)
                && LerpCollection.shelfFacts.count == LerpShaderCategory.shelves.count,
              "table: one row for each shelf")
        guard let directory = ShaderLocations.repoShaderDirectory() else {
            return check(false, "table: no Sources/Shaders here")
        }
        let shaders = LerpShaderFolders(builtIn: [directory]).shaders()
        for facts in LerpCollection.shelfFacts {
            for cover in facts.covers {
                check(shaders.named(cover)?.category == facts.shelf, "table: \(cover) is not on the \(facts.shelf) shelf")
            }
        }
        for shader in shaders {
            check(LerpCollectionID.isValid(shader.name), "table: \(shader.name) cannot be a listing's slug")
        }
        let collections = LerpCollection.builtIn(from: shaders)
        check(collections.map(\.title) == ["Scenes", "Splats", "Simulations", "Abstract",
                                           "SimReady", "Fractals", "Gradients", "Patterns", "Minecraft"],
              "table: every collection has shaders, recommended first: \(collections.map(\.title))")
        check(collections.flatMap(\.shaderNames).sorted() == shaders.map(\.name).sorted(),
              "table: every shipped shader is in exactly one collection")
        // A Mac without Minecraft still has a Scenes, with a cover it can draw.
        let without = LerpCollection.builtIn(from: shaders.filter { !$0.requiresMinecraft })
        check(!without.contains { $0.title == "Minecraft" } && without.first?.cover.shader == "dusk-terrain",
              "table: without Minecraft there is no Minecraft collection, and Scenes has another cover")
        // Both of Scenes' covers are baked, whichever this Mac would show.
        let posters = Set(LerpCollection.posters(from: shaders).map(\.entry))
        for list in [shaders, shaders.filter { !$0.requiresMinecraft }] {
            check(posters.isSuperset(of: LerpCollection.builtIn(from: list).map(\.cover)),
                  "table: every cover a Mac may show is baked: \(posters.map(\.key).sorted())")
        }
        check(posters.count == LerpCollection.shelfFacts.flatMap(\.covers).count, "table: and nothing else is")
    }

    // MARK: - Built-in collections

    /// A v3 record with picks and no field, exactly as the last release wrote it.
    private static func untouchedRecord(_ world: World, _ check: Check) {
        let library = LerpRotationState.libraryProfileID.uuidString, evening = UUID().uuidString
        world.defaults.set([
            "version": 3, "updatedAt": 42.0, "writer": "playground", "activeID": library,
            "profiles": [
                ["id": library, "name": "Library Rotation", "admission": "automatic",
                 "disabled": ["julia/Red", "water/*", "water/Calm", "loose"],
                 "roster": ["calm": ["Day", "Night"], "hill": [], "julia": ["Red", "Blue"], "loose": [], "mine": [],
                            "water": ["Calm", "Deep", "Storm"]]] as [String: Any],
                ["id": evening, "name": "Evening", "admission": "closed", "disabled": ["calm/Night"],
                 "roster": ["calm": ["Day", "Night"], "sponge": [""]]] as [String: Any],
            ],
        ] as [String: Any], forKey: LerpRotation.stateKey)
        let before = ["calm", "calm/Day", "calm/Night", "dots", "hill", "julia", "julia/Blue", "mine", "sponge"]
        check(world.playing == before, "plays what it did: \(world.playing)")
        check(world.workspace.count == 8, "every shader on disk is there")
        check(world.catalog.collections.allSatisfy { world.state.hasInstalled($0.id, in: world.catalog) },
              "every collection says it is installed")

        world.pick { $0.setLook(look("hill"), on: false) }
        world.pick { $0.setLook(look("hill"), on: true) }
        check(world.playing == before && world.record?["collections"] == nil,
              "an edit changes only what it says, and chooses no collections")
        world.pick { $0.setShader("water", on: true) }
        check(world.playing(of: "water") == ["water", "water/Deep", "water/Storm"], "the switch still keeps its picks")
        check((world.record?["profiles"] as? [[String: Any]])?.last?["roster"] as? [String: [String]]
                == ["calm": ["Day", "Night"], "sponge": [""]], "the other playlist is as it was")
    }

    /// A record from before playlists, whose first save by this build is a
    /// collection change.
    private static func olderRecord(_ world: World, _ check: Check) throws {
        world.defaults.set([
            "version": 2, "updatedAt": 42.0, "writer": "playground",
            "disabled": ["julia/Red", "water/*", "calm/Day"],
            "roster": ["calm": ["Day", "Night"], "dots": [], "hill": [], "julia": ["Red", "Blue"], "loose": [],
                       "mine": [], "sponge": [], "water": ["Calm", "Deep", "Storm"]],
        ] as [String: Any], forKey: LerpRotation.stateKey)
        let before = ["calm", "calm/Night", "dots", "hill", "julia", "julia/Blue", "loose", "mine", "sponge"]
        check(world.playing == before, "plays what it did: \(world.playing)")
        try world.remove("lerping/fractals")
        check(world.record?["version"] as? Int == 3
                && world.playing == before.filter { !["julia", "julia/Blue", "sponge"].contains($0) },
              "a removal takes out that collection alone: \(world.playing)")
        world.pick { $0.setLook(look("hill"), on: false) }
        world.pick { $0.setLook(look("hill"), on: true) }
        try world.install("lerping/fractals")
        check(world.playing == before, "and its picks come back: \(world.playing)")
    }

    private static func firstChoice(_ world: World, _ check: Check) throws {
        check(world.playing == everything && world.record == nil, "with no record everything plays")
        check(!world.state.hasInstalled(LerpCollectionID("lerping/scenes")!, in: world.catalog),
              "with no record nothing says it is installed")
        try world.install("lerping/scenes")
        check(world.playing == ["calm", "calm/Day", "calm/Night", "hill", "loose", "mine"],
              "only the chosen one, plus what belongs to none: \(world.playing)")
        check(world.field == ["lerping/scenes": []], "the record says just that: \(String(describing: world.field))")
        try world.install("lerping/patterns")
        check(world.playing == ["calm", "calm/Day", "calm/Night", "dots", "hill", "loose", "mine"],
              "the second is added to the first")
    }

    /// The first-launch window was closed, or never due.
    private static func nothingChosen(_ world: World, _ check: Check) throws {
        try world.download()
        let entries = world.saver.shaders.rotationEntries(), before = world.playing
        try world.update { $0.keepEverything(catalog: entries) }
        check(world.record != nil && world.field == nil && world.playing == before, "it plays what it did: \(world.playing)")
        check(world.catalog.collections.allSatisfy { world.state.hasInstalled($0.id, in: world.catalog) },
              "and every collection says it is installed")
        try world.remove("lerping/fractals")
        check(world.playing == before.filter { !["julia", "julia/Blue", "julia/Red", "sponge"].contains($0) },
              "removing one leaves the others: \(world.playing)")
        try world.install("lerping/fractals")
        check(world.playing == before, "and installing it takes nothing away")
        world.pick { $0.setLook(look("hill"), on: false) }
        let record = world.record as NSDictionary?
        try world.update { $0.keepEverything(catalog: entries) }
        check(world.record as NSDictionary? == record, "it is no answer to give twice")
    }

    private static func firstChange(_ world: World, _ check: Check) throws {
        world.pick { $0.setLook(look("calm/Day"), on: false) }
        try world.remove("lerping/fractals")
        check(world.playing == everything.filter { !["julia", "sponge", "calm/Day"].contains($0) && !$0.hasPrefix("julia/") },
              "with a record, the first removal takes out one collection and nothing else: \(world.playing)")
        check(!world.workspace.contains("julia"), "its shaders are not there at all")
        check(world.field.map { Set($0.keys) } == ["lerping/scenes", "lerping/minecraft", "lerping/splats",
                                                   "lerping/simulations", "lerping/abstract", "lerping/gradients",
                                                   "lerping/patterns", "lerping/simready"],
              "every other shelf counts as installed, with or without shaders today")
    }

    /// The one that matters most: remove, live with it, reinstall.
    private static func removingNeverForgets(_ world: World, _ check: Check) throws {
        world.pick {
            $0.setLook(look("julia/Red"), on: false)
            $0.setLook(look("water/Calm"), on: false)
            $0.setShader("water", on: false)
        }
        let catalog = world.saver.shaders.rotationEntries()
        let evening = try world.update {
            try $0.createProfile(name: "Evening", admission: .closed,
                                 initialLooks: [look("calm"), look("julia/Blue")], catalog: catalog)
        }
        let picked = world.playing

        try world.remove("lerping/fractals")
        try world.remove("lerping/simulations")
        check(!world.workspace.contains("julia") && !world.workspace.contains("water"), "both are gone")

        // Library edits, from the view and its save, one after another.
        let library = world.library()
        for _ in 0..<2 { world.press("hill", in: library); world.press("dots", in: library) }
        world.pick { $0.setLook(look("calm/Day"), on: false) }
        world.pick { $0.setLook(look("calm/Day"), on: true) }
        // Then the other playlist, edited while it is the one playing.
        let there = world.saver.shaders.rotationEntries()
        try world.update { try $0.setActiveProfile(id: evening.id, catalog: there) }
        check(world.playing == ["calm"], "the closed playlist plays what is left of it: \(world.playing)")
        world.pick { $0.setLook(look("calm/Night"), on: true) }
        try world.update { try $0.renameProfile(id: evening.id, to: "Late") }
        // A Shortcut, which adds one exact look, and one taking it away.
        try world.update { try $0.addExactLook(look("hill"), toProfile: evening.id, catalog: there) }
        world.pick { $0.setLook(look("hill"), on: false) }
        try world.update { try $0.setActiveProfile(id: LerpRotationState.libraryProfileID, catalog: there) }
        world.pick { $0.setShader("mine", on: false) }
        world.pick { $0.setShader("mine", on: true) }

        try world.install("lerping/fractals")
        check(world.playing(of: "julia") == ["julia", "julia/Blue"],
              "the hand-picked looks are back, and only those: \(world.playing(of: "julia"))")
        try world.install("lerping/simulations")
        check(world.playing(of: "water") == ["water", "water/Deep", "water/Storm"],
              "one that was switched off whole plays its picks again, since nothing else of it would: "
              + "\(world.playing(of: "water"))")
        check(world.playing.filter { !$0.hasPrefix("water") } == picked, "and the rest is as it was picked")
        let now = world.saver.shaders.rotationEntries()
        try world.update { try $0.setActiveProfile(id: evening.id, catalog: now) }
        check(world.playing == ["calm", "calm/Night", "julia/Blue"],
              "the closed playlist has its look back too: \(world.playing)")
    }

    /// A Library left open across a removal still holds the old cards. A click
    /// in it must not write "no opinion" over the picks of what has gone.
    private static func staleGallery(_ world: World, _ check: Check) throws {
        world.pick {
            $0.setLook(look("julia/Red"), on: false)
            $0.setShader("sponge", on: false)
        }
        let library = world.library(), oldCards = world.saver.shaders
        try world.remove("lerping/fractals")
        world.press("dots", in: library)                    // before it hears
        world.show(in: library, shaders: oldCards)          // it hears, cards not yet redrawn
        world.press("hill", in: library)
        check(!world.playing.contains("dots") && !world.playing.contains("hill"), "its clicks still count")
        check(!world.workspace.contains("julia"), "and do not bring the collection back")
        try world.install("lerping/fractals")
        check(world.playing(of: "julia") == ["julia", "julia/Blue"] && world.playing(of: "sponge").isEmpty,
              "the picks survived it: \(world.playing(of: "julia")), \(world.playing(of: "sponge"))")
    }

    /// An update renames a switched-off preset of a shader that is not
    /// installed. Only the roster can tell the new name is the old look.
    private static func renamedWhileAway(_ world: World, _ check: Check) throws {
        world.pick { $0.setLook(look("julia/Red"), on: false) }
        try world.remove("lerping/fractals")
        world.pick { $0.setLook(look("hill"), on: false) }
        try world.add("julia", "Fractals", ["Crimson", "Blue"])
        world.pick { $0.setLook(look("hill"), on: true) }
        try world.install("lerping/fractals")
        check(world.playing(of: "julia") == ["julia", "julia/Blue"],
              "the look stays off under its new name: \(world.playing(of: "julia"))")
        world.pick { $0.setLook(look("dots"), on: false) }
        check(world.playing(of: "julia") == ["julia", "julia/Blue"], "and after a save")
    }

    private static func filesArriving(_ world: World, _ check: Check) throws {
        world.pick { $0.setLook(look("julia"), on: false) }
        try world.remove("lerping/fractals")
        let before = world.playing
        try world.add("fern", "Fractals", ["Green"])
        check(world.playing == before && !world.workspace.contains("fern"),
              "a shader added to a removed collection does not play")
        try world.add("meadow", "Scenes")
        check(world.playing.contains("meadow"), "a shader added to an installed collection does")
        world.pick { $0.setLook(look("hill"), on: false) }
        check(!world.playing.contains("fern"), "still not, after a save")
        try world.install("lerping/fractals")
        check(world.playing(of: "fern") == ["fern", "fern/Green"] && world.playing(of: "julia") == ["julia/Blue", "julia/Red"],
              "both come with the collection, the old picks among them")

        // A shelf the user's record has never heard of.
        try world.update {
            // As an older build, which knew no Patterns, would have saved it.
            $0 = LerpRotation.stored([LerpRotation.stateKey: (world.record ?? [:]).merging(
                ["collections": world.field!.filter { $0.key != "lerping/patterns" }]) { _, new in new }])
        }
        check(world.field?["lerping/patterns"] == nil && !world.playing.contains("dots"),
              "a new built-in collection is not installed for someone who has chosen")
    }

    private static func lastCollection(_ world: World, _ check: Check) throws {
        // Personal and shelfless shaders are always there; switch them off so
        // that the collections are all there is.
        world.pick { $0.setLooks([look("mine"), look("loose")], on: false) }
        for id in ["lerping/fractals", "lerping/simulations", "lerping/patterns"] { try world.remove(id) }
        let record = world.record as NSDictionary?
        do {
            try world.remove("lerping/scenes")
            check(false, "removing the last collection should throw")
        } catch RotationProfileError.lastCollection(let title) {
            check(title == "Scenes", "it says which: \(title)")
        }
        check(world.record as NSDictionary? == record && world.playing == ["calm", "calm/Day", "calm/Night", "hill"],
              "and nothing changed")

        // Installed is not enough: another collection with everything off does
        // not make this one safe to remove.
        try world.install("lerping/patterns")
        world.pick { $0.setLook(look("dots"), on: false) }
        do {
            try world.remove("lerping/scenes")
            check(false, "removing the last collection with anything on should throw")
        } catch RotationProfileError.lastCollection {
            check(world.playing.contains("hill"), "it still plays")
        }
        do {
            try world.install("lerping/nonesuch")
            check(false, "installing what is not here should throw")
        } catch RotationProfileError.unknownCollection { }
    }

    private static func nothingLeftOn(_ world: World, _ check: Check) throws {
        world.pick {
            $0.setLooks([look("julia"), look("julia/Red"), look("julia/Blue")], on: false)
            $0.setShader("sponge", on: false)
        }
        try world.remove("lerping/fractals")
        try world.install("lerping/fractals")
        check(world.playing == everything, "with all of it off before, all of it comes on: \(world.playing)")
    }

    private static func closedPlaylist(_ world: World, _ check: Check) throws {
        for id in ["lerping/fractals", "lerping/simulations"] { try world.remove(id) }
        let catalog = world.saver.shaders.rotationEntries()
        try world.update {
            let evening = try $0.createProfile(name: "Evening", admission: .closed,
                                               initialLooks: [look("hill")], catalog: catalog)
            try $0.setActiveProfile(id: evening.id, catalog: catalog)
        }
        try world.install("lerping/fractals")
        check(world.playing == ["hill", "julia", "julia/Blue", "julia/Red", "sponge"],
              "its looks are added explicitly: \(world.playing)")
        world.pick { $0.setLook(look("julia/Red"), on: false) }
        try world.remove("lerping/fractals")
        world.pick { $0.setLook(look("calm"), on: true) }
        try world.install("lerping/fractals")
        check(world.playing == ["calm", "hill", "julia", "julia/Blue", "sponge"],
              "and come back as they were picked: \(world.playing)")

        // The Library view edits a closed playlist as one.
        let library = world.library()
        world.press("sponge", in: library)
        check(world.playing == ["calm", "hill", "julia", "julia/Blue"], "a click in the Library is saved to it")
        try world.add("fern", "Fractals")
        check(world.workspace.contains("fern") && !world.playing.contains("fern"), "a new shader is there but not in it")
        try world.update { try $0.setActiveProfile(id: LerpRotationState.libraryProfileID,
                                                   catalog: world.saver.shaders.rotationEntries()) }
        check(world.playing(of: "julia") == ["julia", "julia/Blue", "julia/Red"], "the Library's own picks are apart")
    }

    // MARK: - Downloaded collections

    private static let sign = "ada.neon-nights.sign"

    private static func download(_ world: World, _ check: Check) throws {
        world.pick { $0.setLook(look("hill"), on: false) }
        try world.remove("lerping/simulations")
        let catalog = world.saver.shaders.rotationEntries()
        let evening = try world.update {
            try $0.createProfile(name: "Evening", admission: .closed, initialLooks: [look("calm")], catalog: catalog)
        }
        let before = world.playing
        try world.download()
        check(world.playing == before && !world.workspace.contains(sign), "files on disk alone are not installed")
        check(world.catalog.collections.last?.title == "Neon Nights", "it is there to install")

        try world.install("ada/neon-nights")
        check(world.playing == (before + ["water/Deep", sign + "/Pink"]).sorted(),
              "only the looks it lists are added: \(world.playing)")
        check(world.field?["ada/neon-nights"] == ["water", sign], "the record names its shaders")
        world.pick { $0.setLook(look("dots"), on: false) }
        check(world.playing(of: "water") == ["water/Deep"] && world.playing(of: sign) == [sign + "/Pink"],
              "still only those after a save")

        // Installed while a closed playlist plays: the Library is not flooded
        // when it is switched back to.
        try world.remove("ada/neon-nights")
        try world.download(title: "Second", slug: "second")
        let there = world.saver.shaders.rotationEntries()
        try world.update { try $0.setActiveProfile(id: evening.id, catalog: there) }
        try world.install("ada/second")
        check(world.playing == ["ada.second.sign/Pink", "calm", "water/Deep"], "a closed playlist gets them: \(world.playing)")
        let now = world.saver.shaders.rotationEntries()
        try world.update { try $0.setActiveProfile(id: LerpRotationState.libraryProfileID, catalog: now) }
        check(world.playing(of: "water") == ["water/Deep"] && world.playing(of: "ada.second.sign") == ["ada.second.sign/Pink"],
              "and the Library gets no more than that: \(world.playing)")

        // As a first choice it is the only one.
        let fresh = try World()
        defer { fresh.tearDown() }
        try fresh.download()
        try fresh.install("ada/neon-nights")
        check(fresh.playing == [sign + "/Pink", "loose", "mine", "water/Deep"], "alone on a new Mac: \(fresh.playing)")
    }

    private static func downloadOverInstalled(_ world: World, _ check: Check) throws {
        world.pick { $0.setLooks([look("water/Deep"), look("water/Storm")], on: false) }
        try world.download()
        try world.install("ada/neon-nights")
        check(world.playing(of: "water") == ["water", "water/Calm", "water/Deep"],
              "the listed look turns on, the others are not touched: \(world.playing(of: "water"))")
        check(world.playing(of: sign) == [sign + "/Pink"], "its own shader plays only what is listed")
        try world.remove("ada/neon-nights")
        check(world.workspace.contains("water") && !world.workspace.contains(sign), "removing it leaves the built-in one")
        check(world.playing(of: "water") == ["water", "water/Calm", "water/Deep"], "as it was")

        // A shader switched off whole comes on in the listed look alone.
        let other = try World()
        defer { other.tearDown() }
        other.pick { $0.setShader("water", on: false) }
        try other.download()
        try other.install("ada/neon-nights")
        check(other.playing(of: "water") == ["water/Deep"], "no sibling of a switched-off shader: \(other.playing(of: "water"))")
    }

    private static func reinstalledDownload(_ world: World, _ check: Check) throws {
        world.pick { $0.setLook(look("hill"), on: false) }
        try world.remove("lerping/simulations")
        try world.download(items: [
            ["title": "Water · Deep", "shader": "water", "preset": "Deep", "source": NSNull()],
            ["title": "Water · Calm", "shader": "water", "preset": "Calm", "source": NSNull()],
            ["title": "Sign", "shader": "sign", "preset": "*", "source": "00"],
        ])
        try world.install("ada/neon-nights")
        check(world.playing(of: sign) == [sign, sign + "/Green", sign + "/Pink"], "* is every look")
        world.pick { $0.setLooks([look("water/Calm"), look(sign + "/Green")], on: false) }
        try world.remove("ada/neon-nights")
        try FileManager.default.removeItem(at: world.folders.collections[0].appendingPathComponent("ada.neon-nights"))
        world.pick { $0.setLook(look("dots"), on: false) }
        world.pick { $0.setLook(look("dots"), on: true) }
        try world.download(items: [
            ["title": "Water · Deep", "shader": "water", "preset": "Deep", "source": NSNull()],
            ["title": "Water · Calm", "shader": "water", "preset": "Calm", "source": NSNull()],
            ["title": "Sign", "shader": "sign", "preset": "*", "source": "00"],
        ])
        try world.install("ada/neon-nights")
        check(world.playing(of: "water") == ["water/Deep"] && world.playing(of: sign) == [sign, sign + "/Pink"],
              "picks inside a deleted download come back with it: \(world.playing)")
    }

    private static let waters = ["water", "water/Calm", "water/Deep", "water/Storm"]

    /// `water` comes with a download while its own collection is away. What the
    /// download leaves off is not the user's doing, and ends with it.
    private static func borrowed(_ world: World, _ check: Check) throws {
        // All of it on, in the playlist playing and in one that is not.
        let other = try world.playlist(.automatic, everything)
        try world.download()
        try world.remove("lerping/simulations")
        try world.install("ada/neon-nights")
        check(world.playing(of: "water") == ["water/Deep"], "meanwhile only what is listed: \(world.playing(of: "water"))")
        world.pick { $0.setLook(look("hill"), on: false) }
        try world.remove("ada/neon-nights")
        try world.install("lerping/simulations")
        check(world.playing(of: "water") == waters, "all of it is back: \(world.playing(of: "water"))")
        try world.activate(other)
        check(world.playing(of: "water") == waters, "in the other playlist too: \(world.playing(of: "water"))")
        let profiles = world.record?["profiles"] as? [[String: Any]] ?? []
        check(!profiles.isEmpty && profiles.allSatisfy { $0["kept"] == nil }, "and nothing is left to give back")

        // One look on, by hand. The download's one look was off, so it comes on
        // for as long as the download is there alone.
        for own in [true, false] {
            let picky = try World()
            defer { picky.tearDown() }
            picky.pick { $0.setLooks([look("water"), look("water/Calm"), look("water/Deep")], on: false) }
            if own { try picky.download() } else {
                try picky.download(items: [["title": "Water · Deep", "shader": "water", "preset": "Deep", "source": NSNull()]])
            }
            try picky.remove("lerping/simulations")
            try picky.install("ada/neon-nights")
            check(picky.playing(of: "water") == (own ? [] : ["water/Deep"]), "the pick holds unless nothing would play: \(picky.playing)")
            try picky.remove("ada/neon-nights")
            try picky.install("lerping/simulations")
            check(picky.playing(of: "water") == ["water/Storm"], "the one that was picked, and only that: \(picky.playing(of: "water"))")
        }

        // Switched off whole, with picks under the switch.
        let off = try World()
        defer { off.tearDown() }
        off.pick {
            $0.setLook(look("water/Calm"), on: false)
            $0.setShader("water", on: false)
        }
        try off.add("tide", "Simulations")
        try off.download(items: [["title": "Water · Deep", "shader": "water", "preset": "Deep", "source": NSNull()]])
        try off.remove("lerping/simulations")
        try off.install("ada/neon-nights")
        check(off.playing(of: "water") == ["water/Deep"], "it plays for the download: \(off.playing(of: "water"))")
        try off.remove("ada/neon-nights")
        try off.install("lerping/simulations")
        check(off.playing(of: "water").isEmpty && off.playing.contains("tide"), "and is off again: \(off.playing(of: "water"))")
        off.pick { $0.setShader("water", on: true) }
        check(off.playing(of: "water") == ["water", "water/Deep", "water/Storm"], "with its picks still under the switch")

        // A new Mac, the download first and its shader's own collection after.
        let fresh = try World()
        defer { fresh.tearDown() }
        try fresh.download()
        try fresh.install("ada/neon-nights")
        try fresh.install("lerping/simulations")
        check(fresh.playing == (["loose", "mine", sign + "/Pink"] + waters).sorted(), "all of Simulations: \(fresh.playing)")
        // And the other way round: what is left is the download, playing what it lists.
        try fresh.remove("lerping/simulations")
        check(fresh.playing(of: "water") == ["water/Deep"], "without it, the listed look alone: \(fresh.playing(of: "water"))")
        try fresh.install("lerping/simulations")
        check(fresh.playing(of: "water") == waters, "and all of it once more: \(fresh.playing(of: "water"))")
    }

    /// Two at once, which come back together.
    private static func borrowedTogether(_ world: World, _ check: Check) throws {
        try world.add("tide", "Simulations", ["High", "Low"])
        world.pick { $0.setLook(look("tide/High"), on: false) }
        let before = world.playing
        try world.download(items: [["title": "Water · Deep", "shader": "water", "preset": "Deep", "source": NSNull()],
                                   ["title": "Tide · Low", "shader": "tide", "preset": "Low", "source": NSNull()]])
        try world.remove("lerping/simulations")
        try world.install("ada/neon-nights")
        check(world.playing(of: "water") + world.playing(of: "tide") == ["water/Deep", "tide/Low"], "only what is listed: \(world.playing)")
        try world.remove("ada/neon-nights")
        try world.install("lerping/simulations")
        check(world.playing == before, "both are as they were: \(world.playing)")
    }

    private static func borrowedInPlaylists(_ world: World, _ check: Check) throws {
        try world.add("tide", "Simulations")
        try world.remove("lerping/simulations")
        try world.download()
        let evening = try world.playlist(.closed, ["hill"])
        try world.activate(evening)
        try world.install("ada/neon-nights")
        check(world.playing == [sign + "/Pink", "hill", "water/Deep"], "a closed playlist gets the listed looks: \(world.playing)")
        try world.install("lerping/simulations")
        check(world.playing == ([sign + "/Pink", "hill", "tide"] + waters).sorted(),
              "and all of the collection, as if the download had not been there: \(world.playing)")

        // Picked while it had its own collection, borrowed, and back.
        world.pick { $0.setLooks([look("water"), look("water/Calm")], on: false) }
        try world.remove("lerping/simulations")
        check(world.playing(of: "water") == ["water/Deep"], "borrowed: \(world.playing(of: "water"))")
        try world.install("lerping/simulations")
        check(world.playing(of: "water") == ["water/Deep", "water/Storm"], "as it was picked: \(world.playing(of: "water"))")
        try world.activate(LerpRotationState.libraryProfileID)
        check(world.playing(of: "water") == waters, "the Library's own picks are apart: \(world.playing(of: "water"))")

        // Two downloads share one shader, and the picks outlast both.
        let two = try World()
        defer { two.tearDown() }
        two.pick { $0.setLook(look("water/Calm"), on: false) }
        try two.remove("lerping/simulations")
        try two.download()
        try two.download(title: "Second", slug: "second",
                         items: [["title": "Water · Storm", "shader": "water", "preset": "Storm", "source": NSNull()]])
        try two.install("ada/neon-nights")
        try two.install("ada/second")
        check(two.playing(of: "water") == ["water/Deep", "water/Storm"], "each adds its own: \(two.playing(of: "water"))")
        try two.remove("ada/neon-nights")
        try two.install("lerping/simulations")
        try two.remove("ada/second")
        check(two.playing(of: "water") == ["water", "water/Deep", "water/Storm"], "what was off is what is off: \(two.playing(of: "water"))")
    }

    /// What the user changes meanwhile is theirs, and outlasts the download.
    private static func pickedWhileBorrowed(_ world: World, _ check: Check) throws {
        try world.remove("lerping/simulations")
        try world.download()
        try world.install("ada/neon-nights")
        // From the Library, a switch and back, and one look off for good.
        world.pick { $0.setShader("water", on: false) }
        world.pick { $0.setShader("water", on: true) }
        world.pick { $0.setLook(look("water/Deep"), on: false) }
        try world.remove("ada/neon-nights")
        try world.install("lerping/simulations")
        check(world.playing(of: "water") == ["water", "water/Calm", "water/Storm"], "the one switched off is off: \(world.playing(of: "water"))")

        // And one switched on, by a Shortcut, that had been off by hand.
        let other = try World()
        defer { other.tearDown() }
        other.pick { $0.setLooks([look("water/Calm"), look("water/Storm")], on: false) }
        try other.remove("lerping/simulations")
        try other.download()
        try other.install("ada/neon-nights")
        try other.add("water/Storm", to: LerpRotationState.libraryProfileID)
        check(other.playing(of: "water") == ["water/Deep", "water/Storm"], "it is on at once: \(other.playing(of: "water"))")
        try other.install("lerping/simulations")
        check(other.playing(of: "water") == ["water", "water/Deep", "water/Storm"], "and stays on: \(other.playing(of: "water"))")
    }

    /// The kept picks follow a rename made while they were put away.
    private static func renamedWhileBorrowed(_ world: World, _ check: Check) throws {
        world.pick { $0.setLook(look("water/Calm"), on: false) }
        try world.remove("lerping/simulations")
        try world.download()
        try world.install("ada/neon-nights")
        try world.add("water", "Simulations", ["Still", "Deep", "Tempest"])
        world.pick { $0.setLook(look("hill"), on: false) }
        check(world.playing(of: "water") == ["water/Deep"], "still only the listed one: \(world.playing(of: "water"))")
        try world.install("lerping/simulations")
        check(world.playing(of: "water") == ["water", "water/Deep", "water/Tempest"],
              "the one that was off is off under its new name: \(world.playing(of: "water"))")
    }

    private static func updateAllOff(_ world: World, _ check: Check) throws {
        try world.download()
        try world.install("ada/neon-nights")
        world.pick { $0.setLooks([look("water/Deep"), look(sign + "/Pink")], on: false) }
        let before = world.playing, old = world.catalog
        try world.download(title: "Neon Nights II")
        try world.install("ada/neon-nights", replacing: old)
        check(world.playing == before, "an update turns nothing back on: \(world.playing)")
        let green = [("Water · Deep", "water", "Deep", nil), ("Sign · Pink", "sign", "Pink", "00"), ("Sign · Green", "sign", "Green", "00")]
        let last = world.catalog
        try world.download(items: green.map { title, shader, preset, source in
            ["title": title, "shader": shader, "preset": preset, "source": source ?? NSNull()] as [String: Any]
        })
        try world.install("ada/neon-nights", replacing: last)
        check(world.playing == (before + [sign + "/Green"]).sorted(), "but for what the author adds: \(world.playing)")
    }

    /// Saving a look on a built-in shader puts a copy in the personal folder,
    /// which is what plays from then on.
    private static func savedOver(_ world: World, _ check: Check) throws {
        let before = world.catalog
        try world.write(World.metal("Simulations", ["Calm", "Deep", "Storm", "Mine"]), to: world.folders.personal[0], as: "water")
        let after = world.catalog
        check(after.shaders.named("water")?.origin == .personal, "the copy is what opens")
        check(after.collections == before.collections, "it is in its collection still: \(after.collections.map(\.title))")
        check(after.shipped.map(\.name) == before.shipped.map(\.name) && after.shipped.allSatisfy(\.isBuiltIn),
              "and among what ships")
        guard let simulations = after.collection(LerpCollectionID("lerping/simulations")!) else { return check(false, "no Simulations") }
        check(after.looks(of: simulations).map(\.key) == waters + ["water/Mine"], "with the look that was added: \(after.looks(of: simulations))")
        let cover = after.cover(of: simulations)
        check(cover?.entry == look("water") && cover?.shader.source == before.shipped.named("water")?.source, "the poster is the app's own")
        try world.remove("lerping/simulations")
        check(world.playing(of: "water") == (waters + ["water/Mine"]).sorted(), "their own file is always there")
    }

    private static func precedence(_ world: World, _ check: Check) throws {
        try world.download()
        let shaders = world.folders.collections[0].appendingPathComponent("ada.neon-nights/Shaders")
        try world.write("// impostor", to: shaders, as: "calm")
        try world.write("// impostor", to: shaders, as: "bob.other.sign")
        try world.write("// impostor", to: shaders, as: "extra")
        // Its own prefix, but a built-in of that name exists.
        try world.write("// lerp-category: Scenes\n// ours", to: world.folders.builtIn[0], as: sign)
        // Not a finished download, and one that claims to be built in.
        try world.write("// partial", to: world.folders.collections[0].appendingPathComponent(".incoming/Shaders"), as: "a")
        try world.write("// fake", to: world.folders.collections[0].appendingPathComponent("lerping.scenes/Shaders"),
                        as: "lerping.scenes.calm")
        try world.write("// lost", to: world.folders.collections[0].appendingPathComponent("ada.broken/Shaders"),
                        as: "ada.broken.lost")
        let all = world.folders.shaders()
        check(all.named("calm")?.origin == .builtIn && all.named("calm")?.source.contains("impostor") == false,
              "a downloaded file cannot shadow a built-in")
        check(all.named(sign)?.origin == .builtIn, "nor can one with its own prefix")
        check(all.count == 9 && all.allSatisfy { !$0.source.contains("impostor") },
              "a file outside its collection's names, a partial or a broken download is not a shader: \(all.map(\.name))")
        check(world.folders.downloads().map(\.id.description) == ["ada/neon-nights"], "and only a whole one is a collection")

        // The user's own file wins over both, and is always there. The saver's
        // bundle holds copies of personal shaders; they are still personal.
        try FileManager.default.removeItem(at: world.folders.builtIn[0].appendingPathComponent(sign + ".metal"))
        try world.write("// lerp-category: Scenes\n// edited", to: world.folders.personal[0], as: sign)
        try world.write(World.metal("Fractals"), to: world.folders.personal[0], as: "own")
        try world.write(World.metal("Fractals"), to: world.folders.builtIn[0], as: "own")
        check(world.folders.shaders().named(sign)?.origin == .personal, "a personal file shadows a download")
        world.pick { $0.setLook(look("hill"), on: false) }
        try world.remove("lerping/fractals")
        check(world.playing.contains("own") && !world.workspace.contains("julia"),
              "a personal shader the saver bundles is personal, whatever its category")
    }

    // MARK: - The record

    private static func everyWrite(_ world: World, _ check: Check) throws {
        try world.download()
        world.pick { $0.setLooks([look("hill"), look("julia/Red")], on: false) }
        try world.install("ada/neon-nights")
        try world.remove("lerping/fractals")
        // A key this build would not write, from one that might.
        try world.update {
            $0 = LerpRotation.stored([LerpRotation.stateKey: (world.record ?? [:]).merging(
                ["collections": world.field!.merging(["Not An Id": ["x"]]) { old, _ in old }]) { _, new in new }])
        }
        let field = world.field!
        check(field["Not An Id"] == ["x"] && field["ada/neon-nights"] == ["water", sign], "the field to keep: \(field)")
        let entries = world.saver.shaders.rotationEntries()
        var evening: RotationProfile!
        let writes: [(String, () throws -> Void)] = [
            ("a Library click", { world.press("dots", in: world.library()) }),
            ("a save", { world.pick { $0.setShader("calm", on: false) } }),
            ("a save made from no profile", {
                LerpRotation.write(LerpRotationSelection(discovered: entries), writer: "selftest", to: world.defaults)
            }),
            ("a new playlist", {
                evening = try world.update {
                    try $0.createProfile(name: "Evening", admission: .closed, initialLooks: [look("calm")], catalog: entries)
                }
            }),
            ("a rename", { try world.update { try $0.renameProfile(id: evening.id, to: "Late") } }),
            ("a switch", { try world.update { try $0.setActiveProfile(id: evening.id, catalog: entries) } }),
            ("an exact add", { try world.update { try $0.addExactLook(look("calm/Day"), toProfile: evening.id, catalog: entries) } }),
            ("a save in it", { world.pick { $0.setLook(look("calm"), on: false) } }),
            ("a switch back", { try world.update {
                try $0.setActiveProfile(id: LerpRotationState.libraryProfileID, catalog: entries)
            } }),
            ("a deletion", { try world.update { try $0.deleteProfile(id: evening.id) } }),
        ]
        for (name, write) in writes {
            let before = world.record as NSDictionary?
            try write()
            check(world.record as NSDictionary? != before, "\(name) was saved")
            check(world.field == field, "\(name) keeps the collections: \(String(describing: world.field))")
        }
        check(world.record?["version"] as? Int == 3, "the version is not bumped")
        try world.install("lerping/fractals")
        check(world.playing(of: "julia") == ["julia", "julia/Blue"],
              "the picks in what was removed outlast every one of them, even a save that never knew them: "
              + "\(world.playing(of: "julia"))")
    }

    private static func unreadableRecord(_ world: World, _ check: Check) throws {
        world.pick { $0.setLook(look("hill"), on: false) }
        try world.remove("lerping/fractals")
        let good = world.record!
        let bad: [(String, [String: Any])] = [
            ("a later version", good.merging(["version": 4]) { _, new in new }),
            ("a field of another shape", good.merging(["collections": ["lerping/scenes"]]) { _, new in new }),
            ("a value of another shape", good.merging(["collections": ["lerping/scenes": 1]]) { _, new in new }),
        ]
        for (name, record) in bad {
            world.defaults.set(record, forKey: LerpRotation.stateKey)
            check(world.playing.isEmpty, "\(name) plays nothing: \(world.playing)")
            world.pick { $0.setLook(look("calm"), on: true) }
            for change in [{ try world.install($0) }, world.remove] {
                do {
                    try change("lerping/scenes")
                    check(false, "\(name): a change should throw")
                } catch { }
            }
            check(world.record as NSDictionary? == record as NSDictionary, "\(name) is not written over")
        }
        world.defaults.set(good, forKey: LerpRotation.stateKey)
        check(!world.playing.isEmpty && !world.workspace.contains("julia"), "and is as it was once it can be read")
    }

    // MARK: - The Library and the stills

    private static func shelves(_ world: World, _ check: Check) throws {
        // Two collections with one title, whose shader files call themselves Scenes.
        try world.download(title: "Neon", slug: "zz-top")
        try world.download(title: "Neon", slug: "neon-nights")
        try world.download(title: "Amber", slug: "late-title")
        let ordered = world.folders.shaders().inShelfOrder().map(\.name)
        check(ordered == ["calm", "hill", "julia", "sponge", "water", "dots", "ada.late-title.sign", sign,
                          "ada.zz-top.sign", "loose", "mine"],
              "categories, then downloads by title, then Other: \(ordered)")

        let view = RotationGalleryView(frame: NSRect(x: 0, y: 0, width: 900, height: 600), tileSize: RotationTile.size)
        view.onNew = {}
        let shaders = world.folders.shaders()
        view.show(shaders: shaders, selection: LerpRotationSelection(discovered: shaders.rotationEntries()))
        view.layoutSubtreeIfNeeded()
        let headings: [NSTextField] = RotationSelfTest.all(in: view)
            .filter { $0.identifier?.rawValue.hasPrefix("shelf:") == true && !$0.isHidden }
            .sorted { $0.frame.minY < $1.frame.minY }
        check(headings.map(\.stringValue) == ["Scenes", "Fractals", "Simulations", "Patterns", "Amber", "Neon", "Neon", "Other"],
              "a heading for each, titled with the collection's title: \(headings.map(\.stringValue))")
    }

    /// Gallery stills and posters share a folder and never delete each other's.
    /// The images are stand-ins; nothing is rendered.
    private static func stills(_ world: World, _ check: Check) throws {
        let folder = world.root.appendingPathComponent("Stills")
        let gallery = RotationThumbnails(searchURLs: [], directory: folder)
        let posters = RotationThumbnails(searchURLs: [], recipe: .poster, directory: folder)
        check(posters.recipe.width == 640 && posters.recipe.height == 960 && posters.recipe.seed == gallery.recipe.seed
                && posters.recipe.time == gallery.recipe.time, "a poster is the same still, larger")

        let catalog = world.catalog
        let jobs = RotationThumbnails.jobs(for: catalog.shaders)
        let covers = catalog.collections.compactMap(catalog.cover(of:))
        check(covers.map(\.entry.key) == ["calm", "water", "julia", "dots"], "covers: \(covers.map(\.entry.key))")
        let old = LerpShader(name: "calm", source: "// before the edit", isBuiltIn: true, url: nil)
        let oldJobs = [RotationThumbnails.Job(entry: look("calm"), shader: old)]
        let pixel = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8,
                                     samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            .representation(using: .png, properties: [:])!
        func files() -> Set<String> {
            Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
        }
        func draw(_ stills: RotationThumbnails, _ jobs: [RotationThumbnails.Job]) throws {
            for name in stills.fileNames(for: jobs) { try pixel.write(to: folder.appendingPathComponent(name)) }
        }
        func open(_ stills: RotationThumbnails, _ jobs: [RotationThumbnails.Job]) {
            var finished = false
            stills.start(jobs, onImage: { _, _ in }, onProgress: { _, _ in }, onFinished: { finished = true })
            let deadline = Date().addingTimeInterval(10)
            while !finished, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            check(finished && stills.rendered == 0, "every still came off the disk")
        }

        try draw(gallery, jobs + oldJobs)
        try draw(posters, covers + oldJobs)
        let stale = gallery.fileNames(for: oldJobs), stalePosters = posters.fileNames(for: oldJobs)
        let wanted = gallery.fileNames(for: jobs).union(posters.fileNames(for: covers))
        check(files() == wanted.union(stale).union(stalePosters), "the two sizes have different names")
        open(gallery, Array(jobs.prefix(3)))
        check(files() == wanted.union(stalePosters), "a few cards drop only the old still of a card they drew")
        open(posters, Array(covers.prefix(1)))
        check(files() == wanted, "and a poster only the old poster")

        // Baking owns the folder, for both sizes together.
        try draw(gallery, oldJobs)
        try draw(posters, oldJobs)
        _ = gallery.renderMissing(jobs, keeping: posters.fileNames(for: covers))
        _ = posters.renderMissing(covers, keeping: gallery.fileNames(for: jobs))
        check(files() == wanted, "baking leaves exactly the stills and the posters")
    }
}
