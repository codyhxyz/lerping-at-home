import AppKit

// The two sides of `--community-selftest`: a Mac in a temporary folder, and a
// platform that answers docs/collections.md's routes out of a few dictionaries.

extension CommunitySelfTest {

    // MARK: - A Mac

    @MainActor final class World {
        let platform = Platform()
        /// The real thing to talk to instead of `platform`.
        private let server: URL?
        let root: URL
        let suite: String
        let defaults: UserDefaults
        let folders: LerpShaderFolders
        var folder: URL { folders.collections[0] }
        /// `~/Library/Application Support/Lerping`.
        var support: URL { root.appendingPathComponent("Support") }

        /// What stands in for the Metal compiler, and what it was given.
        var compile: @Sendable (LerpShader) async throws -> Void = { _ in }
        var compiled: [String] = []
        var filesChanged = 0
        /// Called on either side of each change to the record.
        var onRecord: (() throws -> Void)?
        var afterRecord: () -> Void = {}
        var onForget: () -> Void = {}, afterForget: () -> Void = {}

        /// Six built-in shaders and a personal one; or, for a real server, the
        /// ones in `builtIn`.
        init(server: URL? = nil, builtIn: URL? = nil) throws {
            self.server = server
            root = FileManager.default.temporaryDirectory.appendingPathComponent("lerp-community-\(UUID().uuidString)")
            // A domain named by a path is a file at that path, so it goes when
            // the folder does.
            suite = root.appendingPathComponent("rotation").path
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            guard let defaults = UserDefaults(suiteName: suite) else { throw CocoaError(.fileNoSuchFile) }
            self.defaults = defaults
            folders = LerpShaderFolders(collections: [root.appendingPathComponent("Collections")],
                                        builtIn: [builtIn ?? root.appendingPathComponent("BuiltIn")],
                                        personal: [root.appendingPathComponent("Personal")])
            try FileManager.default.createDirectory(at: folders.personal[0], withIntermediateDirectories: true)
            guard builtIn == nil else { return }
            try add("calm", ["Day", "Night"], "Scenes")
            try add("hill", [], "Scenes")
            try add("julia", ["Red", "Blue"], "Fractals")
            try add("water", ["Calm", "Deep", "Storm"], "Simulations")
            try add("dots", [], "Patterns")
            try add("loose", [])
            try addPersonal("mine", Self.metal([]))
        }

        func tearDown() {
            platform.close()
            try? FileManager.default.removeItem(at: root)
        }

        nonisolated static func metal(_ presets: [String], _ category: String? = nil) -> String {
            ((category.map { ["// lerp-category: \($0)"] } ?? [])
                + ["// lerp-param: level float 0 10 = 0"]
                + presets.enumerated().map { "// lerp-preset: \($1) level=\($0 + 1)" }).joined(separator: "\n")
        }

        /// The second version of `sign`.
        nonisolated static let newSign = metal(["Pink", "Green", "Red", "Amber", "Blue", "Gold"])

        func add(_ name: String, _ presets: [String], _ category: String? = nil) throws {
            try FileManager.default.createDirectory(at: folders.builtIn[0], withIntermediateDirectories: true)
            try Self.metal(presets, category)
                .write(to: folders.builtIn[0].appendingPathComponent(name + ".metal"), atomically: true, encoding: .utf8)
        }

        func addPersonal(_ name: String, _ source: String) throws {
            try source.write(to: folders.personal[0].appendingPathComponent(name + ".metal"), atomically: true, encoding: .utf8)
        }

        // MARK: The service

        /// A new one is a new launch.
        func service() -> CommunityClient {
            CommunityClient(
                http: server.map { CommunityHTTP(origin: $0) }
                    ?? CommunityHTTP(origin: platform.origin, protocols: [PlatformProtocol.self]),
                folder: support,
                workspace: CommunityWorkspace(
                    folder: folder,
                    catalog: { [unowned self] in catalog },
                    installed: { [unowned self] in state.collections },
                    compile: { [unowned self] shader in
                        await note(shader)
                        try await compile(shader)
                    },
                    record: { [unowned self] id, catalog, previous in
                        try onRecord?()
                        try update { try $0.installCollection(id, catalog: catalog, replacing: previous) }
                        afterRecord()
                    },
                    forget: { [unowned self] id, catalog in
                        onForget()
                        try update { try $0.removeCollection(id, catalog: catalog) }
                        afterForget()
                    },
                    filesChanged: { [unowned self] in filesChanged += 1 }),
                pause: .milliseconds(30))
        }

        private func note(_ shader: LerpShader) { compiled.append(shader.name) }

