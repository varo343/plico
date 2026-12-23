import AppKit
import SwiftUI

/// List column of Mentions: connection status, email cards and the User
/// Stories from Azure DevOps.
struct MentionsView: View {
    let outlook: OutlookModel
    let openSettings: () -> Void
    var openAzureDevOps: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if ConnectionStatusLine.hasSomethingToSay(outlook) {
                ConnectionStatusLine(outlook: outlook)
                    .padding(.horizontal, SNSpacing.m)
                    .padding(.bottom, SNSpacing.s)
            }
            content
        }
    }

    @ViewBuilder
    private var content: some View {
        if outlook.source == .workItems && outlook.items.isEmpty {
            EmptyState(symbol: "checklist", tint: SNColor.borderSubtle, title: "No User Stories",
                       message: outlook.showsWorkItems
                           ? "None is assigned to you or mentions you. Plico checks again every ten minutes."
                           : "Connect Azure DevOps in Settings: the User Stories assigned to you or that mention you come here, and each new one becomes a note.") {
                if !outlook.showsWorkItems {
                    Button("Azure DevOps Settings", action: openAzureDevOps).buttonStyle(SNCapsuleButtonStyle())
                }
            }
        } else if outlook.account == nil && !outlook.isShowingSamples && !outlook.showsFolderMentions && !outlook.showsWorkItems {
            switch outlook.status {
            case .connecting:
                EmptyState(symbol: "envelope", tint: SNColor.accentSun, title: "Waiting for Microsoft sign-in…",
                           message: "Finish signing in in the window that opened.")
            case .failed(let message):
                EmptyState(symbol: "exclamationmark.triangle", tint: SNColor.accentCoral, title: "Couldn't connect", message: message) {
                    Button("Try Again") { Task { await outlook.connect() } }.buttonStyle(SNCapsuleButtonStyle())
                    Button("Outlook Settings", action: openSettings).buttonStyle(SNCapsuleButtonStyle())
                }
            case .disconnected:
                EmptyState(symbol: "envelope", tint: SNColor.accentMint, title: "Connect Outlook",
                           message: "Show emails where someone @mentions you. Read-only. Plico never changes your mailbox.") {
                    Button("Connect Outlook") { Task { await outlook.connect() } }.buttonStyle(SNCapsuleButtonStyle())
                    Button("Connect Azure DevOps", action: openAzureDevOps).buttonStyle(SNCapsuleButtonStyle())
                }
            default:
                EmptyState(symbol: "checklist", tint: SNColor.accentSun, title: "Bring in what concerns you",
                           message: "Connect Azure DevOps: the User Stories assigned to you or that @mention you come here, and each new one becomes a note. Emails need Outlook and a Microsoft app registration.") {
                    VStack(spacing: SNSpacing.xs) {
                        Button("Connect Azure DevOps", action: openAzureDevOps).buttonStyle(SNCapsuleButtonStyle())
                        Button("Set Up Outlook", action: openSettings).buttonStyle(SNCapsuleButtonStyle())
                        Button("Preview with Sample Emails") { outlook.showSamples(true) }.buttonStyle(SNCapsuleButtonStyle())
                    }
                }
            }
        } else if outlook.items.isEmpty {
            EmptyState(symbol: outlook.scope == .mentions ? "at" : "tray", tint: SNColor.borderSubtle,
                       title: emptyTitle, message: outlook.scope.explanation)
        } else {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(outlook.items) { item in
                        Group {
                            if let info = item.workItem {
                                WorkItemCard(item: item, info: info, isSelected: item.id == outlook.selectedItemID) { outlook.select(item.id) }
                            } else {
                                MentionCard(item: item, isSelected: item.id == outlook.selectedItemID) { outlook.select(item.id) }
                            }
                        }
                        .glidingHoverRow(item.id)
                    }
                }
                .glidingHover()
                .padding(.horizontal, SNSpacing.xs)
                .padding(.bottom, SNSpacing.l)
                .snAnimation(SNMotion.snappy, value: outlook.items.map(\.id))
            }
        }
    }

    private var emptyTitle: String {
        switch outlook.scope {
        case .mentions: "No emails mention you"
        case .flagged: "No flagged emails"
        case .inbox: "Your inbox is empty"
        }
    }
}

/// "Sample emails" while not connected, and Retry / Reconnect when needed.
struct ConnectionStatusLine: View {
    let outlook: OutlookModel

