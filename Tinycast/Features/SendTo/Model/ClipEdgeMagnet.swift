import Foundation

/// ClipEdge's cursor magnet as ClipEdge announces it: which kind, and which clipboard it holds.
struct ClipEdgeMagnet: Equatable, Sendable {
    enum Kind: String, Sendable {
        case pickedUp
        case copied
        case previewed
    }

    let kind: Kind
    let changeCount: Int

    /// ClipEdge's own names; a harness passes private ones so no running app hears it.
    struct Names: Equatable, Sendable {
        let announcement: String
        let query: String
        let consume: String

        static let clipEdge = Names(prefix: "local.codex.ClipEdge.magnet")

        init(prefix: String) {
            announcement = prefix
            query = prefix + ".query"
            consume = prefix + ".consume"
        }
    }

    /// Nil for a released magnet, and for an announcement this version cannot read.
    init?(announcement userInfo: [AnyHashable: Any]?) {
        guard let userInfo, userInfo["state"] as? String == "held",
            let kind = (userInfo["kind"] as? String).flatMap(Kind.init(rawValue:)),
            let changeCount = (userInfo["changeCount"] as? NSNumber)?.intValue
        else { return nil }
        self.kind = kind
        self.changeCount = changeCount
    }

    init(kind: Kind, changeCount: Int) {
        self.kind = kind
        self.changeCount = changeCount
    }

    /// The clipboard still holds what the magnet carries, so sending it sends the magnet.
    func holds(changeCount current: Int) -> Bool { changeCount == current }

    var consumeUserInfo: [String: Any] { ["changeCount": changeCount] }
}

/// Which magnets open Send to; an on-copy magnet rides every copy, so it is not the default.
enum ClipEdgeMagnetSend: String, CaseIterable, Identifiable, Sendable {
    case off
    case pickedUp
    case any

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: String(localized: "Off")
        case .pickedUp: String(localized: "Picked up in ClipEdge")
        case .any: String(localized: "Any magnet")
        }
    }

    /// A preview is ClipEdge browsing, not a hand holding something.
    func accepts(_ kind: ClipEdgeMagnet.Kind) -> Bool {
        switch self {
        case .off: false
        case .pickedUp: kind == .pickedUp
        case .any: kind != .previewed
        }
    }
}
