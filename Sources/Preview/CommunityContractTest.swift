import AppKit
import ImageIO

/// `LerpPreview --community-contract-test ORIGIN`: the app's client against the
/// platform's own Worker, over HTTP. CPU only. `make community-test` runs it.
///
/// ORIGIN is `platform/test/serve.mjs`, whose database holds what
/// `--collections-json` printed and nothing else. Everyone here is the client the
/// playground uses, on a Mac in a temporary folder with the app's real shaders;
/// only the Metal compiler is stood in for. Reviewing is
/// `platform/scripts/review.mjs`, run as the reviewer runs it.
///
/// The two sides hold a submission to the same rules in two languages. `rules`
/// puts one table to both, because a listing that the Worker takes and the client
/// cannot read costs everyone the page it is on.
@MainActor
final class CommunityContractTest {
    private typealias World = CommunitySelfTest.World
    private typealias ID = Community.ListingID

    private struct Person {
        let mac: World
        let app: CommunityClient
    }

    static func run(_ args: [String]) {
        guard let origin = PreviewMain.flagValue(args, "--community-contract-test").flatMap(URL.init(string:)),
              origin.scheme == "http", ["127.0.0.1", "localhost"].contains(origin.host) else {
            PreviewMain.fail("--community-contract-test needs a server on this Mac: use make community-test")
        }
        guard let shaders = ShaderLocations.repoShaderDirectory() else { PreviewMain.fail("no Sources/Shaders here") }
        guard let admin = ProcessInfo.processInfo.environment["LERP_ADMIN_TOKEN"] else {
            PreviewMain.fail("--community-contract-test needs the server's LERP_ADMIN_TOKEN: use make community-test")
        }
        CommunitySelfTest.finish("community contract") {
            let test = CommunityContractTest(origin: origin, shaders: shaders, admin: admin)
            do {
                defer { test.macs.forEach { $0.tearDown() } }
                try await test.runAll()
            } catch { test.failures.append("\(test.part): unexpected error: \(error)") }
            guard test.failures.isEmpty else {
                for failure in test.failures { FileHandle.standardError.write(Data(("FAIL  " + failure + "\n").utf8)) }
                PreviewMain.fail("community contract: \(test.failures.count) check\(test.failures.count == 1 ? "" : "s") failed")
            }
            print("OK    community contract: \(test.checks) checks of the client against the Worker — counts and listings of "
                  + "every built-in, opinions, handles, submissions unseen until review.mjs approves them, pages, "
                  + "installs, updates, screensavers, paging and search, one set of rules on both sides, revocation")
        }
    }

    private let origin: URL
    private let shaders: URL
    private let admin: String
    private let http: CommunityHTTP
    private var macs: [World] = []
    private var failures: [String] = []
    private var checks = 0
    private var part = ""

    private init(origin: URL, shaders: URL, admin: String) {
        self.origin = origin
        self.shaders = shaders
        self.admin = admin
        http = CommunityHTTP(origin: origin)
    }

    private func check(_ ok: Bool, _ what: @autoclosure () -> String) {
        checks += 1
        if !ok { failures.append(part + ": " + what()) }
    }

    private func runAll() async throws {
        let ada = try person(), bea = try person(), cyd = try person()
        part = "built in"
        try await builtIn(ada)
        part = "opinions"
        try await opinions(ada, bea)
        part = "handles"
        try await handles(ada, bea, cyd)
        part = "publishing"
        let sent = try await publishing(ada, bea)
        part = "review"
        let listing = try await review(sent, ada, bea)
        part = "installing"
        try await installing(listing, bea)
        part = "updating"
        try await updating(listing, ada, bea)
        part = "screensaver"
        try await screensaver(ada, bea)
        part = "browsing"
        try await browsing(ada, bea, cyd)
        part = "rules"
        try await rules(ada)
        part = "revoking"
        try await revoking(ada, bea)
    }

    // MARK: - The parts

