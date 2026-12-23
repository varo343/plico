import AppKit
import SwiftUI

public enum SettingsPane: String, CaseIterable, Identifiable {
    case general, editor, integrations, data

    public var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .editor: "Editor"
        case .integrations: "Integrations"
        case .data: "Data"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .editor: "textformat"
        case .integrations: "puzzlepiece.extension"
        case .data: "externaldrive"
        }
    }
}

/// The services Plico connects to, each with its own page under Integrations.
public enum Integration: String, CaseIterable, Identifiable {
    case azureDevOps, outlook, supabase

    public var id: String { rawValue }

    var title: String {
        switch self {
        case .azureDevOps: "Azure DevOps"
        case .outlook: "Outlook"
        case .supabase: "Supabase"
        }
    }

    var summary: String {
        switch self {
        case .azureDevOps: "Your User Stories, in Mentions."
        case .outlook: "Emails that mention you, in Mentions."
        case .supabase: "Share notes and see who's in them."
        }
    }

    var symbol: String {
        switch self {
        case .azureDevOps: "checklist"
        case .outlook: "envelope"
        case .supabase: "person.2"
        }
    }
}

/// Settings, in a sheet over the window: the categories on the left, the
/// chosen one on the right. Esc or the close button puts it away.
struct SettingsSheet: View {
    @Bindable var app: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(SNColor.borderSubtle).frame(width: 1)
            VStack(spacing: 0) {
                header
                ScrollView {
                    page
                        .padding(.horizontal, 28)
                        .padding(.bottom, 28)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .id(app.settingsPane.rawValue + (app.openIntegration?.rawValue ?? ""))
                .transition(.opacity)
            }
            .background(SNColor.card)
        }
        .frame(width: 780, height: 580)
        .snAnimation(SNMotion.snappy, value: app.settingsPane)
        .snAnimation(SNMotion.snappy, value: app.openIntegration)
        .background {
            Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).hidden()
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("Settings")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(SNColor.textSecondary)
                .padding(.horizontal, 10)
                .padding(.top, 22)
                .padding(.bottom, SNSpacing.xs)
            ForEach(SettingsPane.allCases) { pane in
                SettingsSidebarRow(pane: pane, isSelected: app.settingsPane == pane) {
                    app.settingsPane = pane
                    app.openIntegration = nil
                }
            }
            Spacer()
        }
        .padding(.horizontal, 10)
        .frame(width: 196)
        .background(SNColor.sidebar)
    }

    private var header: some View {
        HStack(spacing: SNSpacing.xs) {
            if let integration = app.openIntegration, app.settingsPane == .integrations {
                Button { app.openIntegration = nil } label: {
                    HStack(spacing: 3) {
                        MotionIcon(symbol: "chevron.left", size: 11, weight: .semibold)
                        Text("Integrations")
                    }
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(SNColor.textSecondary)
                    .padding(.horizontal, 6)
                }
                .buttonStyle(SNIconButtonStyle(shape: .capsule, size: CGSize(width: 0, height: 26)))
                .accessibilityLabel("Back to Integrations")
                Text(integration.title).font(SNFont.section).foregroundStyle(SNColor.textPrimary)
            } else {
                Text(app.settingsPane.title).font(SNFont.section).foregroundStyle(SNColor.textPrimary)
            }
            Spacer()
            Button { dismiss() } label: { MotionIcon(symbol: "xmark", size: 11, weight: .bold) }
                .buttonStyle(SNIconButtonStyle(shape: .capsule, size: CGSize(width: 26, height: 26)))
                .hoverLabel("Close (Esc)")
                .accessibilityLabel("Close Settings")
        }
        .padding(.leading, app.openIntegration != nil && app.settingsPane == .integrations ? 20 : 28)
        .padding(.trailing, 16)
        .frame(height: 64)
    }

    @ViewBuilder private var page: some View {
        switch app.settingsPane {
        case .general: GeneralSettings(settings: app.settings)
        case .editor: EditorSettings(settings: app.settings)
        case .data: DataSettings(app: app)
        case .integrations:
            switch app.openIntegration {
            case nil: IntegrationsList(app: app)
            case .azureDevOps?:
                AzureDevOpsSettings(workItems: app.workItems) {
                    app.destination = .mentions
                    dismiss()
                }
            case .outlook?: OutlookSettings(outlook: app.outlook)
            case .supabase?: CloudSettings(cloud: app.cloud)
            }
        }
    }
}