    static func hasSomethingToSay(_ outlook: OutlookModel) -> Bool {
        switch outlook.status {
        case .needsReconnect, .failed: true
        default: outlook.isShowingSamples && outlook.source != .workItems
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SNSpacing.xs) {
            // Samples only: real emails and stories need no line saying where they came from.
            if outlook.isShowingSamples, outlook.source != .workItems {
                HStack(spacing: 6) {
                    Circle().fill(SNColor.borderSubtle).frame(width: 7, height: 7)
                    Text("Sample emails · not connected")
                        .font(.system(size: 11.5))
                        .foregroundStyle(SNColor.textSecondary)
                        .lineLimit(1)
                }
            }
            switch outlook.status {
            case .needsReconnect(let message):
                banner(message, action: "Reconnect") { Task { await outlook.connect() } }
            case .failed(let message):
                banner(message, action: "Retry") { Task { await outlook.refresh() } }
            default:
                EmptyView()
            }
        }
    }

    private func banner(_ message: String, action: String, perform: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: SNSpacing.xs) {
            Text(message).font(.system(size: 11.5)).foregroundStyle(SNColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(action, action: perform).buttonStyle(SNCapsuleButtonStyle())
        }
        .padding(SNSpacing.xs)
        .background(SNColor.accentCoral.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct MentionCard: View {
    let item: ExternalItem
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(item.senderName ?? item.senderAddress ?? "Unknown sender")
                        .font(.system(size: 13, weight: item.isSeenLocally ? .medium : .bold))
                        .foregroundStyle(SNColor.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(item.receivedAt, format: .relative(presentation: .named))
                        .font(.system(size: 11))
                        .foregroundStyle(SNColor.textSecondary)
                        .lineLimit(1)
                }
                Text(item.subject)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(SNColor.textPrimary)
                    .lineLimit(1)
                if !item.preview.isEmpty {
                    Text(item.preview)
                        .font(.system(size: 12))
                        .foregroundStyle(SNColor.textSecondary)
                        .lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, SNSpacing.s)
            .padding(.vertical, 10)
            .background {
                let shape = RoundedRectangle(cornerRadius: SNRadius.standard)
                // The hover highlight is the list's (`glidingHover`), under this card.
                shape.fill(SNColor.card).overlay(shape.strokeBorder(SNColor.borderSubtle, lineWidth: 1))
                    .shadow(color: .black.opacity(0.05), radius: 2, y: 1)
                    .opacity(isSelected ? 1 : 0)
            }
            .contentShape(RoundedRectangle(cornerRadius: SNRadius.standard))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Mentions header controls: filter and refresh.
struct MentionsHeaderControls: View {
    let outlook: OutlookModel
    var workItems: WorkItemsModel?
    @State private var spins = 0

    var body: some View {
        HStack(spacing: 2) {
            SNDropdown(minWidth: 230, showsChevron: false) {
                var entries: [SNMenuEntry] = []
                if outlook.showsWorkItems {
                    entries.append(.header("Source"))
                    entries += MentionsSource.allCases.map { source in
                        .item(SNMenuItem(title: source.title, icon: source.symbol, isChecked: outlook.source == source) { outlook.source = source })
                    }
                }
                if outlook.source != .workItems {
                    entries.append(.header("Emails"))
                    entries += OutlookImportScope.allCases.map { scope in
                        .item(SNMenuItem(title: scope.title, icon: scope.symbol, isChecked: outlook.scope == scope) { outlook.scope = scope })
                    }
                }
                return entries
            } label: {
                MotionIcon(symbol: outlook.source == .workItems ? MentionsSource.workItems.symbol : outlook.scope.symbol, size: 12, weight: .semibold)
            }
            .foregroundStyle(SNColor.textPrimary)
            .hoverLabel(outlook.source == .workItems ? "Showing: User Stories" : "Showing: \(outlook.scope.title)" + (outlook.source == .emails ? "" : " and User Stories"))

            Button {
                spins += 1
                Task {
                    await outlook.refresh()
                    await workItems?.refresh()
                }
            } label: {
                MotionIcon(symbol: "arrow.clockwise", size: 12, weight: .semibold)
                    .rotationEffect(.degrees(outlook.status == .syncing || workItems?.status == .syncing ? 360 : 0))
                    .iconMotion(for: "arrow.clockwise", on: spins)
            }
            .buttonStyle(SNIconButtonStyle())
            .foregroundStyle(SNColor.textPrimary)
            .disabled((outlook.account == nil && workItems?.isConnected != true) || outlook.status == .syncing || workItems?.status == .syncing)
            .hoverLabel(outlook.account == nil ? "Check Azure DevOps now" : workItems?.isConnected == true ? "Refresh Outlook and Azure DevOps" : "Refresh from Outlook")
            .accessibilityLabel("Refresh")
        }
    }
}

extension OutlookImportScope {
    var symbol: String {
        switch self {
        case .mentions: "at"
        case .flagged: "flag"
        case .inbox: "tray"
        }
    }
}

/// The selected email in the note card.
struct MentionDetailView: View {
    let outlook: OutlookModel
    /// Whether this email or story already has a note: the button opens it.
    var hasNote: (ExternalItem) -> Bool = { _ in false }
    let createNote: (ExternalItem) -> Void

    var body: some View {
        if let item = outlook.selectedItem, let info = item.workItem {
            WorkItemDetailView(item: item, info: info, outlook: outlook, hasNote: hasNote(item), createNote: createNote)
                .id(item.id)
                .transition(.opacity)
        } else if let item = outlook.selectedItem {
            ScrollView {
                VStack(alignment: .leading, spacing: SNSpacing.m) {
                    Text(item.subject).font(SNFont.title).foregroundStyle(SNColor.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: SNSpacing.xs) {
                        SNBadge(text: tag(for: item), tone: item.importRule == OutlookImportScope.mentions.rawValue ? .sun : .neutral)
                        Text(senderLine(item)).font(.system(size: 12.5)).foregroundStyle(SNColor.textSecondary)
                    }
                    if !item.preview.isEmpty {
                        HStack(alignment: .top, spacing: SNSpacing.s) {
                            RoundedRectangle(cornerRadius: 1.5).fill(SNColor.borderSubtle).frame(width: 3)
                            Text(item.preview).font(SNFont.body).foregroundStyle(SNColor.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Text("Preview only — the full email stays in Outlook.")
                            .font(.system(size: 11)).foregroundStyle(SNColor.textSecondary)
                    }
                    HStack(spacing: SNSpacing.xs) {
                        Button { createNote(item) } label: {
                            HStack(spacing: 4) { MotionIcon(symbol: hasNote(item) ? "note.text" : "square.and.pencil", size: 11, weight: .semibold); Text(hasNote(item) ? "Open Note" : "Create Note") }
                        }
                        .buttonStyle(SNCapsuleButtonStyle())
                        if let url = item.webUrl {
                            Button { NSWorkspace.shared.open(url) } label: {
                                HStack(spacing: 4) { MotionIcon(symbol: "envelope", size: 11, weight: .semibold); Text("Open in Outlook") }
                            }
                            .buttonStyle(SNCapsuleButtonStyle())
                        }
                        Button { outlook.dismiss(item.id) } label: {
                            HStack(spacing: 4) { MotionIcon(symbol: "xmark.circle", size: 11, weight: .semibold); Text("Dismiss") }
                        }
                        .buttonStyle(SNCapsuleButtonStyle())
                        .hoverLabel("Hides it here only. Outlook isn't changed.")
                    }
                }
                .frame(maxWidth: 680, alignment: .leading)
                .padding(.horizontal, SNSpacing.xl + SNSpacing.xs)
                .padding(.top, SNSpacing.xxs)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(item.id)
            .transition(.opacity)
        } else {
            EmptyState(symbol: outlook.source == .workItems ? "checklist" : "envelope.open", tint: SNColor.borderSubtle,
                       title: outlook.source == .workItems ? "Select a User Story" : (outlook.source == .all && outlook.showsWorkItems ? "Select an email or a User Story" : "Select an email"),
                       message: outlook.items.isEmpty ? "" : "Turn it into a note with one click.")
        }
    }

    private func tag(for item: ExternalItem) -> String {
        OutlookImportScope(rawValue: item.importRule)?.tag ?? "Outlook"
    }

    private func senderLine(_ item: ExternalItem) -> String {
        let sender = [item.senderName, item.senderAddress].compactMap { $0 }.joined(separator: " · ")
        return "\(sender) — \(item.receivedAt.formatted(date: .abbreviated, time: .shortened))"
    }
}

extension OutlookImportScope {
    var tag: String {
        switch self {
        case .mentions: "Mentions you"
        case .flagged: "Flagged"
        case .inbox: "Inbox"
        }
    }
}

extension MentionsSource {
    var symbol: String {
        switch self {
        case .all: "tray.full"
        case .emails: "envelope"
        case .workItems: "checklist"
        }
    }
}

/// A User Story in the Mentions list: number, state and sprint, title, why it's here.
struct WorkItemCard: View {
    let item: ExternalItem
    let info: WorkItemInfo
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("#\(info.id)")
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(SNColor.textSecondary)
                    WorkItemStateBadge(state: info.state, isDone: info.isDone)
                    if let iteration = info.iteration {
                        Text(iteration).font(.system(size: 11)).foregroundStyle(SNColor.textSecondary).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Text(item.receivedAt, format: .relative(presentation: .named))
                        .font(.system(size: 11))
                        .foregroundStyle(SNColor.textSecondary)
                        .lineLimit(1)
                }
                Text(item.subject)
                    .font(.system(size: 13, weight: item.isSeenLocally ? .medium : .bold))
                    .foregroundStyle(info.isDone ? SNColor.textSecondary : SNColor.textPrimary)
                    .lineLimit(2)
                HStack(spacing: 4) {
                    MotionIcon(symbol: info.isMentioned ? "at" : "person.crop.circle", size: 10, weight: .semibold, hover: true)
                    Text(info.isMentioned ? info.mentionedBy.map { "\(info.reason) · \($0)" } ?? info.reason : info.reason)
                        .lineLimit(1)
                }
                .font(.system(size: 11.5))
                .foregroundStyle(SNColor.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, SNSpacing.s)
            .padding(.vertical, 10)
            .background {
                let shape = RoundedRectangle(cornerRadius: SNRadius.standard)
                shape.fill(SNColor.card).overlay(shape.strokeBorder(SNColor.borderSubtle, lineWidth: 1))
                    .shadow(color: .black.opacity(0.05), radius: 2, y: 1)
                    .opacity(isSelected ? 1 : 0)
            }
            .contentShape(RoundedRectangle(cornerRadius: SNRadius.standard))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// "Active", "New", "Resolved": tinted by how far along it is.
struct WorkItemStateBadge: View {
    let state: String
    let isDone: Bool

    var body: some View {
        Text(state.isEmpty ? "No state" : state)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(SNColor.textPrimary)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(tint, in: Capsule())
            .lineLimit(1)
            .fixedSize()
    }

    private var tint: Color {
        if isDone { return SNColor.accentMint }
        switch state.lowercased() {
        case "new", "proposed", "to do": return SNColor.borderSubtle.opacity(0.75)
        case "blocked": return SNColor.accentCoral
        default: return SNColor.accentSun
        }
    }
}

/// The selected User Story in the note card.
struct WorkItemDetailView: View {
    let item: ExternalItem
    let info: WorkItemInfo
    let outlook: OutlookModel
    var hasNote = false
    let createNote: (ExternalItem) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SNSpacing.m) {
                Text(item.subject).font(SNFont.title).foregroundStyle(SNColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                FlowLayout(spacing: SNSpacing.xs) {
                    SNBadge(text: info.reason, tone: info.isMentioned ? .sun : .mint)
                    WorkItemStateBadge(state: info.state, isDone: info.isDone)
                    Text("\(info.type) #\(info.id)").font(.system(size: 12.5)).foregroundStyle(SNColor.textSecondary)
                }
                VStack(alignment: .leading, spacing: 6) {
                    fact("Sprint", info.iteration)
                    fact("Assigned to", info.assignedTo)
                    fact("Priority", info.priority.map(String.init))
                    fact("Story points", info.storyPoints.map { $0.formatted() })
                    fact("Area", info.areaPath)
                    fact("Tags", info.tags.isEmpty ? nil : info.tags.joined(separator: ", "))
                    fact("Mentioned by", info.isMentioned ? info.mentionedBy : nil)
                    fact("Updated", info.changedAt.map { $0.formatted(date: .abbreviated, time: .shortened) })
                }
                if !item.preview.isEmpty {
                    HStack(alignment: .top, spacing: SNSpacing.s) {
                        RoundedRectangle(cornerRadius: 1.5).fill(SNColor.borderSubtle).frame(width: 3)
                        Text(item.preview).font(SNFont.body).foregroundStyle(SNColor.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                    Text(info.isMentioned ? "The comment that mentions you." : "From the description.")
                        .font(.system(size: 11)).foregroundStyle(SNColor.textSecondary)
                }
                HStack(spacing: SNSpacing.xs) {
                    Button { createNote(item) } label: {
                        HStack(spacing: 4) { MotionIcon(symbol: hasNote ? "note.text" : "square.and.pencil", size: 11, weight: .semibold); Text(hasNote ? "Open Note" : "Create Note") }
                    }
                    .buttonStyle(SNCapsuleButtonStyle())
                    if let url = item.webUrl {
                        Button { NSWorkspace.shared.open(url) } label: {
                            HStack(spacing: 4) { MotionIcon(symbol: "arrow.up.right.square", size: 11, weight: .semibold); Text("Open in Azure DevOps") }
                        }
                        .buttonStyle(SNCapsuleButtonStyle())
                    }
                    Button { outlook.dismiss(item.id) } label: {
                        HStack(spacing: 4) { MotionIcon(symbol: "xmark.circle", size: 11, weight: .semibold); Text("Dismiss") }
                    }
                    .buttonStyle(SNCapsuleButtonStyle())
                    .hoverLabel("Hides it here only. Azure DevOps isn't changed.")
                }
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(.horizontal, SNSpacing.xl + SNSpacing.xs)
            .padding(.top, SNSpacing.xxs)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func fact(_ label: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: SNSpacing.s) {
                Text(label).font(.system(size: 12)).foregroundStyle(SNColor.textSecondary).frame(width: 96, alignment: .leading)
                Text(value).font(.system(size: 12.5)).foregroundStyle(SNColor.textPrimary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
