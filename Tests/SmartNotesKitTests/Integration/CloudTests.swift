import Foundation
import Testing
@testable import SmartNotesKit

/// A stand-in for a Supabase project set up with supabase/schema.sql: the
/// same addresses, answers and access rules, kept in memory.
final class FakeCloudServer: HTTPTransport, @unchecked Sendable {
    struct User { var id: String; var email: String; var name: String; var password: String }
    struct Row {
        var id: String, owner: String, title: String, document: String, version: Int
        var updatedAt: Date, updatedBy: String, createdAt: Date, members: Set<String> = []
    }

    private let lock = NSLock()
    private var users: [String: User] = [:]
    private var rows: [String: Row] = [:]
    private var invites: [String: Set<String>] = [:]
    private var images: [String: Data] = [:]
    private var tokens: [String: String] = [:] // access token → user
    private var refreshTokens: [String: String] = [:]
    private var issued = 0
    var expiresIn = 3600
    var refusesRefresh = false
    private(set) var log: [String] = []

    func addUser(email: String, name: String, password: String = "secret1") {
        lock.withLock { users[email] = User(id: UUID().uuidString.lowercased(), email: email, name: name, password: password) }
    }

    func note(_ id: UUID) -> Row? { lock.withLock { rows[id.uuidString.lowercased()] } }
    func imageCount() -> Int { lock.withLock { images.count } }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (status, body) = lock.withLock { handle(request) }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (body, response)
    }

    // MARK: Routes

    private func handle(_ request: URLRequest) -> (Int, Data) {
        let url = request.url!
        let path = url.path
        let query = Dictionary(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.map { ($0.name, $0.value ?? "") } ?? [],
                               uniquingKeysWith: { first, _ in first })
        let method = request.httpMethod ?? "GET"
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0, options: [.fragmentsAllowed]) } as? [String: Any] ?? [:]
        log.append("\(method) \(path)")
        guard request.value(forHTTPHeaderField: "apikey") == "test-key" else { return error(401, "No API key found in request") }

        if path == "/auth/v1/token" || path == "/auth/v1/signup" {
            return auth(path: path, grant: query["grant_type"], body: body)
        }
        let me = request.value(forHTTPHeaderField: "Authorization").flatMap { tokens[String($0.dropFirst("Bearer ".count))] }
        guard let me else { return error(401, "JWT expired") }
        if path == "/auth/v1/logout" { return (204, Data()) }

        switch (method, path) {
        case ("GET", "/rest/v1/shared_notes"):
            let visible = rows.values.filter { $0.owner == me || $0.members.contains(me) }
            let wanted = query["id"].map { String($0.dropFirst(3)) }
            let withDocument = query["select"]?.contains("document::text") == true
            return json(visible.filter { wanted == nil || $0.id == wanted }.map { row(of: $0, withDocument: withDocument) })
        case ("POST", "/rest/v1/shared_notes"):
            let id = body["id"] as! String
            if rows[id] != nil { return error(409, "duplicate key value violates unique constraint \"shared_notes_pkey\"") }
            let document = String(decoding: try! JSONSerialization.data(withJSONObject: body["document"]!), as: UTF8.self)
            let now = Date()
            rows[id] = Row(id: id, owner: me, title: body["title"] as? String ?? "", document: document, version: 1,
                           updatedAt: now, updatedBy: me, createdAt: now)
            return json([row(of: rows[id]!, withDocument: false)])
        case ("DELETE", "/rest/v1/shared_notes"):
            let id = String(query["id"]!.dropFirst(3))
            if rows[id]?.owner == me { rows[id] = nil }
            return (204, Data())
        case ("POST", "/rest/v1/rpc/save_note"):
            let id = body["p_note"] as! String
            guard var row = rows[id], row.owner == me || row.members.contains(me) else { return error(403, "not allowed") }
            guard row.version == body["p_base_version"] as? Int else { return error(409, "version conflict") }
            row.version += 1
            row.title = body["p_title"] as? String ?? ""
            row.document = String(decoding: try! JSONSerialization.data(withJSONObject: body["p_document"]!), as: UTF8.self)
            row.updatedAt = Date()
            row.updatedBy = me
            rows[id] = row
            return json(row.version)
        case ("POST", "/rest/v1/rpc/share_note"):
            let id = body["p_note"] as! String, email = (body["p_email"] as! String).lowercased()
            guard rows[id]?.owner == me || rows[id]?.members.contains(me) == true else { return error(403, "not allowed") }
            if let user = users[email] {
                rows[id]?.members.insert(user.id)
                return json("member")
            }
            invites[id, default: []].insert(email)
            return json("invited")
        case ("POST", "/rest/v1/rpc/unshare_note"):
            let id = body["p_note"] as! String
            if let user = body["p_user"] as? String { rows[id]?.members.remove(user) } else if body["p_email"] == nil { rows[id]?.members.remove(me) }
            if let email = body["p_email"] as? String { invites[id]?.remove(email) }
            return (204, Data())
        case ("GET", "/rest/v1/note_members"):
            let id = String(query["note_id"]!.dropFirst(3))
            return json((rows[id]?.members ?? []).sorted().map { member in
                ["user_id": member, "profile": profile(member) as Any]
            })
        case ("GET", "/rest/v1/note_invites"):
            let id = String(query["note_id"]!.dropFirst(3))
            return json((invites[id] ?? []).sorted().map { ["email": $0] })
        case ("GET", "/rest/v1/profiles"):
            let ids = query["id"]!.dropFirst("in.(".count).dropLast().split(separator: ",").map(String.init)
            return json(ids.compactMap(profile))
        case ("POST", _) where path.hasPrefix("/storage/v1/object/note-images/"):
            images[String(path.dropFirst("/storage/v1/object/note-images/".count))] = request.httpBody
            return json(["Key": path])
        case ("GET", _) where path.hasPrefix("/storage/v1/object/authenticated/note-images/"):
            guard let data = images[String(path.dropFirst("/storage/v1/object/authenticated/note-images/".count))] else { return error(404, "Object not found") }
            return (200, data)
        default:
            return error(404, "No route for \(method) \(path)")
        }
    }

    private func auth(path: String, grant: String?, body: [String: Any]) -> (Int, Data) {
        let user: User
        if path == "/auth/v1/signup" {
            let email = body["email"] as! String
            let name = (body["data"] as? [String: String])?["display_name"] ?? ""
            user = User(id: UUID().uuidString.lowercased(), email: email, name: name, password: body["password"] as! String)
            users[email] = user
            for (note, emails) in invites where emails.contains(email) {
                rows[note]?.members.insert(user.id)
                invites[note]?.remove(email)
            }
        } else if grant == "refresh_token" {
            guard !refusesRefresh, let id = refreshTokens[body["refresh_token"] as? String ?? ""],
                  let found = users.values.first(where: { $0.id == id }) else {
                return error(400, "Invalid Refresh Token: Refresh Token Not Found")
            }
            user = found
        } else {
            guard let found = users[body["email"] as? String ?? ""], found.password == body["password"] as? String else {
                return error(400, "Invalid login credentials")
            }
            user = found
        }
        issued += 1
        let access = "token-\(issued)", refresh = "refresh-\(issued)"
        tokens[access] = user.id
        refreshTokens[refresh] = user.id
        return json(["access_token": access, "refresh_token": refresh, "expires_in": expiresIn,
                     "user": ["id": user.id, "email": user.email, "user_metadata": ["display_name": user.name, "email_verified": true]]])
    }

    private func profile(_ id: String) -> [String: String]? {
        users.values.first { $0.id == id }.map { ["id": $0.id, "email": $0.email, "display_name": $0.name] }
    }

    private func row(of row: Row, withDocument: Bool) -> [String: Any] {
        var object: [String: Any] = [
            "id": row.id, "owner_id": row.owner, "title": row.title, "version": row.version,
            "updated_at": Self.date(row.updatedAt), "updated_by": row.updatedBy, "created_at": Self.date(row.createdAt),
        ]
        if withDocument { object["document"] = row.document }
        return object
    }

    private static func date(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    private func json(_ object: Any) -> (Int, Data) {
        (200, try! JSONSerialization.data(withJSONObject: object, options: [.fragmentsAllowed]))
    }

    private func error(_ status: Int, _ message: String) -> (Int, Data) {
        (status, try! JSONSerialization.data(withJSONObject: ["message": message]))
    }
}