private struct SettingsSidebarRow: View {
    let pane: SettingsPane
    let isSelected: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                MotionIcon(symbol: pane.symbol, size: 13, weight: isSelected ? .semibold : .regular)
                    .frame(width: 18)
                Text(pane.title).font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                Spacer(minLength: 0)
            }
            .foregroundStyle(isSelected ? SNColor.textPrimary : SNColor.textSecondary)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background {
                RoundedRectangle(cornerRadius: 7)
                    .fill(SNColor.borderSubtle.opacity(isSelected ? 0.65 : isHovered ? 0.3 : 0))
            }
            .contentShape(RoundedRectangle(cornerRadius: 7))
            .snHoverPulseSource()
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .snAnimation(SNMotion.hover, value: isHovered)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Every connection to another service, each opening its own page.
private struct IntegrationsList: View {
    let app: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Integration.allCases) { integration in
                IntegrationRow(integration: integration, status: status(of: integration)) {
                    app.openIntegration = integration
                }
            }
            Text("Plico only reads Azure DevOps and Outlook. It never changes a work item or an email.")
                .font(.system(size: 11.5)).foregroundStyle(SNColor.textSecondary)
                .padding(.top, SNSpacing.m)
        }
    }

    private func status(of integration: Integration) -> (text: String, isOn: Bool) {
        switch integration {
        case .azureDevOps:
            if let organization = app.workItems.organization, app.workItems.isConnected { return ("Connected · \(organization.name)", true) }
            return app.outlook.showsWorkItems ? ("Through /storie", true) : ("Not connected", false)
        case .outlook:
            if let account = app.outlook.account { return ("Connected · \(account.address)", true) }
            return app.outlook.showsFolderMentions ? ("Through /menzioni", true) : ("Not connected", false)
        case .supabase:
            if let account = app.cloud.account { return ("Signed in · \(account.author.name)", true) }
            return app.cloud.isConfigured ? ("Set up, not signed in", false) : ("Not set up", false)
        }
    }
}

private struct IntegrationRow: View {
    let integration: Integration
    let status: (text: String, isOn: Bool)
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: SNSpacing.s) {
                MotionIcon(symbol: integration.symbol, size: 15)
                    .foregroundStyle(SNColor.textPrimary)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(integration.title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(SNColor.textPrimary)
                    Text(integration.summary).font(.system(size: 11.5)).foregroundStyle(SNColor.textSecondary)
                }
                Spacer(minLength: SNSpacing.m)
                HStack(spacing: 6) {
                    Circle().fill(status.isOn ? SNColor.accentMint : SNColor.borderSubtle).frame(width: 7, height: 7)
                    Text(status.text).font(.system(size: 12)).foregroundStyle(SNColor.textSecondary).lineLimit(1)
                }
                MotionIcon(symbol: "chevron.right", size: 11, weight: .semibold)
                    .foregroundStyle(SNColor.textSecondary)
                    .offset(x: isHovered ? 2 : 0)
            }
            .padding(.vertical, 14)
            .padding(.horizontal, 8)
            .background(RoundedRectangle(cornerRadius: 8).fill(SNColor.borderSubtle.opacity(isHovered ? 0.3 : 0)))
            .contentShape(Rectangle())
            .snHoverPulseSource()
        }
        .buttonStyle(.plain)
        .padding(.horizontal, -8)
        .overlay(alignment: .bottom) { Rectangle().fill(SNColor.borderSubtle).frame(height: 1) }
        .onHover { isHovered = $0 }
        .snAnimation(SNMotion.hover, value: isHovered)
        .accessibilityLabel("\(integration.title), \(status.text)")
    }
}

// MARK: - Building blocks

/// A group of settings, with a hairline under it and no box around it.
private struct SettingsGroup<Content: View>: View {
    var title = ""
    var footnote: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: SNSpacing.s) {
            if !title.isEmpty {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(SNColor.textPrimary)
            }
            VStack(alignment: .leading, spacing: SNSpacing.s) { content }
            if let footnote {
                Text(footnote).font(.system(size: 11.5)).foregroundStyle(SNColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.top, 6)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { SettingsDivider() }
        .padding(.bottom, 18)
    }
}

