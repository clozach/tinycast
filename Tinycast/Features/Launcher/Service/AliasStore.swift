import Foundation

/// The user's per-entry aliases, keyed like favorites and ranking by `preferenceKey`.
@MainActor
@Observable
final class AliasStore {
    private let defaults: UserDefaults
    private let defaultsKey = "launcherAliases"

    private(set) var aliases: [String: String] {
        didSet { sharedKeys = Self.sharedKeys(in: aliases) }
    }
    private var sharedKeys: Set<String> = []

    /// AppIndex includes this in its result key, invalidating a ranking when an alias changes.
    private(set) var revision = 0

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        aliases = defaults.dictionary(forKey: defaultsKey) as? [String: String] ?? [:]
        sharedKeys = Self.sharedKeys(in: aliases)
    }

    func alias(for entryKey: String) -> String? { aliases[entryKey] }

    func isShared(_ entryKey: String) -> Bool { sharedKeys.contains(entryKey) }

    func searchAlias(for entryKey: String) -> String? {
        aliases[entryKey].map(Self.trimmed)
    }

    nonisolated private static func trimmed(_ alias: String) -> String {
        alias.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func sharedKeys(in aliases: [String: String]) -> Set<String> {
        let groups = Dictionary(grouping: aliases) {
            FuzzyMatch.normalized(trimmed($0.value))
        }
        return Set(groups.values.filter { $0.count > 1 }.flatMap { $0.map(\.key) })
    }

    /// Stored as typed — trimming here would eat the space mid-word — but blank still means none.
    func setAlias(_ alias: String, for entryKey: String) {
        let value = Self.trimmed(alias).isEmpty ? nil : alias
        guard aliases[entryKey] != value else { return }
        aliases[entryKey] = value
        revision &+= 1
        defaults.set(aliases, forKey: defaultsKey)
    }

    func removeKeys(_ keys: Set<String>) {
        let remaining = aliases.filter { !keys.contains($0.key) }
        guard remaining.count != aliases.count else { return }
        aliases = remaining
        revision &+= 1
        defaults.set(aliases, forKey: defaultsKey)
    }

    func replace(_ new: [String: String]) {
        // An import obeys the same rule as typing: blank means none, or it lands unclearable.
        aliases = new.filter { !Self.trimmed($0.value).isEmpty }
        revision &+= 1
        defaults.set(aliases, forKey: defaultsKey)
    }
}
