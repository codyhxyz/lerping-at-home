import Foundation

/// `opinions.json`: what the user thinks of each listing, and whether the
/// server has heard. The file is the truth and works offline; sending is a
/// copy of it that catches up.
@MainActor
final class CommunityOpinions {
    private struct Entry: Codable, Equatable {
        var vote: Community.Opinion.Vote
        var favorite: Bool
        var sent: Bool

        var opinion: Community.Opinion { Community.Opinion(vote: vote, favorite: favorite) }
    }
    private struct Saved: Codable { var opinions: [String: Entry] }

    typealias Send = @MainActor (Community.Opinion, Community.ListingID) async throws -> Void

    private let file: URL
    /// How long an opinion rests before it goes, so that a few quick clicks are
    /// one request.
    private let pause: Duration
    private let send: Send
    private let failed: @MainActor (Community.ListingID, Error) -> Void

    private var entries: [Community.ListingID: Entry] = [:]
    /// Why the file could not be read. It is then left as it is.
    private var unreadable: Error?
    /// One sender for each listing, so its requests cannot overtake each other.
    private var sending: [Community.ListingID: Task<Void, Never>] = [:]

    init(file: URL, pause: Duration, send: @escaping Send,
         failed: @escaping @MainActor (Community.ListingID, Error) -> Void) {
        self.file = file
        self.pause = pause
        self.send = send
        self.failed = failed
        do {
            guard let data = try CommunityFiles.read(file) else { return }
            for (key, entry) in try JSONDecoder().decode(Saved.self, from: data).opinions {
                guard let id = Community.ListingID(key) else { throw CommunityError.file(file.lastPathComponent) }
                entries[id] = entry
            }
        } catch {
            entries = [:]
            unreadable = CommunityError.file(file.lastPathComponent)
        }
    }

    subscript(id: Community.ListingID) -> Community.Opinion { entries[id]?.opinion ?? Community.Opinion() }

    var favorites: [Community.ListingID] { entries.filter(\.value.favorite).map(\.key) }

    var unsent: Set<Community.ListingID> { Set(entries.filter { !$0.value.sent }.keys) }

    func set(_ opinion: Community.Opinion, of id: Community.ListingID) throws {
        if let unreadable { throw unreadable }
        guard opinion != self[id] else { return }
        try save(entries.merging([id: Entry(vote: opinion.vote, favorite: opinion.favorite, sent: false)]) { _, new in new })
        sendUnsent()
    }

    private func save(_ next: [Community.ListingID: Entry]) throws {
        let saved = Saved(opinions: Dictionary(uniqueKeysWithValues: next.map { ($0.key.description, $0.value) }))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try CommunityFiles.write(encoder.encode(saved), to: file)
        entries = next
    }

    // MARK: Sending

    func sendUnsent() {
        for id in unsent where sending[id] == nil {
            sending[id] = Task {
                await deliver(id)
                sending[id] = nil
            }
        }
    }

    /// Until the server has the opinion as it now stands, or will not take it.
    private func deliver(_ id: Community.ListingID) async {
        while entries[id]?.sent == false {
            try? await Task.sleep(for: pause)
            let opinion = self[id]
            do {
                try await send(opinion, id)
                // Changed while it was on its way: that one goes next.
                guard self[id] == opinion else { continue }
                var next = entries
                // No opinion is what the server says of a listing by itself.
                next[id] = opinion == Community.Opinion() ? nil
                    : Entry(vote: opinion.vote, favorite: opinion.favorite, sent: true)
                try save(next)
            } catch {
                guard self[id] == opinion else { continue }
                return failed(id, error)
            }
        }
    }

    /// Returns when nothing is on its way. For the self-test.
    func idle() async {
        while let task = sending.values.first { await task.value }
    }
}
