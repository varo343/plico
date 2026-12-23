import Foundation

/// Talks to Plico Cloud: a Supabase project set up with `supabase/schema.sql`.
/// Signs in with email and password (Supabase Auth), reads and writes shared
/// notes through PostgREST and its functions, and keeps pictures in Storage.
/// The session's tokens live in the Keychain only.
public actor CloudClient {
    public let configuration: CloudConfiguration
    private let transport: HTTPTransport
    private let tokens: TokenStore
    private let now: @Sendable () -> Date
    private var session: OAuthTokens?
    private var refreshing: Task<OAuthTokens, Error>?

    static let tokenAccount = "session"
    static let imageBucket = "note-images"

    public init(configuration: CloudConfiguration, transport: HTTPTransport = URLSessionTransport(),
                tokens: TokenStore, now: @escaping @Sendable () -> Date = Date.init) {
        self.configuration = configuration
        self.transport = transport
        self.tokens = tokens
        self.now = now
        self.session = try? tokens.load(account: Self.tokenAccount)
    }

    public var isSignedIn: Bool { session != nil }

    // MARK: Account

    public func signIn(email: String, password: String) async throws -> CloudAccount {
        let body = try JSONEncoder().encode(["email": email, "password": password])
        let (data, _) = try await raw(authPath("token", query: [URLQueryItem(name: "grant_type", value: "password")]),
                                      method: "POST", body: body, authorized: false)
        return try keep(data)
    }

    public func signUp(email: String, password: String, displayName: String) async throws -> SignUpOutcome {
        struct Body: Encodable { var email: String; var password: String; var data: [String: String] }
        let body = try JSONEncoder().encode(Body(email: email, password: password, data: ["display_name": displayName]))
        let (data, _) = try await raw(authPath("signup"), method: "POST", body: body, authorized: false)
        if let response = try? Self.decoder.decode(AuthResponse.self, from: data), response.access_token != nil {
            return .signedIn(try keep(data))
        }
        return .confirmEmail
    }

    public func signOut() async {
        if session != nil {
            _ = try? await raw(authPath("logout"), method: "POST", body: nil, authorized: true)
        }
        session = nil
        try? tokens.delete(account: Self.tokenAccount)
    }

    /// A valid access token, refreshed when it's about to expire (for the realtime connection).
    public func accessToken() async throws -> String {
        try await validSession().accessToken
    }

    public func setDisplayName(_ name: String, accountID: String) async throws {
        let body = try JSONEncoder().encode(["display_name": name])
        _ = try await raw(restPath("profiles", query: [URLQueryItem(name: "id", value: "eq.\(accountID)")]),
                          method: "PATCH", body: body, authorized: true)
    }

    // MARK: Notes

    /// Every note shared with or by the person signed in.
    public func noteHeads() async throws -> [RemoteNoteHead] {
        let rows: [NoteRow] = try await send(restPath("shared_notes", query: [
            URLQueryItem(name: "select", value: "id,owner_id,title,version,updated_at,updated_by,created_at"),
        ]))
        return rows.map(\.head)
    }

    public func note(id: UUID) async throws -> RemoteNote {
        let rows: [NoteRow] = try await send(restPath("shared_notes", query: [
            URLQueryItem(name: "id", value: "eq.\(id.uuidString.lowercased())"),
            // As text: decoded by `NoteDocument` itself, not as generic JSON.
            URLQueryItem(name: "select", value: "id,owner_id,title,version,updated_at,updated_by,created_at,document::text"),
        ]))
        guard let row = rows.first, let document = row.document else { throw CloudError.notFound }
        return RemoteNote(head: row.head, document: try NoteDocument.decode(Data(document.utf8)))
    }

    /// Shares a note for the first time (the person signed in owns it).
    public func createNote(id: UUID, document: NoteDocument) async throws -> RemoteNoteHead {
        let body = try Self.json(["id": id.uuidString.lowercased(), "title": document.title,
                                  "document": try JSONSerialization.jsonObject(with: document.encoded())])
        let rows: [NoteRow] = try await send(restPath("shared_notes", query: [
            URLQueryItem(name: "select", value: "id,owner_id,title,version,updated_at,updated_by,created_at"),
        ]), method: "POST", body: body, headers: ["Prefer": "return=representation"])
        guard let row = rows.first else { throw CloudError.server("The note wasn't shared.") }
        return row.head
    }

    /// Saves a new version of a shared note made from `baseVersion`; throws
    /// `CloudError.conflict` when someone saved another version first.
    public func saveNote(id: UUID, document: NoteDocument, baseVersion: Int) async throws -> Int {
        let body = try Self.json(["p_note": id.uuidString.lowercased(), "p_title": document.title,
                                  "p_document": try JSONSerialization.jsonObject(with: document.encoded()),
                                  "p_base_version": baseVersion])
        return try await send(rpcPath("save_note"), method: "POST", body: body)
    }

    /// Stops sharing a note: the server's copy goes, everyone else's copy stays theirs.
    public func deleteNote(id: UUID) async throws {
        _ = try await raw(restPath("shared_notes", query: [URLQueryItem(name: "id", value: "eq.\(id.uuidString.lowercased())")]),
                          method: "DELETE", body: nil, authorized: true)
    }

    // MARK: People

    public func members(of noteID: UUID, ownerID: String) async throws -> [CloudMember] {
        let note = noteID.uuidString.lowercased()
        struct MemberRow: Decodable { var user_id: String; var profile: CloudProfile? }
        struct InviteRow: Decodable { var email: String }
        async let memberRows: [MemberRow] = send(restPath("note_members", query: [
            URLQueryItem(name: "note_id", value: "eq.\(note)"),
            URLQueryItem(name: "select", value: "user_id,profile:profiles(id,email,display_name)"),
            URLQueryItem(name: "order", value: "added_at"),
        ]))
        async let inviteRows: [InviteRow] = send(restPath("note_invites", query: [
            URLQueryItem(name: "note_id", value: "eq.\(note)"), URLQueryItem(name: "select", value: "email"),
            URLQueryItem(name: "order", value: "created_at"),
        ]))
        async let owners = profiles([ownerID])
        let owner = try await owners.first
        var people = [CloudMember(kind: .owner, userID: ownerID, email: owner?.email ?? "", name: owner?.name ?? "Owner")]
        people += try await memberRows.map {
            CloudMember(kind: .member, userID: $0.user_id, email: $0.profile?.email ?? "", name: $0.profile?.name ?? "Someone")
        }
        people += try await inviteRows.map { CloudMember(kind: .invited, userID: nil, email: $0.email, name: $0.email) }
        return people
    }

    public func profiles(_ ids: [String]) async throws -> [CloudProfile] {
        let ids = Array(Set(ids)).sorted()
        guard !ids.isEmpty else { return [] }
        return try await send(restPath("profiles", query: [
            URLQueryItem(name: "id", value: "in.(\(ids.joined(separator: ",")))"),
            URLQueryItem(name: "select", value: "id,email,display_name"),
        ]))
    }

    public func invite(email: String, to noteID: UUID) async throws -> InviteOutcome {
        let body = try JSONEncoder().encode(["p_note": noteID.uuidString.lowercased(), "p_email": email])
        let outcome: String = try await send(rpcPath("share_note"), method: "POST", body: body)
        return InviteOutcome(rawValue: outcome) ?? .added
    }

    /// Takes someone (or an invitation, by email) off a note; with neither, the
    /// person signed in leaves it.
    public func remove(userID: String? = nil, email: String? = nil, from noteID: UUID) async throws {
        var body: [String: String] = ["p_note": noteID.uuidString.lowercased()]
        if let userID { body["p_user"] = userID }
        if let email { body["p_email"] = email }
        _ = try await raw(rpcPath("unshare_note"), method: "POST", body: try JSONEncoder().encode(body), authorized: true)
    }

    // MARK: Pictures

    public func upload(_ image: NoteImage, of noteID: UUID) async throws {
        let type = NoteImage.pixelSize(of: image.data) == nil ? "application/octet-stream" : Self.mimeType(of: image.data)
        _ = try await raw(storagePath("object/\(Self.imageBucket)/\(Self.imagePath(image.id, noteID))"), method: "POST",
                          body: image.data, authorized: true, headers: ["Content-Type": type, "x-upsert": "true"])
    }

    public func downloadImage(_ id: UUID, of noteID: UUID) async throws -> Data {
        try await raw(storagePath("object/authenticated/\(Self.imageBucket)/\(Self.imagePath(id, noteID))"),
                      method: "GET", body: nil, authorized: true).0
    }

    // MARK: Requests

    private func send<T: Decodable>(_ url: URL, method: String = "GET", body: Data? = nil,
                                    authorized: Bool = true, headers: [String: String] = [:]) async throws -> T {
        let (data, _) = try await raw(url, method: method, body: body, authorized: authorized, headers: headers)
        do {
            return try Self.decoder.decode(T.self, from: data)
        } catch {
            throw CloudError.server("Plico Cloud sent something unexpected. Is the project set up with schema.sql?")
        }
    }

    @discardableResult
    private func raw(_ url: URL, method: String, body: Data?, authorized: Bool,
                     headers: [String: String] = [:], retried: Bool = false) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.httpBody = body
        request.timeoutInterval = 30
        request.setValue(configuration.publishableKey, forHTTPHeaderField: "apikey")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
        if authorized {
            request.setValue("Bearer \(try await validSession().accessToken)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await transport.data(for: request)
        switch response.statusCode {
        case 200..<300:
            return (data, response)
        case 401 where authorized && !retried:
            // The token was revoked or expired early: refresh once, then give up.
            _ = try await refresh(force: true)
            return try await raw(url, method: method, body: body, authorized: authorized, headers: headers, retried: true)
        case 401:
            throw authorized ? CloudError.signedOut : CloudError.server(Self.message(in: data) ?? "Wrong email or password.")
        case 403: throw CloudError.forbidden
        case 404: throw CloudError.notFound
        case 409: throw Self.message(in: data)?.localizedCaseInsensitiveContains("version") == false
            ? CloudError.server(Self.message(in: data) ?? "Conflict") : CloudError.conflict
        default:
            throw CloudError.server(Self.message(in: data) ?? "Plico Cloud answered with error \(response.statusCode).")
        }
    }

    private func validSession() async throws -> OAuthTokens {
        guard let session else { throw CloudError.signedOut }
        if !session.isExpired(now: now()) { return session }
        return try await refresh(force: false)
    }

    private func refresh(force: Bool) async throws -> OAuthTokens {
        if let refreshing { return try await refreshing.value }
        guard let current = session, let refreshToken = current.refreshToken else { throw CloudError.signedOut }
        if !force, !current.isExpired(now: now()) { return current }
        let url = authPath("token", query: [URLQueryItem(name: "grant_type", value: "refresh_token")])
        let body = try JSONEncoder().encode(["refresh_token": refreshToken])
        let task = Task { () throws -> OAuthTokens in
            let data: Data
            do {
                data = try await raw(url, method: "POST", body: body, authorized: false).0
            } catch CloudError.server, CloudError.forbidden, CloudError.notFound {
                throw CloudError.signedOut
            }
            _ = try keep(data)
            guard let session else { throw CloudError.signedOut }
            return session
        }
        refreshing = task
        defer { refreshing = nil }
        do {
            return try await task.value
        } catch CloudError.signedOut {
            session = nil
            try? tokens.delete(account: Self.tokenAccount)
            throw CloudError.signedOut
        }
    }

    private func keep(_ data: Data) throws -> CloudAccount {
        guard let response = try? Self.decoder.decode(AuthResponse.self, from: data),
              let access = response.access_token, let user = response.user else {
            throw CloudError.server("Plico Cloud didn't start a session.")
        }
        let tokens = OAuthTokens(accessToken: access, refreshToken: response.refresh_token,
                                 expiresAt: now().addingTimeInterval(TimeInterval(response.expires_in ?? 3600)))
        session = tokens
        try self.tokens.save(tokens, account: Self.tokenAccount)
        let email = user.email ?? ""
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let metadata = (object?["user"] as? [String: Any])?["user_metadata"] as? [String: Any]
        let name = (metadata?["display_name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return CloudAccount(id: user.id, email: email, displayName: name ?? String(email.split(separator: "@").first ?? ""))
    }

    // MARK: Addresses

    private func authPath(_ path: String, query: [URLQueryItem] = []) -> URL { url("auth/v1/\(path)", query) }
    private func restPath(_ table: String, query: [URLQueryItem] = []) -> URL { url("rest/v1/\(table)", query) }
    private func rpcPath(_ function: String) -> URL { url("rest/v1/rpc/\(function)", []) }
    private func storagePath(_ path: String) -> URL { url("storage/v1/\(path)", []) }

    private func url(_ path: String, _ query: [URLQueryItem]) -> URL {
        var components = URLComponents(url: configuration.projectURL.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        // PostgREST filters use commas and parentheses; `+` would read as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url!
    }

    static func imagePath(_ id: UUID, _ noteID: UUID) -> String {
        "\(noteID.uuidString.lowercased())/\(id.uuidString.lowercased())"
    }

    private static func mimeType(of data: Data) -> String {
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if data.starts(with: [0xFF, 0xD8]) { return "image/jpeg" }
        if data.starts(with: [0x47, 0x49, 0x46]) { return "image/gif" }
        return "application/octet-stream"
    }

    private static func json(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    private static func message(in data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        for key in ["msg", "message", "error_description", "error"] {
            if let text = object[key] as? String, !text.isEmpty { return text }
        }
        return nil
    }

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            guard let date = CloudDates.parse(text) else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not a date: \(text)"))
            }
            return date
        }
        return decoder
    }()

    // MARK: Wire types

    private struct AuthResponse: Decodable {
        struct User: Decodable {
            var id: String
            var email: String?
        }
        var access_token: String?
        var refresh_token: String?
        var expires_in: Int?
        var user: User?
    }

    private struct NoteRow: Decodable {
        var id: UUID
        var owner_id: String
        var title: String
        var version: Int
        var updated_at: Date
        var updated_by: String?
        var created_at: Date
        var document: String?

        var head: RemoteNoteHead {
            RemoteNoteHead(id: id, ownerID: owner_id, title: title, version: version, updatedAt: updated_at,
                           updatedBy: updated_by, createdAt: created_at)
        }
    }
}

/// Postgres timestamps, with or without fractions of a second.
enum CloudDates {
    static func parse(_ text: String) -> Date? {
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: text) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: text)
    }
}
