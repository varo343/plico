import Foundation

/// Someone else with a shared note open right now.
public struct Collaborator: Identifiable, Hashable, Sendable {
    /// Their account.
    public var id: String
    public var name: String
    public var email: String
    /// The page of the note they're on (0-based).
    public var page: Int

    public init(id: String, name: String, email: String, page: Int) {
        self.id = id
        self.name = name
        self.email = email
        self.page = page
    }
}

/// A text WebSocket, so the realtime protocol can be tested without a server.
public protocol RealtimeSocket: AnyObject, Sendable {
    func send(_ text: String) async throws
    func receive() async throws -> String
    func close()
}

public final class URLSessionRealtimeSocket: RealtimeSocket, @unchecked Sendable {
    private let task: URLSessionWebSocketTask

    public init(url: URL) {
        task = URLSession.shared.webSocketTask(with: url)
        task.resume()
    }

    public func send(_ text: String) async throws { try await task.send(.string(text)) }

    public func receive() async throws -> String {
        switch try await task.receive() {
        case .string(let text): return text
        case .data(let data): return String(decoding: data, as: UTF8.self)
        @unknown default: return ""
        }
    }

    public func close() { task.cancel(with: .goingAway, reason: nil) }
}

/// Supabase Realtime (Phoenix channels over a WebSocket): one private
/// channel per open shared note, `note:<id>`, carrying who's in it (presence)
/// and "saved" messages, so the others fetch the new version at once.
/// Reconnects on its own while any channel is wanted.
@MainActor
public final class RealtimeConnection {
    public var onPresence: (UUID, [Collaborator]) -> Void = { _, _ in }
    /// A message from someone else in the note: its event name and payload.
    public var onMessage: (UUID, String, [String: Any]) -> Void = { _, _, _ in }

    private let url: URL
    private let accessToken: @Sendable () async throws -> String
    private let makeSocket: (URL) -> RealtimeSocket
    private let myID: String
    private var socket: RealtimeSocket?
    private var loops: [Task<Void, Never>] = []
    private var reconnect: Task<Void, Never>?
    private var failures = 0
    private var ref = 0
    /// Channels wanted, with what this Mac tells the others about itself.
    private var channels: [UUID: Channel] = [:]

    private struct Channel {
        var me: [String: Any]
        var joinRef: String?
        var presence: [String: [[String: Any]]] = [:]
    }

    public init(configuration: CloudConfiguration, myID: String,
                accessToken: @escaping @Sendable () async throws -> String,
                makeSocket: @escaping (URL) -> RealtimeSocket = { URLSessionRealtimeSocket(url: $0) }) {
        self.url = configuration.realtimeURL
        self.myID = myID
        self.accessToken = accessToken
        self.makeSocket = makeSocket
    }

    public var joinedNotes: Set<UUID> { Set(channels.keys) }

    /// Enters a note's channel, telling the others `name` and `page`.
    public func join(_ noteID: UUID, name: String, email: String, page: Int) {
        let me: [String: Any] = ["name": name, "email": email, "page": page]
        if channels[noteID] != nil {
            channels[noteID]?.me = me
            sendTrack(noteID)
            return
        }
        channels[noteID] = Channel(me: me)
        if socket == nil { connect() } else { sendJoin(noteID) }
    }

    public func leave(_ noteID: UUID) {
        guard let channel = channels.removeValue(forKey: noteID) else { return }
        if channel.joinRef != nil { send(topic(noteID), "phx_leave", [:], joinRef: channel.joinRef) }
        onPresence(noteID, [])
        if channels.isEmpty { disconnect() }
    }

    public func broadcast(_ noteID: UUID, event: String, payload: [String: Any]) {
        guard let channel = channels[noteID], channel.joinRef != nil else { return }
        send(topic(noteID), "broadcast", ["type": "broadcast", "event": event, "payload": payload], joinRef: channel.joinRef)
    }

    public func disconnect() {
        reconnect?.cancel()
        reconnect = nil
        loops.forEach { $0.cancel() }
        loops = []
        socket?.close()
        socket = nil
        for id in channels.keys {
            channels[id]?.joinRef = nil
            channels[id]?.presence = [:]
        }
    }

    /// Leaves every note and closes the connection (signing out).
    public func close() {
        let ids = Array(channels.keys)
        channels = [:]
        disconnect()
        for id in ids { onPresence(id, []) }
    }

    // MARK: Connection