        /// `RotationStore.update`, less the lock and the notification.
        func update<Result>(_ change: (inout LerpRotationState) throws -> Result) throws -> Result {
            let before = LerpRotation.read(defaults)
            var next = before
            let result = try change(&next)
            guard next != before else { return result }
            guard LerpRotation.persist(&next, writer: "selftest", to: defaults) else { throw RotationProfileError.notSaved }
            return result
        }

        /// One edit in the Library, through its save.
        func pick(_ edit: (inout LerpRotationSelection) -> Void) {
            let selection = LerpRotation.selection(discovered: saver.shaders.rotationEntries(), in: state)
            LerpRotation.write(selection.applying(edit), writer: "selftest", to: defaults)
        }

        // MARK: Reading

        var catalog: LerpCollectionCatalog {
            LerpCollectionCatalog(shaders: folders.shaders(), downloads: folders.downloads())
        }
        var state: LerpRotationState { LerpRotation.read(defaults) }
        var record: [String: Any]? { defaults.dictionary(forKey: LerpRotation.stateKey) }
        var field: [String: [String]]? { record?["collections"] as? [String: [String]] }

        /// What the saver would find and shuffle, from the saved property list
        /// and the disk.
        var saver: (shaders: [LerpShader], playing: [String]) {
            let state = LerpRotation.read(plist: defaults.persistentDomain(forName: suite), discovered: [])
            let shaders = folders.shaders().installed(in: state.collections)
            let entries = shaders.rotationEntries()
            let chosen = LerpRotation.enabled(discovered: entries, in: state)
            return (shaders, LerpMetalView.Config.rotation(of: chosen, from: entries).map(\.key).sorted())
        }
        var playing: [String] { saver.playing }
        var workspace: [String] { saver.shaders.map(\.name) }
        func playing(of shader: String) -> [String] { playing.filter { LerpRotationEntry(key: $0).shader == shader } }

        /// Everything under a folder, folders themselves included, by path.
        static func contents(of folder: URL) throws -> [String: Data] {
            guard FileManager.default.fileExists(atPath: folder.path) else { return [:] }
            var found: [String: Data] = [:]
            for path in try FileManager.default.subpathsOfDirectory(atPath: folder.path) {
                let url = folder.appendingPathComponent(path)
                if try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true { found[path + "/"] = Data() }
                else { found[path] = try Data(contentsOf: url) }
            }
            return found
        }

        /// The files of every download, half-finished ones included.
        var files: [String] { ((try? Self.contents(of: folder)) ?? [:]).keys.filter { !$0.hasSuffix("/") }.sorted() }
        func read(_ path: String) throws -> Data { try Data(contentsOf: folder.appendingPathComponent(path)) }
        func has(_ name: String) -> Bool { FileManager.default.fileExists(atPath: support.appendingPathComponent(name).path) }
        var saved: [String: [String: Any]]? {
            (try? Data(contentsOf: support.appendingPathComponent("opinions.json")))
                .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["opinions"] as? [String: [String: Any]]
        }

        /// All an install may change.
        struct Mac: Equatable {
            let downloads, support: [String: Data]
            let record: NSDictionary?
        }
        var mac: Mac {
            Mac(downloads: (try? Self.contents(of: folder)) ?? [:], support: (try? Self.contents(of: support)) ?? [:],
                record: record as NSDictionary?)
        }

        // MARK: Losing power

        /// The disk and the record as they stood.
        struct Crash {
            let folder: URL
            let installed: LerpInstalledCollections?
        }
        var crashes: [String: Crash] = [:]

        func crash(_ name: String) { crashes[name] = try! copy(Crash(folder: folder, installed: state.collections)) }

        func copy(_ crash: Crash) throws -> Crash {
            let there = root.appendingPathComponent("Crash-\(UUID().uuidString)")
            try FileManager.default.copyItem(at: crash.folder, to: there)
            return Crash(folder: there, installed: crash.installed)
        }

        // MARK: Publishing

        /// An item, with the text of its shader when it brings one.
        nonisolated static func item(_ shader: String, _ preset: String?, _ source: String? = nil) -> [String: Any] {
            var item: [String: Any] = ["title": [shader, preset].compactMap { $0 }.joined(separator: " "),
                                       "shader": shader, "preset": preset ?? NSNull(), "source": NSNull()]
            item["text"] = source
            return item
        }

        nonisolated static func digest(_ text: String) -> String { PortableReference.digest(Data(text.utf8)) }

