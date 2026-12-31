import AppKit
import ImageIO
import Metal

/// LerpPreview — development host for Lerping@Home shaders.
///
///   LerpPreview                     open a live preview window
///   LerpPreview --list              list discovered shaders
///   LerpPreview --params [NAME]     print declared parameters, animations and presets
///   LerpPreview --nca-selftest      check neural CA replay, growth and wound response
///   LerpPreview --animate-selftest  check the `// lerp-animate:` contract
///   LerpPreview --signals-selftest  check world signals and `// lerp-react:`
///   LerpPreview --critter-selftest  check the critter ledger and vitals (CPU only)
///   LerpPreview --collections-selftest
///                                   check what installing and removing a
///                                   collection does to the rotation (CPU only)
///   LerpPreview --community-selftest
///                                   check downloads, votes and accounts against
///                                   a stand-in for the platform (CPU only)
///   LerpPreview --packs-selftest    check what the app downloads for a built-in
///                                   collection, against a server on this Mac
///                                   (CPU only)
///   LerpPreview --publish-selftest  check what a listing sends and refuses to
///                                   (CPU only)
///   LerpPreview --community-contract-test ORIGIN
///                                   check the same client against the platform's
///                                   own Worker at ORIGIN, on this Mac (CPU
///                                   only): `make community-test` runs both
///   LerpPreview --collections-json  the built-in collections and screensavers,
///                                   for the platform (no Metal device needed)
///   LerpPreview --posters DIR       their posters, for the platform: SLUG.jpg
///                                   for each whose picture is ours to upload
///   LerpPreview --web-json          the shaders a browser could play, with
///                                   their looks, for platform/scripts/play.mjs
///                                   (no Metal device needed)
///   LerpPreview --collections-snapshot PATH
///                                   Discover's strip of collections to a PNG:
///                                   no window, and nothing rendered
///       [--size WxH] [--posters DIR] [--installed SLUG,...] [--card SLUG]
///                                   DIR holds SLUG.png, or stills as baked
///   LerpPreview --snapshot DIR      render every shader to PNG in DIR
///       [--size WxH] [--time T] [--seed S] [--shader NAME[,NAME...]] [--looks]
///       [--preset NAME] [--param name=value ...] [--viewer x,y,z] [--signal key=value ...]
///       [--no-captions]
///       [--hdr [--hdr-format exr|heic|avif|png] [--edr-peak P]]
///                                   extended-range stills through the EDR
///                                   path (default exr, peak 4× SDR white)
///   LerpPreview --thumbnails SAVER  bake the Options… gallery's stills into
///                                   a .saver bundle
///   LerpPreview --bench             per-shader GPU cost table (Markdown)
///       [--size WxH] [--frames N] [--shader NAME] [--looks] [--time T] [--seed S]
///
/// `--gputrace PATH.gputrace` (or `LERP_GPUTRACE=PATH`) records a Metal
/// capture: of every frame `--snapshot` draws, or of the live window's first
/// `LERP_GPUTRACE_FRAMES` frames (default 3). Open it in Xcode.
///
/// Live window keys: ←/→ switch shader, space pause/resume, r reload
/// (recompiles, picks up custom-shader edits), q quit.
@main
enum PreviewMain {
    static func main() {
        let args = CommandLine.arguments
        // Search the repo's shader folder when running from a build tree, so
        // the preview works without installing anything.
        let extraSearch = ShaderLocations.repoSearchURLs()
        GPUTrace.prepare(args)

        if args.contains("--artifacts-selftest") {
            PortableArtifactsSelfTest.run()
            return
        }

        if args.contains("--nca-selftest") {
            NeuralCASelfTest.run()
            return
        }

        if args.contains("--life-selftest") {
            guard LifeData.selfTest() else { fail("Game of Life rule self-test failed") }
            let library = makeLibrary(extraSearch).library
            guard let shader = library.shader(named: "game-of-life"),
                  [shader].rotationEntries().count == 10,
                  (try? library.pipeline(for: shader)) != nil
            else { fail("Game of Life must compile and expose exactly ten distinct stories") }
            print("OK    Game of Life rules, canonical patterns, and 10-story rotation")
            return
        }

        if args.contains("--rotation-selftest") {
            guard !LerpDefaults.isProduction else {
                fail("--rotation-selftest requires \(LerpDefaults.moduleOverrideVariable) set to a scratch domain")
            }
            ShelfSelfTest.run(extraSearch)
            RotationSelfTest.run(extraSearch)
            return
        }

        if args.contains("--collections-selftest") {
            guard !LerpDefaults.isProduction else {
                fail("--collections-selftest requires \(LerpDefaults.moduleOverrideVariable) set to a scratch domain")
            }
            CollectionsSelfTest.run()
            return
        }

        if args.contains("--collections-snapshot") {
            CollectionsSnapshot.run(args)
            return
        }

        if args.contains("--community-selftest") {
            guard !LerpDefaults.isProduction else {
                fail("--community-selftest requires \(LerpDefaults.moduleOverrideVariable) set to a scratch domain")
            }
            CommunitySelfTest.run()
            return
        }

        if args.contains("--packs-selftest") {
            PacksSelfTest.run()
            return
        }

        if args.contains("--publish-selftest") {
            PublishSelfTest.run()
            return
        }

        if args.contains("--community-contract-test") {
            guard !LerpDefaults.isProduction else {
                fail("--community-contract-test requires \(LerpDefaults.moduleOverrideVariable) set to a scratch domain")
            }
            CommunityContractTest.run(args)
            return
        }

        if args.contains("--posters") {
            guard let folder = flagValue(args, "--posters") else { fail("--posters DIR") }
            writePosters(to: URL(fileURLWithPath: folder))
            return
        }

        if args.contains("--collections-json") {
            printCollections()
            return
        }

        if args.contains("--web-json") {
            do { print(String(decoding: try WebExport.json(for: platformCatalog().shaders), as: UTF8.self)) }
            catch { fail("web JSON: \(error)") }
            return
        }

        if args.contains("--export-selftest") {
            LoopExportSelfTest.run()
            return
        }

        if args.contains("--signals-selftest") {
            SignalsSelfTest.run()
            return
        }

        if args.contains("--animate-selftest") {
            AnimateSelfTest.run(extraSearch)
            return
        }

        if args.contains("--critter-selftest") {
            CritterSelfTest.run()
            return
        }

        if args.contains("--ferrofluid-selftest") {
            ferrofluidSelfTest(extraSearch)
            return
        }

        if args.contains("--frost-selftest") {
            frostSelfTest(extraSearch)
            return
        }

        if args.contains("--rd-selftest") {
            reactionDiffusionSelfTest(extraSearch)
            return
        }

        if args.contains("--physarum-selftest") {
            if let failure = PhysarumData.selfTest() { fail("physarum self-test: \(failure)") }
            print("OK    physarum: warm == cold at t=60 and after scrubbing back; 1, 7, 16 workers agree")
            return
        }

        if args.contains("--list") {
            for shader in makeLibrary(extraSearch).library.discover() {
                print("\(shader.name)\(shader.isBuiltIn ? "" : "  (custom)")  \(shader.url?.path ?? "")")
            }
            return
        }

        if args.contains("--params") {
            let library = makeLibrary(extraSearch).library
            let only = flagValue(args, "--params").flatMap { $0.hasPrefix("--") ? nil : $0 }
            for shader in library.discover() where only == nil || shader.name == only {
                printParameters(of: shader)
            }
            return
        }

        if let index = args.firstIndex(of: "--thumbnails") {
            guard args.count > index + 1, !args[index + 1].hasPrefix("--") else {
                fail("--thumbnails needs the path to a .saver bundle")
            }
            bakeThumbnails(into: URL(fileURLWithPath: args[index + 1]))
            return
        }

        if args.contains("--ios-stills") {
            guard let folder = flagValue(args, "--ios-stills") else { fail("--ios-stills RESOURCES_DIR") }
            bakeIOSStills(into: URL(fileURLWithPath: folder))
            return
        }

        if args.contains("--bench") {
            bench(args: args, extraSearch: extraSearch)
            return
        }

        if let index = args.firstIndex(of: "--snapshot") {
            let outDir = args.count > index + 1 && !args[index + 1].hasPrefix("--")
                ? args[index + 1] : "build/snapshots"
            snapshotAll(outDir: outDir, args: args, extraSearch: extraSearch)
            return
        }

        runApp(extraSearch: extraSearch, args: args)
    }