    /// What `--collections-json` says and what the app knows, by way of the seed.
    private func builtIn(_ ada: Person) async throws {
        let catalog = ada.mac.catalog
        let collections = catalog.collections.map { ID(.collection, $0.id) }
        let screensavers = catalog.shaders.compactMap(ID.init(builtIn:))
        let all = collections + screensavers
        check(collections.count == 9 && screensavers.count > 100, "the app's own: \(collections.count), \(screensavers.count)")

        let nobody = (100..<200).map { ID(.screensaver, LerpCollectionID("lerping/nothing-\($0)")!) }
        let counts = try await ada.app.counts(for: all + nobody)
        check(Set(counts.keys) == Set(all), "counts for all of it, and for nothing else: "
              + "\(Set(counts.keys).symmetricDifference(all).map(\.description).sorted())")
        check(counts.values.allSatisfy { $0 == Community.Counts() }, "nobody has voted")
        await refused([400], "201 ids in one request") {
            _ = try await self.http.counts(for: (100..<301).map { ID(.screensaver, LerpCollectionID("lerping/nothing-\($0)")!) })
        }

        for collection in catalog.collections {
            let listing = try await ada.app.listing(ID(.collection, collection.id))
            check(listing.builtIn && listing.title == collection.title && listing.summary == collection.summary,
                  "\(collection.id) has its own words: \(listing.title), \(listing.summary)")
            check(listing.collection?.items == collection.items, "\(collection.id) has what the app has in it")
        }
        for shader in catalog.shaders {
            let listing = try await ada.app.listing(ID(builtIn: shader)!)
            check(listing.title == shader.cardTitle && listing.items.map(\.shader) == [shader.name]
                  && listing.items[0].preset == "*" && listing.items[0].source == nil, "\(shader.name) is a listing of all of it")
        }
        for kind in [Community.Kind.collection, .screensaver] {
            let page = try await ada.app.listings(kind: kind, sort: .top, query: "", cursor: nil)
            check(page == Community.Page(listings: [], next: nil), "no built-in \(kind) is a community one")
        }
        await refused([404], "a listing there is not") { _ = try await ada.app.listing(nobody[0]) }
        let (handle, mine) = (try await ada.app.handle(), try await ada.app.mySubmissions())
        check(handle == nil && mine.isEmpty, "she has published nothing")
        check(!ada.mac.has("account.json"), "looking makes no account")
    }

    private let water = Community.ListingID("screensaver/lerping/water")!
    private let scenes = Community.ListingID("collection/lerping/scenes")!

    private func opinions(_ ada: Person, _ bea: Person) async throws {
        func say(_ person: Person, _ vote: Community.Opinion.Vote, _ favorite: Bool, of id: ID,
                 likes: Int, favorites: Int) async throws {
            try person.app.setOpinion(.init(vote: vote, favorite: favorite), of: id)
            await person.app.idle()
            let expected = Community.Counts(likes: likes, favorites: favorites, installs: 0)
            check(person.app.knownCounts(of: id) == expected,
                  "\(vote)\(favorite ? " and a favorite" : "") of \(id) makes \(expected), not \(String(describing: person.app.knownCounts(of: id)))")
            check(person.mac.saved != nil && person.mac.saved?[id.description]?["sent"] as? Bool != false, "\(vote) of \(id) is known to be sent")
        }
        try await say(ada, .like, true, of: water, likes: 1, favorites: 1)
        check(ada.mac.has("account.json"), "the first vote makes an account")
        try await say(ada, .dislike, true, of: water, likes: 0, favorites: 1)
        try await say(bea, .like, false, of: water, likes: 1, favorites: 1)
        try await say(ada, .like, false, of: water, likes: 2, favorites: 0)
        try await say(ada, .none, false, of: water, likes: 1, favorites: 0)
        try await say(ada, .like, true, of: scenes, likes: 1, favorites: 1)
        let seen = try await bea.app.counts(for: [water, scenes])
        check(seen == [water: .init(likes: 1), scenes: .init(likes: 1, favorites: 1)], "and everyone sees the same: \(seen)")

        let (status, counts) = try await raw("PUT", "/api/v1/opinions/\(water)", ["vote": -1, "favorite": false], as: ada)
        check(status == 200 && counts == ["likes": 1, "favorites": 0, "installs": 0], "a dislike is counted and never told: \(counts)")
        let (told, all) = try await raw("POST", "/api/v1/listings/counts", ["ids": [water.description]])
        check(told == 200 && all == ["counts": [water.description: counts]], "in the same shape: \(all)")

        var said: [String] = []
        let watch = NotificationCenter.default.addObserver(forName: Community.changed, object: ada.app, queue: nil) { note in
            let error = note.userInfo?[Community.changedError] as? Error
            MainActor.assumeIsolated { if let error { said.append(error.localizedDescription) } }
        }
        let nothing = ID("collection/lerping/nothing")!
        try ada.app.setOpinion(.init(vote: .like), of: nothing)
        await ada.app.idle()
        NotificationCenter.default.removeObserver(watch)
        check(said == ["Listing not found"], "a refused vote says so in the Worker's words: \(said)")
        check(ada.mac.saved?[nothing.description]?["sent"] as? Bool == false, "and waits for another try")
        try ada.app.setOpinion(.init(), of: nothing)
        await ada.app.idle()
        check(ada.mac.saved != nil && ada.mac.saved?[nothing.description] == nil, "until it is taken back")
    }

