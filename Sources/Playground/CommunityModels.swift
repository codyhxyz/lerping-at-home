import AppKit

/// The platform's JSON, as docs/collections.md spells it, and the service the
/// interface talks to. Names inside are the contract's.
enum Community {

    enum Kind: String, Codable, Sendable { case collection, screensaver }

    /// `collection/ada/neon-nights`: what is voted on. The path alone is what a
    /// download is known by on this Mac, so no two of one owner's share it.
    struct ListingID: Hashable, Codable, Sendable, CustomStringConvertible {
        let kind: Kind
        /// `owner/slug`, without the kind.
        let path: LerpCollectionID

        init(_ kind: Kind, _ path: LerpCollectionID) {
            self.kind = kind
            self.path = path
        }

        /// The listing of a built-in screensaver.
        init?(builtIn shader: LerpShader) {
            guard shader.isBuiltIn,
                  let path = LerpCollectionID(owner: LerpCollectionID.builtInOwner, slug: shader.name) else { return nil }
            self.init(.screensaver, path)
        }

        init?(_ text: String) {
            let parts = text.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, let kind = Kind(rawValue: String(parts[0])),
                  let path = LerpCollectionID(String(parts[1])) else { return nil }
            self.init(kind, path)
        }

        var description: String { kind.rawValue + "/" + path.description }

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            guard let id = ListingID(try container.decode(String.self)) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "not a listing id")
            }
            self = id
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(description)
        }
    }

    struct Counts: Codable, Hashable, Sendable {
        var likes = 0
        var favorites = 0
        var installs = 0
    }

    struct Item: Codable, Hashable, Sendable {
        var title: String
        /// For a community shader, its short name.
        var shader: String
        /// A preset, nil for the declared defaults, or `*` for every look.
        var preset: String?
        /// Nil for a built-in shader, otherwise the SHA-256 of its `.metal`.
        var source: String?

        /// The nulls are written out: the contract has every key present.
        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(title, forKey: .title)
            try container.encode(shader, forKey: .shader)
            try container.encode(preset, forKey: .preset)
            try container.encode(source, forKey: .source)
        }
    }

    struct Listing: Codable, Hashable, Identifiable, Sendable {
        var id: ListingID
        var kind: Kind
        var owner: String
        var slug: String
        var title: String
        var summary: String
        /// A path on the platform's origin.
        var poster: String?
        var builtIn: Bool
        var version: Int
        /// ISO 8601.
        var updatedAt: String
        var counts: Counts
        var items: [Item]

        /// The same thing as the rest of the app knows collections, with the
        /// names its shaders have, or would have, on this Mac.
        var collection: LerpCollection? {
            let items = items.map {
                LerpCollectionItem(title: $0.title, shader: $0.shader, preset: $0.preset, source: $0.source, in: id.path)
            }
            guard let cover = items.first?.look else { return nil }
            return LerpCollection(id: id.path, title: title, summary: summary, author: owner, cover: cover, items: items)
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(id, forKey: .id)
            try container.encode(kind, forKey: .kind)
            try container.encode(owner, forKey: .owner)
            try container.encode(slug, forKey: .slug)
            try container.encode(title, forKey: .title)
            try container.encode(summary, forKey: .summary)
            try container.encode(poster, forKey: .poster)
            try container.encode(builtIn, forKey: .builtIn)
            try container.encode(version, forKey: .version)
            try container.encode(updatedAt, forKey: .updatedAt)
            try container.encode(counts, forKey: .counts)
            try container.encode(items, forKey: .items)
        }
    }

    struct Submission: Codable, Hashable, Sendable {
        var kind: Kind
        var slug: String
        var title: String
        var summary: String
        /// SPDX, or nil when everything in it ships with the app.
        var license: String?
        var items: [Item]
        /// The key in `uploads` of the poster JPEG.
        var poster: String?
        /// File bytes in base 64, by the SHA-256 of the bytes in hex.
        var uploads: [String: String]

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(kind, forKey: .kind)
            try container.encode(slug, forKey: .slug)
            try container.encode(title, forKey: .title)
            try container.encode(summary, forKey: .summary)
            try container.encode(license, forKey: .license)
            try container.encode(items, forKey: .items)
            try container.encode(poster, forKey: .poster)
            try container.encode(uploads, forKey: .uploads)
        }
    }

    /// One of the user's own, from `GET /api/v1/me/listings`.
    struct Submitted: Codable, Hashable, Identifiable, Sendable {
        enum State: String, Codable, Sendable { case pending, approved, rejected }
        var id: ListingID
        var title: String
        var state: State
        var reason: String?
        /// A version of it is on show, whatever became of the newest.
        var live: Bool
    }

    struct Page: Codable, Hashable, Sendable {
        var listings: [Listing]
        /// Pass back as `cursor` for the next page; nil at the end.
        var next: String?
    }

    enum Sort: String, Sendable { case top, new }

    /// The user's own word on a listing.
    struct Opinion: Codable, Hashable, Sendable {
        enum Vote: Int, Codable, Sendable { case dislike = -1, none, like }
        var vote: Vote = .none
        var favorite = false
    }

    /// Posted on the main thread when an opinion or a count changed, by the user
    /// or because the server answered. `object` is the `CommunityService`;
    /// `userInfo[changedIDs]` is the `Set<ListingID>` it happened to.
    static let changed = Notification.Name("LerpCommunityChanged")
    static let changedIDs = "ids"
    /// And `userInfo[changedError]` is the `Error` when an opinion was refused.
    /// It is still the user's opinion, and still unsent. Being offline is not one.
    static let changedError = "error"
}

