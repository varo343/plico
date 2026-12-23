import Foundation
import Testing
@testable import SmartNotesKit

@MainActor
@Suite(.serialized) struct WorkItemsFolderTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("PlicoWorkItems-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func model(folder: URL) throws -> (OutlookModel, AppDependencies) {
        let deps = try AppDependencies.inMemory()
        let preferences = OutlookPreferences(defaults: UserDefaults(suiteName: "SNWorkItems.\(UUID().uuidString)")!)
        let model = OutlookModel(repository: deps.externalItems, integrationStates: deps.integrationStates,
                                 session: OutlookSession(tokenStore: InMemoryTokenStore()), preferences: preferences, mentionsFolder: folder)
        return (model, deps)
    }

    private func run(_ items: String, complete: Bool = true) -> Data {
        Data(#"{"source": "azure-devops", "checkedAt": "2026-12-21T09:00:00+01:00", "complete": \#(complete), "workItems": [\#(items)]}"#.utf8)
    }

    private let assigned = #"""
    {"id": 101, "title": "Export to CSV", "type": "User Story", "state": "Active", "project": "Core",
     "iteration": "Core\\Sprint 42", "priority": 2, "storyPoints": 5, "tags": ["export", "csv"],
     "assignedTo": "Alex", "assignedToMe": true, "changedAt": "2026-12-20T10:00:00Z",
     "url": "https://dev.azure.com/org/Core/_workitems/edit/101", "description": "<div>As a user</div><div>I want CSV</div>"}
    """#
    private let mentioned = #"""
    {"id": 202, "title": "Login banner", "type": "User Story", "state": "New", "mentioned": true,
     "mentionedBy": "Ada", "mentionedAt": "2026-12-21T08:00:00Z", "latestMention": "@Alex can you look?",
     "url": "javascript:alert(1)"}
    """#
    private let restStyle = #"""
    {"id": 303, "fields": {"System.Title": "From the REST API", "System.WorkItemType": "User Story", "System.State": "Resolved",
     "System.IterationPath": "Core\\Sprint 41", "System.Tags": "a; b", "System.AssignedTo": {"displayName": "Alex"},
     "Microsoft.VSTS.Common.Priority": 1, "System.ChangedDate": "2026-12-19T10:00:00Z"}}
    """#

    @Test func aRunFileBecomesWorkItems() throws {
        let batch = try #require(MentionsFolder.batch(from: run([assigned, mentioned, restStyle, #"{"title": "no id"}"#].joined(separator: ","))))
        #expect(batch.isWorkItems && batch.isComplete)
        #expect(batch.drafts.map(\.subject) == ["Export to CSV", "Login banner", "From the REST API"])
        let first = try #require(batch.drafts[0].workItem)
        #expect(first.id == 101 && first.iteration == "Sprint 42" && first.priority == 2 && first.storyPoints == 5)
        #expect(first.tags == ["export", "csv"] && first.isAssignedToMe && !first.isMentioned)
        #expect(batch.drafts[0].preview == "As a user\nI want CSV")
        #expect(batch.drafts[0].webUrl == URL(string: "https://dev.azure.com/org/Core/_workitems/edit/101"))
        let second = try #require(batch.drafts[1].workItem)
        #expect(second.isMentioned && !second.isAssignedToMe && second.mentionedBy == "Ada")
        #expect(batch.drafts[1].preview == "@Alex can you look?" && batch.drafts[1].webUrl == nil)
        #expect(batch.drafts[1].receivedAt == ISO8601DateFormatter().date(from: "2026-12-21T08:00:00Z"))
        let third = try #require(batch.drafts[2].workItem)
        #expect(third.state == "Resolved" && third.isDone && third.tags == ["a", "b"] && third.assignedTo == "Alex")
        #expect(batch.drafts.allSatisfy { $0.key.provider == .azureDevOps && $0.key.accountId == MentionsFolder.workItemsAccountID })
    }

    @Test func workItemsShowInMentionsAndACompleteRunReplacesThem() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (model, _) = try model(folder: folder)
        #expect(!model.showsWorkItems)

        try run([assigned, mentioned, restStyle].joined(separator: ",")).write(to: folder.appendingPathComponent("azure-devops-1.json"))
        model.importMentionsFolder()
        #expect(model.showsWorkItems && !model.showsFolderMentions)
        // Newest first; finished ones last.
        #expect(model.items.map(\.subject) == ["Login banner", "Export to CSV", "From the REST API"])
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("azure-devops-1.json").path))

        // Dismissed stays dismissed; a complete run drops what isn't in it any more.
        let login = try #require(model.items.first { $0.workItem?.id == 202 })
        model.dismiss(login.id)
        try run([assigned, mentioned].joined(separator: ",")).write(to: folder.appendingPathComponent("azure-devops-2.json"))
        model.importMentionsFolder()
        #expect(model.items.map(\.subject) == ["Export to CSV"])

        // An incomplete run only adds.
        try run(restStyle, complete: false).write(to: folder.appendingPathComponent("azure-devops-3.json"))
        model.importMentionsFolder()
        #expect(model.items.count == 2)
    }

    @Test func theSourceFilterAndNotesFromWorkItems() throws {
        let folder = try folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let (model, _) = try model(folder: folder)
        let email = #"{"messages": [{"subject": "Q4 review", "receivedAt": "2026-12-21T10:00:00Z"}], "checkedAt": "2026-12-21T10:00:00Z"}"#
        try Data(email.utf8).write(to: folder.appendingPathComponent("a-outlook.json"))
        try run(assigned).write(to: folder.appendingPathComponent("b-azure.json"))
        model.importMentionsFolder()
        #expect(model.showsWorkItems && model.showsFolderMentions)
        #expect(model.items.map(\.subject) == ["Q4 review", "Export to CSV"])
        model.source = .workItems
        #expect(model.items.map(\.subject) == ["Export to CSV"])
        model.source = .emails
        #expect(model.items.map(\.subject) == ["Q4 review"])
        model.source = .all

        let story = try #require(model.items.first { $0.workItem != nil })
        let note = model.makeNote(from: story, rank: "i")
        #expect(note.title == "#101 Export to CSV")
        // What it is, a link back, its description, then a checklist to start from.
        let types = note.blocks.sorted { $0.rank < $1.rank }.map(\.type)
        #expect(Array(types.prefix(3)) == [.paragraph, .paragraph, .heading3])
        #expect(Array(types.suffix(2)) == [.heading3, .checklistItem])
        #expect(note.blocks[0].content.plainText == "User Story #101 · Active · Sprint 42 · Priority 2")
        #expect(note.blocks[1].content.runs.first?.link == story.webUrl)
        #expect(note.sourceExternalItemId == story.id)
    }
}