    private func handles(_ ada: Person, _ bea: Person, _ cyd: Person) async throws {
        let before = try await ada.app.handle()
        check(before == nil, "an account has no handle until it asks")
        for reserved in ["lerping", "lerping-team", "admin"] {
            await refused([409], "\(reserved) as a handle") { _ = try await ada.app.claimHandle(reserved) }
        }
        let token = try token(of: ada)
        for bad in ["a", "Ada", "ada.b", "-ada", String(repeating: "a", count: 41)] {
            check(!LerpCollectionID.isValid(bad), "\(bad) is no handle here")
            await refused([400], "\(bad) as a handle") { _ = try await self.http.claim(bad, token: token) }
        }
        await refused([409], "publishing without a handle") {
            _ = try await ada.app.submit(self.submission(slug: "too-soon", [self.item("water", nil)]))
        }
        for _ in 1...2 {
            let claimed = try await ada.app.claimHandle("ada")
            check(claimed == "ada", "the same handle again is no change")
        }
        await refused([409], "a second handle") { _ = try await ada.app.claimHandle("ada-2") }
        await refused([409], "somebody else's handle") { _ = try await bea.app.claimHandle("ada") }
        _ = try await bea.app.claimHandle("bea")
        _ = try await cyd.app.claimHandle("cyd")
        let handles = try await [ada.app.handle(), bea.app.handle(), cyd.app.handle()]
        check(handles == ["ada", "bea", "cyd"], "each has their own: \(handles)")
        let (_, me) = try await raw("GET", "/api/v1/me", as: ada)
        check(me == ["handle": "ada"], "nothing else is kept about her: \(me)")
        let (stranger, sentence) = try await raw("GET", "/api/v1/me")
        check(stranger == 401 && Array(sentence.allKeys) as? [String] == ["error"], "an error is one sentence: \(stranger) \(sentence)")
    }

    private struct Sent {
        let id: ID
        let submission: Community.Submission
        let source: Data
        let poster: Data
    }

    private let sign = World.metal(["Pink", "Green"], "Patterns")
    private let neon = Community.ListingID("collection/ada/neon-nights")!

    /// Made the way the publish sheet makes it, from her files.
    private func draft(_ kind: Community.Kind, _ items: [String], of ada: Person) -> (PublishDraft, PublishShaders) {
        var draft = PublishDraft(kind)
        draft.title = "Neon Nights"
        draft.summary = "Signs & rain, “夜” 👩‍🚀"
        draft.slug = "neon-nights"
        draft.license = "CC-BY-4.0"
        draft.items = items.map(LerpRotationEntry.init(key:))
        return (draft, PublishShaders(ada.mac.folders.shaders(), shipped: LerpShaderFolders(builtIn: [shaders]).shaders()))
    }

    private func publishing(_ ada: Person, _ bea: Person) async throws -> Sent {
        try ada.mac.addPersonal("sign", sign)
        let (draft, mine) = draft(.collection, ["sign/Pink", "aurora/Quiet", "water/*", "sign/Green"], of: ada)
        let problems = draft.problems(in: mine, handle: "ada")
        check(problems.isEmpty, "the sheet has nothing against it: \(problems)")
        let poster = try poster(red: 200)
        let submission = try draft.submission(in: mine, handle: "ada", poster: poster)
        check(submission.uploads.count == 2, "one file and a poster go up")
        let id = try await ada.app.submit(submission)
        check(id == neon, "it is hers: \(id)")

        let waiting = try await ada.app.mySubmissions()
        check(waiting == [.init(id: id, title: "Neon Nights", state: .pending, reason: nil, live: false)], "she sees it waiting: \(waiting)")
        let (_, told) = try await raw("GET", "/api/v1/me/listings", as: ada)
        check(told == ["listings": [["id": id.description, "title": "Neon Nights", "state": "pending", "reason": NSNull(), "live": false]]],
              "in the contract's shape: \(told)")
        let theirs = try await bea.app.mySubmissions()
        check(theirs.isEmpty, "nobody else does")
        try await unseen(id, [submission.items[0].source!, submission.poster!], by: [ada, bea], status: 404)
        let (status, _) = try await raw("GET", "/api/v1/admin/queue", as: ada)
        check(status == 401, "nor does an account open the queue: \(status)")
        return Sent(id: id, submission: submission, source: Data(sign.utf8), poster: poster)
    }

    /// By none of the ways there are to a listing.
    private func unseen(_ id: ID, _ blobs: [String], by people: [Person], status: Int) async throws {
        for person in people {
            await refused([status], "\(id) by its id") { _ = try await person.app.listing(id) }
            let page = try await person.app.listings(kind: id.kind, sort: .new, query: "", cursor: nil)
            check(!page.listings.contains { $0.id == id }, "\(id) is not in Community")
            let counts = try await person.app.counts(for: [id])
            check(counts.isEmpty, "nor has \(id) counts")
            for blob in blobs {
                let (answer, _) = try await raw("GET", "/api/v1/blobs/\(blob)", as: person)
                check([404, 410].contains(answer), "nor is \(blob.prefix(8)) served: \(answer)")
            }
        }
        let (page, _) = try await page(id)
        check(page == status, "nor has \(id) a page: \(page)")
    }

