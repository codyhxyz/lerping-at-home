import AppKit

/// `LerpPreview --community-selftest`: downloads, opinions and accounts, through
/// the service the playground uses. CPU only.
///
/// The network is a stand-in for the platform that keeps its own books, and the
/// Mac is a temporary folder and a defaults domain in it. What a check looks at
/// is one of those two — what the server was sent, what is on the disk, what the
/// saver would play — and not what the service says about itself.
@MainActor
enum CommunitySelfTest {

    typealias Check = (Bool, @autoclosure () -> String) -> Void

    static func run() { finish("community self-test", runAll) }

    /// Runs the main thread until `body` is done.
    static func finish(_ name: String, _ body: @escaping @MainActor () async -> Void) {
        var finished = false
        Task {
            await body()
            finished = true
        }
        let deadline = Date().addingTimeInterval(120)
        while !finished, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        if !finished { PreviewMain.fail("\(name): still waiting after two minutes") }
    }

    private static func runAll() async {
        var failures: [String] = []
        func test(_ name: String, _ body: (World, Check) async throws -> Void) async {
            do {
                let world = try World()
                defer { world.tearDown() }
                try await body(world) { ok, what in if !ok { failures.append(name + ": " + what()) } }
            } catch { failures.append("\(name): unexpected error: \(error)") }
        }

        await test("requests", requests)
        await test("limits", limits)
        await test("redirects", redirects)
        await test("text", text)
        await test("hostile names", hostileNames)
        await test("sources", sources)
        await test("install", install)
        await test("a screensaver", screensaver)
        await test("left out", leftOut)
        await test("failed install", failedInstall)
        await test("update", update)
        await test("failed update", failedUpdate)
        await test("removal", removal)
        await test("crash", crash)
        await test("account", account)
        await test("opinions", opinions)
        await test("offline", offline)
        await test("refusal", refusal)
        await test("publishing", publishing)
        await test("posters", posters)
        if !Platform.strays.isEmpty { failures.append("nobody but the platform is ever asked: \(Platform.strays)") }

        guard failures.isEmpty else {
            for failure in failures { FileHandle.standardError.write(Data(("FAIL  " + failure + "\n").utf8)) }
            PreviewMain.fail("community self-test: \(failures.count) check\(failures.count == 1 ? "" : "s") failed")
        }
        print("OK    community: requests say nothing about this Mac, size limits, redirects, hostile text and names, "
              + "banned sources, install, a screensaver alone, left-out items, failures leave nothing, updates keep picks, removal, "
              + "crashes, one account, opinions coalesced and kept offline, refusals, publishing, posters")
    }

    // MARK: - Requests

    private static func requests(_ world: World, _ check: Check) async throws {
        let service = world.service()
        check(world.platform.log.isEmpty, "making the service asks for nothing")
        try world.publish()
        _ = try await service.listings(kind: .collection, sort: .top, query: "c++ & #1", cursor: "a+b/=")
        let query = URLComponents(url: world.platform.log[0].url, resolvingAgainstBaseURL: true)!.percentEncodedQuery!
        check(query == "kind=collection&sort=top&q=c%2B%2B%20%26%20%231&cursor=a%2Bb/%3D", "the query survives: \(query)")
        try await service.install(service.listing(neon)) { _ in }
        try service.setOpinion(.init(vote: .like), of: neon)
        await service.idle()
        _ = try await service.claimHandle("ada")
        _ = try await service.handle()
        _ = try await service.mySubmissions()
        try await service.counts(for: [neon])

        let signedRoutes = ["/api/v1/me", "/api/v1/me/listings", "/api/v1/opinions/", "/api/v1/installs/"]
        let personal = [NSUserName(), NSFullUserName(), ProcessInfo.processInfo.hostName].map { $0.lowercased() }
        for request in world.platform.log {
            let path = request.url.path
            check(request.url.scheme == "https" && request.url.host == world.platform.origin.host, "only the platform: \(request.url)")
            check(request.headers["User-Agent"] == "Lerping" && request.headers["Accept-Language"] == "en",
                  "\(path) names no build, system or language: \(request.headers)")
            check(request.headers["Cookie"] == nil, "\(path) returns no cookie")
            let odd = Set(request.headers.keys).subtracting(["User-Agent", "Accept-Language", "Accept", "Accept-Encoding",
                                                              "Authorization", "Content-Type", "Content-Length"])
            check(odd.isEmpty, "\(path) carries \(odd)")
            check((request.headers["Authorization"] != nil) == signedRoutes.contains(where: path.hasPrefix),
                  "\(path): the token goes where the contract has it, and nowhere else")
            let sent = (request.url.absoluteString + request.headers.description
                + String(decoding: request.body, as: UTF8.self)).lowercased()
            check(!personal.contains(where: sent.contains), "\(path) says whose Mac this is")
        }
        check(world.platform.log.count == 12, "and nothing else was asked: \(world.platform.paths)")

        for good in ["https://example.com", "http://localhost:8787", "http://127.0.0.1:8787/"] {
            check(CommunityHTTP.testOrigin(good) != nil, "\(good) may be tested against")
        }
        for bad in ["http://example.com", "example.com", "ftp://localhost", "https://a@example.com", "https://example.com/x", ""] {
            check(CommunityHTTP.testOrigin(bad) == nil, "\(bad) may not")
        }
    }

