import Foundation

/// Mentions handed to Plico as JSON files in a folder, instead of through
/// Microsoft Graph: written by an agent reading Outlook on the web, or by a
/// flow (Power Automate) saving them to a synced folder. Plico reads each
/// file, keeps its messages like synced ones and deletes the file.
///
/// A file holds one run (`{"checkedAt": …, "messages": [ … ]}`), a list of
/// messages or one message. A message needs a subject and a date, and is read
/// loosely so Graph-style names work too:
/// `id`, `subject`, `from` (`{"name", "address"}`, Graph's
/// `{"emailAddress": {…}}` or a plain address), `receivedAt` /
/// `receivedDateTime` (ISO 8601), `preview` / `bodyPreview`, `webLink` /
/// `webUrl`, `internetMessageId`.
///
/// Azure DevOps work items come the same way (`/storie` in Claude Code, through
/// the Azure DevOps MCP server): `{"source": "azure-devops", "checkedAt": …,
/// "complete": true, "workItems": [ … ]}`. A work item needs an `id` and a
/// `title`; see `workItemDraft(from:checkedAt:)` for the other fields. A
/// complete run is the whole list: work items missing from it (closed,
/// reassigned) leave Plico.
public enum MentionsFolder {
    /// Messages from the folder are kept under this account.
    public static let accountID = "outlook-web"
    /// Work items from the folder are kept under this account.
    public static let workItemsAccountID = "azure-devops"
    public static let workItemsRule = "workItems"

    /// `~/Library/Application Support/SmartNotes/Mentions Inbox`.
    public static func defaultURL() throws -> URL {
        try PersistenceController.defaultStoreURL().deletingLastPathComponent()
            .appendingPathComponent("Mentions Inbox", isDirectory: true)
    }

    public struct Batch: Equatable, Sendable {
        public var drafts: [ExternalItemDraft]
        /// When the source looked (the run's `checkedAt`), if it said.
        public var checkedAt: Date?
        /// Work items rather than emails.
        public var isWorkItems = false
        /// The run lists everything that matches (work items only).
        public var isComplete = false
    }

    /// Nil when the data isn't JSON of a known shape.
    public static func batch(from data: Data) -> Batch? {
        guard let json = try? JSONSerialization.jsonObject(with: data) else { return nil }
        if let run = json as? [String: Any], let items = run["workItems"] as? [[String: Any]] {
            let checkedAt = (run["checkedAt"] as? String).flatMap(date)
            return Batch(drafts: items.compactMap { workItemDraft(from: $0, checkedAt: checkedAt) }, checkedAt: checkedAt,
                         isWorkItems: true, isComplete: run["complete"] as? Bool ?? false)
        }
        if let run = json as? [String: Any], let messages = run["messages"] as? [[String: Any]] {
            return Batch(drafts: messages.compactMap(draft), checkedAt: (run["checkedAt"] as? String).flatMap(date))
        }
        if let messages = json as? [[String: Any]] { return Batch(drafts: messages.compactMap(draft), checkedAt: nil) }
        if let message = json as? [String: Any], let draft = draft(from: message) { return Batch(drafts: [draft], checkedAt: nil) }
        return nil
    }