    private func review(_ sent: Sent, _ ada: Person, _ bea: Person) async throws -> Community.Listing {
        let target = "\(sent.id)@1"
        let list = try await reviewer()
        check(list.ok && list.said.contains("\(target)  Neon Nights  4 items, 1 new") && list.said.contains("1 waiting"),
              "the reviewer sees it: \(list.said)")
        let shown = try await reviewer("show", target)
        let folder = URL(fileURLWithPath: shown.said.split(separator: "\n").last.map(String.init) ?? "")
        check(shown.said.contains("License  CC-BY-4.0") && shown.said.contains("Summary  \(sent.submission.summary)"),
              "with what it says: \(shown.said)")
        check(try Data(contentsOf: folder.appendingPathComponent("sign.metal")) == sent.source
              && Data(contentsOf: folder.appendingPathComponent("poster.jpg")) == sent.poster, "and her very files")
        if folder.lastPathComponent.hasPrefix("lerping-ada.neon-nights-") { try FileManager.default.removeItem(at: folder) }
        let approved = try await reviewer("approve", target)
        check(approved.ok && approved.said.contains("/c/ada/neon-nights"), "it is approved: \(approved.said)")

        let listing = try await bea.app.listing(sent.id)
        check(listing.kind == .collection && listing.owner == "ada" && listing.slug == "neon-nights" && !listing.builtIn
              && listing.version == 1 && listing.counts == Community.Counts(), "whose, and which: \(listing)")
        check(listing.title == sent.submission.title && listing.summary == sent.submission.summary
              && listing.items == sent.submission.items, "what she wrote is what they read: \(listing)")
        check(listing.poster == "/api/v1/blobs/\(sent.submission.poster!)", "the poster is a path: \(listing.poster ?? "none")")
        check(ISO8601DateFormatter().date(from: listing.updatedAt) != nil, "the date is a date: \(listing.updatedAt)")
        // Key by key, with none on either side that the other does not know.
        let (_, told) = try await raw("GET", "/api/v1/listings/\(sent.id)")
        let read = try JSONSerialization.jsonObject(with: JSONEncoder().encode(listing)) as? NSDictionary
        check(told == read, "the client has every key the Worker sends: \(told) \(String(describing: read))")
        let (_, page) = try await raw("GET", "/api/v1/listings?kind=collection&sort=new")
        check(page == ["listings": [told], "next": NSNull()], "a page is the same thing in a list: \(page)")

        for sort in [Community.Sort.top, .new] {
            let page = try await bea.app.listings(kind: .collection, sort: sort, query: "", cursor: nil)
            check(page.listings == [listing] && page.next == nil, "it is in Community, sorted by \(sort)")
        }
        let picture = try await bea.app.poster(for: listing)
        check(picture.map { $0.size.width * 3 == $0.size.height * 2 } == true, "with its poster")
        let mine = try await ada.app.mySubmissions()
        check(mine.map(\.state) == [.approved], "and she is told: \(mine)")

        let (status, html) = try await self.page(sent.id)
        check(status == 200 && html.contains("href=\"lerp://collection/ada/neon-nights\"") && html.contains("og:image"),
              "the link she can now send works: \(status)")
        return listing
    }

    private func installing(_ listing: Community.Listing, _ bea: Person) async throws {
        var steps: [Double] = []
        try await bea.app.install(listing) { steps.append($0) }
        await bea.app.idle()
        check(steps == steps.sorted() && steps.last == 1, "progress goes one way: \(steps)")
        check(bea.mac.files == ["ada.neon-nights/Shaders/ada.neon-nights.sign.metal", "ada.neon-nights/collection.json",
                                "ada.neon-nights/poster"], "her files are there: \(bea.mac.files)")
        check(try bea.mac.read("ada.neon-nights/Shaders/ada.neon-nights.sign.metal") == Data(sign.utf8), "byte for byte")
        check(bea.mac.compiled == ["ada.neon-nights.sign"], "after the compiler had seen it: \(bea.mac.compiled)")
        check(bea.app.leftOut(of: listing.id.path).isEmpty, "with nothing left out")
        let playing = Set(bea.mac.playing.map { LerpRotationEntry(key: $0).shader })
        check(playing == ["ada.neon-nights.sign", "aurora", "water"], "the saver plays that and only that: \(playing)")
        check(bea.mac.playing(of: "aurora") == ["aurora/Quiet"], "and of Aurora the look she chose: \(bea.mac.playing(of: "aurora"))")
        check(bea.app.knownCounts(of: listing.id)?.installs == 1, "it is counted")
        try await bea.app.install(listing) { _ in }
        await bea.app.idle()
        check(bea.app.knownCounts(of: listing.id)?.installs == 1, "once")
    }