    /// `reaction-diffusion` is a stateful simulation behind the purity rule, so
    /// check the rule where it is visible: the PNG for t = 60 must be the same
    /// bytes cold, after every earlier frame was rendered through the same
    /// (cached) provider, and after scrubbing back from later in the epoch.
    static func reactionDiffusionSelfTest(_ extraSearch: [URL]) {
        if let failure = ReactionDiffusionData.selfTest() { fail("reaction-diffusion: \(failure)") }
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("lerp-rd-selftest-\(getpid())")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        func still(after times: [Float], name: String) -> Data {
            let (renderer, library) = makeLibrary(extraSearch)
            guard let shader = library.shader(named: "reaction-diffusion") else {
                fail("reaction-diffusion shader not found")
            }
            let url = dir.appendingPathComponent(name + ".png")
            for time in times {
                let result = LerpSnapshot.render(shader: shader, library: library, renderer: renderer,
                                                 width: 1200, height: 750, time: time, seed: 0.31,
                                                 to: url)
                if let error = result.error { fail("reaction-diffusion: \(error)") }
            }
            guard let data = try? Data(contentsOf: url) else { fail("unreadable still \(url.path)") }
            return data
        }
        let cold = still(after: [60], name: "cold")
        let warm = still(after: stride(from: 0, to: 60, by: 0.5).map { Float($0) } + [60], name: "warm")
        let back = still(after: [200, 60], name: "back")
        guard cold == warm else { fail("reaction-diffusion: t=60 changed after rendering t=0…59.5 first") }
        guard cold == back else { fail("reaction-diffusion: t=60 changed after scrubbing back from t=200") }
        print("OK    reaction-diffusion: blocked step == plain step; t=60 identical cold, warm, and scrubbed back")

        for (w, h) in [(1200, 750), (3840, 2160), (5120, 1440)] {
            let resolution = SIMD2<Float>(Float(w), Float(h))
            let (cols, rows) = ReactionDiffusionData.dimensions(for: resolution)
            let worst = ReactionDiffusionData.worstCaseCatchUp(resolution: resolution) * 1000
            let steady = ReactionDiffusionData.steadyFrameCost(
                device: makeLibrary(extraSearch).renderer.device, resolution: resolution, params: nil)
            print(String(format: "      %dx%d grid %dx%d: worst cold frame %.0f ms (%d steps), "
                         + "steady frame mean %.3f ms / max %.3f ms CPU",
                         w, h, cols, rows, worst, ReactionDiffusionData.epochSteps, steady.mean, steady.max))
        }
    }