private struct SettingsDivider: View {
    var body: some View { Rectangle().fill(SNColor.borderSubtle).frame(height: 1) }
}

/// A setting: what it is on the left, its control on the right.
private struct SettingsRow<Trailing: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: SNSpacing.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(SNColor.textPrimary)
                if !subtitle.isEmpty {
                    Text(subtitle).font(.system(size: 11.5)).foregroundStyle(SNColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: SNSpacing.m)
            trailing
        }
    }
}

private struct TilePressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.snPressEffect(configuration.isPressed, scale: 0.96)
    }
}

/// Segmented control with a sliding indicator (concentric: 10 − 3 = 7).
private struct SNSegmented<Value: Hashable>: View {
    let options: [Value]
    @Binding var selection: Value
    let label: (Value) -> String
    @Namespace private var indicator

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.self) { option in
                let isSelected = option == selection
                Button { selection = option } label: {
                    Text(label(option))
                        .font(.system(size: 12, weight: isSelected ? .semibold : .regular).monospacedDigit())
                        .foregroundStyle(isSelected ? SNColor.textPrimary : SNColor.textSecondary)
                        .frame(minWidth: 40)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background {
                            if isSelected {
                                RoundedRectangle(cornerRadius: 7).fill(SNColor.card)
                                    .shadow(color: .black.opacity(0.08), radius: 1.5, y: 1)
                                    .matchedGeometryEffect(id: "segment", in: indicator)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(TilePressStyle())
                .accessibilityLabel(label(option))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(SNColor.borderSubtle.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
        .snAnimation(.spring(response: 0.3, dampingFraction: 0.75), value: selection)
    }
}

// MARK: - Panes

struct GeneralSettings: View {
    let settings: SettingsModel

    var body: some View {
        SettingsGroup(title: "Appearance") {
            SettingsRow(title: "Theme", subtitle: "System follows your Mac's light or dark setting.") {
                SNSegmented(
                    options: AppearancePreference.allCases,
                    selection: Binding(get: { settings.settings.appearance }, set: { value in settings.update { $0.appearance = value } }),
                    label: { $0.title }
                )
            }
        }
    }
}

struct EditorSettings: View {
    let settings: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsGroup(title: "Text", footnote: "Applies to text without its own font or size. Formatting you set on text is kept.") {
                SettingsRow(title: "Font", subtitle: "") {
                    SNSegmented(
                        options: FontFamilyPreset.allCases,
                        selection: Binding(get: { settings.settings.defaultFontFamily }, set: { value in settings.update { $0.defaultFontFamily = value } }),
                        label: { $0.menuTitle }
                    )
                }
                SettingsRow(title: "Size", subtitle: "") {
                    SNSegmented(
                        options: FontSizePreset.allCases,
                        selection: Binding(get: { settings.settings.defaultFontSize }, set: { value in settings.update { $0.defaultFontSize = value } }),
                        label: { "\($0.rawValue)" }
                    )
                }
            }
            SettingsGroup(title: "Preview") {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Weekend plans")
                        .font(Font(RichTextAttributes.font(family: settings.settings.defaultFontFamily,
                                                          size: settings.settings.defaultFontSize.points + 4, weight: .semibold, italic: false)))
                    Text("Pick up coffee beans, call the plumber, and write a calm, readable note about it.")
                        .font(Font(RichTextAttributes.font(family: settings.settings.defaultFontFamily,
                                                          size: settings.settings.defaultFontSize.points, weight: .regular, italic: false)))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(SNColor.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .snAnimation(SNMotion.snappy, value: settings.settings.defaultFontSize)
            }
        }
    }
}

/// Plico Cloud: the Supabase project, the account, how syncing is going.
struct CloudSettings: View {
    let cloud: CloudModel
    @State private var address = ""
    @State private var key = ""
    @State private var name = ""
    @State private var addressIsValid = true
    @State private var copiedScript = false

    private var projectFields: some View {
        VStack(alignment: .leading, spacing: SNSpacing.s) {
            LabeledField(title: "Project URL", placeholder: "https://your-project.supabase.co", text: $address, isValid: addressIsValid)
            LabeledField(title: "Publishable key", placeholder: "sb_publishable_…", text: $key, isValid: addressIsValid)
            if !addressIsValid {
                Text("That doesn't look like a project URL (https://….supabase.co) and key.")
                    .font(.system(size: 11.5)).foregroundStyle(SNColor.destructive)
            }
        }
    }

    private func connectButton(_ title: String) -> some View {
        Button(title) { addressIsValid = cloud.configure(address: address, key: key) }
            .buttonStyle(SNCapsuleButtonStyle())
            .disabled(address.isEmpty || key.isEmpty
                      || (cloud.configuration?.projectURL.absoluteString == address && cloud.configuration?.publishableKey == key))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if cloud.isConfigured {
                SettingsGroup(title: "Project", footnote: "Everyone you share notes with connects to this same project.") {
                    VStack(alignment: .leading, spacing: SNSpacing.s) {
                        projectFields
                        HStack {
                            Button("Disconnect") { cloud.removeConfiguration(); address = ""; key = "" }
                                .buttonStyle(SNCapsuleButtonStyle(isDestructive: true))
                            Spacer()
                            connectButton("Save")
                        }
                    }
                }
            } else {
                SettingsGroup(title: "Set up sharing", footnote: "Takes about five minutes, once. Supabase's free plan is enough.") {
                    VStack(alignment: .leading, spacing: SNSpacing.m) {
                        SetupStep(number: 1, title: "Create a free Supabase project",
                                  detail: "Sign up at supabase.com and choose New Project. Any name and region will do.") {
                            Button("Open Supabase") { NSWorkspace.shared.open(URL(string: "https://supabase.com/dashboard/new")!) }
                                .buttonStyle(SNCapsuleButtonStyle())
                        }
                        SetupStep(number: 2, title: "Prepare it for Plico",
                                  detail: "Copy the setup script. In your project, open SQL Editor, paste it and press Run.") {
                            Button(copiedScript ? "Copied" : "Copy Setup Script") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(CloudSetupScript.sql, forType: .string)
                                copiedScript = true
                            }
                            .buttonStyle(SNCapsuleButtonStyle())
                        }
                        SetupStep(number: 3, title: "Connect Plico",
                                  detail: "On your project's home page, click Connect: copy the Project URL and the publishable key here.") {
                            EmptyView()
                        }
                        VStack(alignment: .leading, spacing: SNSpacing.s) {
                            projectFields
                            HStack {
                                Spacer()
                                connectButton("Connect")
                            }
                        }
                        .padding(.leading, 36)
                        SetupStep(number: 4, title: "Invite people",
                                  detail: "Send them the same URL and key. They connect here and make their own account; then use Share at the top of any note.") {
                            EmptyView()
                        }
                    }
                }
            }
            if cloud.isConfigured {
                SettingsGroup(title: "Account") {
                    if let account = cloud.account {
                        VStack(alignment: .leading, spacing: SNSpacing.s) {
                            HStack(spacing: SNSpacing.s) {
                                CollaboratorAvatar(name: account.author.name, seed: account.id, size: 30)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(account.author.name).font(.system(size: 13.5, weight: .semibold))
                                    Text(account.email).font(.system(size: 11.5)).foregroundStyle(SNColor.textSecondary)
                                }
                                Spacer()
                                Button("Sign Out") { cloud.signOut() }
                                    .buttonStyle(SNCapsuleButtonStyle())
                            }
                            HStack(spacing: SNSpacing.xs) {
                                LabeledField(title: "Name others see", placeholder: "Your name", text: $name, isValid: true, isMonospaced: false)
                                Button("Save") { Task { await cloud.setDisplayName(name) } }
                                    .buttonStyle(SNCapsuleButtonStyle())
                                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || name == account.displayName)
                                    .padding(.top, 15)
                            }
                        }
                        .foregroundStyle(SNColor.textPrimary)
                        .onAppear { name = account.displayName }
                    } else {
                        CloudSignInForm(cloud: cloud)
                            .foregroundStyle(SNColor.textPrimary)
                    }
                }
            }
            if cloud.isSignedIn {
                SettingsGroup(title: "Shared notes") {
                    SettingsRow(title: cloud.sharedNoteIDs.isEmpty ? "No shared notes yet" : "\(cloud.sharedNoteIDs.count) shared \(cloud.sharedNoteIDs.count == 1 ? "note" : "notes")",
                                subtitle: cloud.syncError ?? cloud.lastSyncAt.map { "Checked \($0.formatted(.relative(presentation: .named))). Plico checks every minute, and at once when someone saves a note you have open." }
                                    ?? "Share a note from the Share button at the top of it.") {
                        Button("Check Now") { cloud.syncNow() }
                            .buttonStyle(SNCapsuleButtonStyle())
                    }
                }
            }
        }
        .onAppear {
            address = cloud.configuration?.projectURL.absoluteString ?? ""
            key = cloud.configuration?.publishableKey ?? ""
        }
    }
}