    private func updating(_ listing: Community.Listing, _ ada: Person, _ bea: Person) async throws {
        try bea.app.setOpinion(.init(vote: .like, favorite: true), of: listing.id)
        await bea.app.idle()
        try ada.mac.addPersonal("sign", World.newSign)
        let (_, mine) = draft(.collection, [], of: ada)
        var draft = PublishDraft(updating: listing.id, title: "Neon Nights II", summary: listing.summary,
                                 license: "CC-BY-4.0", items: listing.items, in: mine)
        draft.items.append(LerpRotationEntry(key: "sign/Gold"))
        let second = try draft.submission(in: mine, handle: "ada", poster: poster(red: 90), listed: [listing.id])
        _ = try await ada.app.submit(second)
        let meanwhile = try await bea.app.listing(listing.id)
        check(meanwhile.version == 1 && meanwhile.items == listing.items, "the approved version stays up: \(meanwhile.version)")
        let (unapproved, _) = try await raw("GET", "/api/v1/blobs/\(second.poster!)", as: bea)
        check(unapproved == 404, "and nothing of the new one is served: \(unapproved)")
        let rejected = try await reviewer("reject", "\(listing.id)@2", "The", "poster", "is", "blank")
        check(rejected.ok, "a reviewer can say no: \(rejected.said)")
        let told = try await ada.app.mySubmissions()
        check(told == [.init(id: listing.id, title: "Neon Nights II", state: .rejected, reason: "The poster is blank", live: true)],
              "and why, and that the first is still up: \(told)")

        _ = try await ada.app.submit(second)
        let stale = try await reviewer("approve", "\(listing.id)@2")
        check(!stale.ok && stale.said.contains("not waiting"), "only what was read can be approved: \(stale.said)")
        let approved = try await reviewer("approve", "\(listing.id)@3")
        check(approved.ok, "the third is: \(approved.said)")
        let now = try await bea.app.listing(listing.id)
        check(now.version == 3 && now.title == "Neon Nights II" && now.items == second.items, "it replaces the first: \(now)")
        check(now.counts == Community.Counts(likes: 1, favorites: 1, installs: 1), "and keeps its votes: \(now.counts)")
        try await bea.app.install(now) { _ in }
        await bea.app.idle()
        check(try bea.mac.read("ada.neon-nights/Shaders/ada.neon-nights.sign.metal") == Data(World.newSign.utf8),
              "installing again brings the new file")
        check(bea.mac.playing(of: "ada.neon-nights.sign").contains("ada.neon-nights.sign/Gold"), "and what she added")
    }

    private let signs = Community.ListingID("screensaver/ada/signs")!

    private func screensaver(_ ada: Person, _ bea: Person) async throws {
        var (draft, mine) = draft(.screensaver, ["sign/*"], of: ada)
        check(draft.problems(in: mine, handle: "ada", listed: [neon])[.slug] != nil, "not under the slug her collection has")
        let same = try draft.submission(in: mine, handle: "ada", poster: poster(red: 10))
        await refused([409], "nor would the Worker take it") { _ = try await ada.app.submit(same) }
        draft.slug = "signs"
        let id = try await ada.app.submit(draft.submission(in: mine, handle: "ada", poster: poster(red: 10), listed: [neon]))
        check(id == signs, "a screensaver of her own: \(id)")
        try await approve(id, version: 1)
        let page = try await bea.app.listings(kind: .screensaver, sort: .top, query: "", cursor: nil)
        check(page.listings.map(\.id) == [id] && page.listings.first?.items.map(\.preset) == ["*"], "is one item: \(page)")
        try bea.app.setOpinion(.init(vote: .like), of: id)
        await bea.app.idle()
        check(bea.app.knownCounts(of: id) == Community.Counts(likes: 1) && bea.app.knownCounts(of: neon)?.favorites == 1,
              "voted on apart from the collection")
        let (status, html) = try await self.page(id)
        check(status == 200 && html.contains("lerp://screensaver/ada/signs"), "with a page of its own: \(status)")
        try await bea.app.install(page.listings[0]) { _ in }
        await bea.app.idle()
        check(bea.mac.playing(of: "ada.signs.sign").contains("ada.signs.sign/Gold"), "and it installs: \(bea.mac.playing)")
        check(bea.app.knownCounts(of: id) == Community.Counts(likes: 1, installs: 1), "and is counted")
    }

