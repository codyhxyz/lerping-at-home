import CryptoKit
import Foundation

/// Puts packs on this Mac and takes them off it.
///
/// A pack is gathered in `.incoming/<slug>`, each file under its digest, and is
/// moved into place whole. That folder is the note that a download is wanted: a
/// launch that finds one carries on, with every finished file kept.
struct LerpPackStore: Sendable {
    enum Problem: LocalizedError {
        case refused(Int), wrong(String), full(needed: Int)
        var errorDescription: String? {
            switch self {
            case .refused(let status): "The server answered \(status)."
            case .wrong: "What arrived is not what was asked for."
            case .full(let needed): "\(Int64(needed).formatted(.byteCount(style: .file))) of free space is needed."
            }
        }
    }

    let root: URL
    let origin: URL

    static let live = LerpPackStore(root: LerpPacks.directories().last!,
                                    origin: URL(string: "https://lerping.codyh.xyz")!)

    private func incoming(_ slug: String) -> URL { root.appendingPathComponent(".incoming").appendingPathComponent(slug) }

    /// The collections whose download was under way when the app last quit.
    func unfinished() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(".incoming").path)) ?? []).sorted()
    }

    /// Fetches what is missing. `progress` is told how much is here, of 1.
    func fetch(_ pack: LerpPack, for slug: String, progress: @escaping @Sendable (Double) -> Void) async throws {
        let manager = FileManager.default
        let folder = root.appendingPathComponent(slug), parts = incoming(slug)
        try manager.createDirectory(at: parts, withIntermediateDirectories: true)
        // A file the last version of the pack had too is not fetched again.
        for file in LerpPacks.files(in: folder) where pack.files.contains(file) && !file.isArchive {
            let part = parts.appendingPathComponent(file.sha256)
            if !manager.fileExists(atPath: part.path) { try manager.copyItem(at: folder.appendingPathComponent(file.name), to: part) }
        }
        var missing: [LerpPack.File] = []
        for file in pack.files where try !Self.matches(parts.appendingPathComponent(file.sha256), file) { missing.append(file) }

        // An archive is on the disk twice until it is unpacked.
        let needed = missing.reduce(0) { $0 + $1.bytes } + pack.files.compactMap(\.unpacked).reduce(0, +)
        let free = try root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage ?? .max
        guard free > Int64(needed) else { throw Problem.full(needed: needed) }

        let total = Double(pack.bytes), meter = Meter(done: pack.bytes - missing.reduce(0) { $0 + $1.bytes }) { progress(Double($0) / total) }
        for file in missing {
            try await download(file, to: parts.appendingPathComponent(file.sha256), meter)
        }
        try Task.checkCancellation()

        let made = parts.appendingPathComponent("made")
        try? manager.removeItem(at: made)
        try manager.createDirectory(at: made, withIntermediateDirectories: true)
        for file in pack.files {
            let part = parts.appendingPathComponent(file.sha256)
            if file.isArchive { try Self.unpack(part, into: made) }
            else { try manager.moveItem(at: part, to: made.appendingPathComponent(file.name)) }
        }
        try JSONEncoder().encode(pack.files).write(to: made.appendingPathComponent(LerpPacks.manifestFile))
        if manager.fileExists(atPath: folder.path) { _ = try manager.replaceItemAt(folder, withItemAt: made) }
        else { try manager.moveItem(at: made, to: folder) }
        try manager.removeItem(at: parts)
        LerpPacks.changed()
    }

    /// Takes a pack from an older version of the screensaver, which carried it.
    /// Without effect unless every file is what would have been fetched.
    func adopt(_ pack: LerpPack, for slug: String, from old: URL) throws {
        let manager = FileManager.default, folder = root.appendingPathComponent(slug)
        guard !manager.fileExists(atPath: folder.path) else { return }
        let single = pack.files.filter { !$0.isArchive }
        guard try single.allSatisfy({ try Self.matches(old.appendingPathComponent($0.name), $0) }) else { return }
        // What came out of an archive is known by how much there is of it.
        let names = Set(single.map(\.name))
        let rest = (manager.enumerator(at: old, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey])?.allObjects as? [URL] ?? [])
            .filter { !names.contains($0.lastPathComponent) && !$0.lastPathComponent.hasPrefix(".") }
        let bytes = try rest.reduce(0) { $0 + (try $1.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) }
        guard bytes == pack.files.compactMap(\.unpacked).reduce(0, +) else { return }
        try manager.createDirectory(at: incoming(slug), withIntermediateDirectories: true)
        let made = incoming(slug).appendingPathComponent("made")
        try manager.copyItem(at: old, to: made)
        try JSONEncoder().encode(pack.files).write(to: made.appendingPathComponent(LerpPacks.manifestFile))
        try manager.moveItem(at: made, to: folder)
        try abandon(slug)
        LerpPacks.changed()
    }

    /// The download is no longer wanted.
    func abandon(_ slug: String) throws {
        if FileManager.default.fileExists(atPath: incoming(slug).path) { try FileManager.default.removeItem(at: incoming(slug)) }
    }

    func remove(_ slug: String) throws {
        let folder = root.appendingPathComponent(slug)
        if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
        LerpPacks.changed()
    }

    // MARK: One file

    private func download(_ file: LerpPack.File, to part: URL, _ meter: Meter) async throws {
        let url = origin.appendingPathComponent("release/\(file.sha256).\((file.name as NSString).pathExtension)")
        var request = URLRequest(url: url, timeoutInterval: 60)
        request.setValue("Lerping", forHTTPHeaderField: "User-Agent")
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        let before = meter.done
        let (arrived, response) = try await Self.session.download(for: request, delegate: Watch { meter.report(before + Int($0)) })
        defer { try? FileManager.default.removeItem(at: arrived) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Problem.refused(status) }
        guard try Self.matches(arrived, file) else { throw Problem.wrong(file.name) }
        try? FileManager.default.removeItem(at: part)
        try FileManager.default.moveItem(at: arrived, to: part)
        meter.done = before + file.bytes
        meter.report(meter.done)
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.waitsForConnectivity = true
        config.timeoutIntervalForResource = 6 * 3600
        return URLSession(configuration: config)
    }()

    static func matches(_ url: URL, _ file: LerpPack.File) throws -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256(), size = 0
        while let part = try autoreleasepool(invoking: { try handle.read(upToCount: 4 << 20) }), !part.isEmpty {
            hash.update(data: part)
            size += part.count
        }
        return size == file.bytes && hash.finalize().map { String(format: "%02x", $0) }.joined() == file.sha256
    }

    private static func unpack(_ archive: URL, into folder: URL) throws {
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-xf", archive.path, "-C", folder.path]
        try tar.run()
        tar.waitUntilExit()
        guard tar.terminationStatus == 0 else { throw Problem.wrong(archive.lastPathComponent) }
    }

    private final class Meter: @unchecked Sendable {
        var done: Int
        let report: (Int) -> Void
        init(done: Int, report: @escaping (Int) -> Void) {
            self.done = done
            self.report = report
            report(done)
        }
    }

    private final class Watch: NSObject, URLSessionDownloadDelegate {
        private let written: @Sendable (Int64) -> Void
        private var watching: NSKeyValueObservation?
        init(_ written: @escaping @Sendable (Int64) -> Void) { self.written = written }
        // `download(for:delegate:)` keeps the byte counts to itself, and the task's own count is what tells.
        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
            watching = task.observe(\.countOfBytesReceived) { [written] task, _ in written(task.countOfBytesReceived) }
        }
        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
    }
}