/// Azure DevOps: connect with a personal access token, then your User
/// Stories show in Mentions. You make notes of the ones you want there.
struct AzureDevOpsSettings: View {
    let workItems: WorkItemsModel
    let showMentions: () -> Void
    @State private var organization = ""
    @State private var token = ""
    @State private var problem: String?
    @State private var isConnecting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let identity = workItems.identity, let organization = workItems.organization {
                SettingsGroup(title: "Connected", footnote: "Plico only reads Azure DevOps. It never changes a work item.") {
                    VStack(alignment: .leading, spacing: SNSpacing.s) {
                        SettingsRow(title: identity.displayName.isEmpty ? organization.name : identity.displayName,
                                    subtitle: "\(organization.name) · \(statusText)") {
                            Button("Check Now") { Task { await workItems.refresh() } }
                                .buttonStyle(SNCapsuleButtonStyle())
                                .disabled(workItems.status == .syncing)
                        }
                        if case .failed(let message) = workItems.status {
                            Text(message).font(.system(size: 11.5)).foregroundStyle(SNColor.destructive)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        HStack {
                            Button("Show in Mentions", action: showMentions).buttonStyle(SNCapsuleButtonStyle())
                            Spacer()
                            Button("Disconnect") { workItems.disconnect() }
                                .buttonStyle(SNCapsuleButtonStyle(isDestructive: true))
                        }
                    }
                }
            } else {
                SettingsGroup(title: "Connect Azure DevOps",
                              footnote: "Plico checks every ten minutes for the User Stories assigned to you or that @mention you.") {
                    VStack(alignment: .leading, spacing: SNSpacing.m) {
                        SetupStep(number: 1, title: "Make a personal access token",
                                  detail: "In Azure DevOps: User settings ▸ Personal access tokens ▸ New Token. Organization: yours, not \"All accessible organizations\" (those stop working in January 2027). Scopes: Work Items, Read. Copy it.") {
                            Button("Open Azure DevOps") {
                                let page = AzureDevOpsOrganization(organization)?.tokensPage ?? URL(string: "https://dev.azure.com")!
                                NSWorkspace.shared.open(page)
                            }
                            .buttonStyle(SNCapsuleButtonStyle())
                        }
                        SetupStep(number: 2, title: "Paste it here",
                                  detail: "With your organization's address, then press Connect. The token stays in your Mac's Keychain.") {
                            EmptyView()
                        }
                        VStack(alignment: .leading, spacing: SNSpacing.s) {
                            LabeledField(title: "Organization", placeholder: "https://dev.azure.com/your-org", text: $organization)
                            LabeledField(title: "Personal access token", placeholder: "Paste the token", text: $token, isSecure: true)
                            if let problem {
                                Text(problem).font(.system(size: 11.5)).foregroundStyle(SNColor.destructive)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            HStack {
                                Spacer()
                                Button(isConnecting ? "Connecting…" : "Connect") {
                                    isConnecting = true
                                    Task {
                                        problem = await workItems.connect(organization: organization, token: token)
                                        isConnecting = false
                                        if problem == nil { token = "" }
                                    }
                                }
                                .buttonStyle(SNCapsuleButtonStyle())
                                .disabled(organization.isEmpty || token.isEmpty || isConnecting)
                            }
                        }
                        .padding(.leading, 36)
                    }
                }
                SettingsGroup(title: "Without a token",
                              footnote: "It uses your usual Microsoft sign-in, in the browser, through Azure DevOps' own MCP server.") {
                    SettingsRow(title: "Run /storie in Claude Code",
                                subtitle: "In the Plico folder. The User Stories it finds come to Mentions too.") {
                        EmptyView()
                    }
                }
            }
        }
    }

