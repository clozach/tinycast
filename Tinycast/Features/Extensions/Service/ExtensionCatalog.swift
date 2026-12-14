import Foundation

struct InstalledExtension: Sendable, Hashable, Identifiable {
    let manifest: ExtensionManifest
    let directory: URL
    /// Read by `scan`, off the main actor, so publishing launcher rows never touches the disk.
    var installedAt: Date?

    var id: String { manifest.name }
    var title: String { manifest.title }

    /// Assets usually live in `assets/`, but a few manifests point at the extension root.
    var iconPath: String? {
        guard let icon = manifest.icon else { return nil }
        let candidates = [
            directory.appendingPathComponent("assets").appendingPathComponent(icon),
            directory.appendingPathComponent(icon)
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }?.path
    }

    var assetsPath: String { directory.appendingPathComponent("assets").path }

    func bundleURL(for command: ExtensionCommand) -> URL? {
        let url = directory.appendingPathComponent("\(command.name).js")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func command(named name: String) -> ExtensionCommand? {
        manifest.commands.first { $0.name == name }
    }
}

struct ExtensionCommandRef: Sendable, Hashable {
    let extensionName: String
    let commandName: String

    /// The `AppEntry.id` an extension command is surfaced under.
    var entryID: String { "extension:\(extensionName)/\(commandName)" }

    init(extensionName: String, commandName: String) {
        self.extensionName = extensionName
        self.commandName = commandName
    }

    init?(entryID: String) {
        guard entryID.hasPrefix("extension:") else { return nil }
        let body = entryID.dropFirst("extension:".count)
        guard let slash = body.lastIndex(of: "/") else { return nil }
        extensionName = String(body[body.startIndex..<slash])
        commandName = String(body[body.index(after: slash)...])
    }
}

/// Finds and installs extensions, stored in Raycast's own layout so a built one imports as-is.
enum ExtensionCatalog {
    /// Keyed by bundle id, so a Debug build never shares installs with a release channel.
    static func extensionsDirectory() -> URL {
        supportDirectory().appendingPathComponent("extensions", isDirectory: true)
    }

    static func storageDirectory() -> URL {
        supportDirectory().appendingPathComponent("extension-data", isDirectory: true)
    }

    /// Outside `extension-data`, whose every file the cleanup sweep reads as one extension's own.
    static func commandMetadataFile() -> URL {
        supportDirectory().appendingPathComponent("extension-commands.json", isDirectory: false)
    }

    /// Outside the directories the cleanup sweep reads, like `commandMetadataFile`.
    static func storeVersionsFile() -> URL {
        supportDirectory().appendingPathComponent("extension-versions.json", isDirectory: false)
    }

    /// Per-extension `environment.supportPath` — an extension's own scratch directory.
    static func supportPath(for name: String) -> URL {
        supportRoot().appendingPathComponent(safeName(name), isDirectory: true)
    }

    static func supportRoot() -> URL {
        supportDirectory().appendingPathComponent("extension-support", isDirectory: true)
    }

    /// npm-style names flattened to one path segment; a second copy that drifts orphans every file.
    static func safeName(_ name: String) -> String {
        name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "@", with: "")
    }

    private static func supportDirectory() -> URL {
        let base =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first ?? FileManager.default.homeDirectoryForCurrentUser
        let bundleID = Bundle.main.bundleIdentifier ?? "com.tinycast.app"
        return base.appendingPathComponent(bundleID, isDirectory: true)
    }