    private func browsing(_ ada: Person, _ bea: Person, _ cyd: Person) async throws {
        var walls: [ID] = []
        for number in 11...45 {
            var wall = submission(slug: "wall-\(number)", [item("water", nil)])
            wall.title = "Wall \(number)"
            walls.append(try await cyd.app.submit(wall))
            try await approve(walls.last!, version: 1)
        }
        func everything(_ sort: Community.Sort) async throws -> (all: [ID], pages: Int) {
            var ids: [ID] = [], pages = 0, cursor: String?
            repeat {
                let page = try await bea.app.listings(kind: .collection, sort: sort, query: "", cursor: cursor)
                ids += page.listings.map(\.id)
                cursor = page.next
                pages += 1
            } while cursor != nil && pages < 10
            return (ids, pages)
        }
        let new = try await everything(.new)
        check(new.all == walls.reversed() + [neon] && new.pages == 2, "newest first, over two pages: \(new)")
        for person in [ada, bea] {
            try person.app.setOpinion(.init(vote: .like), of: walls[6])
            await person.app.idle()
        }
        let top = try await everything(.top)
        check(Array(top.all.prefix(2)) == [walls[6], neon] && Set(top.all) == Set(new.all) && top.all.count == new.all.count,
              "best first, and nothing twice: \(top)")
        for (query, count) in [("wall 17", 1), ("WALL", 30), ("cyd/wall-2", 10), ("signs & rain", 1), ("“夜”", 1), ("c++ 100%_", 0)] {
            let found = try await bea.app.listings(kind: .collection, sort: .top, query: query, cursor: nil)
            check(found.listings.count == count, "\(query) finds \(count): \(found.listings.count)")
        }
        await refused([400], "a made-up cursor") {
            _ = try await bea.app.listings(kind: .collection, sort: .top, query: "", cursor: "abc")
        }
        for number in 50..<60 { _ = try await cyd.app.submit(submission(slug: "wait-\(number)", [item("water", nil)])) }
        await refused([429], "an eleventh waiting") {
            _ = try await cyd.app.submit(self.submission(slug: "wait-60", [self.item("water", nil)]))
        }
    }

    // MARK: - One set of rules

    /// Whether the Worker takes it. Each one replaces the last, so that one
    /// place in the queue does for all of them.
    private func takes(_ submission: Community.Submission, from ada: Person) async throws -> Bool {
        do {
            _ = try await ada.app.submit(submission)
            return true
        } catch CommunityError.refused(let status, _) where [400, 422].contains(status) { return false }
    }

    /// Whether the client reads the listing it would become.
    private func reads(_ submission: Community.Submission) -> Bool {
        (try? Community.Listing(id: ID(submission.kind, LerpCollectionID(owner: "ada", slug: submission.slug)!),
                                kind: submission.kind, owner: "ada", slug: submission.slug, title: submission.title,
                                summary: submission.summary, poster: nil, builtIn: false, version: 1,
                                updatedAt: "2026-12-01T00:00:00Z", counts: .init(), items: submission.items).checked()) != nil
    }