    private var statusText: String {
        switch workItems.status {
        case .syncing, .connecting: return "checking…"
        case .offline: return "offline"
        case .failed: return "couldn't check"
        default:
            guard let checked = workItems.lastCheckAt else { return "not checked yet" }
            return "checked \(checked.formatted(.relative(presentation: .named)))"
        }
    }
}

/// One numbered step of setting up sharing, with its action on the right.
private struct SetupStep<Action: View>: View {
    let number: Int
    let title: String
    let detail: String
    @ViewBuilder let action: Action

    var body: some View {
        HStack(alignment: .top, spacing: SNSpacing.s) {
            Text("\(number)")
                .font(.system(size: 12.5, weight: .bold, design: .rounded))
                .foregroundStyle(SNColor.textPrimary)
                .frame(width: 24, height: 24)
                .background(OrganicBlobShape().fill(SNColor.accentSun))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(SNColor.textPrimary)
                Text(detail).font(.system(size: 12)).foregroundStyle(SNColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: SNSpacing.s)
            action
        }
    }
}

struct DataSettings: View {
    let app: AppModel
    @State private var confirmDelete = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsGroup {
                SettingsRow(title: "Export all notes",
                            subtitle: "A folder with notes.json (complete backup) and a Markdown file per note, Trash included.") {
                    Button("Export…") { app.exportAllNotes() }
                        .buttonStyle(SNCapsuleButtonStyle())
                }
                SettingsDivider().padding(.vertical, 4)
                SettingsRow(title: "Stored on this Mac",
                            subtitle: app.dependencies.isInMemory
                                ? "This session uses a temporary in-memory store (sample data)."
                                : "Notes never leave this Mac unless you export or share them.") {
                    Button("Show in Finder") { app.revealStoreInFinder() }
                        .buttonStyle(SNCapsuleButtonStyle())
                        .disabled(app.dependencies.isInMemory)
                }
                SettingsDivider().padding(.vertical, 4)
                SettingsRow(title: "Delete all local data",
                            subtitle: "Permanently deletes every note, including Trash, and resets settings. Export first if you want a backup.") {
                    Button("Delete All…") { confirmDelete = true }
                        .buttonStyle(SNCapsuleButtonStyle(isDestructive: true))
                }
            }
        }
        .confirmDestructiveAction(
            "Delete all notes and data?",
            isPresented: $confirmDelete,
            message: "All \(app.notes.activeNotes.count + app.notes.trashed.count) notes, including Trash, will be permanently deleted. This can't be undone.",
            actionTitle: "Delete Everything"
        ) {
            app.deleteAllData()
        }
    }
}