    private static func limits(_ world: World, _ check: Check) async throws {
        let service = world.service()
        for declared in [true, false] {
            world.platform.interfere = { _ in .init(body: Data(repeating: 32, count: 6 << 20), declaresLength: declared) }
            await throwsError(.tooLarge, "a page without end, length declared \(declared)", check) {
                _ = try await service.listings(kind: .collection, sort: .new, query: "", cursor: nil)
            }
        }
        check(world.platform.bytesTaken < 6 << 20, "it stops reading at the limit: \(world.platform.bytesTaken)")

        for (status, body, sentence) in [
            (429, #"{"error":"Please wait and try again"}"#, "Please wait and try again"),
            (500, #"{"error":"Two\n lines\u202e"}"#, "Two lines"),
            (502, "<html>", "The server answered 502."),
            (404, #"{"error":"\u0000"}"#, "The server answered 404."),
        ] {
            world.platform.interfere = { _ in .init(status: status, body: Data(body.utf8)) }
            await throwsError(.refused(status: status, sentence), "status \(status)", check) { _ = try await service.listing(neon) }
        }
        world.platform.interfere = { _ in .init(body: Data("[]".utf8)) }
        await throwsError(.unreadable, "an answer of another shape", check) { _ = try await service.listing(neon) }
        world.platform.interfere = { _ in .init(error: URLError(.notConnectedToInternet)) }
        do {
            _ = try await service.listing(neon)
            check(false, "offline should throw")
        } catch { check(error is URLError, "offline is said as offline: \(error)") }
    }

    private static func redirects(_ world: World, _ check: Check) async throws {
        try world.publish()
        let service = world.service()
        try service.setOpinion(.init(favorite: true), of: neon)
        await service.idle()
        for target in ["https://evil.example/listing", "http://\(world.platform.origin.host!)/api/v1/me", "https://\(world.platform.origin.host!)/elsewhere"] {
            let before = world.platform.log.count
            world.platform.interfere = { _ in .init(status: 302, redirect: URL(string: target)!) }
            await throwsError(.refused(status: 302, "The server answered 302."), "a redirect to \(target)", check) {
                _ = try await service.handle()
            }
            check(world.platform.log.count == before + 1, "\(target) is never asked, with or without the token")
        }
        for poster in ["//evil.example/p.jpg", "https://evil.example/p.jpg", "/\\evil.example/p.jpg/../../x", "p.jpg", "@evil.example/"] {
            world.platform.interfere = nil
            var listing = try await service.listing(neon)
            listing.poster = poster
            let before = world.platform.log.count
            do {
                _ = try await service.poster(for: listing)
                check(false, "a poster at \(poster) should throw")
            } catch { }
            check(world.platform.log.dropFirst(before).allSatisfy { $0.url.host == world.platform.origin.host }, "\(poster) is not asked for elsewhere")
        }
    }

    // MARK: - What strangers write

    private static func text(_ world: World, _ check: Check) {
        for (raw, shown) in [
            ("Neon Nights", "Neon Nights"), ("  a \t\n b  ", "a b"), ("evil\u{202E}gpj.exe", "evilgpj.exe"),
            ("\u{2066}a\u{2069}\u{200F}\u{061C}", "a"), ("a\u{0}b\u{1B}[31m", "a b [31m"), ("line\u{2028}two\u{2029}", "line two"),
            ("zero\u{200B}\u{FEFF}width", "zerowidth"), ("tag\u{E0041}\u{E0042}", "tag"), ("\u{F8FF}", ""),
            ("Größe · 夜 · ليل", "Größe · 夜 · ليل"), ("👩‍🚀", "👩‍🚀"), ("می‌خواهم", "می‌خواهم"),
        ] {
            check(Community.plainText(raw) == shown, "\(raw.debugDescription) is \(Community.plainText(raw).debugDescription)")
        }
        for good in ["Deep", "Day & Night", "AC/DC", "Größe", "10%", "..and then"] {
            check(Community.isPresetName(good), "\(good) is a preset name")
        }
        for bad in ["", "../../evil", "..", "/etc/passwd", "a/../b", "a\nb", "a\u{202E}b", "a\u{0}", "\"", "Defaults", "*",
                    String(repeating: "x", count: 121)] {
            check(!Community.isPresetName(bad), "\(bad.debugDescription) is not")
        }
    }

    private static func hostileNames(_ world: World, _ check: Check) async throws {
        let service = world.service()
        let sign = world.platform.add(Data(World.metal(["Pink"]).utf8))
        func item(_ changes: [String: Any]) -> [String: Any] {
            (["title": "Sign", "shader": "sign", "preset": "Pink", "source": sign] as [String: Any]).merging(changes) { $1 }
        }
        let before = world.mac
        let listing = Community.Listing(id: neon, kind: .collection, owner: "ada", slug: "neon-nights", title: "Neon Nights",
                                        summary: "", poster: nil, builtIn: false, version: 1, updatedAt: "", counts: .init(), items: [])

        var bad: [(String, [String: Any])] = []
        for name in ["../../evil", "..", "/etc", "a/b", "a.b", ".hidden", "Ada", "", "a", "ada\u{202E}x", "ada\n", "lerping"] {
            bad.append(("owner \(name)", ["owner": name]))
            bad.append(("slug \(name)", ["slug": name]))
            bad.append(("id with \(name)", ["id": "collection/ada/" + name]))
            bad.append(("id and slug \(name)", ["id": "collection/ada/" + name, "slug": name]))
            if name != "lerping" { bad.append(("shader \(name)", ["items": [item(["shader": name])]])) }
            if name != "lerping" { bad.append(("built-in shader \(name)", ["items": [item(["shader": name, "source": NSNull()])]])) }
        }
        for preset in ["../../evil", "/etc/passwd", "a\nb", "Deep\u{202E}", "Defaults", ""] {
            bad.append(("preset \(preset)", ["items": [item(["preset": preset])]]))
        }
        for source in ["../../evil", "", sign.uppercased(), String(sign.dropLast())] {
            bad.append(("source \(source)", ["items": [item(["source": source])]]))
        }
        bad += [
            ("another collection", ["id": "collection/ada/other", "slug": "other"]),
            ("another kind", ["id": "screensaver/ada/neon-nights", "kind": "screensaver"]),
            ("a kind that is not the id's", ["kind": "screensaver"]),
            ("a kind there is not", ["kind": "app"]),
            ("a stranger claiming to be built in", ["builtIn": true]),
            ("no title", ["title": "\u{202E}\u{200B}"]),
            ("a long title", ["title": String(repeating: "x", count: 81)]),
            ("a long summary", ["summary": String(repeating: "x", count: 161)]),
            ("no items", ["items": [[String: Any]]()]),
            ("101 items", ["items": (0...100).map { item(["preset": "P\($0)"]) }]),
            ("one name for two files", ["items": [item([:]), item(["source": world.platform.add(Data("// other".utf8))])]]),
            ("the same thing twice", ["items": [item([:]), item(["title": "Sign again"])]]),
            ("an item with no title", ["items": [item(["title": " "])]]),
        ]
        for (name, changes) in bad {
            try world.publish(changing: changes)
            world.platform.log.removeAll()
            await throwsError(.unreadable, name, check) { try await service.install(listing) { _ in } }
            check(world.platform.paths == ["GET /api/v1/listings/collection/ada/neon-nights"],
                  "\(name): nothing is fetched for it: \(world.platform.paths)")
        }
        check(world.mac == before, "and nothing is written")
        check(world.platform.accounts == 0, "nor is an account made")

        // The same listing with none of that wrong, so that the above means something.
        try world.publish(changing: ["items": [item([:])], "title": "Neon\u{202E} Nights"])
        try await service.install(listing) { _ in }
        check(world.catalog.downloads.map(\.title) == ["Neon Nights"], "a good one installs, with its title cleaned")

        for (name, changes) in [("a page with a bad listing", ["title": ""]), ("a page with a built-in one", ["owner": "lerping", "id": "collection/lerping/neon-nights", "builtIn": true])] as [(String, [String: Any])] {
            try world.publish(changing: changes)
            await throwsError(.unreadable, name, check) {
                _ = try await service.listings(kind: .collection, sort: .top, query: "", cursor: nil)
            }
        }
        for id in ["collection/lerping/scenes", "screensaver/lerping/water"] {
            var other = listing
            other.id = Community.ListingID(id)!
            await throwsError(.builtIn, "installing \(id)", check) { try await service.install(other) { _ in } }
        }
    }

    /// What a shared file may hold. `--community-contract-test` puts both lists
    /// to the Worker.
    nonisolated static let allowedSources = [
        "fragment half4 lerpMain() {}", "#define included 1\n#if included\n#endif", "// see #includes", "#pragma unroll",
        "#pragma mark - x", "#define STR(x) #x", "int important = 1; // imports", "// lerp-data: pipes\n", "// lerp-data: images\n",
        "// lerp-param: image float 0 1 = 0", "// not lerp-data: image:x", String(repeating: "/", count: 512 * 1024),
    ]
    /// What it may not, and what is said of it.
    nonisolated static let bannedSources = [
        "#include <metal_stdlib>": "uses #include", "  #  include \"/etc/passwd\"": "uses #include",
        "#\t\u{B}\u{C}include \"x\"": "uses #include", "#\u{A0}include \"x\"": "uses #include",
        "#\u{85}include \"x\"": "uses #include", "#\u{180E}include \"x\"": "uses #include", "#\u{2028}include \"x\"": "uses #include",
        "#inc\\\nlude \"x\"": "uses #include", "#inc\\  \r\nlude \"x\"": "uses #include", "#\\\n\\\ninclude \"x\"": "uses #include",
        "#inc??/\nlude \"x\"": "uses #include", "??=include \"x\"": "uses #include", "%:include \"x\"": "uses #include",
        "#/**/include \"x\"": "uses #/*", "#include_next <x>": "uses #include_next", "#include\"x\"": "uses #include",
        "#includeé": "uses #include",
        "#import <x>": "uses #import", "#embed \"/etc/passwd\"": "uses #embed", "/* */ #include <x>": "uses #include",
        "#if __has_include(<x>)": "uses __has_include", "_Pra\\\ngma(\"once\")": "uses _Pragma",
        "a\0b": "has a NUL in it", "// lerp-data: image:me": "needs an image or a capture",
        "// lerp-data: SPLAT:orbit:home": "needs an image or a capture", "x\n  //  LERP-DATA: Image:me": "needs an image or a capture",
        "x\r//\u{200B}lerp-data: image:me": "needs an image or a capture",
        String(repeating: "/", count: 512 * 1024 + 1): "is larger than 512 KiB",
    ]

    private static func sources(_ world: World, _ check: Check) async throws {
        for source in allowedSources {
            let problem = Community.problem(withSource: Data(source.utf8))
            check(problem == nil, "\(source.prefix(40).debugDescription) \(problem ?? "")")
        }
        for (source, why) in bannedSources {
            let problem = Community.problem(withSource: Data(source.utf8))
            check(problem == why, "\(source.prefix(40).debugDescription): \(problem ?? "allowed")")
        }
        check(Community.problem(withSource: Data([0x2F, 0x2F, 0xFF, 0xFE])) == "is not UTF-8 text", "bytes that are not text")
    }

    // MARK: - Installing

    private nonisolated static let neon = Community.ListingID("collection/ada/neon-nights")!
    private nonisolated static let sign = "ada.neon-nights.sign"

    private static func install(_ world: World, _ check: Check) async throws {
        world.pick { $0.setLook(look("hill"), on: false) }
        let before = world.playing
        let poster = World.jpeg(width: 40, height: 60)
        try world.publish(poster: poster)
        let service = world.service()
        let listing = try await service.listing(neon)
        var progress: [Double] = []
        try await service.install(listing) { progress.append($0) }
        await service.idle()

        check(world.playing == (before + [sign + "/Pink", "ada.neon-nights.glow"]).sorted(), "its looks play, and only those it lists: \(world.playing)")
        check(world.files == ["ada.neon-nights/collection.json", "ada.neon-nights/poster",
                              "ada.neon-nights/Shaders/\(sign).metal", "ada.neon-nights/Shaders/ada.neon-nights.glow.metal"].sorted(),
              "the files the contract names, and no others: \(world.files)")
        check(try! world.read("ada.neon-nights/Shaders/\(sign).metal") == Data(World.metal(["Pink", "Green"]).utf8)
                && world.read("ada.neon-nights/poster") == poster, "as they were published")
        let saved = try JSONDecoder().decode(Community.Listing.self, from: world.read("ada.neon-nights/collection.json"))
        check(saved == listing, "with the listing")
        check(world.compiled.sorted() == ["ada.neon-nights.glow", sign], "each was compiled once: \(world.compiled)")
        check(progress.first == 0 && progress.last == 1 && progress == progress.sorted() && progress.count > 4,
              "progress runs from 0 to 1: \(progress)")
        check(world.platform.paths.filter { $0.contains("/blobs/") }.count == 3, "each file was fetched once")
        check(world.platform.installs == ["collection/ada/neon-nights"] && service.knownCounts(of: neon)?.installs == 1, "and it was counted")
        check(service.leftOut(of: neon.path).isEmpty, "nothing was left out")

        // Two names for one file, installed twice at once.
        let one = World.metal(["Pink"])
        try world.publish(slug: "twins", items: [World.item("a1", nil, one), World.item("b1", nil, one)])
        world.platform.log.removeAll()
        world.platform.latency = 0.05
        let twins = try await service.listing(Community.ListingID("collection/ada/twins")!)
        async let first: Void = service.install(twins) { _ in }
        try await Task.sleep(for: .milliseconds(20))
        await throwsError(.busy("Neon Nights"), "a second install of the same one", check) { try await service.install(twins) { _ in } }
        try await first
        check(world.platform.paths.filter { $0.contains("/blobs/") }.count == 1, "a shared file is fetched once")
        check(world.playing.contains("ada.twins.a1") && world.playing.contains("ada.twins.b1"), "and is both")
    }

    /// One shader published by itself comes and goes as a collection of one.
    private static func screensaver(_ world: World, _ check: Check) async throws {
        world.pick { $0.setLook(look("hill"), on: false) }
        let before = world.playing, id = Community.ListingID("screensaver/ada/glow")!
        try world.publish(.screensaver, slug: "glow", items: [World.item("glow", "*", World.metal(["Soft"]))],
                          poster: World.jpeg(width: 40, height: 60), changing: ["title": "Glow"])
        let service = world.service()
        try await service.install(service.listing(id)) { _ in }
        await service.idle()
        check(world.playing == (before + ["ada.glow.glow", "ada.glow.glow/Soft"]).sorted(), "every look of it plays: \(world.playing)")
        check(world.files == ["ada.glow/Shaders/ada.glow.glow.metal", "ada.glow/collection.json", "ada.glow/poster"],
              "from a folder like any other: \(world.files)")
        check(world.catalog.downloads.map(\.title) == ["Glow"], "on a shelf of its name")
        let saved = try JSONDecoder().decode(Community.Listing.self, from: world.read("ada.glow/collection.json"))
        check(saved.id == id, "which knows what it is: \(saved.id)")
        check(world.platform.installs == [id.description] && service.knownCounts(of: id)?.installs == 1, "it is counted as itself")
        try service.remove(id.path)
        check(world.playing == before && world.files.isEmpty, "and it goes: \(world.files)")
    }

    private static func leftOut(_ world: World, _ check: Check) async throws {
        try world.publish(items: [
            World.item("water", "Deep"), World.item("water", "Molten"), World.item("tomorrow", "*"),
            World.item("sign", "Pink", World.metal(["Pink"])),
        ])
        let service = world.service()
        try await service.install(service.listing(neon)) { _ in }
        await service.idle()
        check(service.leftOut(of: neon.path).map(\.title) == ["water Molten", "tomorrow *"],
              "it says which: \(service.leftOut(of: neon.path).map(\.title))")
        check(world.field?["ada/neon-nights"] == ["water", sign], "the rest is installed: \(String(describing: world.field))")
        // The next version of the app has it. It was not installed, so it does
        // not walk in with every look it has.
        try world.add("tomorrow", ["Bright"], "Scenes")
        check(!world.playing.contains { $0.hasPrefix("tomorrow") }, "what was left out does not turn up later: \(world.playing)")

        try world.publish(slug: "later", items: [World.item("water", "Molten"), World.item("next-year", "*")])
        let before = world.mac
        await throwsError(.nothingToInstall("Neon Nights"), "one with nothing this app has", check) {
            try await service.install(service.listing(Community.ListingID("collection/ada/later")!)) { _ in }
        }
        check(world.mac == before, "and nothing is written")
    }

    /// Every way an install can fail, on a Mac with the collection and without.
    private static let waysToFail: [(String, CommunityError?, (World) throws -> Void)] = [
        ("a file that is not the one listed", .shader("Sign", "does not match its listing"), { world in
            world.platform.interfere = { $0.url.path.hasSuffix(World.digest(World.newSign)) ? .init(body: Data("// other".utf8)) : nil }
        }),
        ("a file past the limit", .tooLarge, { world in
            world.platform.interfere = {
                $0.url.path.hasSuffix(World.digest(World.newSign)) ? .init(body: Data(repeating: 47, count: 600 << 10), declaresLength: false) : nil
            }
        }),
        ("a file that is gone", .refused(status: 410, "Blob withdrawn"), { world in
            world.platform.interfere = {
                $0.url.path.hasSuffix(World.digest(World.newSign)) ? .init(status: 410, body: Data(#"{"error":"Blob withdrawn"}"#.utf8)) : nil
            }
        }),
        ("a banned include", .shader("Sign", "uses #include"), { world in
            try world.publish(items: [World.item("sign", "Pink", World.newSign + "\n#include </etc/passwd>")])
        }),
        ("a file that is not text", .shader("Sign", "is not UTF-8 text"), { world in
            let digest = world.platform.add(Data([0xFF, 0xFE, 0x00]))
            try world.publish(items: [["title": "Sign", "shader": "sign", "preset": NSNull(), "source": digest]])
        }),
        ("a preset its file does not have", .shader("Sign", "has no preset called Mauve"), { world in
            try world.publish(items: [World.item("glow", "*", World.metal([])), World.item("sign", "Mauve", World.newSign)])
        }),
        ("a shader that does not compile", .shader("sign", "does not compile"), { world in
            world.compile = { if $0.name == sign { throw CommunityError.shader("sign", "does not compile") } }
        }),
        ("a poster that is not one", .poster, { world in
            try world.publish(items: [World.item("sign", "Pink", World.newSign)], poster: Data("<svg/>".utf8))
        }),
        ("a record that cannot be saved", nil, { world in world.onRecord = { throw RotationProfileError.notSaved } }),
        ("a lost connection", nil, { world in
            world.platform.interfere = { $0.url.path.contains("/blobs/") ? .init(error: URLError(.networkConnectionLost)) : nil }
        }),
    ]

    private static func failedInstall(_ world: World, _ check: Check) async throws {
        for (name, expected, breakIt) in waysToFail {
            let world = try World()
            defer { world.tearDown() }
            world.pick { $0.setLook(look("hill"), on: false) }
            try world.publish(items: [World.item("sign", "Pink", World.newSign), World.item("glow", "*", World.metal([]))])
            try breakIt(world)
            let before = world.mac
            let service = world.service()
            await throwsError(expected, name, check) { try await service.install(stub()) { _ in } }
            await service.idle()
            check(world.mac == before, "\(name) leaves nothing: \(world.files)")
            check(world.platform.installs.isEmpty && world.platform.accounts == 0, "\(name) is not counted")
        }

        // Given up halfway through compiling.
        try world.publish()
        let before = world.mac
        world.compile = { _ in try await Task.sleep(for: .seconds(30)) }
        let service = world.service()
        let task = Task { try await service.install(stub()) { _ in } }
        while world.files.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        check(world.workspace.count == 7, "a download under way is not in the library: \(world.workspace)")
        task.cancel()
        do {
            try await task.value
            check(false, "a cancelled install should throw")
        } catch { check(error is CancellationError, "cancelling says so: \(error)") }
        check(world.mac == before, "a cancelled install leaves nothing: \(world.files)")
        world.compile = { _ in }
        try await service.install(stub()) { _ in }
        check(world.playing.contains(sign + "/Pink"), "and does not stand in the way of the next")
    }

    // MARK: - Updating

    /// Version 1, installed and then made the user's own.
    private static func installedAndPicked(_ world: World) async throws -> CommunityClient {
        world.pick { $0.setLook(look("dots"), on: false) }
        try world.publish(items: [
            World.item("water", "Deep"), World.item("water", "Calm"),
            World.item("sign", "Pink", World.metal(["Pink", "Green", "Red", "Amber"])),
            World.item("sign", "Green", World.metal(["Pink", "Green", "Red", "Amber"])),
            World.item("sign", "Red", World.metal(["Pink", "Green", "Red", "Amber"])),
            World.item("glow", "*", World.metal([])),
            World.item("lamp", "*", World.metal(["Low"])),
        ])
        let service = world.service()
        try await service.install(stub()) { _ in }
        await service.idle()
        world.pick {
            $0.setLooks([look("water/Calm"), look(sign + "/Green")], on: false)
            $0.setShader("ada.neon-nights.lamp", on: false)
        }
        return service
    }

    /// Version 2. `glow` is gone and `moon` is new. `sign` has two looks more,
    /// of which it lists one, takes Red off the list and puts Amber on it.
    /// `water` gains an item, and `lamp` a look.
    private static func publishUpdate(_ world: World) throws {
        try world.publish(version: 2, items: [
            World.item("water", "Deep"), World.item("water", "Calm"), World.item("water", "Storm"),
            World.item("sign", "Pink", World.newSign), World.item("sign", "Green", World.newSign),
            World.item("sign", "Amber", World.newSign), World.item("sign", "Blue", World.newSign),
            World.item("lamp", "*", World.metal(["Low", "High"])),
            World.item("moon", "Full", World.metal(["Full", "Half"])),
        ])
    }

    private static func update(_ world: World, _ check: Check) async throws {
        let service = try await installedAndPicked(world)
        world.pick { $0.setLook(look("water/Storm"), on: false) }
        let rest = world.playing.filter { !$0.hasPrefix("ada.") && !$0.hasPrefix("water") }
        try publishUpdate(world)
        world.filesChanged = 0
        try await service.install(stub()) { _ in }

        check(world.playing(of: sign) == ["Amber", "Blue", "Pink"].map { sign + "/" + $0 },
              "of its own shader: the picks stay, what it newly lists comes on, what it does not list is off: \(world.playing(of: sign))")
        check(world.playing(of: "water") == ["water", "water/Deep", "water/Storm"],
              "of a built-in one: a look switched off stays off, a new item comes on: \(world.playing(of: "water"))")
        check(world.playing(of: "ada.neon-nights.lamp").isEmpty, "a shader switched off whole stays off")
        check(world.playing(of: "ada.neon-nights.moon") == ["ada.neon-nights.moon/Full"], "a new shader plays what is listed")
        check(!world.workspace.contains("ada.neon-nights.glow") && !world.files.contains { $0.contains("glow") }, "a dropped one is gone")
        check(world.playing.filter { !$0.hasPrefix("ada.") && !$0.hasPrefix("water") } == rest, "nothing else changes")
        check(world.field?["ada/neon-nights"] == ["water", sign, "ada.neon-nights.lamp", "ada.neon-nights.moon"], "the record names its shaders")
        check(world.filesChanged == 1, "the library is told its files changed")
        check(!world.files.contains { $0.hasPrefix(".") }, "and nothing is left of the old version: \(world.files)")
        await service.idle()
        check(world.platform.installs == ["collection/ada/neon-nights"], "it still counts once")

        // The same version again, over picks.
        world.pick { $0.setLook(look(sign + "/Pink"), on: false) }
        let picked = world.playing
        try await service.install(stub()) { _ in }
        check(world.playing == picked, "installing the same version again changes nothing: \(world.playing)")
        world.pick { $0.setLook(look("hill"), on: false) }
        world.pick { $0.setLook(look("hill"), on: true) }
        check(world.playing == picked, "nor does the save after it")

        // In a closed playlist what is newly listed is added, and only that.
        let closed = try World()
        defer { closed.tearDown() }
        let other = try await installedAndPicked(closed)
        let there = closed.saver.shaders.rotationEntries()
        try closed.update {
            let evening = try $0.createProfile(name: "Evening", admission: .closed,
                                               initialLooks: [look("hill"), look(sign + "/Pink")], catalog: there)
            try $0.setActiveProfile(id: evening.id, catalog: there)
        }
        try publishUpdate(closed)
        try await other.install(stub()) { _ in }
        check(closed.playing.filter { $0.hasPrefix(sign) || $0.hasPrefix("water") || $0 == "hill" }
                == [sign + "/Amber", sign + "/Blue", sign + "/Pink", "hill", "water/Storm"],
              "a closed playlist gets what is new: \(closed.playing)")
        let now = closed.saver.shaders.rotationEntries()
        try closed.update { try $0.setActiveProfile(id: LerpRotationState.libraryProfileID, catalog: now) }
        check(!closed.playing.contains(sign + "/Gold") && !closed.playing.contains(sign + "/Green")
                && !closed.playing.contains("ada.neon-nights.moon/Half"),
              "and the Library, meanwhile, none of what is not listed: \(closed.playing(of: sign))")
    }

    private static func failedUpdate(_ world: World, _ check: Check) async throws {
        for (name, expected, breakIt) in waysToFail {
            let world = try World()
            defer { world.tearDown() }
            let service = try await installedAndPicked(world)
            try publishUpdate(world)
            try breakIt(world)
            let before = world.mac
            await throwsError(expected, name, check) { try await service.install(stub()) { _ in } }
            check(world.mac == before, "\(name) leaves the version that was there: \(world.files)")
        }
    }

    private static func removal(_ world: World, _ check: Check) async throws {
        let service = try await installedAndPicked(world)
        let picked = world.playing
        try service.remove(neon.path)
        check(world.files.isEmpty && world.field?["ada/neon-nights"] == nil, "record and files are gone: \(world.files)")
        check(!world.playing.contains { $0.hasPrefix("ada.") }, "and it does not play")
        try await service.install(stub()) { _ in }
        // The contract turns on what a download lists of a built-in shader that
        // is there without it, which is the one pick this does not keep.
        check(world.playing == (picked + ["water/Calm"]).sorted(), "installed again, it is as it was picked: \(world.playing)")

        // The last thing playing.
        world.pick { selection in
            selection.setLooks(selection.discovered.filter { !$0.shader.hasPrefix("ada.") }, on: false)
        }
        let before = world.mac
        do {
            try service.remove(neon.path)
            check(false, "removing the last thing playing should throw")
        } catch RotationProfileError.lastCollection { } catch { check(false, "unexpected: \(error)") }
        check(world.mac == before, "and changes nothing: \(world.files)")
    }

    /// The disk as it stood at each point where the power could have gone, put
    /// in front of a new launch.
    private static func crash(_ world: World, _ check: Check) async throws {
        func relaunch(_ name: String, at crash: World.Crash, expecting expected: [String: Data]) throws {
            CommunityInstaller.settle(in: crash.folder, installed: crash.installed)
            let after = try World.contents(of: crash.folder)
            check(after == expected, "\(name): \(after.keys.sorted())")
        }
        let nothing: [String: Data] = [:]

        // A first install, by someone who has never chosen a collection. To
        // them everything on disk is installed, the leftover included.
        try world.publish()
        var service = world.service()
        world.compile = { [world] _ in await world.crash("compiling") }
        world.onRecord = { world.crash("moved") }
        world.afterRecord = { world.crash("recorded") }
        try await service.install(stub()) { _ in }
        try relaunch("while compiling", at: world.crashes["compiling"]!, expecting: nothing)
        try relaunch("in place, not recorded", at: world.crashes["moved"]!, expecting: nothing)
        try relaunch("recorded, not cleared up", at: world.crashes["recorded"]!, expecting: try World.contents(of: world.folder))

        // An update that changes which shaders it brings.
        world.crashes = [:]
        world.compile = { _ in }; world.onRecord = nil; world.afterRecord = {}
        try service.remove(neon.path)
        service = try await installedAndPicked(world)
        let old = try World.contents(of: world.folder)
        try publishUpdate(world)
        world.compile = { [world] _ in await world.crash("compiling") }
        world.onRecord = { world.crash("moved") }
        world.afterRecord = { world.crash("recorded") }
        try await service.install(stub()) { _ in }
        let new = try World.contents(of: world.folder)
        try relaunch("update, while compiling", at: world.crashes["compiling"]!, expecting: old)
        let between = try world.copy(world.crashes["moved"]!)
        try FileManager.default.removeItem(at: between.folder.appendingPathComponent("ada.neon-nights"))
        try relaunch("update, between the two moves", at: between, expecting: old)
        try relaunch("update, in place, not recorded", at: world.crashes["moved"]!, expecting: old)
        try relaunch("update, recorded, not cleared up", at: world.crashes["recorded"]!, expecting: new)

        // The clearing up itself, stopped halfway, with the old listing still
        // there and its shaders gone.
        let rubbish = world.crashes["recorded"]!.folder.appendingPathComponent(".incoming/\(UUID().uuidString)/old/ada.neon-nights")
        try FileManager.default.createDirectory(at: rubbish, withIntermediateDirectories: true)
        try old["ada.neon-nights/collection.json"]!.write(to: rubbish.appendingPathComponent("collection.json"))
        try relaunch("update, half cleared up", at: world.crashes["recorded"]!, expecting: new)

        // A removal.
        world.crashes = [:]
        world.onForget = { world.crash("noted") }
        world.afterForget = { world.crash("forgotten") }
        try service.remove(neon.path)
        try relaunch("removal, not recorded", at: world.crashes["noted"]!, expecting: new)
        try relaunch("removal, recorded", at: world.crashes["forgotten"]!, expecting: nothing)
    }

    // MARK: - Accounts and opinions

    private static func account(_ world: World, _ check: Check) async throws {
        try world.publish()
        let service = world.service()
        _ = try await service.listings(kind: .collection, sort: .top, query: "", cursor: nil)
        try await service.counts(for: [neon])
        let handle = try await service.handle()
        let mine = try await service.mySubmissions()
        check(handle == nil && mine.isEmpty && world.platform.accounts == 0 && !world.has("account.json"),
              "looking around makes no account")

        world.platform.latency = 0.05
        for id in ["collection/lerping/scenes", "screensaver/lerping/water", "collection/ada/neon-nights"] {
            try service.setOpinion(.init(vote: .like), of: Community.ListingID(id)!)
        }
        async let claimed = service.claimHandle("ada")
        async let installed: Void = service.install(stub()) { _ in }
        _ = try await (claimed, installed)
        await service.idle()
        check(world.platform.accounts == 1, "five things at once make one account, not \(world.platform.accounts)")
        check(Set(world.platform.log.compactMap { $0.headers["Authorization"] }) == ["Bearer " + world.platform.tokens[0]],
              "and all go out under it")
        let file = world.support.appendingPathComponent("account.json")
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        check(mode == 0o600, "nobody else can read it: \(String(mode ?? 0, radix: 8))")
        check(try! JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: String] == ["token": world.platform.tokens[0]],
              "it holds the token")
        check(!(try FileManager.default.contentsOfDirectory(atPath: world.support.path)).contains { $0.hasPrefix(".") }, "no draft is left")

        let relaunched = world.service()
        let again = try await relaunched.handle()
        check(again == "ada" && world.platform.accounts == 1, "the next launch is the same account")

        try Data("{".utf8).write(to: file)
        await throwsError(.file("account.json"), "a damaged file", check) { _ = try await relaunched.claimHandle("ada") }
        check(try! Data(contentsOf: file) == Data("{".utf8) && world.platform.accounts == 1, "it is not written over with a new account")

        for bad in ["short", "with a space in the middle", "line\r\nX-Evil: 1 aaaaaaaaaaaaaa"] {
            let other = try World()
            defer { other.tearDown() }
            other.platform.interfere = { $0.url.path == "/api/v1/accounts" ? .init(status: 201, json: ["token": bad]) : nil }
            await throwsError(.unreadable, "the token \(bad.debugDescription)", check) { _ = try await other.service().claimHandle("ada") }
            check(!other.has("account.json"), "it is not kept")
        }
    }

    private static func opinions(_ world: World, _ check: Check) async throws {
        try world.publish()
        let service = world.service()
        var heard = 0
        let observer = NotificationCenter.default.addObserver(forName: Community.changed, object: service, queue: nil) { note in
            if (note.userInfo?[Community.changedIDs] as? Set<Community.ListingID>)?.contains(neon) == true { heard += 1 }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        for vote in [Community.Opinion.Vote.like, .none, .dislike, .like, .dislike] {
            try service.setOpinion(.init(vote: vote, favorite: vote == .dislike), of: neon)
            check(service.opinion(of: neon).vote == vote, "it is there at once")
        }
        check(heard == 5, "each is announced: \(heard)")
        check(world.saved?["collection/ada/neon-nights"] as NSDictionary? == ["vote": -1, "favorite": true, "sent": false], "and saved, as unsent")
        await service.idle()
        check(world.platform.opinions["collection/ada/neon-nights"] as NSDictionary? == ["vote": -1, "favorite": true], "the server has the last")
        check(world.platform.paths.filter { $0.hasPrefix("PUT") }.count == 1, "from one request: \(world.platform.paths)")
        check(world.saved?["collection/ada/neon-nights"] as NSDictionary? == ["vote": -1, "favorite": true, "sent": true], "and that is noted")
        check(service.knownCounts(of: neon) == Community.Counts(likes: 0, favorites: 1, installs: 0) && heard == 6, "the counts came back")

        // Changed while the last one is on its way.
        world.platform.latency = 0.1
        world.platform.log.removeAll()
        try service.setOpinion(.init(vote: .like), of: neon)
        while world.platform.log.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        try service.setOpinion(.init(vote: .like, favorite: true), of: neon)
        try service.setOpinion(.init(), of: neon)
        await service.idle()
        check(world.platform.opinions["collection/ada/neon-nights"] as NSDictionary? == ["vote": 0, "favorite": false]
                && world.platform.log.count == 2, "it ends in the last state: \(world.platform.paths)")
        check(world.saved?.isEmpty == true, "no opinion takes no room")

        // More than the contract's two hundred ids.
        world.platform.log.removeAll()
        world.platform.latency = 0
        let many = (0..<450).map { Community.ListingID("screensaver/lerping/s\($0)")! }
        let counts = try await service.counts(for: many + [neon])
        let sizes = world.platform.log.compactMap { ($0.json?["ids"] as? [String])?.count }
        check(sizes.sorted() == [51, 200, 200] && counts.count == 1, "asked for in batches: \(sizes)")

        try Data("[]".utf8).write(to: world.support.appendingPathComponent("opinions.json"))
        let relaunched = world.service()
        await throwsError(.file("opinions.json"), "a damaged file", check) { try relaunched.setOpinion(.init(vote: .like), of: neon) }
        check(try! Data(contentsOf: world.support.appendingPathComponent("opinions.json")) == Data("[]".utf8), "is not written over")
    }

    private static func offline(_ world: World, _ check: Check) async throws {
        try world.publish()
        let water = Community.ListingID("screensaver/lerping/water")!, scenes = Community.ListingID("collection/lerping/scenes")!
        world.platform.offline = true
        var service: CommunityClient! = world.service()
        var errors: [Error] = []
        let observer = NotificationCenter.default.addObserver(forName: Community.changed, object: nil, queue: nil) { note in
            if let error = note.userInfo?[Community.changedError] as? Error { errors.append(error) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        try service.setOpinion(.init(favorite: true), of: water)
        try service.setOpinion(.init(vote: .like), of: scenes)
        try service.setOpinion(.init(), of: scenes)
        await service.idle()
        check(service.opinion(of: water).favorite && errors.isEmpty, "a favorite made offline is kept, without complaint: \(errors)")
        check(world.saved?["screensaver/lerping/water"] as NSDictionary? == ["vote": 0, "favorite": true, "sent": false], "as unsent")
        check(world.saved?["collection/lerping/scenes"] == nil, "one taken back before anyone heard is forgotten")

        // The next launch, back online.
        service = nil
        service = world.service()
        check(service.opinion(of: water).favorite, "it is there after a relaunch")
        check(service.favorites(.screensaver) == [water] && service.favorites(.collection).isEmpty, "and among the favorites of its kind")
        world.platform.offline = false
        world.platform.log.removeAll()
        try await Task.sleep(for: .milliseconds(50))
        check(world.platform.log.isEmpty, "a launch by itself sends nothing")
        try await service.counts(for: [water])
        await service.idle()
        check(world.platform.opinions.isEmpty, "nor does asking for counts")
        service.sendOpinions()
        await service.idle()
        check(world.platform.opinions["screensaver/lerping/water"] as NSDictionary? == ["vote": 0, "favorite": true],
              "it goes when Discover opens")
        check(world.platform.opinions.count == 1 && world.platform.accounts == 1, "and nothing else does")

        // Or after the next change to anything.
        world.platform.offline = true
        try service.setOpinion(.init(vote: .dislike), of: water)
        await service.idle()
        world.platform.offline = false
        try service.setOpinion(.init(vote: .like), of: neon)
        await service.idle()
        check(world.platform.opinions["screensaver/lerping/water"] as NSDictionary? == ["vote": -1, "favorite": false], "or with the next change")
    }

    private static func refusal(_ world: World, _ check: Check) async throws {
        try world.publish()
        let service = world.service()
        var errors: [String] = []
        let observer = NotificationCenter.default.addObserver(forName: Community.changed, object: service, queue: nil) { note in
            if let error = note.userInfo?[Community.changedError] as? Error { errors.append(error.localizedDescription) }
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        world.platform.interfere = {
            $0.method == "PUT" ? .init(status: 410, body: Data(#"{"error":"This listing was withdrawn"}"#.utf8)) : nil
        }
        try service.setOpinion(.init(vote: .like), of: neon)
        await service.idle()
        check(errors == ["This listing was withdrawn"], "the server's own words are passed on: \(errors)")
        check(service.opinion(of: neon).vote == .like
                && world.saved?["collection/ada/neon-nights"] as NSDictionary? == ["vote": 1, "favorite": false, "sent": false],
              "the opinion stays, unsent")
        world.platform.interfere = nil
        service.sendOpinions()
        await service.idle()
        check(world.platform.opinions["collection/ada/neon-nights"] != nil && errors.count == 1, "and goes once it is taken")
    }

    // MARK: - Publishing and posters

    private static func publishing(_ world: World, _ check: Check) async throws {
        let service = world.service()
        await throwsError(.handle, "a handle with a slash", check) { _ = try await service.claimHandle("ada/x") }
        check(world.platform.log.isEmpty, "it is not even asked for")
        let claimed = try await service.claimHandle("ada")
        check(claimed == "ada", "a good one is claimed")

        let source = Data(World.metal(["Pink"]).utf8), poster = World.jpeg(width: 40, height: 60)
        let digest = PortableReference.digest(source), posterDigest = PortableReference.digest(poster)
        func submission(_ source: Data, as digest: String) -> Community.Submission {
            Community.Submission(kind: .collection, slug: "neon-nights", title: "Neon Nights", summary: "", license: "CC0-1.0",
                                 items: [.init(title: "Sign", shader: "sign", preset: nil, source: digest)], poster: posterDigest,
                                 uploads: [digest: source.base64EncodedString(), posterDigest: poster.base64EncodedString()])
        }
        let id = try await service.submit(submission(source, as: digest))
        check(id == neon, "it says what it is now called: \(id)")
        let sent = world.platform.log.last!
        check(Set(sent.json?.keys.map { $0 } ?? []) == ["kind", "slug", "title", "summary", "license", "items", "poster", "uploads"],
              "the submission is the contract's")
        let mine = try await service.mySubmissions()
        check(mine == [Community.Submitted(id: neon, title: "Neon Nights", state: .pending, reason: nil, live: false)], "and it is waiting: \(mine)")

        world.platform.interfere = { $0.method == "POST" ? .init(status: 202, json: ["id": "collection/ada/other", "state": "pending"]) : nil }
        await throwsError(.unreadable, "an answer about something else", check) { _ = try await service.submit(submission(source, as: digest)) }
    }

    private static func posters(_ world: World, _ check: Check) async throws {
        let service = world.service()
        let good = World.jpeg(width: 40, height: 60)
        try world.publish(poster: good)
        let listing = try await service.listing(neon)
        let image = try await service.poster(for: listing)
        check(image?.size == NSSize(width: 40, height: 60), "a poster is a picture: \(String(describing: image?.size))")
        let count = world.platform.log.count
        _ = try await service.poster(for: listing)
        check(world.platform.log.count == count, "asked for once")
        try world.publish()
        let bare = try await service.poster(for: service.listing(neon))
        check(bare == nil, "a listing without one has none")

        let png = NSBitmapImageRep(data: good)!.representation(using: .png, properties: [:])!
        for (name, data) in [("a PNG", png), ("a vector", Data("<svg/>".utf8)), ("a truncated one", good.prefix(20)),
                             ("one of 5000 pixels", World.jpeg(width: 5000, height: 2))] {
            try world.publish(poster: data)
            await throwsError(.poster, name, check) { _ = try await service.poster(for: service.listing(neon)) }
        }
        try world.publish(poster: good)
        world.platform.interfere = { $0.url.path.contains("/blobs/") ? .init(body: World.jpeg(width: 20, height: 30)) : nil }
        let fresh = world.service()
        await throwsError(.poster, "another picture than the one listed", check) { _ = try await fresh.poster(for: listing) }
    }

    // MARK: - Helpers

    private static func look(_ key: String) -> LerpRotationEntry { LerpRotationEntry(key: key) }

    /// What the interface would be holding: enough of a listing to ask by.
    private static func stub() -> Community.Listing {
        Community.Listing(id: neon, kind: .collection, owner: "ada", slug: "neon-nights", title: "Neon Nights", summary: "",
                          poster: nil, builtIn: false, version: 1, updatedAt: "", counts: .init(), items: [])
    }

    /// That `body` throws `expected`, or anything when that is nil.
    private static func throwsError(_ expected: CommunityError?, _ name: String, _ check: Check,
                                    _ body: () async throws -> Void) async {
        do {
            try await body()
            check(false, "\(name) should throw")
        } catch {
            check(expected == nil || error as? CommunityError == expected, "\(name) says: \(error.localizedDescription)")
        }
    }
}
