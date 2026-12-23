import Foundation
import Testing
@testable import SmartNotesKit

/// Answers like Azure DevOps' REST API, for one organization and one user.
final class FakeAzureDevOps: HTTPTransport, @unchecked Sendable {
    struct Item {
        var id: Int
        var title: String
        var state = "Active"
        var description = "<div>Users can export.</div><div>Up to 10k rows.</div>"
        var criteria = "<ul><li>Exports CSV</li><li>Shows progress</li></ul>"
        var assignedToMe = false
        var mentionedBy: String?
    }

    let me = (id: "1d4c-me", name: "Alex Rivera")
    var token = "good-token"
    var items: [Item] = []
    /// Like the documentation says: @RecentMentions only in the web portal.
    var refusesRecentMentions = false
    /// An organization where every resource is still preview.
    var previewOnly = false
    private(set) var requests: [URLRequest] = []
    private let lock = NSLock()

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { requests.append(request) }
        let url = request.url!
        func answer(_ status: Int, _ json: Any) -> (Data, HTTPURLResponse) {
            (try! JSONSerialization.data(withJSONObject: json), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        guard request.value(forHTTPHeaderField: "Authorization") == "Basic " + Data(":\(token)".utf8).base64EncodedString() else {
            return (Data("<html>Sign in</html>".utf8), HTTPURLResponse(url: url, statusCode: 203, httpVersion: nil, headerFields: nil)!)
        }
        let path = url.path
        let version = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "api-version" }!.value!
        // Like Azure: connectionData, and here the comments too, answer only a preview version.
        if (previewOnly || path.hasSuffix("/_apis/connectionData") || path.hasSuffix("/comments")) && !version.contains("-preview") {
            return answer(400, ["message": "The requested version \"\(version)\" of the resource is under preview. The -preview flag must be supplied in the api-version for such requests. For example: \"\(version)-preview\""])
        }
        if path.hasSuffix("/_apis/connectionData") {
            return answer(200, ["authenticatedUser": ["id": me.id, "providerDisplayName": me.name]])
        }
        if path.hasSuffix("/_apis/wit/wiql") {
            let body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as! [String: String]
            let wiql = body["query"]!
            #expect(wiql.contains("IN GROUP 'Microsoft.RequirementCategory'"))
            let ids: [Int]
            if wiql.contains("@RecentMentions") {
                if refusesRecentMentions { return answer(400, ["message": "The macro '@RecentMentions' is not supported."]) }
                ids = items.filter { $0.mentionedBy != nil }.map(\.id)
            } else if wiql.contains("[System.History] CONTAINS WORDS 'Alex Rivera'") {
                // Your name in the discussion: mentions, and one where you were only named.
                ids = items.filter { $0.mentionedBy != nil }.map(\.id) + [999]
            } else {
                #expect(wiql.contains("[System.AssignedTo] = @Me"))
                ids = items.filter { $0.assignedToMe && !["Closed", "Done"].contains($0.state) }.map(\.id)
            }
            return answer(200, ["workItems": ids.map { ["id": $0] }])
        }
        if path.hasSuffix("/_apis/wit/workitems") {
            let ids = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "ids" }!.value!
                .split(separator: ",").compactMap { Int($0) }
            let all = items + [Item(id: 999, title: "Named, not mentioned")]
            return answer(200, ["value": all.filter { ids.contains($0.id) }.map { item in
                ["id": item.id, "fields": [
                    "System.Id": item.id, "System.Title": item.title, "System.WorkItemType": "User Story",
                    "System.State": item.state, "System.TeamProject": "Plico App", "System.IterationPath": "Plico App\\Sprint 7",
                    "System.AssignedTo": ["displayName": item.assignedToMe ? me.name : "Sam Lee"],
                    "System.ChangedDate": "2026-12-20T10:00:00Z",
                    "System.Description": item.description, "Microsoft.VSTS.Common.AcceptanceCriteria": item.criteria,
                ] as [String: Any]]
            }])
        }
        if path.contains("/_apis/wit/workItems/"), path.hasSuffix("/comments") {
            #expect(path.contains("/Plico App/")) // the project's name in the path
            let id = Int(url.deletingLastPathComponent().lastPathComponent)!
            let item = items.first { $0.id == id }
            var comments: [[String: Any]] = [["text": "Unrelated", "createdBy": ["displayName": "Sam Lee"], "createdDate": "2026-12-01T09:00:00Z"]]
            if let by = item?.mentionedBy {
                comments.append(["text": "<div><a href=\"#\" data-vss-mention=\"version:2.0,\(me.id)\">@\(me.name)</a> can you check the export?</div>",
                                 "createdBy": ["displayName": by], "createdDate": "2026-12-21T09:00:00Z"])
            } else {
                comments.append(["text": "Alex Rivera was here", "createdBy": ["displayName": "Sam Lee"], "createdDate": "2026-12-21T09:00:00Z"])
            }
            return answer(200, ["comments": comments])
        }
        return answer(404, ["message": "Not found"])
    }
}