    private func connect() {
        let socket = makeSocket(url)
        self.socket = socket
        loops = [
            Task { [weak self] in
                while !Task.isCancelled {
                    do {
                        let text = try await socket.receive()
                        self?.handle(text)
                    } catch {
                        self?.connectionLost()
                        return
                    }
                }
            },
            Task { [weak self] in
                var beats = 0
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(25))
                    guard !Task.isCancelled else { return }
                    self?.send("phoenix", "heartbeat", [:], joinRef: nil)
                    beats += 1
                    // Tokens last an hour: hand the channels a fresh one every ten minutes.
                    if beats % 24 == 0 { await self?.refreshTokens() }
                }
            },
        ]
        for id in channels.keys { sendJoin(id) }
    }

    private func connectionLost() {
        disconnect()
        guard !channels.isEmpty else { return }
        failures += 1
        let delay = min(30, 1 << min(failures, 5))
        reconnect = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self, self.socket == nil, !self.channels.isEmpty else { return }
            self.connect()
        }
        for id in channels.keys { onPresence(id, []) }
    }

    private func sendJoin(_ noteID: UUID) {
        Task { [weak self] in
            guard let self, let token = try? await self.accessToken() else { return }
            guard self.channels[noteID] != nil else { return }
            let joinRef = self.nextRef()
            self.channels[noteID]?.joinRef = joinRef
            self.send(self.topic(noteID), "phx_join", [
                "config": [
                    "broadcast": ["self": false, "ack": false],
                    "presence": ["key": self.myID],
                    "postgres_changes": [] as [Any],
                    "private": true,
                ],
                "access_token": token,
            ], joinRef: joinRef, ref: joinRef)
        }
    }

    private func sendTrack(_ noteID: UUID) {
        guard let channel = channels[noteID], channel.joinRef != nil else { return }
        send(topic(noteID), "presence", ["type": "presence", "event": "track", "payload": channel.me], joinRef: channel.joinRef)
    }

    private func refreshTokens() async {
        guard let token = try? await accessToken() else { return }
        for (id, channel) in channels where channel.joinRef != nil {
            send(topic(id), "access_token", ["access_token": token], joinRef: channel.joinRef)
        }
    }

    private func send(_ topic: String, _ event: String, _ payload: [String: Any], joinRef: String?, ref: String? = nil) {
        guard let socket else { return }
        var message: [String: Any] = ["topic": topic, "event": event, "payload": payload, "ref": ref ?? nextRef()]
        if let joinRef { message["join_ref"] = joinRef }
        guard let data = try? JSONSerialization.data(withJSONObject: message) else { return }
        let text = String(decoding: data, as: UTF8.self)
        Task { try? await socket.send(text) }
    }

    private func nextRef() -> String {
        ref += 1
        return String(ref)
    }

    private func topic(_ noteID: UUID) -> String { "realtime:note:\(noteID.uuidString.lowercased())" }

    private func noteID(fromTopic topic: String) -> UUID? {
        guard topic.hasPrefix("realtime:note:") else { return nil }
        return UUID(uuidString: String(topic.dropFirst("realtime:note:".count)))
    }

    // MARK: Messages

    func handle(_ text: String) {
        guard let message = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any],
              let event = message["event"] as? String, let topic = message["topic"] as? String,
              let payload = message["payload"] as? [String: Any] else { return }
        guard let noteID = noteID(fromTopic: topic), channels[noteID] != nil else { return }
        switch event {
        case "phx_reply":
            let isJoin = (message["ref"] as? String) == channels[noteID]?.joinRef
            if isJoin, payload["status"] as? String == "ok" {
                failures = 0
                sendTrack(noteID)
            } else if isJoin {
                channels[noteID]?.joinRef = nil
            }
        case "presence_state":
            channels[noteID]?.presence = payload.compactMapValues { ($0 as? [String: Any])?["metas"] as? [[String: Any]] }
            publishPresence(noteID)
        case "presence_diff":
            var presence = channels[noteID]?.presence ?? [:]
            for (key, value) in payload["joins"] as? [String: Any] ?? [:] {
                presence[key, default: []] += (value as? [String: Any])?["metas"] as? [[String: Any]] ?? []
            }
            for (key, value) in payload["leaves"] as? [String: Any] ?? [:] {
                let gone = Set(((value as? [String: Any])?["metas"] as? [[String: Any]] ?? []).compactMap { $0["phx_ref"] as? String })
                presence[key]?.removeAll { gone.contains($0["phx_ref"] as? String ?? "") }
                if presence[key]?.isEmpty == true { presence[key] = nil }
            }
            channels[noteID]?.presence = presence
            publishPresence(noteID)
        case "broadcast":
            guard let name = payload["event"] as? String else { return }
            onMessage(noteID, name, payload["payload"] as? [String: Any] ?? [:])
        case "phx_error", "phx_close":
            channels[noteID]?.joinRef = nil
            channels[noteID]?.presence = [:]
            publishPresence(noteID)
        default:
            break
        }
    }

    private func publishPresence(_ noteID: UUID) {
        let people = (channels[noteID]?.presence ?? [:]).compactMap { key, metas -> Collaborator? in
            guard key != myID, let meta = metas.last else { return nil }
            let email = meta["email"] as? String ?? ""
            let name = (meta["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? email
            return Collaborator(id: key, name: name, email: email, page: meta["page"] as? Int ?? 0)
        }
        onPresence(noteID, people.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending })
    }
}
