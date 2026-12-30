import Foundation

/// The two small files of the user's own next to the shaders, written whole or
/// not at all and readable by nobody else.
enum CommunityFiles {
    /// The bytes, or nil when there is no such file. Any other trouble throws:
    /// a file that is there and unreadable must not be taken for a new Mac's.
    static func read(_ file: URL) throws -> Data? {
        do { return try Data(contentsOf: file) } catch CocoaError.fileReadNoSuchFile { return nil }
    }

    static func write(_ data: Data, to file: URL) throws {
        let folder = file.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let draft = folder.appendingPathComponent(".\(file.lastPathComponent).\(UUID().uuidString)")
        // Private from the moment it exists, rather than after a chmod.
        let descriptor = open(draft.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        do {
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
            guard rename(draft.path, file.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            unlink(draft.path)
            throw error
        }
    }
}

/// `account.json`: a random token, and all the server knows the user by. Made
/// the first time something has to be sent as somebody.
@MainActor
final class CommunityAccount {
    private struct Saved: Codable { let token: String }

    private let file: URL
    private let create: @Sendable () async throws -> String
    private var creating: Task<String, Error>?

    init(file: URL, create: @escaping @Sendable () async throws -> String) {
        self.file = file
        self.create = create
    }

    /// The token, or nil before there is an account.
    func existing() throws -> String? {
        guard let data = try CommunityFiles.read(file) else { return nil }
        // Not replaced by a new one: a handle may hang on it.
        guard let saved = try? JSONDecoder().decode(Saved.self, from: data) else {
            throw CommunityError.file(file.lastPathComponent)
        }
        return saved.token
    }

    /// The token, asking for an account first when there is none. Callers that
    /// arrive meanwhile get the same one. It is a task of its own so that a
    /// caller who gives up does not lose a token the server has handed out.
    func token() async throws -> String {
        if let creating { return try await creating.value }
        if let token = try existing() { return token }
        let task = Task { [create, file] in
            let token = try await create()
            try CommunityFiles.write(JSONEncoder().encode(Saved(token: token)), to: file)
            return token
        }
        creating = task
        defer { creating = nil }
        return try await task.value
    }
}