        /// Puts `ada/<slug>` up, less whatever `changing` says about it.
        func publish(slug: String = "neon-nights", version: Int = 1, items: [[String: Any]] = [
            item("sign", "Pink", metal(["Pink", "Green"])), item("glow", nil, metal([])),
        ], poster: Data? = nil, changing: [String: Any] = [:]) throws {
            let items = items.map { item in
                var item = item
                if let text = item.removeValue(forKey: "text") as? String { item["source"] = platform.add(Data(text.utf8)) }
                return item
            }
            let id = "collection/ada/" + slug
            platform.listings[id] = ([
                "id": id, "kind": "collection", "owner": "ada", "slug": slug, "title": "Neon Nights", "summary": "Signs over water.",
                "poster": poster.map { "/api/v1/blobs/" + platform.add($0) } ?? NSNull(), "builtIn": false, "version": version,
                "updatedAt": "2026-12-01T00:00:00Z", "items": items,
            ] as [String: Any]).merging(changing) { $1 }
        }

        static func jpeg(width: Int, height: Int) -> Data {
            NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 3,
                             hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                .representation(using: .jpeg, properties: [:])!
        }
    }

    // MARK: - A platform

    struct Request {
        let method: String
        let url: URL
        let headers: [String: String]
        let body: Data
        var json: [String: Any]? { try? JSONSerialization.jsonObject(with: body) as? [String: Any] }
    }

    struct Answer {
        var status = 200
        var body = Data()
        var declaresLength = true
        var redirect: URL?
        var error: URLError?

        init(status: Int = 200, body: Data = Data(), declaresLength: Bool = true, redirect: URL? = nil, error: URLError? = nil) {
            self.status = status
            self.body = body
            self.declaresLength = declaresLength
            self.redirect = redirect
            self.error = error
        }
        init(status: Int = 200, json: [String: Any]) {
            self.init(status: status, body: try! JSONSerialization.data(withJSONObject: json))
        }
        static func refused(_ status: Int, _ sentence: String) -> Answer { Answer(status: status, json: ["error": sentence]) }
    }

    /// One server, at a host of its own.
    @MainActor final class Platform {
        private static var byHost: [String: Platform] = [:]
        /// Requests to anywhere there is no platform. There should be none.
        static var strays: [URL] = []

        let origin: URL
        var log: [Request] = []
        var paths: [String] { log.map { $0.method + " " + $0.url.path } }
        var bytesTaken = 0

        var listings: [String: [String: Any]] = [:]
        private var blobs: [String: Data] = [:]
        var tokens: [String] = []
        var accounts: Int { tokens.count }
        private var handle: String?
        var opinions: [String: [String: Any]] = [:]
        var installs: [String] = []
        private var submitted: [[String: Any]] = []

        var latency = 0.0
        var offline = false
        /// Answers in the platform's place, or nil to let it.
        var interfere: ((Request) -> Answer?)?

        init() {
            origin = URL(string: "https://platform-\(Self.byHost.count).example")!
            Self.byHost[origin.host!] = self
        }

        /// From here it is as if the network were gone.
        func close() { offline = true }

        func add(_ blob: Data) -> String {
            let digest = PortableReference.digest(blob)
            blobs[digest] = blob
            return digest
        }

        static func answer(_ request: Request) -> (platform: Platform, answer: Answer)? {
            guard let platform = byHost[request.url.host ?? ""] else {
                strays.append(request.url)
                return nil
            }
            platform.log.append(request)
            if platform.offline { return (platform, Answer(error: URLError(.notConnectedToInternet))) }
            return (platform, platform.interfere?(request) ?? platform.route(request))
        }

        private func counts(_ id: String) -> [String: Any] {
            ["likes": opinions[id]?["vote"] as? Int == 1 ? 1 : 0, "favorites": opinions[id]?["favorite"] as? Bool == true ? 1 : 0,
             "installs": installs.contains { "collection/" + $0 == id } ? 1 : 0]
        }

        private func listing(_ id: String) -> [String: Any]? { listings[id]?.merging(["counts": counts(id)]) { $1 } }

