import CryptoKit
import Foundation
import Network

/// `LerpPreview --packs-selftest`: what the app downloads for a built-in
/// collection, against a server on this Mac that can lie, stall and refuse.
/// CPU only, in a temporary folder.
enum PacksSelfTest {

    static func run() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lerp-packs-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        var failures: [String] = []
        func check(_ ok: Bool, _ what: @autoclosure () -> String) { if !ok { failures.append(what()) } }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let world = try World(root)
            // Before anything asks where packs are, or which there are.
            setenv(LerpPacks.folderVariable, root.path, 1)
            let done = DispatchSemaphore(value: 0)
            nonisolated(unsafe) var found: [String] = []
            Task.detached {
                do { found = try await everything(world) } catch { found = ["unexpected error: \(error)"] }
                done.signal()
            }
            check(done.wait(timeout: .now() + 60) == .success, "still going after a minute")
            failures += found
        } catch { check(false, "unexpected error: \(error)") }

        guard failures.isEmpty else {
            for failure in failures { FileHandle.standardError.write(Data("FAIL  packs: \(failure)\n".utf8)) }
            exit(1)
        }
        print("OK    packs: awaited collections, whole or not at all, wrong bytes, refusals, stopping and carrying on, a new version, an old screensaver's files, removal")
    }

    private static func everything(_ world: World) async throws -> [String] {
        var failures: [String] = []
        func check(_ ok: Bool, _ what: @autoclosure () -> String) { if !ok { failures.append(what()) } }
        func fails(_ what: String, _ body: () async throws -> Void) async {
            do { try await body(); failures.append(what + ": did not fail") } catch {}
        }
        let manager = FileManager.default, store = world.store, pack = world.pack, splats = LerpPacks.splats
        let folder = world.root.appendingPathComponent("splats")
        func has(_ name: String) -> Data? { try? Data(contentsOf: folder.appendingPathComponent(name)) }

        // What waits, and what does not.
        func shader(_ name: String, _ line: String, _ origin: LerpShaderOrigin = .builtIn) -> LerpShader {
            LerpShader(name: name, source: "// \(line)\n", origin: origin, url: nil)
        }
        let castle = shader("splat-castle", "lerp-data: splat:orbit:castle")
        let copy = shader("my-castle", "lerp-data: splat:orbit:castle", .personal)
        let own = shader("my-photo", "lerp-data: splat:window:my-photo", .personal)
        let water = shader("water", "lerp-description: Water.")
        let catalog = LerpCollectionCatalog(shaders: [castle, copy, own, water], shipped: [castle, water])
        check(LerpPacks.catalog == ["splats": pack], "the catalog is not the one in the folder")
        check(castle.awaitsPack && copy.awaitsPack, "a capture that is not here is not awaited")
        check(!own.awaitsPack && !water.awaitsPack, "something with no pack is awaited")
        check(catalog.awaits(splats) && !catalog.awaits(LerpPacks.simReady), "the wrong collections are awaited")
        check(!LerpInstalledCollections.everything(in: catalog).contains(splats), "everything on disk includes what is not")
        check(!LerpRotationState().hasInstalled(splats, in: catalog), "an awaited collection counts as installed")

        // Wrong bytes, and a refusal: nothing is put in place, and what was right is kept.
        world.server.say(world.castle, .wrong)
        await fails("wrong bytes") { try await store.fetch(pack, for: "splats") { _ in } }
        check(!manager.fileExists(atPath: folder.path), "a pack with wrong bytes was put in place")
        check(store.unfinished() == ["splats"], "a download that failed is forgotten")
        world.server.say(world.castle, .refuse)
        await fails("refused") { try await store.fetch(pack, for: "splats") { _ in } }

        // Stopping. The file under way is lost, the ones before it are not.
        world.server.say(world.castle, .stall)
        let stopped = Task { try await store.fetch(pack, for: "splats") { _ in } }
        try await Task.sleep(for: .milliseconds(300))
        stopped.cancel()
        await fails("stopped") { try await stopped.value }
        check(store.unfinished() == ["splats"] && catalog.awaits(splats), "stopping left the wrong thing")

        // Carrying on.
        world.server.say(world.castle, .truth)
        world.server.forget()
        let progress = Progress()
        try await store.fetch(pack, for: "splats") { progress.add($0) }
        check(world.server.asked == [world.castle.sha256], "carrying on asked for \(world.server.asked.count) files")
        check(progress.seen == progress.seen.sorted() && progress.seen.last == 1, "progress went \(progress.seen)")
        check(progress.seen.first.map { $0 > 0 } == true, "what was here already does not count")
        check(has("castle.lsplat") == world.bytes[world.castle.sha256] && has("bonsai.lsplat") != nil, "the captures are not here")
        check(has("castle.path.json") == Data("{}".utf8), "the archive was not unpacked")
        check(store.unfinished().isEmpty, "a finished download is still wanted")
        check(!castle.awaitsPack && !catalog.awaits(splats) && LerpPacks.isCurrent(splats), "a pack that is here is awaited")
        check(LerpInstalledCollections.everything(in: catalog).contains(splats), "everything on disk leaves out what is")

        // Only a file of the pack itself is trusted with a capture's full size.
        check(LerpPacks.vouches(for: folder.appendingPathComponent("castle.lsplat")), "a pack's capture is not trusted")
        let elsewhere = world.root.appendingPathComponent("elsewhere.lsplat")
        try Data("x".utf8).write(to: elsewhere)
        try manager.createSymbolicLink(at: folder.appendingPathComponent("link.lsplat"), withDestinationURL: elsewhere)
        check(!LerpPacks.vouches(for: folder.appendingPathComponent("link.lsplat")), "a link out of a pack is trusted")
        check(!LerpPacks.vouches(for: elsewhere), "a file beside a pack is trusted")

        // A new version fetches what changed, and takes the place of the old one.
        world.server.forget()
        let newer = LerpPack(files: [world.castle, world.newBonsai] + pack.files.filter { $0.unpacked != nil })
        try await store.fetch(newer, for: "splats") { _ in }
        check(!world.server.asked.contains(world.castle.sha256), "a capture that did not change was fetched again")
        check(has("bonsai.lsplat") == world.bytes[world.newBonsai.sha256], "the old capture stayed")
        check(has("link.lsplat") == nil, "the old folder was added to")
        check(!LerpPacks.isCurrent(splats), "a pack the app does not name is current")

        try store.remove("splats")
        check(castle.awaitsPack && catalog.awaits(splats), "a removed pack is still here")

        // What an older screensaver carried.
        let carried = world.root.appendingPathComponent("older/Splats")
        try manager.createDirectory(at: carried, withIntermediateDirectories: true)
        for file in pack.files where file.unpacked == nil {
            try world.bytes[file.sha256]!.write(to: carried.appendingPathComponent(file.name))
        }
        try store.adopt(pack, for: "splats", from: carried)
        check(catalog.awaits(splats), "a pack with a file missing was taken over")
        try Data("{}".utf8).write(to: carried.appendingPathComponent("castle.path.json"))
        try store.adopt(pack, for: "splats", from: carried)
        check(!catalog.awaits(splats) && LerpPacks.isCurrent(splats), "an older screensaver's captures were not taken over")
        check(manager.fileExists(atPath: carried.appendingPathComponent("castle.lsplat").path), "they were moved, not copied")
        try store.remove("splats")
        try Data("other".utf8).write(to: carried.appendingPathComponent("castle.lsplat"))
        try store.adopt(pack, for: "splats", from: carried)
        check(catalog.awaits(splats) && store.unfinished().isEmpty, "another version's captures were taken over")
        return failures
    }

    private final class Progress: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [Double] = []
        var seen: [Double] { lock.withLock { all } }
        func add(_ value: Double) { lock.withLock { all.append(value) } }
    }

    /// Two captures and an archive, and the server that has them.
    private final class World: @unchecked Sendable {
        let root: URL, server: Server, store: LerpPackStore, pack: LerpPack
        let castle: LerpPack.File, newBonsai: LerpPack.File
        let bytes: [String: Data]

        init(_ root: URL) throws {
            self.root = root
            var bytes: [String: Data] = [:]
            func file(_ name: String, _ data: Data, unpacked: Int? = nil) -> LerpPack.File {
                let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                bytes[digest] = data
                return LerpPack.File(name: name, sha256: digest, bytes: data.count, unpacked: unpacked)
            }
            let paths = root.appendingPathComponent("paths")
            try FileManager.default.createDirectory(at: paths, withIntermediateDirectories: true)
            try Data("{}".utf8).write(to: paths.appendingPathComponent("castle.path.json"))
            let archive = root.appendingPathComponent("paths.tar"), tar = Process()
            tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            tar.arguments = ["-cf", archive.path, "-C", paths.path, "castle.path.json"]
            try tar.run()
            tar.waitUntilExit()

            castle = file("castle.lsplat", Data(repeating: 7, count: 3 << 20))
            newBonsai = file("bonsai.lsplat", Data("a newer bonsai".utf8))
            pack = LerpPack(files: [file("bonsai.lsplat", Data("bonsai".utf8)),
                                    file("paths.tar", try Data(contentsOf: archive), unpacked: 2), castle])
            self.bytes = bytes
            try JSONEncoder().encode(["splats": pack]).write(to: root.appendingPathComponent(LerpPacks.catalogFile))
            server = try Server(bytes)
            store = LerpPackStore(root: root, origin: server.origin)
        }
    }

    private final class Server: @unchecked Sendable {
        enum Answer { case truth, wrong, refuse, stall }
        private let listener: NWListener, queue = DispatchQueue(label: "packs-selftest")
        private let files: [String: Data]
        private var answers: [String: Answer] = [:], log: [String] = []
        var asked: [String] { queue.sync { log } }
        var origin: URL { URL(string: "http://127.0.0.1:\(listener.port!.rawValue)")! }

        init(_ files: [String: Data]) throws {
            self.files = files
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            listener = try NWListener(using: parameters)
            let ready = DispatchSemaphore(value: 0)
            listener.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
            listener.newConnectionHandler = { [self] in $0.start(queue: queue); answer($0) }
            listener.start(queue: queue)
            guard ready.wait(timeout: .now() + 5) == .success else { throw URLError(.cannotConnectToHost) }
        }

        func say(_ file: LerpPack.File, _ answer: Answer) { queue.sync { answers[file.sha256] = answer } }
        func forget() { queue.sync { log = [] } }

        private func answer(_ connection: NWConnection) {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [self] data, _, _, _ in
                let path = String(decoding: data ?? Data(), as: UTF8.self).split(separator: " ").dropFirst().first ?? ""
                let name = path.split(separator: "/").last.map(String.init) ?? ""
                let digest = String(name.prefix { $0 != "." })
                log.append(digest)
                guard path.hasPrefix("/release/"), var body = files[digest], answers[digest] != .refuse else {
                    return send(connection, "404 Not Found", Data(), of: 0)
                }
                let size = body.count
                switch answers[digest] {
                case .wrong: body[body.count - 1] ^= 1
                case .stall: body = body.prefix(size / 2)
                default: break
                }
                send(connection, "200 OK", body, of: size)
            }
        }

        private func send(_ connection: NWConnection, _ status: String, _ body: Data, of size: Int) {
            let head = Data("HTTP/1.1 \(status)\r\nContent-Length: \(size)\r\nConnection: close\r\n\r\n".utf8)
            connection.send(content: head + body, completion: .contentProcessed { _ in
                if body.count == size { connection.send(content: nil, isComplete: true, completion: .contentProcessed { _ in connection.cancel() }) }
            })
        }
    }
}