    /// `raycast-x` is Beta v2; both roots can exist, and switching leaves the other one empty.
    static func raycastExtensionRoots() -> [URL] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return ["raycast", "raycast-x"].map {
            home.appendingPathComponent(".config/\($0)/extensions", isDirectory: true)
        }
    }

    /// The first root holding anything, so an empty channel never reads as not installed.
    static func raycastExtensionsDirectory() -> URL? {
        raycastExtensionRoots().first { root in
            let entries = try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            return !(entries ?? []).isEmpty
        }
    }

    /// An unreadable or half-written directory is skipped rather than failing the whole scan.
    nonisolated static func scan() -> [InstalledExtension] {
        let root = extensionsDirectory()
        let entries =
            (try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: [.isDirectoryKey, .addedToDirectoryDateKey],
                options: [.skipsHiddenFiles])) ?? []
        return
            entries
            .compactMap { directory -> InstalledExtension? in
                try? restoreExecutablePermissions(in: directory)
                guard let manifest = try? ExtensionManifest.load(directory: directory),
                    manifest.supportsMacOS
                else { return nil }
                let added = try? directory.resourceValues(forKeys: [.addedToDirectoryDateKey])
                return InstalledExtension(
                    manifest: manifest, directory: directory, installedAt: added?.addedToDirectoryDate)
            }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    /// GitHub's raw-file downloads lose mode bits, so restore runnable helper assets by content.
    nonisolated static func restoreExecutablePermissions(in directory: URL) throws {
        let fileManager = FileManager.default
        let assets = directory.appendingPathComponent("assets", isDirectory: true)
        guard
            let enumerator = fileManager.enumerator(
                at: assets,
                includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles])
        else { return }

        while let file = enumerator.nextObject() as? URL {
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true,
                !fileManager.isExecutableFile(atPath: file.path), isExecutablePayload(file)
            else { continue }
            let attributes = try fileManager.attributesOfItem(atPath: file.path)
            let permissions = (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0o644
            let executeBits = (permissions & 0o444) >> 2
            try fileManager.setAttributes(
                [.posixPermissions: permissions | executeBits], ofItemAtPath: file.path)
        }
    }

    private nonisolated static func isExecutablePayload(_ file: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 4) else { return false }
        let bytes = Array(data)
        if bytes.starts(with: [0x23, 0x21]) { return true }
        return [
            [0xCA, 0xFE, 0xBA, 0xBE], [0xBE, 0xBA, 0xFE, 0xCA],
            [0xCA, 0xFE, 0xBA, 0xBF], [0xBF, 0xBA, 0xFE, 0xCA],
            [0xCE, 0xFA, 0xED, 0xFE], [0xCF, 0xFA, 0xED, 0xFE],
            [0xFE, 0xED, 0xFA, 0xCE], [0xFE, 0xED, 0xFA, 0xCF]
        ].contains(bytes)
    }

    // MARK: - Install

    enum InstallError: LocalizedError {
        case notAnExtension(URL)
        case noBuiltCommands(String)
        case wrongPlatform(String)
        case copyFailed(String)
        case unsafeName(String)
        case unexpectedName(expected: String, found: String)

        var errorDescription: String? {
            switch self {
            case .notAnExtension(let url):
                return String(
                    localized: """
                        \(url.lastPathComponent) doesn't contain a Raycast extension (no package.json \
                        with commands).
                        """)
            case .noBuiltCommands(let name):
                return String(
                    localized: """
                        \(name) has no built command bundles. Tinycast installs prebuilt extensions — run \
                        `ray build` in the extension folder first, or import one from an installed Raycast.
                        """)
            case .wrongPlatform(let name):
                return String(localized: "\(name) doesn't support macOS.")
            case .copyFailed(let reason):
                return String(localized: "Couldn't install the extension: \(reason)")
            case .unsafeName(let name):
                return String(localized: "“\(name)” can't be an extension's folder name, so it wasn't installed.")
            case .unexpectedName(let expected, let found):
                return String(
                    localized: "The update for \(expected) names a different extension, \(found), so it wasn't installed.")
            }
        }
    }

    /// Never `.js.map`s; the version it replaces goes to the Trash once the new one is in place.
    @discardableResult
    static func install(
        from source: URL, in directory: URL = ExtensionCatalog.extensionsDirectory(),
        expectedName: String? = nil,
        discard: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
    ) throws -> InstalledExtension {
        guard let manifest = try? ExtensionManifest.load(directory: source) else {
            throw InstallError.notAnExtension(source)
        }
        guard manifest.supportsMacOS else { throw InstallError.wrongPlatform(manifest.title) }
        if let expectedName, expectedName != manifest.name {
            throw InstallError.unexpectedName(expected: expectedName, found: manifest.name)
        }
        guard let folder = folderName(for: manifest.name) else { throw InstallError.unsafeName(manifest.name) }
        if let unsafe = manifest.commands.first(where: { folderName(for: $0.name) != $0.name }) {
            throw InstallError.unsafeName(unsafe.name)
        }

        let fm = FileManager.default
        let built = manifest.commands.filter {
            fm.fileExists(atPath: source.appendingPathComponent("\($0.name).js").path)
        }
        guard !built.isEmpty else { throw InstallError.noBuiltCommands(manifest.title) }

        let destination = directory.appendingPathComponent(folder, isDirectory: true)
        let workspace = directory.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        // Named like the install, because the replaced version reaches the Trash from here.
        let staging = workspace.appendingPathComponent(folder, isDirectory: true)
        do {
            defer { try? fm.removeItem(at: workspace) }
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            try fm.copyItem(
                at: source.appendingPathComponent("package.json"),
                to: staging.appendingPathComponent("package.json"))
            for command in built {
                let file = "\(command.name).js"
                try fm.copyItem(
                    at: source.appendingPathComponent(file),
                    to: staging.appendingPathComponent(file))
            }
            let assets = source.appendingPathComponent("assets")
            if fm.fileExists(atPath: assets.path) {
                try fm.copyItem(at: assets, to: staging.appendingPathComponent("assets"))
            }
            let nodeModules = source.appendingPathComponent("node_modules")
            if fm.fileExists(atPath: nodeModules.path) {
                try fm.copyItem(
                    at: nodeModules, to: staging.appendingPathComponent("node_modules"))
            }
            try restoreExecutablePermissions(in: staging)
            if fm.fileExists(atPath: destination.path) {
                try exchange(staging, destination)
                do { try discard(staging) } catch {
                    try exchange(staging, destination)
                    throw error
                }
            } else {
                try fm.moveItem(at: staging, to: destination)
            }
        } catch {
            throw InstallError.copyFailed(error.localizedDescription)
        }

        // Re-read from the install location so the returned value points at the copy.
        let installedManifest = try ExtensionManifest.load(directory: destination)
        return InstalledExtension(manifest: installedManifest, directory: destination)
    }

    /// One step, so a command launched during an update finds the old version or the new one.
    private static func exchange(_ first: URL, _ second: URL) throws {
        guard renamex_np(first.path, second.path, UInt32(RENAME_SWAP)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    /// One visible path segment, so no manifest can name `..`, a hidden folder or a nested path.
    static func folderName(for name: String) -> String? {
        let folder = name.replacingOccurrences(of: "/", with: "-")
        guard !folder.isEmpty, !folder.hasPrefix("."), !folder.contains("\u{0}"), !folder.contains(":")
        else { return nil }
        return folder
    }

    /// Both paths it owns: nothing else collects the scratch dir, and the dialog promises it goes.
    static func uninstall(_ installed: InstalledExtension) throws {
        try? FileManager.default.removeItem(at: supportPath(for: installed.manifest.name))
        try FileManager.default.removeItem(at: installed.directory)
    }

    /// Raycast keys installs by UUID, so only the manifest says what a directory holds.
    nonisolated static func importableFromRaycast() -> [InstalledExtension] {
        let fm = FileManager.default
        let entries = raycastExtensionRoots().flatMap { root in
            (try? fm.contentsOfDirectory(
                at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        }
        return
            entries
            .compactMap { directory -> InstalledExtension? in
                guard let manifest = try? ExtensionManifest.load(directory: directory),
                    manifest.supportsMacOS,
                    // Skip half-installed or source-only directories.
                    manifest.commands.contains(where: {
                        fm.fileExists(atPath: directory.appendingPathComponent("\($0.name).js").path)
                    })
                else { return nil }
                return InstalledExtension(manifest: manifest, directory: directory)
            }
            // Both channels can hold one extension; the earlier root wins, so it is offered once.
            .reduce(into: [InstalledExtension]()) { unique, candidate in
                guard !unique.contains(where: { $0.manifest.name == candidate.manifest.name }) else {
                    return
                }
                unique.append(candidate)
            }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }
}