@MainActor
@Suite struct AzureDevOpsTests {
    @Test func organizationAcceptsTheUsualAddresses() {
        #expect(AzureDevOpsOrganization("contoso")?.baseURL.absoluteString == "https://dev.azure.com/contoso")
        #expect(AzureDevOpsOrganization("https://dev.azure.com/contoso/Plico%20App/_workitems")?.baseURL.absoluteString == "https://dev.azure.com/contoso")
        #expect(AzureDevOpsOrganization("dev.azure.com/contoso")?.name == "contoso")
        #expect(AzureDevOpsOrganization("contoso.visualstudio.com")?.baseURL.absoluteString == "https://contoso.visualstudio.com")
        #expect(AzureDevOpsOrganization("http://dev.azure.com/contoso") == nil)
        #expect(AzureDevOpsOrganization("https://example.com/contoso") == nil)
        #expect(AzureDevOpsOrganization("") == nil)
    }

    private func makeApp(_ server: FakeAzureDevOps) throws -> AppModel {
        let deps = try AppDependencies.inMemory()
        deps.azureDevOpsTransport = server
        return AppModel(dependencies: deps)
    }

    private func sampleServer(refusesRecentMentions: Bool = false) -> FakeAzureDevOps {
        let server = FakeAzureDevOps()
        server.refusesRecentMentions = refusesRecentMentions
        server.items = [
            .init(id: 101, title: "Export to CSV", assignedToMe: true),
            .init(id: 102, title: "Dark mode for reports", description: "", criteria: "", mentionedBy: "Sam Lee"),
            .init(id: 103, title: "Old login page", state: "Closed", assignedToMe: true),
        ]
        return server
    }

    @Test func aWrongTokenIsRefusedAndNothingIsKept() async throws {
        let server = sampleServer()
        let app = try makeApp(server)
        let problem = await app.workItems.connect(organization: "contoso", token: "bad")
        #expect(problem?.contains("token") == true)
        #expect(!app.workItems.isConnected)
        #expect(try app.dependencies.azureDevOpsTokens.load(account: WorkItemsModel.tokenAccount) == nil)
    }

    @Test func connectingBringsYourStoriesToMentionsOnly() async throws {
        let server = sampleServer()
        let app = try makeApp(server)
        #expect(await app.workItems.connect(organization: "https://dev.azure.com/contoso", token: "good-token") == nil)
        #expect(app.workItems.identity?.displayName == "Alex Rivera")
        #expect(try app.dependencies.azureDevOpsTokens.load(account: WorkItemsModel.tokenAccount)?.accessToken == "good-token")

        // Mentions: the open one assigned to you and the one mentioning you; not the closed one.
        let listed = app.outlook.items.compactMap(\.workItem)
        #expect(Set(listed.map(\.id)) == [101, 102])
        let mention = try #require(listed.first { $0.id == 102 })
        #expect(mention.isMentioned && mention.mentionedBy == "Sam Lee")
        let mentionItem = try #require(app.outlook.items.first { $0.workItem?.id == 102 })
        #expect(mentionItem.preview == "@Alex Rivera can you check the export?")
        #expect(mentionItem.webUrl?.absoluteString == "https://dev.azure.com/contoso/Plico%20App/_workitems/edit/102")

        // No note until you make one; refreshing makes none either.
        #expect(try app.dependencies.notes.allNotes().isEmpty)
        await app.workItems.refresh()
        #expect(try app.dependencies.notes.allNotes().isEmpty)
    }

