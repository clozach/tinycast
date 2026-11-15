import Foundation

/// Follows ClipEdge's own announcements and reads nothing of ClipEdge's; asks once at start.
@MainActor
final class ClipEdgeMagnetMonitor {
    private(set) var held: ClipEdgeMagnet?
    private let center: DistributedNotificationCenter
    private let names: ClipEdgeMagnet.Names
    private var observer: NotificationToken?

    init(center: DistributedNotificationCenter = .default(), names: ClipEdgeMagnet.Names = .clipEdge) {
        self.center = center
        self.names = names
    }

    func start() {
        guard observer == nil else { return }
        let token = center.addObserver(
            forName: Notification.Name(names.announcement), object: nil, queue: .main
        ) { [weak self] notification in
            let magnet = ClipEdgeMagnet(announcement: notification.userInfo)
            Task { @MainActor [weak self] in self?.held = magnet }
        }
        observer = NotificationToken(token, center: center)
        post(names.query, userInfo: nil)
    }

    /// ClipEdge drops its magnet only while the clipboard still holds what it carries.
    func consume(_ magnet: ClipEdgeMagnet) {
        if held == magnet { held = nil }
        post(names.consume, userInfo: magnet.consumeUserInfo)
    }

    private func post(_ name: String, userInfo: [String: Any]?) {
        center.postNotificationName(
            Notification.Name(name), object: nil, userInfo: userInfo, deliverImmediately: true)
    }
}
