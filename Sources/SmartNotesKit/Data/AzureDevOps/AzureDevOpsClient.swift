import Foundation

/// Where an Azure DevOps organization lives: `https://dev.azure.com/<org>`
/// (or an older `https://<org>.visualstudio.com`).
public struct AzureDevOpsOrganization: Codable, Equatable, Sendable {
    public var baseURL: URL

    /// Accepts the organization's name or any address in it
    /// ("contoso", "dev.azure.com/contoso/Project/_workitems", "contoso.visualstudio.com").
    public init?(_ text: String) {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("."), !text.contains("/") {
            text = "https://dev.azure.com/" + text
        } else if !text.lowercased().hasPrefix("http") {
            text = "https://" + text
        }
        guard let components = URLComponents(string: text), let host = components.host?.lowercased(),
              components.scheme?.lowercased() == "https" else { return nil }
        if host == "dev.azure.com" {
            guard let name = components.path.split(separator: "/").first.map(String.init), Self.isName(name) else { return nil }
            baseURL = URL(string: "https://dev.azure.com/\(name)")!
        } else if host.hasSuffix(".visualstudio.com") {
            let name = String(host.dropLast(".visualstudio.com".count))
            guard Self.isName(name) else { return nil }
            baseURL = URL(string: "https://\(name).visualstudio.com")!
        } else {
            return nil
        }
    }

    /// The organization's name, as shown in Settings.
    public var name: String {
        baseURL.host == "dev.azure.com" ? baseURL.lastPathComponent : String(baseURL.host?.split(separator: ".").first ?? "")
    }

    /// Where personal access tokens are made.
    public var tokensPage: URL { baseURL.appendingPathComponent("_usersSettings/tokens") }

    func workItemPage(project: String?, id: Int) -> URL {
        var url = baseURL
        if let project, !project.isEmpty { url.appendPathComponent(project) }
        return url.appendingPathComponent("_workitems/edit/\(id)")
    }

    private static func isName(_ name: String) -> Bool {
        !name.isEmpty && name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == "." }
    }
}

/// Who the token belongs to.
public struct AzureDevOpsIdentity: Codable, Equatable, Sendable {
    public var id: String
    public var displayName: String
}

public enum AzureDevOpsError: Error, Equatable, LocalizedError {
    case unauthorized
    case forbidden
    case offline
    case server(Int, String)

    public var errorDescription: String? {
        switch self {
        case .unauthorized: "Azure DevOps didn't accept the token. It may have expired: make a new one."
        case .forbidden: "The token can't read work items. Give it the Work Items (Read) scope."
        case .offline: "You're offline."
        case .server(let status, let message): message.isEmpty ? "Azure DevOps answered with error \(status)." : message
        }
    }
}

/// A User Story (or Bug, or any requirement) that concerns you, with what a note needs.
public struct FetchedWorkItem: Equatable, Sendable {
    public var draft: ExternalItemDraft
    /// The description and the acceptance criteria, as text (one paragraph per line).
    public var description: String
    public var acceptanceCriteria: String
}