    private func rules(_ ada: Person) async throws {
        func agree(_ what: String, _ here: Bool, _ submission: Community.Submission) async throws {
            let there = try await takes(submission, from: ada)
            check(here == there, "\(what): the app says \(here), the Worker \(there)")
            check(!there || reads(submission), "\(what): the Worker takes what the client cannot read")
        }
        let plain = submission(slug: "trial", [item("water", nil)])

        // Words. The limits are bytes, and an é is two.
        let e = { String(repeating: "é", count: $0) }
        for text in ["", " ", "A", "夜", "👩‍🚀", "e\u{301}", "a\nb", "a\tb", "a\u{0}b", "a\u{7F}b", "a\u{85}b", "a\u{A0}b", "a\u{2028}b",
                     "a\u{202E}b", "a\u{2066}b", "a\u{200F}b", "a\u{200B}b", "a\u{E000}b", "\u{200B}", "\u{200D}", "\u{E000} \u{FEFF}",
                     "\u{3164}", e(40), e(41), e(80), e(81)] {
            let name = "\(text.prefix(4).debugDescription) of \(text.utf8.count) bytes"
            var one = plain
            one.title = text
            try await agree("title \(name)", PublishDraft.problem(in: text, bytes: 80) == nil, one)
            one = plain
            one.summary = text
            try await agree("summary \(name)", text.isEmpty || PublishDraft.problem(in: text, bytes: 160) == nil, one)
            one = plain
            one.items[0].title = text
            try await agree("item title \(name)", PublishDraft.problem(in: text, bytes: 160) == nil, one)
        }

        for slug in ["ab", "a", "a--b", "-ab", "ab-", "a_b", "a.b", "a/b", "Ab", "é1", String(repeating: "a", count: 40),
                     String(repeating: "a", count: 41)] {
            var one = plain
            one.slug = slug
            let here = LerpCollectionID.isValid(slug), there = try await takes(one, from: ada)
            check(here == there, "slug \(slug): the app says \(here), the Worker \(there)")
            one = plain
            one.items[0] = item(slug, nil, digest(sign))
            one.uploads = upload(sign)
            one.license = "MIT"
            try await agree("shader name \(slug)", here, one)
        }

        for name in ["Pink", "It’s Late", "AC/DC", "..and", "a/.b", "👩‍🚀", "夜", "a*", "defaults 2", "De faults", "Defaults", "DEFAULTS",
                     " defaults ", " * ", "", " ", "/a", "a/..", "../a", "a/./b", "..", ".", "a\tb", "a\u{202E}b", "a\u{200B}b", "\u{E000}a",
                     "a\u{A0}b", String(repeating: "n", count: 120), String(repeating: "n", count: 121)] {
            let source = "// lerp-param: level float 0 1 = 0\n// lerp-preset: \"\(name)\" level=1\n"
            var one = submission(slug: "trial", [item("sign", name, digest(source))], license: "MIT")
            one.uploads = upload(source)
            try await agree("preset \(name.debugDescription)", Community.isPresetName(name)
                            && PublishShaders.presetNames(in: source).contains(name), one)
        }
        var quoted = submission(slug: "trial", [item("sign", "a\"b", digest(sign))], license: "MIT")
        quoted.uploads = upload(sign)
        try await agree("preset with a quote", Community.isPresetName("a\"b"), quoted)

        for source in CommunitySelfTest.allowedSources + CommunitySelfTest.bannedSources.keys.sorted() {
            var one = submission(slug: "trial", [item("sign", nil, digest(source))], license: "MIT")
            one.uploads = upload(source)
            try await agree("source \(source.prefix(40).debugDescription)",
                            Community.problem(withSource: Data(source.utf8)) == nil, one)
        }

        for license in ["MIT", "MIT OR Apache-2.0", "(MIT AND CC-BY-4.0) OR CC0-1.0", "GPL-2.0-only WITH Classpath-exception-2.0",
                        "LicenseRef-Mine", "Mine", "mit", "", "MIT\n", " MIT", "MIT AND", "MIT, CC0-1.0", nil] {
            var one = submission(slug: "trial", [item("sign", nil, digest(sign))], license: license)
            one.uploads = upload(sign)
            try await agree("license \(license ?? "none")", license.map(SPDXExpression.isValid) ?? false, one)
        }

        let many = World.metal((1...101).map { "P\($0)" })
        for count in [100, 101] {
            var one = submission(slug: "trial", (1...count).map { item("many", "P\($0)", digest(many)) }, license: "MIT")
            one.uploads = upload(many)
            try await agree("\(count) items", count <= PublishDraft.maxItems, one)
        }
        for (what, items) in [("no items", []), ("one look twice", [item("water", nil), item("water", nil)]),
                              ("two files of one name", [item("sign", nil, digest(sign)), item("sign", "Pink", digest(World.newSign))])] {
            var one = submission(slug: "trial", items, license: "MIT")
            if !items.isEmpty, items[0].source != nil { one.uploads = upload(sign, World.newSign) }
            try await agree(what, false, one)
        }
        for (what, items) in [("a shader the app lacks", [item("nothing-here", nil)]), ("a preset the app lacks", [item("water", "Nothing")])] {
            let there = try await takes(submission(slug: "trial", items), from: ada)
            check(!there, "\(what) is refused")
        }

        let padded = { (size: Int) in try self.poster(red: 1) + Data(count: size - self.poster(red: 1).count) }
        for (what, poster, here) in [("640 by 960", World.jpeg(width: 640, height: 960), true), ("landscape", World.jpeg(width: 960, height: 640), false),
                                     ("square", World.jpeg(width: 640, height: 640), false), ("4095 tall", World.jpeg(width: 2730, height: 4095), true),
                                     ("4200 tall", World.jpeg(width: 2800, height: 4200), false),
                                     ("1 MiB", try padded(1 << 20), true), ("a byte over", try padded(1 << 20 + 1), false)] {
            var one = plain
            one.poster = PortableReference.digest(poster)
            one.uploads = [one.poster!: poster.base64EncodedString()]
            let there = try await takes(one, from: ada)
            check(there == here, "a poster \(what): the Worker says \(there)")
            check(!there || Community.poster(from: poster) != nil, "a poster \(what): the Worker takes what the client cannot read")
        }

        // As much as the sheet lets one submission hold.
        let large = (0..<10).map {
            LerpShader(name: "large-\($0)", source: "// \($0)\n" + String(repeating: "x", count: 500_000), isBuiltIn: false, url: nil)
        }
        let heavy = PublishShaders(large)
        var draft = PublishDraft(.collection)
        draft.title = "Heavy"
        draft.slug = "trial"
        draft.license = "MIT"
        draft.items = large.map { .wholeShader($0.name) }
        let most = try draft.submission(in: heavy, handle: "ada", poster: padded(1 << 20))
        let fits = try await takes(most, from: ada)
        check(fits, "the Worker reads the largest draft there can be")
    }

    // MARK: - Taking it back

