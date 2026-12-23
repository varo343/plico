import SwiftUI

// MARK: - Avatars

/// A person in Plico's own hand: their initials on a soft organic blob, its
/// colour and tilt picked from their account (the same on every Mac).
struct CollaboratorAvatar: View {
    let name: String
    let seed: String
    var size: CGFloat = 26
    /// Rings for a moment (they just saved).
    var isActive = false

    private static let tints: [(Color, Color)] = [
        (SNColor.accentMint, SNColor.textPrimary), (SNColor.accentCoral, SNColor.textPrimary),
        (SNColor.accentSun, SNColor.textPrimary), (SNColor.accentYellow, SNColor.ink),
    ]

    var body: some View {
        let number = Self.number(seed)
        let (fill, ink) = Self.tints[number % Self.tints.count]
        let tilt = Angle.degrees(Double(number % 4) * 90 + Double(number % 7) * 6)
        ZStack {
            // Card-coloured ring, so overlapping avatars read as separate.
            OrganicBlobShape().fill(SNColor.card)
                .frame(width: size + 4, height: size + 4)
                .rotationEffect(tilt)
            OrganicBlobShape().fill(fill)
                .overlay(OrganicBlobShape().stroke(isActive ? SNColor.focusRing : SNColor.outline.opacity(0.55),
                                                   lineWidth: isActive ? 2 : 1))
                .frame(width: size, height: size)
                .rotationEffect(tilt)
                .scaleEffect(isActive ? 1.08 : 1)
            Text(Self.initials(name))
                .font(.system(size: size * 0.38, weight: .bold, design: .rounded))
                .foregroundStyle(ink)
                .minimumScaleFactor(0.6)
        }
        .frame(width: size + 4, height: size + 4)
        .snAnimation(SNMotion.snappy, value: isActive)
        .accessibilityHidden(true)
    }

    static func initials(_ name: String) -> String {
        let words = name.split { $0.isWhitespace || $0 == "." || $0 == "_" || $0 == "-" || $0 == "@" }
        let letters = words.prefix(2).compactMap(\.first).map { String($0).uppercased() }
        return letters.isEmpty ? "?" : letters.joined()
    }

    /// A stable number from the seed (Swift's hash changes every launch).
    static func number(_ seed: String) -> Int {
        var hash: UInt32 = 2_166_136_261
        for byte in seed.utf8 { hash = (hash ^ UInt32(byte)) &* 16_777_619 }
        return Int(hash % 10_007)
    }
}

/// Who else is in the open note, top right of the note card. Each avatar
/// pops in when they arrive and says who it is (and their page) on hover.
struct PresenceStack: View {
    let cloud: CloudModel
    let noteID: UUID
    var pageCount = 1
    private static let shown = 4

    var body: some View {
        let people = cloud.collaborators(in: noteID)
        HStack(spacing: -7) {
            ForEach(Array(people.prefix(Self.shown).enumerated()), id: \.element.id) { index, person in
                PresenceAvatar(person: person, pageCount: pageCount, lastSaved: cloud.lastSavedBy[person.id])
                    .zIndex(Double(Self.shown - index))
                    .transition(.scale(scale: 0.3).combined(with: .opacity))
            }
            if people.count > Self.shown {
                Text("+\(people.count - Self.shown)")
                    .font(.system(size: 10.5, weight: .bold, design: .rounded))
                    .foregroundStyle(SNColor.textPrimary)
                    .frame(width: 26, height: 26)
                    .background(OrganicBlobShape().fill(SNColor.borderSubtle))
                    .overlay(OrganicBlobShape().stroke(SNColor.card, lineWidth: 2))
                    .hoverLabel(people.dropFirst(Self.shown).map(\.name).joined(separator: ", "))
                    .transition(.scale(scale: 0.3).combined(with: .opacity))
            }
        }
        .snAnimation(.spring(response: 0.38, dampingFraction: 0.7), value: people.map(\.id))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(people.isEmpty ? "" : "Also here: " + people.map(\.name).joined(separator: ", "))
    }
}

