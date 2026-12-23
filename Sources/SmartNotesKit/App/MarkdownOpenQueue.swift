import Foundation

/// Files opened with Plico from Finder ("Open With", a double click when
/// Plico is the default app for Markdown). They can arrive before the
/// window and its model exist, so they wait here until a handler is set.
@MainActor
public final class MarkdownOpenQueue {
    public static let shared = MarkdownOpenQueue()

    private var pending: [URL] = []
    private var handler: (([URL]) -> Void)?

    public init() {}

    public func open(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        if let handler { handler(urls) } else { pending += urls }
    }

    /// Delivers what is already waiting, then every later file.
    public func setHandler(_ handler: @escaping ([URL]) -> Void) {
        self.handler = handler
        guard !pending.isEmpty else { return }
        let urls = pending
        pending = []
        handler(urls)
    }
}
