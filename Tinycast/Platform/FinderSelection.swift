import AppKit

/// Finder answers only through its scripting dictionary, which needs Automation consent.
@MainActor
enum FinderSelection {
    /// Joined on a linefeed, which Finder forbids in a name; a comma would split paths.
    private static let script = """
        set AppleScript's text item delimiters to linefeed
        tell application "Finder" to set chosen to (get selection as alias list)
        set paths to {}
        repeat with one in chosen
            set end of paths to POSIX path of one
        end repeat
        return paths as text
        """

    /// Finder's own POSIX spelling, folders keeping their slash; nil when Finder refused.
    static func paths() -> [String]? {
        guard let apple = NSAppleScript(source: script) else { return nil }
        var error: NSDictionary?
        let result = apple.executeAndReturnError(&error)
        guard error == nil else { return nil }
        return result.stringValue?.split(separator: "\n").map(String.init) ?? []
    }
}