private struct PresenceAvatar: View {
    let person: Collaborator
    let pageCount: Int
    let lastSaved: Date?
    @State private var isActive = false

    var body: some View {
        CollaboratorAvatar(name: person.name, seed: person.id, isActive: isActive)
            .hoverLabel(pageCount > 1 ? "\(person.name) · page \(person.page + 1)" : "\(person.name) is here")
            .onChange(of: lastSaved) {
                isActive = true
                Task {
                    try? await Task.sleep(for: .seconds(1.4))
                    isActive = false
                }
            }
    }
}

// MARK: - Share button

/// "Share" next to the note's "⋯": opens who the note is shared with, to
/// invite people (signing in to Plico Cloud first, if needed).
struct ShareNoteButton: View {
    let app: AppModel
    let noteID: UUID
    @State private var controller = FloatingPanelController()
    @State private var anchor = AnchorBox()
    @State private var isOpen = false

    var body: some View {
        let isShared = app.cloud.isShared(noteID)
        Button { isOpen ? controller.close() : open() } label: {
            HStack(spacing: 5) {
                MotionIcon(symbol: isShared ? "person.2" : "person.crop.circle.badge.plus", size: 12, weight: .semibold)
                Text(isShared ? "Shared" : "Share").font(.system(size: 12.5, weight: .semibold))
            }
            .padding(.horizontal, 9)
        }
        .buttonStyle(SNIconButtonStyle(isActive: isOpen || isShared, shape: .capsule, size: CGSize(width: 0, height: 26)))
        .foregroundStyle(SNColor.textPrimary)
        .background(AnchorReader(box: anchor))
        .hoverLabel(isShared ? "Shared with others" : "Share this note")
        .accessibilityLabel(isShared ? "Shared. Manage sharing" : "Share note")
        .onDisappear { controller.close() }
    }

    private func open() {
        guard let window = anchor.view?.window, let rect = anchor.screenRect else { return }
        controller.onClose = { isOpen = false }
        let panel = SharePanel(app: app, noteID: noteID) { controller.close() }
        controller.show(SNFloatingSurface { panel }.fixedSize().modifier(PopIn()), below: rect, in: window,
                        acceptsKey: true, alignsTrailing: true)
        isOpen = true
    }
}

/// The share panel: set up Plico Cloud, sign in, or invite people and see who has the note.
struct SharePanel: View {
    let app: AppModel
    let noteID: UUID
    let dismiss: () -> Void
    @State private var email = ""
    @State private var isWorking = false
    @State private var message: (text: String, isError: Bool)?
    @State private var confirmsStop = false

    private var cloud: CloudModel { app.cloud }