extension AppearancePreference {
    var title: String {
        switch self {
        case .system: "System"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}

struct OutlookSettings: View {
    @Bindable var outlook: OutlookModel
    @State private var confirmDisconnect = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsGroup(title: "Connection") {
                SettingsRow(title: outlook.account?.address ?? "Not connected",
                            subtitle: outlook.account == nil
                                ? (outlook.configuration.isComplete ? "Ready to connect." : "Add your app registration below first.")
                                : "Read-only. Plico never sends, deletes or changes email.") {
                    if outlook.account == nil {
                        Button(outlook.status == .connecting ? "Connecting…" : "Connect") { Task { await outlook.connect() } }
                            .buttonStyle(SNCapsuleButtonStyle())
                            .disabled(!outlook.configuration.isComplete || outlook.status == .connecting)
                    } else {
                        Button("Disconnect…") { confirmDisconnect = true }
                            .buttonStyle(SNCapsuleButtonStyle(isDestructive: true))
                    }
                }
            }

            SettingsGroup(title: "Show in Mentions", footnote: outlook.scope == .mentions
                ? "Mentions uses a Microsoft Graph beta feature. If Microsoft changes it, switch to Flagged or All inbox."
                : nil) {
                VStack(alignment: .leading, spacing: SNSpacing.xs) {
                    SNSegmented(options: OutlookImportScope.allCases, selection: $outlook.scope, label: { $0.title })
                    Text(outlook.scope.explanation).font(.system(size: 11.5)).foregroundStyle(SNColor.textSecondary)
                }
            }

            SettingsGroup(title: "App registration", footnote: "Using a work account? Check your company's policy for third-party apps first. Your organization may need to approve access.") {
                VStack(alignment: .leading, spacing: SNSpacing.s) {
                    LabeledField(title: "Application (client) ID", placeholder: "00000000-0000-0000-0000-000000000000",
                                 text: Binding(get: { outlook.configuration.clientID }, set: { outlook.configuration.clientID = $0.trimmingCharacters(in: .whitespaces) }),
                                 isValid: outlook.configuration.clientID.isEmpty || UUID(uuidString: outlook.configuration.clientID) != nil)
                    HStack(alignment: .bottom, spacing: SNSpacing.xs) {
                        LabeledField(title: "Account type or tenant ID", placeholder: "common",
                                     text: Binding(get: { outlook.configuration.tenant }, set: { outlook.configuration.tenant = $0.trimmingCharacters(in: .whitespaces) }),
                                     isValid: !outlook.configuration.tenant.isEmpty)
                        SNDropdown(minWidth: 240) {
                            [("common", "Work and personal accounts"), ("organizations", "Work or school accounts"), ("consumers", "Personal accounts")].map { value, title in
                                .item(SNMenuItem(title: title, isChecked: outlook.configuration.tenant == value, shortcut: value) { outlook.configuration.tenant = value })
                            }
                        } label: {
                            Text("Presets").font(.system(size: 12))
                        }
                    }
                    HStack(spacing: SNSpacing.xs) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Redirect URI").font(.system(size: 11, weight: .semibold)).foregroundStyle(SNColor.textSecondary)
                            Text(OutlookConfiguration.redirectURI).font(.system(size: 12.5, design: .monospaced)).foregroundStyle(SNColor.textPrimary)
                                .textSelection(.enabled)
                        }
                        Spacer()
                        Button("Copy") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(OutlookConfiguration.redirectURI, forType: .string)
                        }
                        .buttonStyle(SNCapsuleButtonStyle())
                    }
                    Rectangle().fill(SNColor.borderSubtle).frame(height: 1)
                    SetupSteps()
                }
            }
        }
        .confirmationDialog("Disconnect Outlook?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
            Button("Disconnect and Remove Saved Emails", role: .destructive) { outlook.disconnect(removeSavedMessages: true) }
            Button("Disconnect, Keep Saved Emails") { outlook.disconnect(removeSavedMessages: false) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your sign-in is removed from this Mac. Notes you created from emails are kept either way.")
        }
    }
}