/// Community listings, opinions and publishing, as the interface sees them.
///
/// Every `async` call may go to the network and throws an error whose
/// `localizedDescription` can be shown as it is. Making a service fetches
/// nothing.
@MainActor
protocol CommunityService: AnyObject {

    // MARK: Listings

    /// Approved community listings, a page at a time.
    func listings(kind: Community.Kind, sort: Community.Sort, query: String,
                  cursor: String?) async throws -> Community.Page
    func listing(_ id: Community.ListingID) async throws -> Community.Listing
    /// Counts for up to any number of ids, built-in ones included. Remembered
    /// for `knownCounts`.
    @discardableResult
    func counts(for ids: [Community.ListingID]) async throws -> [Community.ListingID: Community.Counts]
    /// The last counts the server gave; nil, and drawn blank, without any.
    func knownCounts(of id: Community.ListingID) -> Community.Counts?
    /// The image a listing supplies, or nil when it has none and the still of
    /// its cover look is the poster.
    func poster(for listing: Community.Listing) async throws -> NSImage?

    // MARK: Opinions

    /// Kept on this Mac, so there is always an answer.
    func opinion(of id: Community.ListingID) -> Community.Opinion
    /// Everything of a kind the user has favorited, built in or not, in any
    /// order. From this Mac: it is what Discover's Favorites lists.
    func favorites(_ kind: Community.Kind) -> [Community.ListingID]
    /// Saved here before it returns, and sent afterwards. Throws only when it
    /// could not be saved. Posts `Community.changed` now, and again with the
    /// new counts once the server has it.
    func setOpinion(_ opinion: Community.Opinion, of id: Community.ListingID) throws
    /// Another try for the opinions the server has not heard. Discover opened.
    /// With none waiting, nothing is asked for.
    func sendOpinions()

    // MARK: Installing

    /// Downloads, verifies and compiles a community listing, then puts it in the
    /// workspace and the rotation: a screensaver as a collection of one.
    /// `progress` runs from 0 to 1. On any failure nothing is installed.
    func install(_ listing: Community.Listing, progress: @escaping @MainActor (Double) -> Void) async throws
    /// What the last install of this collection left out, because this app has
    /// no such built-in screensaver or preset.
    func leftOut(of id: LerpCollectionID) -> [Community.Item]
    /// Takes a downloaded collection out of the rotation and deletes its files.
    func remove(_ id: LerpCollectionID) throws

    // MARK: Publishing

    /// The user's handle, or nil before one is claimed. Never makes an account.
    func handle() async throws -> String?
    /// Claims a handle for good and returns it.
    func claimHandle(_ handle: String) async throws -> String
    /// Sends a listing for review and returns its id.
    func submit(_ submission: Community.Submission) async throws -> Community.ListingID
    func mySubmissions() async throws -> [Community.Submitted]
}