    var body: some View {
        VStack(alignment: .leading, spacing: SNSpacing.s) {
            if !cloud.isConfigured {
                setUp
            } else if !cloud.isSignedIn {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Share this note").font(.system(size: 14, weight: .semibold))
                    Text("Sign in to Plico Cloud to share notes and see who's in them.")
                        .font(.system(size: 12)).foregroundStyle(SNColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                CloudSignInForm(cloud: cloud)
            } else {
                sharing
            }
        }
        .foregroundStyle(SNColor.textPrimary)
        .padding(SNSpacing.s)
        .frame(width: 340, alignment: .leading)
    }

    private var setUp: some View {
        VStack(alignment: .leading, spacing: SNSpacing.s) {
            HStack(spacing: SNSpacing.s) {
                MotionIcon(symbol: "person.2", size: 14, weight: .semibold)
                    .frame(width: 34, height: 34)
                    .background(OrganicBlobShape().fill(SNColor.accentMint))
                VStack(alignment: .leading, spacing: 2) {
                    Text("Share notes with Plico Cloud").font(.system(size: 14, weight: .semibold))
                    Text("It needs a free Supabase project, set up once in four short steps. Settings walks you through them.")
                        .font(.system(size: 12)).foregroundStyle(SNColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Spacer()
                Button("Show Me How") {
                    dismiss()
                    app.openSettings(integration: .supabase)
                }
                .buttonStyle(SNCapsuleButtonStyle())
            }
        }
    }

    @ViewBuilder private var sharing: some View {
        let title = app.notes.editor.map { $0.note.id == noteID ? $0.note.displayTitle : nil } ?? nil
        let isShared = cloud.isShared(noteID)
        let isOwner = cloud.isOwner(of: noteID)
        Text(title.map { "Share “\($0)”" } ?? "Share note").font(.system(size: 14, weight: .semibold)).lineLimit(1)

        HStack(spacing: SNSpacing.xs) {
            TextField("Email address", text: $email)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(SNColor.canvas, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(SNColor.borderSubtle, lineWidth: 1))
                .onSubmit(invite)
            Button(action: invite) {
                if isWorking { ProgressView().controlSize(.small) } else { Text("Invite") }
            }
            .buttonStyle(SNCapsuleButtonStyle())
            .disabled(isWorking || !email.contains("@"))
        }
        if let message {
            Text(message.text)
                .font(.system(size: 11.5))
                .foregroundStyle(message.isError ? SNColor.destructive : SNColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .transition(.opacity)
        }

        if isShared {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(cloud.members[noteID] ?? []) { member in
                    MemberRow(member: member, isMe: member.userID == cloud.account?.id,
                              canRemove: isOwner && member.kind != .owner && member.userID != cloud.account?.id,
                              isHere: cloud.collaborators(in: noteID).contains { $0.id == member.userID }) {
                        Task {
                            do { try await cloud.remove(member, from: noteID) } catch { show(error) }
                        }
                    }
                }
                if cloud.members[noteID] == nil {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity)
                }
            }
            Divider().overlay(SNColor.borderSubtle)
            HStack(spacing: SNSpacing.xs) {
                syncStatus
                Spacer()
                Button(confirmsStop ? (isOwner ? "Stop for everyone?" : "Leave this note?") : (isOwner ? "Stop Sharing" : "Leave")) {
                    guard confirmsStop else {
                        confirmsStop = true
                        Task {
                            try? await Task.sleep(for: .seconds(3))
                            confirmsStop = false
                        }
                        return
                    }
                    Task {
                        do {
                            if isOwner { try await cloud.stopSharing(noteID) } else { try await cloud.leave(noteID) }
                            confirmsStop = false
                        } catch { show(error) }
                    }
                }
                .buttonStyle(SNCapsuleButtonStyle(isDestructive: true))
                .hoverLabel(isOwner ? "The others keep their copy, which stops updating" : "Your copy stays, and stops updating")
            }
        } else {
            Text("Only you can see this note. Invite someone and it's shared with them: you both edit the same note, and see each other in it.")
                .font(.system(size: 12)).foregroundStyle(SNColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        EmptyView()
            .task(id: isShared) { if isShared { await cloud.loadMembers(of: noteID) } }
    }

    @ViewBuilder private var syncStatus: some View {
        if cloud.syncingNoteIDs.contains(noteID) {
            Label("Saving…", systemImage: "arrow.triangle.2.circlepath").font(.system(size: 11.5)).foregroundStyle(SNColor.textSecondary)
        } else if let error = cloud.syncError {
            Text(error).font(.system(size: 11.5)).foregroundStyle(SNColor.destructive).lineLimit(2)
        } else if let date = cloud.lastSyncAt {
            Text("Up to date · \(date.formatted(.relative(presentation: .named)))")
                .font(.system(size: 11.5)).foregroundStyle(SNColor.textSecondary)
        }
    }

    private func invite() {
        let address = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard address.contains("@"), !isWorking else { return }
        isWorking = true
        Task {
            defer { isWorking = false }
            do {
                switch try await cloud.invite(address, to: noteID) {
                case .added: message = ("Shared with \(address). It's in their notes within a minute.", false)
                case .invited: message = ("Invited \(address). They get the note when they make a Plico Cloud account with this email.", false)
                }
                email = ""
            } catch {
                show(error)
            }
        }
    }

    private func show(_ error: Error) {
        message = (error.localizedDescription, true)
    }
}

private struct MemberRow: View {
    let member: CloudMember
    let isMe: Bool
    let canRemove: Bool
    let isHere: Bool
    let remove: () -> Void

    var body: some View {
        HStack(spacing: SNSpacing.xs) {
            CollaboratorAvatar(name: member.name, seed: member.userID ?? member.email, size: 24)
                .opacity(member.kind == .invited ? 0.5 : 1)
            VStack(alignment: .leading, spacing: 0) {
                Text(isMe ? "\(member.name) (you)" : member.name).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                if member.email != member.name, !member.email.isEmpty {
                    Text(member.email).font(.system(size: 11)).foregroundStyle(SNColor.textSecondary).lineLimit(1)
                }
            }
            Spacer(minLength: SNSpacing.xs)
            if isHere {
                Text("Here now").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(SNColor.textSecondary)
            }
            Text(member.kind == .owner ? "Owner" : member.kind == .invited ? "Invited" : "Can edit")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(SNColor.textSecondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(WobblyCapsuleShape(variant: member.kind == .owner ? 1 : 3).fill(SNColor.canvas))
            if canRemove {
                Button(action: remove) { MotionIcon(symbol: "xmark", size: 9, weight: .bold) }
                    .buttonStyle(SNIconButtonStyle(shape: .capsule, size: CGSize(width: 20, height: 20)))
                    .hoverLabel(member.kind == .invited ? "Cancel invitation" : "Remove from note")
                    .accessibilityLabel("Remove \(member.name)")
            }
        }
        .padding(.vertical, 3)
    }
}

// MARK: - Signing in

/// Email and password, to sign in or make an account (share panel and Settings).
struct CloudSignInForm: View {
    let cloud: CloudModel
    @State private var email = ""
    @State private var password = ""
    @State private var name = ""
    @State private var createsAccount = false

    var body: some View {
        VStack(alignment: .leading, spacing: SNSpacing.xs) {
            if createsAccount {
                field("Your name", text: $name)
            }
            field("Email", text: $email)
            field("Password", text: $password, isSecure: true)
            if let message = cloud.authMessage {
                Text(message).font(.system(size: 11.5)).foregroundStyle(SNColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button(createsAccount ? "I have an account" : "Create an account") { createsAccount.toggle() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(SNColor.textSecondary)
                Spacer()
                Button(action: submit) {
                    if cloud.isAuthenticating { ProgressView().controlSize(.small) } else { Text(createsAccount ? "Create Account" : "Sign In") }
                }
                .buttonStyle(SNCapsuleButtonStyle())
                .keyboardShortcut(.defaultAction)
                .disabled(cloud.isAuthenticating || !email.contains("@") || password.count < 6 || (createsAccount && name.isEmpty))
            }
        }
    }

    private func field(_ title: String, text: Binding<String>, isSecure: Bool = false) -> some View {
        Group {
            if isSecure { SecureField(title, text: text) } else { TextField(title, text: text) }
        }
        .textFieldStyle(.plain)
        .font(.system(size: 13))
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(SNColor.canvas, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(SNColor.borderSubtle, lineWidth: 1))
        .onSubmit(submit)
    }

    private func submit() {
        guard email.contains("@"), password.count >= 6, !cloud.isAuthenticating else { return }
        let email = email.trimmingCharacters(in: .whitespacesAndNewlines), password = password
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            if createsAccount { await cloud.signUp(email: email, password: password, name: name) } else { await cloud.signIn(email: email, password: password) }
            if cloud.isSignedIn { self.password = "" }
        }
    }
}
