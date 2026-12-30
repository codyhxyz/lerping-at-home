import AppKit

/// The service of a build that has none. It has no listings and no opinions,
/// and says so to whoever asks for one. Everything on this Mac works without it.
@MainActor
final class CommunityAbsent: CommunityService {
    private struct Absent: LocalizedError {
        var errorDescription: String? { "This version has no community." }
    }

    func listings(kind: Community.Kind, sort: Community.Sort, query: String,
                  cursor: String?) async throws -> Community.Page { throw Absent() }
    func listing(_ id: Community.ListingID) async throws -> Community.Listing { throw Absent() }
    @discardableResult
    func counts(for ids: [Community.ListingID]) async throws -> [Community.ListingID: Community.Counts] { throw Absent() }
    func knownCounts(of id: Community.ListingID) -> Community.Counts? { nil }
    func poster(for listing: Community.Listing) async throws -> NSImage? { throw Absent() }
    func opinion(of id: Community.ListingID) -> Community.Opinion { Community.Opinion() }
    func favorites(_ kind: Community.Kind) -> [Community.ListingID] { [] }
    func setOpinion(_ opinion: Community.Opinion, of id: Community.ListingID) throws { throw Absent() }
    func install(_ listing: Community.Listing, progress: @escaping @MainActor (Double) -> Void) async throws { throw Absent() }
    func remove(_ id: LerpCollectionID) throws { throw Absent() }
    func handle() async throws -> String? { throw Absent() }
    func claimHandle(_ handle: String) async throws -> String { throw Absent() }
    func submit(_ submission: Community.Submission) async throws -> Community.ListingID { throw Absent() }
    func mySubmissions() async throws -> [Community.Submitted] { throw Absent() }
}