private struct LabeledField: View {
    let title: String
    let placeholder: String
    @Binding var text: String
    var isValid = true
    var isMonospaced = true
    var isSecure = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(SNColor.textSecondary)
            Group {
                if isSecure { SecureField(placeholder, text: $text) } else { TextField(placeholder, text: $text) }
            }
                .textFieldStyle(.plain)
                .font(.system(size: 12.5, design: isMonospaced ? .monospaced : .default))
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(SNColor.card, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(isValid ? SNColor.borderSubtle : SNColor.accentCoral, lineWidth: isValid ? 1 : 1.5))
        }
    }
}

private struct SetupSteps: View {
    private let steps = [
        "Open Microsoft Entra ▸ App registrations ▸ New registration. Name it \"Plico\".",
        "Supported account types: pick what you use (work, personal, or both).",
        "Redirect URI: platform \"Public client/native (mobile & desktop)\", value smartnotes://auth.",
        "API permissions ▸ Microsoft Graph ▸ Delegated: User.Read, Mail.Read, offline_access.",
        "Copy the Application (client) ID here, then press Connect.",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: SNSpacing.xs) {
            HStack {
                Text("How to set up (5 minutes)").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(SNColor.textPrimary)
                Spacer()
                Button {
                    if let url = URL(string: "https://entra.microsoft.com/#view/Microsoft_AAD_RegisteredApps/ApplicationsListBlade") {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    HStack(spacing: 4) { MotionIcon(symbol: "square.and.arrow.up", size: 11, weight: .semibold); Text("Open Entra") }
                }
                .buttonStyle(SNCapsuleButtonStyle())
            }
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: SNSpacing.xs) {
                    Text("\(index + 1)")
                        .font(.system(size: 11, weight: .bold, design: .rounded))
                        .frame(width: 18, height: 18)
                        .background(WobblyCapsuleShape(variant: index, amplitude: 1.6).fill(SNColor.accentSun))
                    Text(step).font(.system(size: 12)).foregroundStyle(SNColor.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
