import Foundation

/// What a held launcher shortcut picks up from the app it displaced.
struct SendToPickup: Equatable, Sendable {
    let payload: SendToPayload
    let source: String

    static let finderBundleID = "com.apple.finder"

    /// Finder's own selection wins there; elsewhere only selected text counts, never the clipboard.
    static func capture(
        bundleID: String?, appName: String, finderPaths: () -> [String]?, selectedText: () -> String?
    ) -> SendToPickup? {
        let source = String(localized: "Selected in \(appName)")
        if bundleID == finderBundleID, let paths = finderPaths(), !paths.isEmpty {
            return SendToPickup(payload: .files(paths.map { URL(fileURLWithPath: $0) }), source: source)
        }
        guard let text = selectedText(), !text.isEmpty else { return nil }
        return SendToPickup(payload: .text(text), source: source)
    }
}