/// A realtime socket that never hears anything (the tests check for changes themselves).
final class SilentSocket: RealtimeSocket, @unchecked Sendable {
    func send(_ text: String) async throws {}
    func receive() async throws -> String {
        try await Task.sleep(for: .seconds(3600))
        throw CancellationError()
    }
    func close() {}
}

/// Sharing a note on Plico Cloud between two people, each with their own Mac.
@MainActor
@Suite struct CloudSharingTests {
    private func makeApp(_ server: FakeCloudServer) throws -> AppModel {
        let deps = try AppDependencies.inMemory()
        deps.cloudTransport = server
        deps.cloudSocket = { _ in SilentSocket() }
        deps.cloudPushDelay = .zero
        deps.cloudPollInterval = .seconds(3600)
        let app = AppModel(dependencies: deps)
        #expect(app.cloud.configure(address: "https://plico-test.supabase.co/", key: "test-key"))
        return app
    }

    private func signIn(_ app: AppModel, _ email: String) async {
        await app.cloud.signIn(email: email, password: "secret1")
        await app.cloud.settle()
    }

    /// Makes a note in `app` and opens it.
    private func makeNote(_ app: AppModel, _ rows: [String]) -> UUID {
        app.notes.createNote()
        let editor = app.notes.editor!
        editor.setTitle("Trip")
        editor.setContent(RichText(plain: rows[0]), ofBlock: editor.note.blocks[0].id)
        for text in rows.dropFirst() {
            let last = editor.note.blocks.last!
            editor.splitBlock(last.id, atUTF16Offset: last.content.utf16Length)
            editor.setContent(RichText(plain: text), ofBlock: editor.note.blocks.last!.id)
        }
        editor.flush()
        return editor.note.id
    }