    /// Exercise the actual render path cold, cached, and after a backwards scrub.
    static func ferrofluidSelfTest(_ extraSearch: [URL]) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lerp-ferrofluid-\(getpid())")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func render(_ times: [Float], _ name: String, seed: Float = 0.31) -> Data {
            let (renderer, library) = makeLibrary(extraSearch)
            guard let shader = library.shader(named: "ferrofluid") else { fail("missing ferrofluid") }
            let url = dir.appendingPathComponent(name + ".png")
            for time in times {
                let result = LerpSnapshot.render(shader: shader, library: library, renderer: renderer,
                                                 width: 320, height: 200, time: time, seed: seed, to: url)
                if let error = result.error { fail("ferrofluid: \(error)") }
            }
            guard let data = try? Data(contentsOf: url) else { fail("ferrofluid: cannot read snapshot") }
            return data
        }
        let cold = render([30], "cold")
        let warm = render([0, 10, 20, 30], "warm")
        let back = render([40, 30], "back")
        guard cold == warm && cold == back else { fail("ferrofluid: history changed the frame") }
        guard cold != render([30], "other", seed: 0.77) else { fail("ferrofluid: seed had no effect") }
        guard cold != render([20], "earlier") else { fail("ferrofluid: time had no effect") }
        guard render([100], "epoch-cold") == render([80, 90, 100], "epoch-warm") else { fail("ferrofluid: epoch replay changed the frame") }
        print("OK    ferrofluid: cold, warm, scrubbed and epoch replay agree; seed and time change frame")
    }

    static func frostSelfTest(_ extraSearch: [URL]) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lerp-frost-\(getpid())")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func render(_ times: [Float], _ name: String, seed: Float = 0.31) -> Data {
            let (renderer, library) = makeLibrary(extraSearch)
            guard let shader = library.shader(named: "frost-dendrites") else { fail("missing frost") }
            let url = dir.appendingPathComponent(name + ".png")
            for time in times {
                let result = LerpSnapshot.render(shader: shader, library: library, renderer: renderer,
                                                 width: 320, height: 200, time: time, seed: seed, to: url)
                if let error = result.error { fail("frost: \(error)") }
            }
            guard let data = try? Data(contentsOf: url) else { fail("frost: cannot read snapshot") }
            return data
        }
        let cold = render([30], "cold")
        let warm = render([0, 10, 20, 30], "warm")
        let back = render([40, 30], "back")
        guard cold == warm && cold == back else { fail("frost: history changed the frame") }
        guard cold != render([30], "other", seed: 0.77) else { fail("frost: seed had no effect") }
        print("OK    frost: cold, warm and scrubbed frames agree; seed changes frame")
    }

    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(("error: " + message + "\n").data(using: .utf8)!)
        exit(1)
    }

    /// A renderer and a library over it, or the one error every mode reports the
    /// same way. Four subcommands opened these two lines; a machine with no GPU
    /// should not be told four different things about it.
    static func makeLibrary(_ extraSearch: [URL]) -> (renderer: LerpRenderer, library: ShaderLibrary) {
        guard let renderer = LerpRenderer() else { fail("no Metal device") }
        return (renderer, ShaderLibrary(device: renderer.device, extraSearchURLs: extraSearch))
    }

    static func flagValue(_ args: [String], _ flag: String) -> String? {
        guard let index = args.firstIndex(of: flag), args.count > index + 1 else { return nil }
        return args[index + 1]
    }

    /// Every value of a repeatable flag, e.g. `--param a=1 --param b=2`.
    static func flagValues(_ args: [String], _ flag: String) -> [String] {
        var out: [String] = []
        for (index, arg) in args.enumerated() where arg == flag && args.count > index + 1 {
            out.append(args[index + 1])
        }
        return out
    }

    // MARK: - Collections

    /// The built-in collections and screensavers, from the checkout's shader
    /// files alone: the same answer on every machine, so shaders this one
    /// cannot run are in it. `drawn` is the shaders whose pictures may be
    /// uploaded, and a collection's cover is one of them where it has any.
    private static func platformCatalog() -> (shaders: [LerpShader], collections: [LerpCollection], drawn: [LerpShader]) {
        guard let directory = ShaderLocations.repoShaderDirectory() else { fail("no Sources/Shaders here") }
        let shaders = LerpShaderFolders(builtIn: [directory]).shaders()
        guard !shaders.isEmpty else { fail("no .metal files in \(directory.path)") }
        let rules = PublishShaders(shaders)
        let drawn = shaders.filter { rules.stillProblem(of: LerpRotationEntry(shader: $0.name)) == nil }
        let covers = Dictionary(uniqueKeysWithValues: LerpCollection.builtIn(from: drawn).map { ($0.id, $0.cover) })
        let collections = LerpCollection.builtIn(from: shaders).map {
            LerpCollection(id: $0.id, title: $0.title, summary: $0.summary, author: $0.author, tier: $0.tier,
                           cover: covers[$0.id] ?? $0.cover, items: $0.items)
        }
        return (shaders, collections, drawn)
    }

    /// Ids are listing ids, the ones votes are counted by.
    static func printCollections() {
        let (shaders, collections, _) = platformCatalog()
        let owner = LerpCollectionID.builtInOwner
        let json: [String: Any] = [
            "collections": collections.map { collection -> [String: Any] in
                ["id": "collection/\(collection.id)", "title": collection.title, "summary": collection.summary,
                 "tier": collection.tier?.rawValue ?? NSNull(),
                 "cover": ["shader": collection.cover.shader, "preset": collection.cover.preset ?? NSNull()] as [String: Any],
                 "shaders": collection.shaderNames]
            },
            "screensavers": shaders.map { shader -> [String: Any] in
                ["id": "screensaver/\(owner)/\(shader.name)", "title": shader.cardTitle, "shader": shader.name,
                 "collection": LerpCollection.builtInID(of: shader).map { "collection/\($0)" } ?? NSNull(),
                 "presets": shader.presets.map(\.name)]
            },
        ]
        do {
            let data = try JSONSerialization.data(withJSONObject: json,
                                                  options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            print(String(decoding: data, as: UTF8.self))
        } catch { fail("collections JSON: \(error)") }
    }

    /// The posters `platform/scripts/seed.mjs --posters` reads. The stills they
    /// are made of stay in `.stills`, so another run draws only what changed.
    static func writePosters(to folder: URL) {
        let (shaders, collections, drawn) = platformCatalog()
        guard let device = MTLCreateSystemDefaultDevice() else { fail("no Metal device") }
        let runnable = drawn.filter { $0.isSupported(on: device) }
        let catalog = LerpCollectionCatalog(shaders: shaders, shipped: shaders)
        let posters = collections.compactMap { collection in
            catalog.cover(of: collection).map { (slug: collection.id.slug, job: $0) }
        }.filter { poster in runnable.contains { $0.name == poster.job.shader.name } }
            + runnable.map { (slug: $0.name, job: .init(entry: [$0].rotationEntries()[0], shader: $0)) }

        let stills = RotationThumbnails(searchURLs: ShaderLocations.repoSearchURLs(), recipe: .poster,
                                        directory: folder.appendingPathComponent(".stills"))
        var failed = stills.renderMissing(posters.map(\.job)).failed
        for (slug, job) in posters {
            guard let still = stills.existingURL(entry: job.entry, source: job.shader.source),
                  let image = PublishPoster.image(CGImageSourceCreateWithURL(still as CFURL, nil)) else { continue }
            do {
                let size = CGSize(width: image.width, height: image.height)
                try PublishPoster.jpeg(image, crop: .init(of: size)).write(to: folder.appendingPathComponent(slug + ".jpg"))
            } catch { failed.append("\(slug): \(error.localizedDescription)") }
        }
        for failure in failed { print("FAIL  \(failure)") }
        print("\(failed.isEmpty ? "OK   " : "FAIL ") \(posters.count) posters -> \(folder.path)")
        exit(failed.isEmpty ? 0 : 1)
    }

    // MARK: - Parameter listing

    static func printParameters(of shader: LerpShader) {
        guard !shader.parameters.isEmpty || !shader.presets.isEmpty || !shader.parameterErrors.isEmpty else { return }
        print(shader.name)
        for error in shader.parameterErrors {
            print("  ERROR \(error)")
        }
        for param in shader.parameters {
            let range = param.type == .float || param.type == .int
                ? String(format: "  [%g … %g]", param.min, param.max) : ""
            print("  \(param.name)  \(param.type.rawValue) = \(param.defaultValue.literal)\(range)  \"\(param.label)\"")
            if let animation = param.animation {
                print("    animate \(animation.declarationLiteral)")
            }
        }
        for preset in shader.presets {
            let body = (preset.values.map { ($0.key, $0.value.literal) }
                        + preset.animations.map { ($0.key, $0.value.presetLiteral) })
                .sorted { $0.0 < $1.0 }
                .map { "\($0.0)=\($0.1)" }.joined(separator: ", ")
            print("  preset \(preset.name): \(body)")
        }
        print("")
    }

    /// Builds the values for a snapshot: declared defaults, then `--preset`,
    /// then any `--param name=value` on top.
    static func parameterValues(for shader: LerpShader, args: [String]) -> LerpParameterValues {
        var values = shader.defaultParameterValues()
        if let presetName = flagValue(args, "--preset") {
            guard let preset = shader.preset(named: presetName) else {
                fail("shader '\(shader.name)' has no preset named '\(presetName)'"
                     + (shader.presets.isEmpty ? "" : " (has: \(shader.presets.map(\.name).joined(separator: ", ")))"))
            }
            values.apply(preset)
        }
        for override in flagValues(args, "--param") {
            let parts = override.split(separator: "=", maxSplits: 1).map(String.init)
            guard parts.count == 2 else { fail("--param expects name=value, got '\(override)'") }
            guard let param = shader.parameters.first(where: { $0.name == parts[0] }) else {
                fail("shader '\(shader.name)' has no parameter '\(parts[0])'"
                     + (shader.parameters.isEmpty ? "" : " (has: \(shader.parameters.map(\.name).joined(separator: ", ")))"))
            }
            let raw = parts[1]
            // `name=animate(…)` sets it drifting, exactly as in a preset; a
            // plain value pins it, exactly as in a preset.
            if raw.lowercased().hasPrefix("animate") {
                do {
                    guard case .animate(let spec) = try LerpParamParser.parseSetting(raw, line: 0, text: override)
                    else { fail("'\(raw)' is not animate or animate(LOW, HIGH[, period=S])") }
                    let animation = try LerpParamParser.resolveAnimation(spec, for: param,
                                                                         fallback: values.animations[param.name]
                                                                             ?? param.animation)
                    values.animate(param.name, with: animation)
                } catch {
                    fail("--param \(override): \(error)")
                }
                continue
            }
            if param.type == .color {
                guard case .color(let color)? = try? LerpParamParser.parseColor(raw, line: 0, text: override) else {
                    fail("'\(raw)' is not a colour (use #RRGGBB, #RRGGBBAA or (r,g,b[,a]))")
                }
                values.set(param.name, .color(color))
            } else if let number = Double(raw) {
                values.set(param.name, to: number)
            } else if let flag = LerpParamParser.boolean(raw) {
                values.set(param.name, to: flag)
            } else {
                fail("'\(raw)' is not a number or bool")
            }
        }
        return values
    }

    // MARK: - Snapshot mode

    static func signalOverrides(_ args: [String]) -> [String: LerpParamValue] {
        var overrides: [String: LerpParamValue] = [:]
        for (index, arg) in args.enumerated() where arg == "--signal" {
            guard args.indices.contains(index + 1) else { fail("--signal expects key=value") }
            let raw = args[index + 1]
            let parts = raw.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { fail("--signal expects key=value, got '\(raw)'") }
            let (name, value) = (String(parts[0]), String(parts[1]))
            if let domain = LerpSignalValues.scalarDomain(for: name) {
                guard let number = Double(value), domain.contains(number) else {
                    fail("--signal \(name) expects a number in \(domain)")
                }
                overrides[name] = .scalar(number)
            } else if LerpSignalValues.colorNames.contains(name) {
                do {
                    let parsed = try LerpParamParser.parseColor(value, line: 0, text: raw)
                    guard let rgba = parsed.colorValue, (0..<4).allSatisfy({ (0...1).contains(rgba[$0]) }) else {
                        fail("--signal \(name) expects color components in 0...1")
                    }
                    overrides[name] = parsed
                } catch { fail("--signal \(raw): \(error)") }
            } else {
                fail("--signal unknown key '\(name)'")
            }
        }
        return overrides
    }

    static func snapshotAll(outDir: String, args: [String], extraSearch: [URL]) {
        let signals = signalOverrides(args)
        let (renderer, library) = makeLibrary(extraSearch)

        let (width, height) = size(args, default: (1200, 750))
        let time = Float(flagValue(args, "--time") ?? "3.0") ?? 3.0
        let seed = Float(flagValue(args, "--seed") ?? "0.5") ?? 0.5
        let only = flagValue(args, "--shader")
        // `--hdr` writes extended-range stills through the EDR path instead.
        let hdrPeak: Float? = args.contains("--hdr")
            ? Float(flagValue(args, "--edr-peak") ?? "") ?? LerpEDR.defaultPeak : nil
        let ext = hdrPeak == nil ? "png" : (flagValue(args, "--hdr-format") ?? "exr")
        // `--viewer x,y,z` stands in for a tracked head (see `LerpViewer` for
        // the units), so a look's head parallax can be checked without a camera.
        let viewer: LerpViewer = flagValue(args, "--viewer").map { raw in
            let v = raw.split(separator: ",").compactMap { Float($0.trimmingCharacters(in: .whitespaces)) }
            guard v.count == 3 else { fail("--viewer expects x,y,z, got '\(raw)'") }
            return LerpViewer(x: v[0], y: v[1], z: v[2])
        } ?? .centered

        let outURL = URL(fileURLWithPath: outDir)
        try? FileManager.default.createDirectory(at: outURL, withIntermediateDirectories: true)

        var shaders = library.discover()
        if let only {
            let names = Set(only.split(separator: ",").map(String.init))
            shaders = shaders.filter { names.contains($0.name) }
        }
        guard !shaders.isEmpty else { fail("no shaders found\(only.map { " named \($0)" } ?? "")") }

        // `--looks` draws every preset too, as NAME--0.png, NAME--1.png… after
        // the defaults' NAME.png, in the order the file declares them.
        let stills = shaders.flatMap { shader -> [(shader: LerpShader, file: String, params: LerpParameterValues)] in
            let own = [(shader, shader.name, parameterValues(for: shader, args: args))]
            guard args.contains("--looks") else { return own }
            return own + shader.presets.enumerated().map { index, preset in
                var values = shader.defaultParameterValues()
                values.apply(preset)
                return (shader, "\(shader.name)--\(index)", values)
            }
        }

        GPUTrace.start(device: renderer.device)
        var failed = false
        for (shader, file, params) in stills {
            let url = outURL.appendingPathComponent(file + "." + ext)
            let result = LerpSnapshot.render(shader: shader, library: library, renderer: renderer,
                                            width: width, height: height,
                                            time: time, seed: seed,
                                            params: params,
                                            hdrPeak: hdrPeak,
                                            viewer: viewer,
                                            captions: !args.contains("--no-captions"),
                                            signalOverrides: signals,
                                            to: url)
            if let error = result.error {
                failed = true
                print("FAIL  \(shader.name): \(error)")
            } else {
                let peak = hdrPeak == nil ? "" : String(format: " peak=%.2f", result.peak)
                print(String(format: "OK    %-16s luma=%.3f%@  %@", (shader.name as NSString).utf8String!,
                             result.meanLuminance, peak, url.path))
            }
        }
        GPUTrace.stop()
        exit(failed ? 1 : 0)
    }

    static func size(_ args: [String], default fallback: (Int, Int)) -> (Int, Int) {
        guard let size = flagValue(args, "--size") else { return fallback }
        let parts = size.lowercased().split(separator: "x")
        guard parts.count == 2, let width = Int(parts[0]), let height = Int(parts[1]) else { return fallback }
        return (width, height)
    }

    // MARK: - GPU cost table

    /// What each look costs the GPU at a given size, offscreen: the number the
    /// screensaver logs once per look switch (`LerpGPUCost`), measured for all
    /// of them at once instead of over a week of real sessions.
    ///
    /// Every frame is its own command buffer through `LerpRenderer.encodePass`,
    /// the path the live view draws with, timed by the GPU's own
    /// `gpuStartTime`/`gpuEndTime`. The clock advances 1/60 s a frame from the
    /// gallery's t=6 (or `--time T`), so a shader whose cost moves with time is
    /// sampled across two seconds of itself; bench a few start times (and
    /// seeds, which pick the scene for many looks) to cover a look whose
    /// expensive moments are minutes apart. The first frames are thrown away:
    /// they pay for residency and clock ramp-up, not for the shader.
    static func bench(args: [String], extraSearch: [URL]) {
        let (renderer, library) = makeLibrary(extraSearch)
        let (width, height) = size(args, default: (3840, 2160))
        let frames = max(1, Int(flagValue(args, "--frames") ?? "") ?? 120)
        let warmup = 10
        let only = flagValue(args, "--shader")
        let start = Float(flagValue(args, "--time") ?? "") ?? 6
        let seed = Float(flagValue(args, "--seed") ?? "") ?? 0.37

        var shaders = library.discover()
        if let only { shaders = shaders.filter { $0.name == only } }
        guard !shaders.isEmpty else { fail("no shaders found\(only.map { " named \($0)" } ?? "")") }
        let looks: [(entry: LerpRotationEntry, shader: LerpShader)] = args.contains("--looks")
            ? RotationThumbnails.jobs(for: shaders).map { ($0.entry, $0.shader) }
            : shaders.map { (LerpRotationEntry(shader: $0.name), $0) }

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                                                                  width: width, height: height,
                                                                  mipmapped: false)
        descriptor.usage = [.renderTarget]
        descriptor.storageMode = .private
        guard let target = renderer.device.makeTexture(descriptor: descriptor) else {
            fail("could not allocate a \(width)x\(height) target")
        }

        var rows: [(summary: LerpGPUCost.Summary, compileMs: Double)] = []
        var failed = false
        for look in looks {
            let compileStart = CFAbsoluteTimeGetCurrent()
            let pipeline: MTLRenderPipelineState
            let data: LerpDataProvider?
            do {
                pipeline = try library.pipeline(for: look.shader)
                data = try library.dataProvider(for: look.shader)
            } catch {
                failed = true
                print("FAIL  \(look.shader.name): \(error)")
                continue
            }
            // Zero for every preset after a shader's first look: the pipeline
            // is cached, which is also what the live view gets.
            let compileMs = (CFAbsoluteTimeGetCurrent() - compileStart) * 1000
            let values = look.shader.parameterValues(for: look.entry)
            var buffers: [MTLCommandBuffer] = []
            for frame in 0..<(warmup + frames) {
                let uniforms = LerpUniforms(resolution: SIMD2<Float>(Float(width), Float(height)),
                                            time: start + Float(frame) / 60, seed: seed)
                guard let buffer = renderer.encodePass(target: target, pipeline: pipeline,
                                                       uniforms: uniforms, params: values, data: data)
                else { fail("could not encode a frame of \(look.entry.key)") }
                buffer.commit()
                buffers.append(buffer)
            }
            buffers.forEach { $0.waitUntilCompleted() }
            // Queued back to back, so they overlap on the GPU; count what each
            // added, exactly as the live meter does (see `LerpGPUCost.busyMs`).
            // The warm-up frames are measured too, only so the first counted
            // frame has a predecessor to be measured against.
            var previousEnd: CFTimeInterval = 0
            let samples = buffers.filter { $0.status == .completed }.map { buffer in
                defer { previousEnd = max(previousEnd, buffer.gpuEndTime) }
                return LerpGPUCost.busyMs(start: buffer.gpuStartTime, end: buffer.gpuEndTime,
                                          previousEnd: previousEnd)
            }.dropFirst(warmup)
            // `--samples`: every frame's time, in order, so a p95 far above the
            // mean can be told apart as a trend, a period or a few outliers.
            if args.contains("--samples") {
                print("samples \(look.entry.key): "
                      + samples.map { String(format: "%.2f", $0) }.joined(separator: " "))
            }
            rows.append((LerpGPUCost.summarize(look: look.entry.key, samplesMs: Array(samples),
                                               width: width, height: height, seconds: 0),
                         compileMs))
        }

        let budget = 1000.0 / 60
        print("GPU time per frame at \(width)x\(height), \(frames) frames per look from t=\(start) "
              + "after \(warmup) warm-up, \(renderer.device.name). Sorted by p95.\n")
        print("| look | mean ms | p95 ms | max ms | % of 60 fps budget | compile ms |")
        print("|---|---:|---:|---:|---:|---:|")
        for row in rows.sorted(by: { $0.summary.p95Ms > $1.summary.p95Ms }) {
            let s = row.summary
            print(String(format: "| %@ | %.3f | %.3f | %.3f | %.0f%% | %.0f |",
                         s.look, s.meanMs, s.p95Ms, s.maxMs, 100 * s.meanMs / budget, row.compileMs))
        }
        exit(failed ? 1 : 0)
    }

    // MARK: - Baking the Options… gallery into a .saver bundle

    /// Renders one still per (shader, preset) into `<bundle>/Contents/Resources/
    /// Thumbnails`, using the exact cache the screensaver's Options… sheet reads
    /// at runtime — same recipe, same content-addressed filenames.
    ///
    /// The shader list comes from the bundle's *own* `Resources/Shaders`, not
    /// from `ShaderLibrary.discover()`. That is the point: the stills baked into
    /// a bundle have to be the stills for the shaders in that bundle, whatever
    /// happens to be in the repo or in the user's drop folder at the time. It is
    /// also what makes `make install` correct — it bakes custom shaders into the
    /// installed copy first, then runs this over the result, so a custom shader
    /// gets a tile like every other look.
    ///
    /// The built-in collections' covers are baked too, at poster size.
    ///
    /// Incremental for free: a still whose file is already there is a hit, so a
    /// rebuild that changed one `.metal` redraws one shader's looks and nothing
    /// else, and a rebuild that changed none redraws nothing.
    static func bakeThumbnails(into bundle: URL) {
        let resources = bundle.appendingPathComponent("Contents/Resources")
        let shaderDir = resources.appendingPathComponent("Shaders")
        // Same `// lerp-requires:` rule as `discover()`: a look this GPU cannot
        // run gets no still here, and is not offered by the gallery either.
        let device = MTLCreateSystemDefaultDevice()
        let shaders = ShaderLocations.metalFiles(in: shaderDir)
            .compactMap { LerpShader(contentsOf: $0, origin: .builtIn) }
            .filter { shader in device.map { shader.isSupported(on: $0) } ?? true }
        guard !shaders.isEmpty else {
            fail("no .metal files in \(shaderDir.path) — is that a Lerping@Home.saver bundle?")
        }
        let cache = RotationThumbnails(
            searchURLs: [shaderDir],
            directory: resources.appendingPathComponent(RotationThumbnails.bundledFolder))
        // The built-in collections' posters go in beside the stills, so each run
        // is told what the other keeps.
        let posters = RotationThumbnails(searchURLs: [shaderDir], recipe: .poster, directory: cache.cacheDirectory)
        let jobs = RotationThumbnails.jobs(for: shaders)
        // Not only the ones this Mac would show: a release leaves out what is
        // drawn with Minecraft's textures, and most Macs cannot run it.
        let covers = LerpCollection.posters(from: shaders)
        var failed = false
        for (what, stills, work, other) in [("gallery stills", cache, jobs, posters.fileNames(for: covers)),
                                            ("posters", posters, covers, cache.fileNames(for: jobs))] {
            let started = CFAbsoluteTimeGetCurrent()
            let result = stills.renderMissing(work, keeping: other)
            let seconds = CFAbsoluteTimeGetCurrent() - started
            for failure in result.failed { print("FAIL  \(failure)") }
            print(String(format: "OK    %d %@ for %d shaders in %.2f s "
                         + "(%d rendered, %d already there) -> %@",
                         work.count, what, Set(work.map(\.entry.shader)).count, seconds, result.rendered,
                         result.cached, stills.cacheDirectory.path))
            failed = failed || !result.failed.isEmpty
        }
        exit(failed ? 1 : 0)
    }

    /// One card a screensaver, for the iOS app: the look it opens on, at the
    /// size an iPad draws a card. Read from the app's own Shaders folder, so a
    /// still and the look it opens are the same source.
    static func bakeIOSStills(into resources: URL) {
        let shaderDir = resources.appendingPathComponent("Shaders")
        let shaders = ShaderLocations.metalFiles(in: shaderDir)
            .compactMap { LerpShader(contentsOf: $0, origin: .builtIn) }
        guard !shaders.isEmpty else { fail("no .metal files in \(shaderDir.path)") }
        let stills = RotationThumbnails(
            searchURLs: ShaderLocations.repoSearchURLs(), recipe: .card,
            directory: resources.appendingPathComponent(RotationThumbnails.bundledFolder))
        let result = stills.renderMissing(RotationThumbnails.cards(for: shaders))
        for failure in result.failed { print("FAIL  \(failure)") }
        print("OK    \(result.rendered) stills rendered, \(result.cached) already there")
        exit(result.failed.isEmpty ? 0 : 1)
    }

    // MARK: - Live preview app

    static func runApp(extraSearch: [URL], args: [String]) {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let delegate = PreviewAppDelegate(extraSearch: extraSearch, args: args)
        app.delegate = delegate
        app.run()
    }
}

