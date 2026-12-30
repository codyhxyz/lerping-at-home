import AppKit
import os

/// The live `CommunityService`. Made without touching the network; see
/// docs/collections.md for what is asked of it when.
@MainActor
final class CommunityClient: CommunityService {
    private static let log = Logger(subsystem: LerpDefaults.productionModule, category: "community")

    private let http: CommunityHTTP
    private let account: CommunityAccount
    private let installer: CommunityInstaller
    private var opinions: CommunityOpinions!

    private var known: [Community.ListingID: Community.Counts] = [:]
    private var leftOut: [LerpCollectionID: [Community.Item]] = [:]
    /// By path and version. The session keeps no cache of its own.
    private let posters = NSCache<NSString, NSImage>()
    private var counting: [LerpCollectionID: Task<Void, Never>] = [:]

    /// `folder` holds `account.json` and `opinions.json`.
    init(http: CommunityHTTP, folder: URL, workspace: CommunityWorkspace, pause: Duration = .milliseconds(400)) {
        self.http = http
        account = CommunityAccount(file: folder.appendingPathComponent("account.json")) { try await http.createAccount() }
        installer = CommunityInstaller(http: http, workspace: workspace)
        opinions = CommunityOpinions(
            file: folder.appendingPathComponent("opinions.json"), pause: pause,
            send: { [weak self] in
                guard let self else { throw CancellationError() }
                try await send($0, of: $1)
            },
            failed: { [weak self] in self?.opinionFailed($0, $1) })
        posters.countLimit = 100
    }

    // MARK: Listings

    func listings(kind: Community.Kind, sort: Community.Sort, query: String,
                  cursor: String?) async throws -> Community.Page {
        opinions.sendUnsent()
        let page = try await http.listings(kind: kind, sort: sort, query: query, cursor: cursor)
        learn(Dictionary(uniqueKeysWithValues: page.listings.map { ($0.id, $0.counts) }))
        return page
    }

    func listing(_ id: Community.ListingID) async throws -> Community.Listing {
        let listing = try await http.listing(id)
        learn([id: listing.counts])
        return listing
    }

    /// Only Discover asks for counts and listings, so asking for either is how
    /// it is known to be open and unsent opinions get another try.
    @discardableResult
    func counts(for ids: [Community.ListingID]) async throws -> [Community.ListingID: Community.Counts] {
        opinions.sendUnsent()
        let ids = Array(Set(ids))
        var counts: [Community.ListingID: Community.Counts] = [:]
        for start in stride(from: 0, to: ids.count, by: 200) {
            counts.merge(try await http.counts(for: Array(ids[start..<min(start + 200, ids.count)]))) { _, new in new }
        }
        learn(counts)
        return counts
    }

    func knownCounts(of id: Community.ListingID) -> Community.Counts? { known[id] }

    private func learn(_ counts: [Community.ListingID: Community.Counts]) {
        let news = counts.filter { known[$0.key] != $0.value }
        known.merge(news) { _, new in new }
        if !news.isEmpty { changed(Set(news.keys)) }
    }

    private func changed(_ ids: Set<Community.ListingID>, error: Error? = nil) {
        var info: [String: Any] = [Community.changedIDs: ids]
        info[Community.changedError] = error
        NotificationCenter.default.post(name: Community.changed, object: self, userInfo: info)
    }

    func poster(for listing: Community.Listing) async throws -> NSImage? {
        guard let path = listing.poster else { return nil }
        let key = "\(path) \(listing.version)" as NSString
        if let image = posters.object(forKey: key) { return image }
        let data = try await http.poster(path)
        // Decoded off the main thread, all of it, so drawing the card does not.
        guard let picture = await Task.detached(operation: { Community.poster(from: data) }).value else {
            throw CommunityError.poster
        }
        let image = NSImage(cgImage: picture, size: NSSize(width: picture.width, height: picture.height))
        posters.setObject(image, forKey: key)
        return image
    }

    // MARK: Opinions

    func opinion(of id: Community.ListingID) -> Community.Opinion { opinions[id] }

    func setOpinion(_ opinion: Community.Opinion, of id: Community.ListingID) throws {
        try opinions.set(opinion, of: id)
        changed([id])
    }

    private func send(_ opinion: Community.Opinion, of id: Community.ListingID) async throws {
        // Taken back before the server ever heard: nothing to make an account for.
        if opinion == Community.Opinion(), try account.existing() == nil { return }
        learn([id: try await http.set(opinion, of: id, token: account.token())])
    }

    private func opinionFailed(_ id: Community.ListingID, _ error: Error) {
        Self.log.notice("opinion of \(id.description, privacy: .public) not sent: \(error.localizedDescription, privacy: .public)")
        // Offline is not a refusal. It goes the next time there is a chance.
        if !(error is URLError) { changed([id], error: error) }
    }

    // MARK: Installing

    func install(_ listing: Community.Listing, progress: @escaping @MainActor (Double) -> Void) async throws {
        let id = listing.id.path
        leftOut[id] = try await installer.install(listing.id, title: listing.title, progress: progress)
        // The install stands whether or not it could be counted.
        counting[id] = Task {
            do { learn([listing.id: try await http.countInstall(of: id, token: account.token())]) } catch {
                Self.log.notice("install of \(id.description, privacy: .public) not counted: \(error.localizedDescription, privacy: .public)")
            }
            counting[id] = nil
        }
    }

    func leftOut(of id: LerpCollectionID) -> [Community.Item] { leftOut[id] ?? [] }

    func remove(_ id: LerpCollectionID) throws { try installer.remove(id) }

    // MARK: Publishing

    func handle() async throws -> String? {
        guard let token = try account.existing() else { return nil }
        return try await http.handle(token: token)
    }

    func claimHandle(_ handle: String) async throws -> String {
        guard LerpCollectionID.isValid(handle) else { throw CommunityError.handle }
        return try await http.claim(handle, token: account.token())
    }

    /// The files are held to the rules they will be downloaded under before any
    /// of them is sent.
    func submit(_ submission: Community.Submission) async throws -> Community.ListingID {
        for (digest, text) in submission.uploads {
            guard let data = Data(base64Encoded: text), PortableReference.digest(data) == digest else {
                throw CommunityError.shader(submission.title, "has a file that does not match its digest")
            }
            if digest == submission.poster, Community.poster(from: data) == nil { throw CommunityError.poster }
            for item in submission.items where item.source == digest {
                if let problem = Community.problem(withSource: data) { throw CommunityError.shader(item.title, problem) }
            }
        }
        return try await http.submit(submission, token: account.token())
    }

    func mySubmissions() async throws -> [Community.Submitted] {
        guard let token = try account.existing() else { return [] }
        return try await http.submissions(token: token)
    }

    /// Returns when nothing is on its way to the server. For the self-test.
    func idle() async {
        await opinions.idle()
        while let task = counting.values.first { await task.value }
    }
}