    private func rows(_ app: AppModel, _ id: UUID) throws -> [String] {
        try #require(try app.dependencies.notes.note(id: id)).blocks.map(\.content.plainText)
    }

    private func edit(_ app: AppModel, row index: Int, to text: String) {
        let editor = app.notes.editor!
        editor.setContent(RichText(plain: text), ofBlock: editor.note.blocks[index].id)
        editor.flush()
    }

    private func setUpPair() async throws -> (FakeCloudServer, AppModel, AppModel) {
        let server = FakeCloudServer()
        server.addUser(email: "alice@example.com", name: "Alice")
        server.addUser(email: "bob@example.com", name: "Bob")
        let alice = try makeApp(server), bob = try makeApp(server)
        await signIn(alice, "alice@example.com")
        await signIn(bob, "bob@example.com")
        #expect(alice.cloud.account?.displayName == "Alice" && bob.cloud.account?.displayName == "Bob")
        return (server, alice, bob)
    }

    @Test func aSharedNoteReachesThePersonAndTheirChangesComeBack() async throws {
        let (server, alice, bob) = try await setUpPair()
        let id = makeNote(alice, ["Book flights", "Pack"])
        #expect(try await alice.cloud.invite("Bob@Example.com ", to: id) == .added)
        #expect(alice.cloud.isShared(id) && alice.cloud.isOwner(of: id))
        #expect(alice.cloud.members[id]?.map(\.name) == ["Alice", "Bob"])

        bob.cloud.syncNow()
        await bob.cloud.settle()
        #expect(try rows(bob, id) == ["Book flights", "Pack"])
        #expect(bob.cloud.isShared(id) && !bob.cloud.isOwner(of: id))
        #expect(try bob.dependencies.notes.note(id: id)?.title == "Trip")

        bob.notes.select(id)
        edit(bob, row: 1, to: "Pack the tent")
        await bob.cloud.settle()
        #expect(server.note(id)?.version == 2)

        alice.cloud.syncNow()
        await alice.cloud.settle()
        // The open editor shows it, and it's saved.
        #expect(alice.notes.editor?.note.blocks.map(\.content.plainText) == ["Book flights", "Pack the tent"])
        #expect(try rows(alice, id) == ["Book flights", "Pack the tent"])
        // It's in Alice's history as Bob's.
        let versions = try alice.dependencies.history.versions(of: id)
        #expect(versions.first?.author.name == "Bob")
    }

    @Test func changesMadeAtTheSameTimeAreMerged() async throws {
        let (server, alice, bob) = try await setUpPair()
        let id = makeNote(alice, ["One", "Two"])
        _ = try await alice.cloud.invite("bob@example.com", to: id)
        bob.cloud.syncNow()
        await bob.cloud.settle()
        bob.notes.select(id)

        // Alice saves first; Bob, who hasn't seen it, saves next.
        edit(alice, row: 0, to: "One by Alice")
        await alice.cloud.settle()
        edit(bob, row: 1, to: "Two by Bob")
        await bob.cloud.settle()
        #expect(server.note(id)?.version == 3)
        #expect(try rows(bob, id) == ["One by Alice", "Two by Bob"])

        alice.cloud.syncNow()
        await alice.cloud.settle()
        #expect(try rows(alice, id) == ["One by Alice", "Two by Bob"])
    }

