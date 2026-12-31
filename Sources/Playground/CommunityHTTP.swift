import Foundation

/// What stopped a request, an install or an opinion, in a sentence that can be
/// shown as it is.
enum CommunityError: LocalizedError, Equatable {
    /// The server said no. The sentence is its own.
    case refused(status: Int, String)
    /// An answer that is not what the contract says, or not about what was asked.
    case unreadable
    case tooLarge
    /// One screensaver of a collection cannot be installed, and why.
    case shader(String, String)
    case poster
    case nothingToInstall(String)
    case builtIn
    case busy(String)
    case handle
    /// A file of ours that is there and cannot be read.
    case file(String)

    var errorDescription: String? {
        switch self {
        case let .refused(_, sentence): return sentence
        case .unreadable: return "The server sent something this version cannot read."
        case .tooLarge: return "The server sent more than it should."
        case let .shader(name, problem): return "\(name) \(problem)."
        case .poster: return "The poster is not a JPEG of 1 MiB or less."
        case let .nothingToInstall(title): return "Nothing in \(title) runs in this version."
        case .builtIn: return "It comes with the app."
        case let .busy(name): return "\(name) is still being installed."
        case .handle: return "A handle is 2 to 40 lowercase letters, digits and hyphens."
        case let .file(name): return "\(name) cannot be read."
        }
    }
}

/// The platform's routes, as docs/collections.md lists them. What comes back has
/// been through `CommunityChecks.swift` before a caller sees it.
///
/// A request carries what the contract says and nothing about this Mac. That
/// takes some doing: left alone, URLSession names the app, its build and the
/// system in `User-Agent` and the user's languages in `Accept-Language`.
final class CommunityHTTP: Sendable {
    /// Points a test at another server. HTTPS, or plain HTTP to this Mac.
    static let originVariable = "LERP_COMMUNITY_ORIGIN"
    /// The platform's, or the one a test names.
    static let liveOrigin: URL = {
        guard let text = ProcessInfo.processInfo.environment[originVariable] else { return PortableLinks.origin }
        guard let test = testOrigin(text) else {
            fatalError("\(originVariable) is not an https origin or one on this Mac: \(text)")
        }
        return test
    }()

    static let maxSourceBytes = 512 * 1024
    static let maxPosterBytes = 1024 * 1024
    private static let maxAnswerBytes = 1024 * 1024
    private static let maxPageBytes = 4 * 1024 * 1024

    let origin: URL
    private let session: URLSession

    /// `protocols` is the self-test's stand-in for the network.
    init(origin: URL = PortableLinks.origin, protocols: [AnyClass] = []) {
        self.origin = origin
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpAdditionalHeaders = ["User-Agent": "Lerping", "Accept-Language": "en"]
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 300
        if !protocols.isEmpty { config.protocolClasses = protocols }
        session = URLSession(configuration: config)
    }

    /// An origin a test may name, or nil.
    static func testOrigin(_ text: String) -> URL? {
        guard let url = URL(string: text), let host = url.host, url.user == nil, url.query == nil,
              url.path.isEmpty || url.path == "/",
              url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1"].contains(host))
        else { return nil }
        return url
    }

    // MARK: Listings

    func listings(kind: Community.Kind, sort: Community.Sort, query: String, cursor: String?) async throws -> Community.Page {
        var fields = [URLQueryItem(name: "kind", value: kind.rawValue), URLQueryItem(name: "sort", value: sort.rawValue)]
        if !query.isEmpty { fields.append(URLQueryItem(name: "q", value: query)) }
        if let cursor { fields.append(URLQueryItem(name: "cursor", value: cursor)) }
        let data = try await send("GET", "/api/v1/listings", query: fields, limit: Self.maxPageBytes)
        var page = try Self.decode(Community.Page.self, from: data)
        page.listings = try page.listings.map { try $0.checked() }
        guard page.listings.allSatisfy({ $0.kind == kind && !$0.builtIn }),
              Set(page.listings.map(\.id)).count == page.listings.count else { throw CommunityError.unreadable }
        return page
    }

    func listing(_ id: Community.ListingID) async throws -> Community.Listing {
        let data = try await send("GET", "/api/v1/listings/\(id)")
        return try Self.decode(Community.Listing.self, from: data).checked(as: id)
    }

    /// At most 200 at a time, which is the contract's limit.
    func counts(for ids: [Community.ListingID]) async throws -> [Community.ListingID: Community.Counts] {
        struct Request: Encodable { let ids: [Community.ListingID] }
        struct Answer: Decodable { let counts: [String: Community.Counts] }
        let data = try await send("POST", "/api/v1/listings/counts", body: Request(ids: ids))
        let counts = try Self.decode(Answer.self, from: data).counts
        return Dictionary(uniqueKeysWithValues: Set(ids).compactMap { id in
            counts[id.description].map { (id, $0) }
        })
    }

    /// A published file, or nil when what came is not the file with that digest.
    func blob(_ sha256: String, limit: Int) async throws -> Data? {
        let data = try await send("GET", "/api/v1/blobs/\(sha256)", limit: limit)
        return PortableReference.digest(data) == sha256 ? data : nil
    }

    /// A listing's image, at the path it gives.
    func poster(_ path: String) async throws -> Data {
        let data = try await send("GET", path, limit: Self.maxPosterBytes)
        // The platform serves these as blobs, by digest.
        let name = String(path.split(separator: "/").last ?? "")
        guard !PortableReference.isDigest(name) || PortableReference.digest(data) == name else {
            throw CommunityError.poster
        }
        return data
    }

    // MARK: With an account