final class PreviewAppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?
    private var metalView: LerpMetalView?
    private var titleTimer: Timer?
    private let extraSearch: [URL]
    private let args: [String]

    init(extraSearch: [URL], args: [String]) {
        self.extraSearch = extraSearch
        self.args = args
    }

    /// Live-window flags, for side-by-side comparisons between two processes:
    ///   --shader NAME     pin a shader (default: first discovered)
    ///   --seed S          fixed u.seed
    ///   --time T          start the shader clock at T
    ///   --epoch E         with --time: clock = T + (now - E), E in Unix
    ///                     seconds, so two windows launched apart stay in sync
    ///   --frame X,Y,W,H   window content rect in screen points
    ///   --label TEXT      prefix for the titlebar
    ///   --edr [--edr-peak P]  EDR output, highlights lifted to at most P×
    ///                     SDR white (default 4; 0 = all the screen offers)
    func applicationDidFinishLaunching(_ notification: Notification) {
        let flag = { PreviewMain.flagValue(self.args, $0) }
        let rect = flag("--frame").map { $0.split(separator: ",").compactMap { Double($0) } }
            .flatMap { $0.count == 4 ? NSRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) : nil }
        guard let view = LerpMetalView(frame: NSRect(origin: .zero, size: rect?.size ?? NSSize(width: 960, height: 600)),
                                      extraSearchURLs: extraSearch) else {
            PreviewMain.fail("no Metal device")
        }
        view.config = LerpMetalView.Config(shaderName: flag("--shader"), renderScale: 1.0,
                                          shuffleInterval: .infinity)
        view.onCompileError = { name, error in
            print("compile error in \(name):\n\(error)")
        }
        if args.contains("--edr") {
            view.config.extendedDynamicRange = true
            if let peak = flag("--edr-peak").flatMap(Float.init) { view.config.edrPeak = max(0, peak) }
        }
        if let seed = flag("--seed").flatMap(Float.init) { view.seed = seed }
        let label = flag("--label").map { $0 + " — " } ?? ""

        let window = NSWindow(contentRect: view.frame,
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.title = label + "Lerping@Home Preview"
        window.contentView = view
        if let rect { window.setFrameOrigin(rect.origin) } else { window.center() }
        window.makeKeyAndOrderFront(nil)
        // A comparison window launched from a script should be seen, not stacked
        // behind whatever app has focus — but without taking the keyboard from it.
        if rect != nil { window.orderFrontRegardless() }
        window.isReleasedWhenClosed = false

        self.window = window
        self.metalView = view
        if let name = flag("--shader") {
            guard let shader = view.shaderLibrary.shader(named: name) else { PreviewMain.fail("no shader named \(name)") }
            view.setShader(shader)
        }
        view.start()
        let start = flag("--time").flatMap(Double.init)
        let epoch = flag("--epoch").flatMap(Double.init)
        if let start { view.time = start + (epoch.map { Date().timeIntervalSince1970 - $0 } ?? 0) }
        // Occlusion pauses each window's clock separately, so two synced
        // windows drift apart whenever one is covered. Re-pin to the shared
        // epoch whenever that has happened.
        let resync = { [weak view] in
            guard let view, let start, let epoch, view.isRunning else { return }
            let due = start + Date().timeIntervalSince1970 - epoch
            if abs(view.time - due) > 0.05 { view.time = due }
        }
        if GPUTrace.start(device: view.shaderLibrary.device) {
            let frames = Double(ProcessInfo.processInfo.environment["LERP_GPUTRACE_FRAMES"] ?? "") ?? 3
            DispatchQueue.main.asyncAfter(deadline: .now() + max(1, frames) / 60) { GPUTrace.stop() }
        }

        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleKey(event) == true ? nil : event
        }

        titleTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let view = self.metalView else { return }
                resync()
                let range = view.isEDRActive
                    ? String(format: "EDR %.1fx of %.1fx", view.edrHeadroomInUse,
                             LerpEDR.potentialHeadroom(of: self.window?.screen))
                    : view.config.extendedDynamicRange
                        ? "SDR, EDR held back: \(LerpEDR.blocker(on: self.window?.screen) ?? "pending")"
                        : "SDR"
                self.window?.title = label + "\(view.currentShaderName) · \(range) (\(view.statusText))"
            }
        }
        titleTimer?.tolerance = 0.5

        NSApp.activate(ignoringOtherApps: true)
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard let view = metalView else { return false }
        switch event.keyCode {
        case 123: view.showNextShader(-1); return true // left arrow
        case 124: view.showNextShader(1); return true  // right arrow
        default: break
        }
        switch event.charactersIgnoringModifiers {
        case " ":
            view.isRunning ? view.stop() : view.start()
            return true
        case "r":
            // Rediscover + recompile current shader (picks up file edits).
            let name = view.currentShaderName
            if let shader = view.shaderLibrary.shader(named: name) {
                view.setShader(shader)
            }
            return true
        case "q":
            NSApp.terminate(nil)
            return true
        default:
            return false
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

/// `MTLCaptureManager` to a `.gputrace` file, without Xcode attached.
///
/// Outside Xcode, Metal offers the `.gpuTraceDocument` destination only to a
/// process that had `MTL_CAPTURE_ENABLED=1` in its environment when Metal
/// loaded, so `prepare` sets it before anything has asked for a device. The
/// capture is scoped to the device, which takes in every queue on it — the live
/// view's renderer is private to the view and does not need to be reachable.
enum GPUTrace {
    private static var path: String?
    private static var capturing = false

    static func prepare(_ args: [String]) {
        path = PreviewMain.flagValue(args, "--gputrace")
            ?? ProcessInfo.processInfo.environment["LERP_GPUTRACE"].flatMap { $0.isEmpty ? nil : $0 }
        if path != nil { setenv("MTL_CAPTURE_ENABLED", "1", 1) }
    }

    @discardableResult
    static func start(device: MTLDevice) -> Bool {
        guard let path, !capturing else { return false }
        let manager = MTLCaptureManager.shared()
        guard manager.supportsDestination(.gpuTraceDocument) else {
            PreviewMain.fail("this process cannot write .gputrace files (MTL_CAPTURE_ENABLED was not honoured)")
        }
        let url = URL(fileURLWithPath: path)
        // The capture will not overwrite, and a stale trace is worse than none.
        try? FileManager.default.removeItem(at: url)
        let descriptor = MTLCaptureDescriptor()
        descriptor.captureObject = device
        descriptor.destination = .gpuTraceDocument
        descriptor.outputURL = url
        do {
            try manager.startCapture(with: descriptor)
        } catch {
            PreviewMain.fail("could not start GPU capture: \(error)")
        }
        capturing = true
        return true
    }

    static func stop() {
        guard capturing else { return }
        MTLCaptureManager.shared().stopCapture()
        capturing = false
        FileHandle.standardError.write(("GPU trace written to \(path ?? "")\n").data(using: .utf8)!)
    }
}