    @Test func picturesTravelWithTheNote() async throws {
        let (server, alice, bob) = try await setUpPair()
        let id = makeNote(alice, ["Look"])
        let picture = TestImages.image()
        let editor = try #require(alice.notes.editor)
        #expect(editor.insertImages([picture], relativeTo: editor.note.blocks[0].id, placeAfter: true))
        editor.flush()
        _ = try await alice.cloud.invite("bob@example.com", to: id)
        #expect(server.imageCount() == 1)

        bob.cloud.syncNow()
        await bob.cloud.settle()
        let received = try #require(try bob.dependencies.notes.note(id: id)).blocks.compactMap(\.image)
        #expect(received.map(\.id) == [picture.id] && received.first?.data == picture.data)
    }

    @Test func someoneWithoutAnAccountGetsTheNoteWhenTheyMakeOne() async throws {
        let server = FakeCloudServer()
        server.addUser(email: "alice@example.com", name: "Alice")
        let alice = try makeApp(server)
        await signIn(alice, "alice@example.com")
        let id = makeNote(alice, ["Hello"])
        #expect(try await alice.cloud.invite("carla@example.com", to: id) == .invited)
        #expect(alice.cloud.members[id]?.map(\.kind) == [.owner, .invited])

        let carla = try makeApp(server)
        await carla.cloud.signUp(email: "carla@example.com", password: "secret1", name: "Carla")
        await carla.cloud.settle()
        #expect(carla.cloud.account?.displayName == "Carla")
        #expect(try rows(carla, id) == ["Hello"])
    }

    @Test func leavingOrDeletingForGoodDoesntBringTheNoteBack() async throws {
        let (server, alice, bob) = try await setUpPair()
        let id = makeNote(alice, ["Shared"])
        _ = try await alice.cloud.invite("bob@example.com", to: id)
        bob.cloud.syncNow()
        await bob.cloud.settle()
        #expect(bob.cloud.isShared(id))

        bob.notes.moveToTrash(id)
        bob.notes.deletePermanently(id)
        await bob.cloud.settle()
        #expect(server.note(id)?.members.isEmpty == true)
        bob.cloud.syncNow()
        await bob.cloud.settle()
        #expect(try bob.dependencies.notes.note(id: id) == nil)

        // The owner stops sharing: the copy on the server goes, hers stays.
        try await alice.cloud.stopSharing(id)
        #expect(server.note(id) == nil && !alice.cloud.isShared(id))
        #expect(try rows(alice, id) == ["Shared"])
    }

    @Test func aSessionThatCantBeRenewedSignsOut() async throws {
        let server = FakeCloudServer()
        server.addUser(email: "alice@example.com", name: "Alice")
        server.expiresIn = 0
        server.refusesRefresh = true
        let alice = try makeApp(server)
        await alice.cloud.signIn(email: "alice@example.com", password: "secret1")
        await alice.cloud.settle()
        #expect(!alice.cloud.isSignedIn)
        #expect(alice.cloud.authMessage?.contains("Sign in again") == true)
    }

    @Test func aWrongPasswordSaysSo() async throws {
        let server = FakeCloudServer()
        server.addUser(email: "alice@example.com", name: "Alice")
        let alice = try makeApp(server)
        await alice.cloud.signIn(email: "alice@example.com", password: "nope123")
        #expect(!alice.cloud.isSignedIn && alice.cloud.authMessage == "Invalid login credentials")
    }

    @Test func projectAddressesAreChecked() {
        #expect(CloudConfiguration(address: "https://abc.supabase.co/", key: " k ")?.projectURL.absoluteString == "https://abc.supabase.co")
        #expect(CloudConfiguration(address: "http://abc.supabase.co", key: "k") == nil)
        #expect(CloudConfiguration(address: "http://localhost:54321", key: "k") != nil)
        #expect(CloudConfiguration(address: "https://abc.supabase.co", key: "") == nil)
        let realtime = CloudConfiguration(address: "https://abc.supabase.co", key: "k")!.realtimeURL.absoluteString
        #expect(realtime == "wss://abc.supabase.co/realtime/v1/websocket?apikey=k&vsn=1.0.0")
    }
}

/// The realtime protocol: joining a note's channel, who's in it, "saved" messages.
@MainActor
@Suite struct RealtimeTests {
    final class RecordingSocket: RealtimeSocket, @unchecked Sendable {
        private let lock = NSLock()
        private var sentTexts: [String] = []
        private var incoming: [String] = []
        private var waiting: CheckedContinuation<String, Error>?