    @Test func createNoteFromAStoryHasItsDetailsAndIsMadeOnce() async throws {
        let server = sampleServer()
        let app = try makeApp(server)
        await app.workItems.connect(organization: "contoso", token: "good-token")
        let exportItem = try #require(app.outlook.items.first { $0.workItem?.id == 101 })
        #expect(app.noteID(forMention: exportItem) == nil)
        app.createNote(fromMention: exportItem)
        #expect(app.destination == .notes)

        let export = try #require(try app.dependencies.notes.allNotes().first { $0.title == "#101 Export to CSV" })
        let texts = export.blocks.sorted { $0.rank < $1.rank }.map { ($0.type, $0.content.plainText) }
        #expect(texts.first?.1 == "User Story #101 · Active · Sprint 7")
        #expect(texts.contains { $0 == (.paragraph, "Open in Azure DevOps") })
        #expect(texts.contains { $0 == (.paragraph, "Up to 10k rows.") })
        #expect(texts.filter { $0.0 == .checklistItem }.map(\.1) == ["Exports CSV", "Shows progress", ""])

        // Again: the same note opens.
        #expect(app.noteID(forMention: exportItem) == export.id)
        app.notes.select(nil)
        app.createNote(fromMention: exportItem)
        #expect(app.notes.selectedNoteID == export.id)
        #expect(try app.dependencies.notes.allNotes().count == 1)

        // In the Trash it doesn't count: a new one can be made.
        app.notes.moveToTrash(export.id)
        #expect(app.noteID(forMention: exportItem) == nil)

        let dark = try #require(app.outlook.items.first { $0.workItem?.id == 102 })
        app.createNote(fromMention: dark)
        let darkNote = try #require(try app.dependencies.notes.allNotes().first { $0.title == "#102 Dark mode for reports" })
        #expect(darkNote.blocks.contains { $0.type == .quote && $0.content.plainText.contains("can you check the export") })
        #expect(darkNote.blocks.contains { $0.content.plainText == "Sam Lee mentioned you:" })
    }

    @Test func withoutRecentMentionsTheCommentsDecide() async throws {
        let server = sampleServer(refusesRecentMentions: true)
        let app = try makeApp(server)
        await app.workItems.connect(organization: "contoso", token: "good-token")
        // 102 mentions you in a comment; 999 only has your name in it.
        #expect(Set(app.outlook.items.compactMap(\.workItem?.id)) == [101, 102])
        #expect(app.outlook.items.first { $0.workItem?.id == 102 }?.workItem?.isMentioned == true)
    }

    @Test func previewOnlyResourcesAreAskedAgainWithPreview() async throws {
        let server = sampleServer()
        server.previewOnly = true
        let app = try makeApp(server)
        #expect(await app.workItems.connect(organization: "contoso", token: "good-token") == nil)
        #expect(Set(app.outlook.items.compactMap(\.workItem?.id)) == [101, 102])
    }

    @Test func goneFromAzureMeansGoneFromMentionsButTheNoteStays() async throws {
        let server = sampleServer()
        let app = try makeApp(server)
        await app.workItems.connect(organization: "contoso", token: "good-token")
        app.createNote(fromMention: try #require(app.outlook.items.first { $0.workItem?.id == 101 }))
        server.items[0].state = "Closed"
        await app.workItems.refresh()
        #expect(app.outlook.items.compactMap(\.workItem?.id) == [102])
        #expect(try app.dependencies.notes.allNotes().contains { $0.title == "#101 Export to CSV" })

        app.workItems.disconnect()
        #expect(app.outlook.items.isEmpty)
        #expect(try app.dependencies.azureDevOpsTokens.load(account: WorkItemsModel.tokenAccount) == nil)
        #expect(try app.dependencies.notes.allNotes().count == 1)
    }

    @Test func storiesFromStorieInClaudeCodeWaitInMentions() throws {
        let app = try makeApp(FakeAzureDevOps())
        let json = #"{"source": "azure-devops", "complete": true, "workItems": [{"id": 7, "title": "Bulk edit", "state": "Active", "assignedToMe": true, "description": "<p>Edit many rows.</p>"}]}"#
        let batch = try #require(MentionsFolder.batch(from: Data(json.utf8)))
        try app.dependencies.externalItems.upsert(batch.drafts, syncedAt: .now)
        app.outlook.workItemsUpdated(checkedAt: .now) // as the folder import does
        let item = try #require(app.outlook.items.first { $0.workItem?.id == 7 })
        #expect(try app.dependencies.notes.allNotes().isEmpty)
        app.createNote(fromMention: item)
        let notes = try app.dependencies.notes.allNotes()
        #expect(notes.map(\.title) == ["#7 Bulk edit"])
        #expect(notes[0].blocks.contains { $0.content.plainText == "Edit many rows." })
    }

    @Test func anExpiredTokenSaysSo() async throws {
        let server = sampleServer()
        let app = try makeApp(server)
        await app.workItems.connect(organization: "contoso", token: "good-token")
        server.token = "rotated"
        await app.workItems.refresh()
        guard case .failed(let message) = app.workItems.status else { Issue.record("expected a failure"); return }
        #expect(message.contains("expired"))
    }
}