    static func draft(from message: [String: Any]) -> ExternalItemDraft? {
        func string(_ keys: String...) -> String? {
            for key in keys {
                if let value = message[key] as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return value.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            return nil
        }
        guard let subject = string("subject", "Subject"),
              let receivedAt = string("receivedAt", "receivedDateTime", "DateTimeReceived").flatMap(date) else { return nil }
        let (senderName, senderAddress) = sender(message["from"] ?? message["From"] ?? message["sender"])
        let internetMessageId = string("internetMessageId", "InternetMessageId")
        // Same message, same card: the source's ID, else what identifies it.
        let externalId = string("id", "Id") ?? internetMessageId
            ?? [senderAddress ?? senderName ?? "", subject, ISO8601DateFormatter().string(from: receivedAt)].joined(separator: "|")
        let webUrl = string("webLink", "webUrl", "WebLink").flatMap(URL.init(string:))
            .flatMap { $0.scheme?.lowercased() == "https" && LinkValidator.isAllowed($0) ? $0 : nil }
        return ExternalItemDraft(
            key: ExternalItemKey(provider: .outlook, accountId: accountID, externalId: externalId),
            internetMessageId: internetMessageId, subject: subject, senderName: senderName, senderAddress: senderAddress,
            preview: String((string("preview", "bodyPreview", "BodyPreview") ?? "").prefix(1000)),
            receivedAt: receivedAt, webUrl: webUrl, importRule: OutlookImportScope.mentions.rawValue
        )
    }

    /// One work item: `id` (number), `title`, `type`, `state`, `project`,
    /// `iteration` (path or name), `areaPath`, `priority`, `storyPoints`, `tags`
    /// (list, or "a; b"), `assignedTo`, `assignedToMe`, `mentioned`,
    /// `mentionedBy`, `mentionedAt`, `changedAt`, `url`, `description`,
    /// `latestMention` (the comment that mentions you). Field names from the
    /// REST API (`System.Title`…) are read too.
    static func workItemDraft(from item: [String: Any], checkedAt: Date?) -> ExternalItemDraft? {
        let fields = item["fields"] as? [String: Any] ?? [:]
        func value(_ keys: String...) -> Any? {
            for key in keys {
                if let value = item[key] ?? fields[key], !(value is NSNull) { return value }
            }
            return nil
        }
        func string(_ keys: String...) -> String? {
            for key in keys {
                let raw = item[key] ?? fields[key]
                // Identity fields come as {"displayName": …} from the REST API.
                let text = (raw as? String) ?? ((raw as? [String: Any])?["displayName"] as? String)
                if let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty { return text }
            }
            return nil
        }
        func number(_ keys: String...) -> Double? {
            for key in keys {
                if let value = (item[key] ?? fields[key]) as? NSNumber { return value.doubleValue }
                if let text = (item[key] ?? fields[key]) as? String, let value = Double(text) { return value }
            }
            return nil
        }
        func flag(_ key: String) -> Bool { (value(key) as? Bool) ?? ((value(key) as? NSNumber)?.boolValue ?? false) }

        guard let id = number("id", "System.Id").map({ Int($0) }), id > 0,
              let title = string("title", "System.Title") else { return nil }
        let tags: [String] = (value("tags") as? [String])
            ?? (string("tags", "System.Tags")?.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) } ?? [])
        let iteration = string("iteration", "iterationPath", "System.IterationPath")
            .map { $0.split(separator: "\\").last.map(String.init) ?? $0 }
        let assignedToMe = flag("assignedToMe")
        let mentioned = flag("mentioned")
        let mentionedAt = string("mentionedAt").flatMap(date)
        let changedAt = string("changedAt", "System.ChangedDate").flatMap(date)
        let info = WorkItemInfo(
            id: id,
            type: string("type", "System.WorkItemType") ?? "Work Item",
            state: string("state", "System.State") ?? "",
            project: string("project", "System.TeamProject"),
            iteration: iteration,
            areaPath: string("areaPath", "System.AreaPath"),
            priority: number("priority", "Microsoft.VSTS.Common.Priority").map { Int($0) },
            storyPoints: number("storyPoints", "Microsoft.VSTS.Scheduling.StoryPoints"),
            tags: tags.filter { !$0.isEmpty },
            assignedTo: string("assignedTo", "System.AssignedTo"),
            // A run that doesn't say why: it was asked for the items assigned to you.
            isAssignedToMe: assignedToMe || !mentioned,
            isMentioned: mentioned,
            mentionedBy: string("mentionedBy"),
            mentionedAt: mentionedAt,
            changedAt: changedAt
        )
        let url = string("url", "webUrl", "link").flatMap(URL.init(string:))
            .flatMap { $0.scheme?.lowercased() == "https" && LinkValidator.isAllowed($0) ? $0 : nil }
        let preview = string("latestMention") ?? string("description", "System.Description").map(plainText) ?? ""
        return ExternalItemDraft(
            key: ExternalItemKey(provider: .azureDevOps, accountId: workItemsAccountID, externalId: String(id)),
            subject: title, senderName: info.mentionedBy ?? info.assignedTo, senderAddress: nil,
            preview: String(preview.prefix(1000)),
            receivedAt: mentionedAt ?? changedAt ?? checkedAt ?? Date(),
            webUrl: url, importRule: workItemsRule, workItem: info
        )
    }

    /// Work item descriptions are HTML: their text, on one line per paragraph.
    static func plainText(_ html: String) -> String {
        guard html.contains("<") else { return html }
        let text = HTMLTables.inline(html.replacing(/(?i)<\/(p|div|li|h\d)>/, with: "<br>")).plainText
        return text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    private static func sender(_ value: Any?) -> (String?, String?) {
        if let address = value as? String {
            return address.contains("@") ? (nil, address) : (address, nil)
        }
        guard var fields = value as? [String: Any] else { return (nil, nil) }
        if let inner = fields["emailAddress"] as? [String: Any] { fields = inner }
        let name = (fields["name"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let address = (fields["address"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return (name, address)
    }

    private static func date(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }

    /// What one look at the folder brought in.
    public struct ImportResult: Equatable, Sendable {
        /// The latest `checkedAt` (or now) of the email files read; nil if none.
        public var mentionsCheckedAt: Date?
        /// The same for work item files.
        public var workItemsCheckedAt: Date?
    }

    /// Reads every `.json` file in `folder` into `repository` and deletes it.
    /// A file that can't be read is left as it is, for a look later.
    @MainActor
    public static func importAll(in folder: URL, into repository: ExternalItemRepository, now: Date) -> ImportResult {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        var result = ImportResult()
        for file in files.filter({ $0.pathExtension.lowercased() == "json" }).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard let data = try? Data(contentsOf: file), let batch = batch(from: data) else {
                Log.app.error("Mentions folder: skipped a file that isn't a mentions file")
                continue
            }
            do {
                try repository.upsert(batch.drafts, syncedAt: now)
                if batch.isWorkItems, batch.isComplete {
                    // Closed or reassigned since the last run: gone from the list.
                    let current = Set(batch.drafts.map(\.key))
                    let stale = try repository.items(provider: .azureDevOps, accountId: workItemsAccountID, includeDismissed: true)
                        .map(\.dedupeKey).filter { !current.contains($0) }
                    try repository.remove(keys: stale)
                }
                try? FileManager.default.removeItem(at: file)
                let checkedAt = batch.checkedAt ?? now
                if batch.isWorkItems {
                    result.workItemsCheckedAt = max(result.workItemsCheckedAt ?? .distantPast, checkedAt)
                } else {
                    result.mentionsCheckedAt = max(result.mentionsCheckedAt ?? .distantPast, checkedAt)
                }
            } catch {
                Log.app.error("Mentions folder: saving failed: \(String(describing: error), privacy: .public)")
            }
        }
        return result
    }

    /// `importAll`, for callers that only need to know when anything was read.
    @MainActor
    public static func importFiles(in folder: URL, into repository: ExternalItemRepository, now: Date) -> Date? {
        let result = importAll(in: folder, into: repository, now: now)
        return [result.mentionsCheckedAt, result.workItemsCheckedAt].compactMap { $0 }.max()
    }
}

/// Calls `onChange` (on the main queue) when files are added to a folder.
final class FolderWatcher: @unchecked Sendable {
    private let source: DispatchSourceFileSystemObject

    init?(folder: URL, onChange: @escaping @MainActor () -> Void) {
        let descriptor = open(folder.path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: [.write, .rename], queue: .main)
        source.setEventHandler { MainActor.assumeIsolated { onChange() } }
        source.setCancelHandler { close(descriptor) }
        source.resume()
    }

    deinit { source.cancel() }
}