        var sent: [[String: Any]] {
            lock.withLock { sentTexts }.compactMap { (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any] }
        }

        func send(_ text: String) async throws { lock.withLock { sentTexts.append(text) } }

        func receive() async throws -> String {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock {
                    if !incoming.isEmpty { continuation.resume(returning: incoming.removeFirst()) } else { waiting = continuation }
                }
            }
        }

        func deliver(_ object: [String: Any]) {
            let text = String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
            lock.withLock {
                if let waiting { self.waiting = nil; waiting.resume(returning: text) } else { incoming.append(text) }
            }
        }

        func close() {}
    }

    private func settle() async {
        for _ in 0..<20 { await Task.yield(); try? await Task.sleep(for: .milliseconds(2)) }
    }

    @Test func joiningShowsWhoElseIsThere() async throws {
        let socket = RecordingSocket()
        let connection = RealtimeConnection(configuration: CloudConfiguration(address: "https://abc.supabase.co", key: "k")!,
                                            myID: "me", accessToken: { "jwt" }, makeSocket: { _ in socket })
        var people: [Collaborator] = []
        var messages: [String] = []
        connection.onPresence = { _, found in people = found }
        connection.onMessage = { _, event, payload in messages.append("\(event) \(payload["version"] ?? "")") }
        let note = UUID()
        let topic = "realtime:note:\(note.uuidString.lowercased())"
        connection.join(note, name: "Alex", email: "a@example.com", page: 0)
        await settle()

        let join = try #require(socket.sent.first { $0["event"] as? String == "phx_join" })
        #expect(join["topic"] as? String == topic)
        let payload = try #require(join["payload"] as? [String: Any])
        #expect(payload["access_token"] as? String == "jwt")
        #expect(((payload["config"] as? [String: Any])?["private"] as? Bool) == true)

        socket.deliver(["topic": topic, "event": "phx_reply", "ref": join["ref"]!, "payload": ["status": "ok", "response": [:] as [String: Any]]])
        await settle()
        let track = try #require(socket.sent.first { $0["event"] as? String == "presence" })
        #expect(((track["payload"] as? [String: Any])?["payload"] as? [String: Any])?["name"] as? String == "Alex")

        socket.deliver(["topic": topic, "event": "presence_state", "payload": [
            "me": ["metas": [["phx_ref": "1", "name": "Alex", "page": 0]]],
            "giulia": ["metas": [["phx_ref": "2", "name": "Giulia", "email": "g@example.com", "page": 2]]],
        ]])
        await settle()
        #expect(people.map(\.name) == ["Giulia"] && people.first?.page == 2)

        socket.deliver(["topic": topic, "event": "presence_diff", "payload": [
            "joins": ["marco": ["metas": [["phx_ref": "3", "name": "Marco", "page": 0]]]],
            "leaves": ["giulia": ["metas": [["phx_ref": "2"]]]],
        ]])
        await settle()
        #expect(people.map(\.name) == ["Marco"])

        socket.deliver(["topic": topic, "event": "broadcast", "payload": ["type": "broadcast", "event": "saved", "payload": ["version": 4]]])
        await settle()
        #expect(messages == ["saved 4"])

        connection.broadcast(note, event: "saved", payload: ["version": 5])
        await settle()
        #expect(socket.sent.contains { ($0["payload"] as? [String: Any])?["event"] as? String == "saved" })

        connection.leave(note)
        await settle()
        #expect(people.isEmpty)
        #expect(socket.sent.contains { $0["event"] as? String == "phx_leave" })
    }

    @Test func avatarsAreStableAndUseInitials() {
        #expect(CollaboratorAvatar.initials("Giulia Rossi") == "GR")
        #expect(CollaboratorAvatar.initials("marco@example.com") == "ME")
        #expect(CollaboratorAvatar.initials("") == "?")
        #expect(CollaboratorAvatar.number("abc") == CollaboratorAvatar.number("abc"))
    }
}

@Suite struct CloudSetupScriptTests {
    /// The script Settings copies is the one in supabase/schema.sql.
    @Test func theCopiedScriptIsTheSchemaFile() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let file = try String(contentsOf: root.appendingPathComponent("supabase/schema.sql"), encoding: .utf8)
        #expect(CloudSetupScript.sql + "\n" == file || CloudSetupScript.sql == file)
    }
}