    func createAccount() async throws -> String {
        struct Answer: Decodable { let token: String }
        let token = try Self.decode(Answer.self, from: try await send("POST", "/api/v1/accounts")).token
        // It goes into a header, so nothing that could end one.
        guard (16...512).contains(token.utf8.count), token.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw CommunityError.unreadable
        }
        return token
    }

    private struct Handle: Codable { let handle: String? }

    func handle(token: String) async throws -> String? {
        let handle = try Self.decode(Handle.self, from: try await send("GET", "/api/v1/me", token: token)).handle
        guard handle.map(LerpCollectionID.isValid) != false else { throw CommunityError.unreadable }
        return handle
    }

    func claim(_ handle: String, token: String) async throws -> String {
        let data = try await send("PUT", "/api/v1/me", body: Handle(handle: handle), token: token)
        guard try Self.decode(Handle.self, from: data).handle == handle else { throw CommunityError.unreadable }
        return handle
    }

    func set(_ opinion: Community.Opinion, of id: Community.ListingID, token: String) async throws -> Community.Counts {
        let data = try await send("PUT", "/api/v1/opinions/\(id)", body: opinion, token: token)
        return try Self.decode(Community.Counts.self, from: data)
    }

    func countInstall(of id: Community.ListingID, token: String) async throws -> Community.Counts {
        try Self.decode(Community.Counts.self, from: try await send("POST", "/api/v1/installs/\(id)", token: token))
    }

    func submit(_ submission: Community.Submission, token: String) async throws -> Community.ListingID {
        struct Answer: Decodable { let id: Community.ListingID }
        let data = try await send("POST", "/api/v1/listings", body: submission, token: token, patience: 120)
        let id = try Self.decode(Answer.self, from: data).id
        guard id.kind == submission.kind, id.path.slug == submission.slug else { throw CommunityError.unreadable }
        return id
    }

    func submissions(token: String) async throws -> [Community.Submitted] {
        struct Answer: Decodable { let listings: [Community.Submitted] }
        let data = try await send("GET", "/api/v1/me/listings", token: token)
        let listings = try Self.decode(Answer.self, from: data).listings.map {
            Community.Submitted(id: $0.id, title: Community.plainText($0.title), state: $0.state,
                                reason: $0.reason.map(Community.plainText), live: $0.live)
        }
        guard Set(listings.map(\.id)).count == listings.count else { throw CommunityError.unreadable }
        return listings
    }

    // MARK: Sending

    private static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) } catch { throw CommunityError.unreadable }
    }

    private func send(_ method: String, _ path: String, query: [URLQueryItem] = [], body: some Encodable,
                      token: String? = nil, patience: TimeInterval = 20) async throws -> Data {
        try await send(method, path, query: query, json: try JSONEncoder().encode(body), token: token, patience: patience)
    }

    /// One request, and the body of its answer when that is a success. `path`
    /// may come from the server, so it is resolved and then held to the origin.
    private func send(_ method: String, _ path: String, query: [URLQueryItem] = [], json: Data? = nil,
                      token: String? = nil, limit: Int = maxAnswerBytes, patience: TimeInterval = 20) async throws -> Data {
        var parts = URLComponents()
        parts.queryItems = query.isEmpty ? nil : query
        // A plus sign is legal in a query and means a space to whoever reads it.
        let suffix = parts.percentEncodedQuery.map { "?" + $0.replacingOccurrences(of: "+", with: "%2B") } ?? ""
        guard path.hasPrefix("/"), let url = URL(string: path + suffix, relativeTo: origin)?.absoluteURL,
              url.scheme == origin.scheme, url.host == origin.host, url.port == origin.port,
              url.user == nil, url.password == nil else { throw CommunityError.unreadable }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: patience)
        request.httpMethod = method
        request.httpShouldHandleCookies = false
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let json {
            request.httpBody = json
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let (data, status) = try await Transfer(limit: limit).run(request, in: session)
        guard (200..<300).contains(status) else {
            struct Refusal: Decodable { let error: String }
            let sentence = (try? JSONDecoder().decode(Refusal.self, from: data)).map { Community.plainText($0.error) } ?? ""
            throw CommunityError.refused(status: status, sentence.isEmpty ? "The server answered \(status)."
                                                                          : String(sentence.prefix(300)))
        }
        return data
    }
}

/// One request. It stops at the byte past `limit`, whatever length the server
/// declared, and follows no redirect: the contract has none, and following one
/// would carry the request somewhere it was not meant for.
private final class Transfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let limit: Int
    // Touched before the task starts, then only on the session's serial queue.
    private var data = Data()
    private var status = 0
    private var failure: Error?
    private var continuation: CheckedContinuation<(Data, Int), Error>?

    init(limit: Int) { self.limit = limit }

    func run(_ request: URLRequest, in session: URLSession) async throws -> (Data, Int) {
        let task = session.dataTask(with: request)
        task.delegate = self
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                continuation = $0
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    private func stop(_ task: URLSessionTask, _ error: Error) {
        if failure == nil { failure = error }
        task.cancel()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
        stop(task, CommunityError.refused(status: response.statusCode, "The server answered \(response.statusCode)."))
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard response.expectedContentLength <= Int64(limit) else {
            completionHandler(.cancel)
            return stop(dataTask, CommunityError.tooLarge)
        }
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        guard failure == nil else { return }
        guard data.count + chunk.count <= limit else { return stop(dataTask, CommunityError.tooLarge) }
        data.append(chunk)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = failure ?? error {
            let cancelled = (error as? URLError)?.code == .cancelled
            continuation?.resume(throwing: cancelled ? CancellationError() : error)
        } else {
            continuation?.resume(returning: (data, status))
        }
        continuation = nil
    }
}