        private func route(_ request: Request) -> Answer {
            let path = request.url.path, route = request.method + " " + path
            func rest(_ prefix: String) -> String? { route.hasPrefix(prefix) ? String(route.dropFirst(prefix.count)) : nil }

            if route == "POST /api/v1/accounts" {
                tokens.append("token-\(tokens.count)-" + UUID().uuidString)
                return Answer(status: 201, json: ["token": tokens.last!])
            }
            if route == "GET /api/v1/listings" {
                return Answer(json: ["listings": listings.keys.sorted().map { listing($0)! }, "next": NSNull()])
            }
            if route == "POST /api/v1/listings/counts" {
                let ids = (request.json?["ids"] as? [String] ?? []).filter { listings[$0] != nil || opinions[$0] != nil }
                return Answer(json: ["counts": Dictionary(uniqueKeysWithValues: ids.map { ($0, counts($0)) })])
            }
            if let id = rest("GET /api/v1/listings/") {
                return listing(id).map { Answer(json: $0) } ?? .refused(404, "Listing not found")
            }
            if let digest = rest("GET /api/v1/blobs/") {
                return blobs[digest].map { Answer(body: $0) } ?? .refused(404, "Blob not found")
            }

            guard tokens.contains(where: { request.headers["Authorization"] == "Bearer " + $0 }) else {
                return .refused(401, "Account required")
            }
            if route == "GET /api/v1/me" { return Answer(json: ["handle": handle ?? NSNull()]) }
            if route == "PUT /api/v1/me" {
                handle = request.json?["handle"] as? String
                return Answer(json: ["handle": handle!])
            }
            if route == "GET /api/v1/me/listings" { return Answer(json: ["listings": submitted]) }
            if let id = rest("PUT /api/v1/opinions/") {
                opinions[id] = request.json
                return Answer(json: counts(id))
            }
            if let id = rest("POST /api/v1/installs/") {
                if !installs.contains(id) { installs.append(id) }
                return Answer(json: counts("collection/" + id))
            }
            if route == "POST /api/v1/listings", let input = request.json {
                let id = "\(input["kind"]!)/\(handle!)/\(input["slug"]!)"
                submitted.append(["id": id, "title": input["title"]!, "state": "pending", "reason": NSNull()])
                return Answer(status: 202, json: ["id": id, "state": "pending"])
            }
            return .refused(404, "Route not found")
        }
    }

    /// Hands URLSession's requests to `Platform`, on the main thread where it
    /// lives, and the answers back a piece at a time.
    final class PlatformProtocol: URLProtocol, @unchecked Sendable {
        // Both only on the loading thread.
        private var stopped = false
        private var steps: [() -> Void] = []

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() { stopped = true }

        override func startLoading() {
            nonisolated(unsafe) let thread = Thread.current
            let asked = Request(method: request.httpMethod ?? "GET", url: request.url!, headers: request.allHTTPHeaderFields ?? [:],
                                body: request.httpBodyStream.map(Self.read) ?? request.httpBody ?? Data())
            DispatchQueue.main.async { [self] in
                let found = MainActor.assumeIsolated { Platform.answer(asked) }
                let wait = MainActor.assumeIsolated { found?.platform.latency ?? 0 }
                DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [self] in
                    plan(found?.answer ?? Answer(error: URLError(.cannotFindHost))) { count in
                        DispatchQueue.main.async { MainActor.assumeIsolated { found?.platform.bytesTaken += count } }
                    }
                    perform(#selector(next), on: thread, with: nil, waitUntilDone: false)
                }
            }
        }

        private func plan(_ answer: Answer, took: @escaping (Int) -> Void) {
            if let error = answer.error {
                steps = [{ [self] in client?.urlProtocol(self, didFailWithError: error) }]
                return
            }
            var headers = ["Content-Type": "application/json", "Set-Cookie": "id=1; Path=/"]
            headers["Location"] = answer.redirect?.absoluteString
            if answer.declaresLength { headers["Content-Length"] = "\(answer.body.count)" }
            let response = HTTPURLResponse(url: request.url!, statusCode: answer.status, httpVersion: "HTTP/1.1", headerFields: headers)!
            if let redirect = answer.redirect {
                // As CFNetwork does it: the request as it was, at another address.
                var next = request
                next.url = redirect
                steps = [{ [self] in client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response) }]
                return
            }
            steps = [{ [self] in client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed) }]
            for start in stride(from: 0, to: answer.body.count, by: 1 << 16) {
                let piece = answer.body.dropFirst(start).prefix(1 << 16)
                steps.append { [self] in
                    client?.urlProtocol(self, didLoad: Data(piece))
                    took(piece.count)
                }
            }
            steps.append { [self] in client?.urlProtocolDidFinishLoading(self) }
        }

        @objc private func next() {
            guard !stopped, !steps.isEmpty else { return }
            steps.removeFirst()()
            // Slowly enough that a client that wants no more can say so.
            perform(#selector(next), with: nil, afterDelay: 0.0005)
        }

        private static func read(_ stream: InputStream) -> Data {
            stream.open()
            defer { stream.close() }
            var data = Data(), buffer = [UInt8](repeating: 0, count: 1 << 16)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 { data.append(contentsOf: buffer[..<count]) }
            return data
        }
    }
}
