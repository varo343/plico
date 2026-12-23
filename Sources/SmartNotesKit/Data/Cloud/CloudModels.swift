import Foundation

/// The Supabase project Plico Cloud runs on: its address and its publishable
/// ("anon") key. Neither is secret (every copy of the app carries them); what
/// each person can read is decided by the project's row-level security.
public struct CloudConfiguration: Codable, Hashable, Sendable {
    public var projectURL: URL
    public var publishableKey: String

    public init(projectURL: URL, publishableKey: String) {
        self.projectURL = projectURL
        self.publishableKey = publishableKey
    }

    /// Nil unless the address is an https URL (or a local one) and the key isn't empty.
    public init?(address: String, key: String) {
        var trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let host = url.host, !host.isEmpty, !key.isEmpty,
              url.scheme == "https" || (url.scheme == "http" && ["localhost", "127.0.0.1"].contains(host)) else { return nil }
        self.init(projectURL: url, publishableKey: key)
    }

    var realtimeURL: URL {
        var components = URLComponents(url: projectURL.appending(path: "realtime/v1/websocket"), resolvingAgainstBaseURL: false)!
        components.scheme = projectURL.scheme == "http" ? "ws" : "wss"
        components.queryItems = [URLQueryItem(name: "apikey", value: publishableKey), URLQueryItem(name: "vsn", value: "1.0.0")]
        return components.url!
    }
}

/// The person signed in to Plico Cloud.
public struct CloudAccount: Codable, Hashable, Sendable {
    public var id: String
    public var email: String
    public var displayName: String

    public init(id: String, email: String, displayName: String) {
        self.id = id
        self.email = email
        self.displayName = displayName
    }

    public var author: NoteAuthor { NoteAuthor(id: id, name: displayName.isEmpty ? email : displayName) }
}

public struct CloudProfile: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var email: String
    public var displayName: String

    public init(id: String, email: String, displayName: String) {
        self.id = id
        self.email = email
        self.displayName = displayName
    }

    public var name: String { displayName.isEmpty ? email : displayName }

    enum CodingKeys: String, CodingKey {
        case id, email
        case displayName = "display_name"
    }
}

/// A shared note on the server, without its content.
public struct RemoteNoteHead: Hashable, Sendable {
    public var id: UUID
    public var ownerID: String
    public var title: String
    public var version: Int
    public var updatedAt: Date
    public var updatedBy: String?
    public var createdAt: Date
}

public struct RemoteNote: Sendable {
    public var head: RemoteNoteHead
    public var document: NoteDocument
}

/// Someone a note is shared with: the owner, a member, or an invitation
/// waiting for its person to make an account.
public struct CloudMember: Hashable, Sendable, Identifiable {
    public enum Kind: Hashable, Sendable { case owner, member, invited }
    public var kind: Kind
    public var userID: String?
    public var email: String
    public var name: String

    public var id: String { userID ?? "invite:\(email)" }
}

public enum InviteOutcome: String, Sendable {
    /// They have an account: the note is in their list the next time Plico checks.
    case added = "member"
    /// No account yet: they get the note when they make one with this email.
    case invited
}

public enum SignUpOutcome: Sendable {
    case signedIn(CloudAccount)
    /// The project asks new accounts to confirm their email first.
    case confirmEmail
}

public enum CloudError: LocalizedError, Equatable {
    case notConfigured
    case signedOut
    case conflict
    case forbidden
    case notFound
    case server(String)

    public var errorDescription: String? {
        switch self {
        case .notConfigured: "Plico Cloud isn't set up. Add your Supabase project in Settings ▸ Integrations ▸ Supabase."
        case .signedOut: "You're signed out of Plico Cloud."
        case .conflict: "Someone else saved this note at the same time."
        case .forbidden: "You don't have access to this note anymore."
        case .notFound: "This note isn't shared anymore."
        case .server(let message): message
        }
    }
}

/// A shared note's link on this Mac: which server version it last saw.
public struct SharedNoteLink: Equatable, Sendable {
    public var noteID: UUID
    public var ownerID: String
    public var accountID: String
    public var remoteVersion: Int
    /// The document of `remoteVersion`: changes are merged from it.
    public var base: NoteDocument
    public var uploadedImages: Set<UUID>
    public var lastSyncedAt: Date?

    public init(noteID: UUID, ownerID: String, accountID: String, remoteVersion: Int, base: NoteDocument,
                uploadedImages: Set<UUID>, lastSyncedAt: Date?) {
        self.noteID = noteID
        self.ownerID = ownerID
        self.accountID = accountID
        self.remoteVersion = remoteVersion
        self.base = base
        self.uploadedImages = uploadedImages
        self.lastSyncedAt = lastSyncedAt
    }
}

@MainActor
public protocol SharedNoteLinkRepository: AnyObject {
    func link(for noteID: UUID) throws -> SharedNoteLink?
    func allLinks() throws -> [SharedNoteLink]
    func save(_ link: SharedNoteLink) throws
    func deleteLink(for noteID: UUID) throws
}