    private func revoking(_ ada: Person, _ bea: Person) async throws {
        let listing = try await bea.app.listing(neon)
        let source = listing.items.compactMap(\.source)[0], poster = String(listing.poster!.split(separator: "/").last!)
        let done = try await reviewer("revoke", neon.description, "Copied")
        check(done.ok, "a listing can be withdrawn: \(done.said)")
        // Her screensaver still lists the same source file.
        try await unseen(neon, [poster], by: [ada, bea], status: 410)
        await refused([410], "sending it again") {
            _ = try await ada.app.submit(self.submission(slug: "neon-nights", [self.item("water", nil)]))
        }
        let told = try await ada.app.mySubmissions()
        check(told.first { $0.id == neon } == .init(id: neon, title: "Neon Nights II", state: .rejected, reason: "Withdrawn", live: false),
              "she is told: \(told)")
        await refused([410], "a vote on it") { _ = try await self.http.set(.init(vote: .like), of: self.neon, token: self.token(of: bea)) }

        let before = bea.mac.mac, playing = bea.mac.playing
        await refused([410], "installing it") { try await bea.app.install(listing) { _ in } }
        check(bea.mac.mac == before && bea.mac.playing == playing, "who has it keeps it")

        let alone = try await bea.app.listing(signs)
        check(alone.items.map(\.source) == [source], "her screensaver is not withdrawn with it")
        let file = try await reviewer("revoke", "blob:sha256:\(source)", "Copied")
        check(file.ok, "a file can be: \(file.said)")
        try await unseen(signs, [source], by: [bea], status: 410)
    }

    // MARK: - Making things

    private func person() throws -> Person {
        let mac = try World(server: origin, builtIn: shaders)
        macs.append(mac)
        return Person(mac: mac, app: mac.service())
    }

    private func token(of person: Person) throws -> String {
        let file = person.mac.support.appendingPathComponent("account.json")
        return try JSONDecoder().decode([String: String].self, from: Data(contentsOf: file))["token"]!
    }

    private func digest(_ text: String) -> String { World.digest(text) }
    private func upload(_ files: String...) -> [String: String] {
        Dictionary(uniqueKeysWithValues: files.map { (digest($0), Data($0.utf8).base64EncodedString()) })
    }
    private func item(_ shader: String, _ preset: String?, _ source: String? = nil) -> Community.Item {
        Community.Item(title: "One", shader: shader, preset: preset, source: source)
    }
    private func submission(slug: String, _ items: [Community.Item], license: String? = nil) -> Community.Submission {
        Community.Submission(kind: .collection, slug: slug, title: "One", summary: "", license: license, items: items,
                             poster: nil, uploads: [:])
    }

    /// A picture through the publish sheet's own hands, told apart by color.
    private func poster(red: Int) throws -> Data {
        let canvas = CGContext(data: nil, width: 700, height: 960, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        canvas.setFillColor(red: Double(red) / 255, green: 0.2, blue: 0.4, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: 700, height: 960))
        let image = canvas.makeImage()!
        return try PublishPoster.jpeg(image, crop: .init(of: CGSize(width: image.width, height: image.height)))
    }

    // MARK: - Asking

    private func refused(_ statuses: Set<Int>, _ what: String, _ body: () async throws -> Void) async {
        do {
            try await body()
            check(false, "\(what) was let through")
        } catch CommunityError.refused(let status, let sentence) {
            check(statuses.contains(status), "\(what) answers \(statuses), not \(status) \(sentence)")
            check(!sentence.hasPrefix("The server answered"), "\(what) says why: \(sentence)")
        } catch { check(false, "\(what): \(error)") }
    }

    /// Past the client, for what it does not show.
    private func ask(_ method: String, _ path: String, _ body: Any? = nil, token: String? = nil) async throws -> (Int, Data) {
        var request = URLRequest(url: URL(string: origin.absoluteString + path)!)
        request.httpMethod = method
        request.httpBody = try body.map { try JSONSerialization.data(withJSONObject: $0) }
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        let (data, response) = try await URLSession.shared.data(for: request)
        return ((response as! HTTPURLResponse).statusCode, data)
    }

    private func raw(_ method: String, _ path: String, _ body: Any? = nil,
                     as person: Person? = nil) async throws -> (Int, NSDictionary) {
        let (status, data) = try await ask(method, path, body, token: person.map(token(of:)))
        return (status, (try? JSONSerialization.jsonObject(with: data)) as? NSDictionary ?? [:])
    }

    private func page(_ id: ID) async throws -> (Int, String) {
        let (status, data) = try await ask("GET", PublishDraft.link(to: id).path)
        return (status, String(decoding: data, as: UTF8.self))
    }

    /// Without the script's second or so to draw a card.
    private func approve(_ id: ID, version: Int) async throws {
        let (status, data) = try await ask("POST", "/api/v1/admin/reviews", ["target": "\(id)@\(version)", "decision": "approve"], token: admin)
        check(status == 200, "\(id) is approved: \(String(decoding: data, as: UTF8.self))")
    }

    /// `platform/scripts/review.mjs`, with the token this process was given.
    private func reviewer(_ arguments: String...) async throws -> (ok: Bool, said: String) {
        let script = shaders.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("platform/scripts/review.mjs")
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["node", script.path] + arguments
        process.environment = ProcessInfo.processInfo.environment.merging(["LERP_ORIGIN": origin.absoluteString]) { $1 }
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let output = pipe.fileHandleForReading
        let said = try await Task.detached { try output.readToEnd() ?? Data() }.value
        process.waitUntilExit()
        return (process.terminationStatus == 0, String(decoding: said, as: UTF8.self))
    }
}