/// Reads Azure DevOps with a personal access token (Work Items: Read). Never
/// writes there. Lists the requirements (User Stories, Product Backlog Items…)
/// that are assigned to you and still open, and those that @mention you.
public actor AzureDevOpsClient {
    private let organization: AzureDevOpsOrganization
    private let token: String
    private let transport: HTTPTransport
    /// The API version every call asks for.
    static let apiVersion = "7.1"

    public init(organization: AzureDevOpsOrganization, token: String, transport: HTTPTransport) {
        self.organization = organization
        self.token = token
        self.transport = transport
    }

    /// Checks the token and says whose it is.
    public func identity() async throws -> AzureDevOpsIdentity {
        // connectionData exists only as a preview API.
        let json = try await get("_apis/connectionData", query: [], version: "7.1-preview.1")
        guard let user = json["authenticatedUser"] as? [String: Any], let id = user["id"] as? String,
              id != "00000000-0000-0000-0000-000000000000" else { throw AzureDevOpsError.unauthorized }
        let name = (user["providerDisplayName"] as? String) ?? (user["customDisplayName"] as? String) ?? ""
        return AzureDevOpsIdentity(id: id, displayName: name)
    }

    /// The work items that concern `me`, newest change first (at most 200).
    public func workItems(for me: AzureDevOpsIdentity) async throws -> [FetchedWorkItem] {
        let requirement = "[System.WorkItemType] IN GROUP 'Microsoft.RequirementCategory'"
        let assigned = try await query("""
            SELECT [System.Id] FROM WorkItems WHERE \(requirement) AND [System.AssignedTo] = @Me \
            AND [System.State] NOT IN ('Closed', 'Done', 'Removed', 'Resolved', 'Completed') ORDER BY [System.ChangedDate] DESC
            """)
        // @RecentMentions (the last 30 days) is documented for the web portal
        // only: when the API refuses it, look for your name in the discussion
        // instead, and keep only what the comments confirm.
        var mentioned: [Int]
        var mentionsNeedChecking = false
        do {
            mentioned = try await query("SELECT [System.Id] FROM WorkItems WHERE \(requirement) AND [System.Id] IN (@RecentMentions) ORDER BY [System.ChangedDate] DESC")
        } catch AzureDevOpsError.server(let status, _) where status == 400 {
            let name = me.displayName.replacingOccurrences(of: "'", with: "''")
            mentioned = name.isEmpty ? [] : try await query("""
                SELECT [System.Id] FROM WorkItems WHERE \(requirement) AND [System.ChangedDate] >= @Today - 30 \
                AND [System.History] CONTAINS WORDS '\(name)' ORDER BY [System.ChangedDate] DESC
                """)
            mentionsNeedChecking = true
        }

        let assignedSet = Set(assigned)
        let ids = Array((assigned + mentioned.filter { !assignedSet.contains($0) }).prefix(200))
        guard !ids.isEmpty else { return [] }
        let json = try await get("_apis/wit/workitems", query: [
            URLQueryItem(name: "ids", value: ids.map(String.init).joined(separator: ",")),
            URLQueryItem(name: "errorPolicy", value: "omit"),
        ])
        let values = (json["value"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
        let byID = Dictionary(values.compactMap { item in (item["id"] as? Int).map { ($0, item) } }, uniquingKeysWith: { a, _ in a })

        var result: [FetchedWorkItem] = []
        for id in ids {
            guard let item = byID[id], let fields = item["fields"] as? [String: Any] else { continue }
            var entry: [String: Any] = ["id": id, "fields": fields, "assignedToMe": assignedSet.contains(id)]
            let project = fields["System.TeamProject"] as? String
            entry["url"] = organization.workItemPage(project: project, id: id).absoluteString
            if mentioned.contains(id) {
                // The comment that mentions you: who, when, what. A few at most.
                let mention = result.filter { $0.draft.workItem?.isMentioned == true }.count < 30
                    ? try? await latestMention(of: me, in: id, project: project) : nil
                if let mention {
                    entry["mentioned"] = true
                    entry["mentionedBy"] = mention.by
                    entry["mentionedAt"] = mention.at
                    entry["latestMention"] = mention.text
                } else if !mentionsNeedChecking {
                    entry["mentioned"] = true
                } else if !assignedSet.contains(id) {
                    continue // your name, but not a mention
                }
            }
            guard let draft = MentionsFolder.workItemDraft(from: entry, checkedAt: nil) else { continue }
            result.append(FetchedWorkItem(
                draft: draft,
                description: (fields["System.Description"] as? String).map(MentionsFolder.plainText) ?? "",
                acceptanceCriteria: (fields["Microsoft.VSTS.Common.AcceptanceCriteria"] as? String).map(MentionsFolder.plainText) ?? ""
            ))
        }
        return result
    }

    // MARK: Requests

    private func query(_ wiql: String) async throws -> [Int] {
        let json = try await send("_apis/wit/wiql", query: [URLQueryItem(name: "$top", value: "200")], body: ["query": wiql])
        return (json["workItems"] as? [Any] ?? []).compactMap { ($0 as? [String: Any])?["id"] as? Int }
    }

    private func latestMention(of me: AzureDevOpsIdentity, in id: Int, project: String?) async throws -> (by: String, at: String, text: String)? {
        guard let project else { return nil }
        let json = try await get("\(project)/_apis/wit/workItems/\(id)/comments",
                                 query: [URLQueryItem(name: "$top", value: "100")], version: "7.1-preview.4")
        let comments = (json["comments"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
        let mentions = comments.filter { comment in
            let text = comment["text"] as? String ?? ""
            return text.localizedCaseInsensitiveContains(me.id)
                || (!me.displayName.isEmpty && text.localizedCaseInsensitiveContains("@" + me.displayName))
        }
        guard let latest = mentions.max(by: { ($0["createdDate"] as? String ?? "") < ($1["createdDate"] as? String ?? "") }) else { return nil }
        let by = (latest["createdBy"] as? [String: Any])?["displayName"] as? String ?? ""
        return (by, latest["createdDate"] as? String ?? "", MentionsFolder.plainText(latest["text"] as? String ?? ""))
    }

    private func get(_ path: String, query: [URLQueryItem], version: String = apiVersion) async throws -> [String: Any] {
        try await send(path, query: query, body: nil, version: version)
    }

    private func send(_ path: String, query: [URLQueryItem], body: [String: Any]?, version: String = apiVersion) async throws -> [String: Any] {
        var components = URLComponents(url: organization.baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        components.queryItems = query + [URLQueryItem(name: "api-version", value: version)]
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 30
        request.setValue("Basic " + Data(":\(token)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let data: Data, response: HTTPURLResponse
        do {
            (data, response) = try await transport.data(for: request)
        } catch let error as URLError where [.notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .timedOut].contains(error.code) {
            throw AzureDevOpsError.offline
        }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        // Some resources are still preview in some organizations: ask again the way Azure says.
        if response.statusCode == 400, !version.contains("-preview"),
           (json?["message"] as? String)?.contains("-preview") == true {
            return try await send(path, query: query, body: body, version: version + "-preview")
        }
        switch response.statusCode {
        // A token it doesn't know gets the sign-in page (203, HTML), not a 401.
        case 200..<300 where response.statusCode != 203 && json != nil: return json!
        case 200..<300, 401: throw AzureDevOpsError.unauthorized
        case 403: throw AzureDevOpsError.forbidden
        default: throw AzureDevOpsError.server(response.statusCode, json?["message"] as? String ?? "")
        }
    }
}
