import Foundation

@main
@MainActor
struct ExtensionCleanupTests {
    static var failures = 0

    static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        if !condition() {
            failures += 1
            print("FAIL: \(message)")
        } else {
            print("PASS  \(message)")
        }
    }

    // MARK: - Fixtures

    /// `Roots` is injected, so `Bundle.main` — the real install — is never consulted.
    static func makeRoots() -> (ExtensionCleanup.Roots, URL) {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("ext-cleanup-test-\(UUID().uuidString)", isDirectory: true)
        let roots = ExtensionCleanup.Roots(
            temp: base.appendingPathComponent("temp", isDirectory: true),
            support: base.appendingPathComponent("support", isDirectory: true),
            data: base.appendingPathComponent("data", isDirectory: true))
        for url in [roots.temp, roots.support, roots.data] {
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
        return (roots, base)
    }

    static func makeDirectory(_ parent: URL, _ name: String, bytes: Int = 1024) {
        let url = parent.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try? Data(repeating: 0, count: bytes).write(to: url.appendingPathComponent("payload.bin"))
    }

    static func makeFile(_ parent: URL, _ name: String, bytes: Int = 512) {
        try? Data(repeating: 0, count: bytes).write(to: parent.appendingPathComponent(name))
    }

    static func exists(_ url: URL, _ name: String) -> Bool {
        FileManager.default.fileExists(atPath: url.appendingPathComponent(name).path)
    }

    // MARK: - Cases

    /// A workspace is ours by name. Anything else in the temp root belongs to somebody else.
    static func sweepTakesOnlyOurWorkspaces() {
        let (roots, base) = makeRoots()
        defer { try? FileManager.default.removeItem(at: base) }

        makeDirectory(roots.temp, "tinycast-install-ABC123")
        makeDirectory(roots.temp, "tinycast-install-DEF456")
        makeDirectory(roots.temp, "keep-me")
        makeFile(roots.temp, "unrelated.txt")

        ExtensionCleanup.sweepWorkspaces(in: roots.temp)

        expect(!exists(roots.temp, "tinycast-install-ABC123"), "a stale workspace is swept")
        expect(!exists(roots.temp, "tinycast-install-DEF456"), "every stale workspace is swept")
        expect(exists(roots.temp, "keep-me"), "another app's directory survives")
        expect(exists(roots.temp, "unrelated.txt"), "an unrelated file survives")
    }

    /// The installed set is the authority: what it names is kept, everything else is a leftover.
    static func cleanTakesOnlyOrphans() {
        let (roots, base) = makeRoots()
        defer { try? FileManager.default.removeItem(at: base) }

        makeDirectory(roots.support, "kill-process")
        makeDirectory(roots.support, "speedtest")
        makeFile(roots.data, "kill-process.json")
        makeFile(roots.data, "speedtest.json")
        makeDirectory(roots.temp, "tinycast-install-STRAY")

        let report = ExtensionCleanup.clean(installed: ["kill-process"], in: roots)

        expect(exists(roots.support, "kill-process"), "an installed extension keeps its scratch dir")
        expect(exists(roots.data, "kill-process.json"), "an installed extension keeps its data")
        expect(!exists(roots.support, "speedtest"), "an orphaned scratch dir goes")
        expect(!exists(roots.data, "speedtest.json"), "an orphaned data file goes")
        expect(!exists(roots.temp, "tinycast-install-STRAY"), "a stray workspace goes")
        expect(report.items == 3, "the report counts every removal: \(report.items)")
        expect(report.bytes > 0, "the report measures what it freed: \(report.bytes)")
    }

    /// An npm-scoped name flattens the same way everywhere, or its files orphan themselves.
    static func scopedNamesMatchTheirDirectories() {
        let (roots, base) = makeRoots()
        defer { try? FileManager.default.removeItem(at: base) }

        makeDirectory(roots.support, ExtensionCatalog.safeName("@scope/thing"))
        makeFile(roots.data, "\(ExtensionCatalog.safeName("@scope/thing")).json")

        let report = ExtensionCleanup.clean(installed: ["@scope/thing"], in: roots)

        expect(report.isEmpty, "a scoped name matches its own directory: \(report.items) removed")
        expect(exists(roots.support, "scope-thing"), "the scoped scratch dir survives")
    }

    static func reclaimableMatchesClean() {
        let (roots, base) = makeRoots()
        defer { try? FileManager.default.removeItem(at: base) }

        makeDirectory(roots.support, "gone-one")
        makeDirectory(roots.support, "gone-two")
        makeFile(roots.data, "gone-one.json")

        let predicted = ExtensionCleanup.reclaimable(installed: [], in: roots)
        let actual = ExtensionCleanup.clean(installed: [], in: roots)

        expect(predicted.items == 3, "reclaimable counts every stray: \(predicted.items)")
        expect(predicted == actual, "reclaimable predicts clean exactly")
    }

    /// Nothing to do is not a failure, and neither is a root that was never created.
    static func emptyAndMissingRootsAreSafe() {
        let (roots, base) = makeRoots()
        defer { try? FileManager.default.removeItem(at: base) }

        expect(ExtensionCleanup.clean(installed: [], in: roots).isEmpty, "empty roots report nothing")

        let missing = ExtensionCleanup.Roots(
            temp: base.appendingPathComponent("nope-temp"),
            support: base.appendingPathComponent("nope-support"),
            data: base.appendingPathComponent("nope-data"))
        expect(ExtensionCleanup.clean(installed: [], in: missing).isEmpty, "missing roots report nothing")
        ExtensionCleanup.sweepWorkspaces(in: missing.temp)
    }

    /// The installer and the sweep have to agree on the name, which is why one type owns it.
    static func workspaceIsSweptByItsOwnPrefix() {
        let (roots, base) = makeRoots()
        defer { try? FileManager.default.removeItem(at: base) }

        let workspace = ExtensionCleanup.workspace(in: roots.temp)
        try? FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        ExtensionCleanup.sweepWorkspaces(in: roots.temp)

        expect(
            !FileManager.default.fileExists(atPath: workspace.path),
            "a workspace the installer would make is one the sweep finds")
    }

    static func executableAssetsAreRestored() {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("ext-mode-test-\(UUID().uuidString)", isDirectory: true)
        let assets = base.appendingPathComponent("assets", isDirectory: true)
        try? FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }

        let binary = assets.appendingPathComponent("helper")
        let script = assets.appendingPathComponent("script")
        let text = assets.appendingPathComponent("readme")
        try? Data([0xCF, 0xFA, 0xED, 0xFE]).write(to: binary)
        try? Data("#!/bin/sh\nexit 0\n".utf8).write(to: script)
        try? Data("ordinary asset".utf8).write(to: text)
        for file in [binary, script, text] {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o644], ofItemAtPath: file.path)
        }

        try? ExtensionCatalog.restoreExecutablePermissions(in: base)

        expect(FileManager.default.isExecutableFile(atPath: binary.path), "a Mach-O helper is repaired")
        expect(FileManager.default.isExecutableFile(atPath: script.path), "a script helper is repaired")
        expect(!FileManager.default.isExecutableFile(atPath: text.path), "an ordinary asset stays data")
    }

    /// Raycast Beta keeps extensions under `raycast-x`; checking only `raycast` missed it.
    static func bothRaycastChannelsAreSearched() {
        let roots = ExtensionCatalog.raycastExtensionRoots().map(\.path)
        expect(roots.count == 2, "both channels are searched: \(roots.count)")
        expect(
            roots.contains { $0.hasSuffix("/.config/raycast/extensions") },
            "the stable channel is searched")
        expect(
            roots.contains { $0.hasSuffix("/.config/raycast-x/extensions") },
            "the beta channel is searched")
    }

    static func bundledDependenciesSurviveInstall() {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("ext-install-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let source = base.appendingPathComponent("source", isDirectory: true)
        let dependencies = source.appendingPathComponent("node_modules/example", isDirectory: true)
        let destination = base.appendingPathComponent("installed", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dependencies, withIntermediateDirectories: true)
            let manifest =
                #"{"name":"fixture","title":"Fixture","commands":[{"name":"main","title":"Main","mode":"no-view"}]}"#
            try Data(manifest.utf8).write(to: source.appendingPathComponent("package.json"))
            try Data("module.exports = {};".utf8).write(to: source.appendingPathComponent("main.js"))
            try Data("source map".utf8).write(to: source.appendingPathComponent("main.js.map"))
            try Data("module.exports = 42;".utf8).write(to: dependencies.appendingPathComponent("index.js"))
            let installed = try ExtensionCatalog.install(from: source, in: destination)
            let copied = installed.directory.appendingPathComponent("node_modules/example/index.js")
            let content = try String(contentsOf: copied, encoding: .utf8)
            expect(content == "module.exports = 42;", "bundled dependency bytes survive installation")
            expect(
                !FileManager.default.fileExists(
                    atPath: installed.directory.appendingPathComponent("main.js.map").path),
                "command source maps remain excluded")
            try FileManager.default.removeItem(at: source.appendingPathComponent("node_modules"))
            var discarded: [URL] = []
            let replaced = try ExtensionCatalog.install(
                from: source, in: destination,
                discard: { discarded.append($0); try FileManager.default.removeItem(at: $0) })
            expect(discarded.map(\.lastPathComponent) == ["fixture"], "the replaced version is handed to the Trash")
            let bundle = destination.appendingPathComponent("fixture/main.js")
            try Data("module.exports = 2;".utf8).write(to: source.appendingPathComponent("main.js"))
            var live: [String?] = [], handed: [String?] = []
            func main(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }
            let refused = try? ExtensionCatalog.install(
                from: source, in: destination,
                discard: {
                    live.append(main(bundle))
                    handed.append(main($0.appendingPathComponent("main.js")))
                    throw CocoaError(.fileWriteNoPermission)
                })
            expect(live == ["module.exports = 2;"], "the new version is in place before the old one leaves")
            expect(handed == ["module.exports = {};"], "the old version is what the Trash is handed")
            expect(
                refused == nil && main(bundle) == "module.exports = {};",
                "an update whose old version cannot be trashed puts that version back")
            let leftovers = try FileManager.default.contentsOfDirectory(atPath: destination.path)
            expect(leftovers == ["fixture"], "no staging folder outlives the swap")
            expect(
                !FileManager.default.fileExists(
                    atPath: replaced.directory.appendingPathComponent("node_modules").path),
                "reinstall without dependencies removes the previous bundled packages")
            expect(
                replaced.bundleURL(for: replaced.manifest.commands[0]) != nil, "inlined builds still install")
        } catch {
            expect(false, "install fixture failed: \(error)")
        }
    }

    static func unsafeOrForeignManifestsAreRefused() {
        expect(ExtensionCatalog.folderName(for: "coffee") == "coffee", "an ordinary name is its folder")
        expect(ExtensionCatalog.folderName(for: "@scope/tool") == "@scope-tool", "a scoped name stays one folder")
        for unsafe in ["..", ".", ".hidden", "", "a:b"] {
            expect(ExtensionCatalog.folderName(for: unsafe) == nil, "\(unsafe.debugDescription) is never a folder")
        }
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("ext-refuse-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let destination = base.appendingPathComponent("installed", isDirectory: true)
        let keep = destination.appendingPathComponent("coffee/main.js")
        func source(_ manifest: String) throws -> URL {
            let folder = base.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(manifest.utf8).write(to: folder.appendingPathComponent("package.json"))
            try Data("module.exports = {};".utf8).write(to: folder.appendingPathComponent("main.js"))
            return folder
        }
        func refused(_ manifest: String, expectedName: String? = nil) -> Bool {
            do {
                _ = try ExtensionCatalog.install(
                    from: try source(manifest), in: destination, expectedName: expectedName,
                    discard: { _ in fatalError("a refused install never discards") })
                return false
            } catch { return true }
        }
        do {
            try FileManager.default.createDirectory(
                at: keep.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("original".utf8).write(to: keep)
        } catch {
            expect(false, "refusal fixture failed: \(error)")
            return
        }
        let command = #""commands":[{"name":"main","title":"Main","mode":"no-view"}]"#
        expect(refused(#"{"name":"..","title":"Up","# + command + "}"), "a manifest named .. is refused")
        expect(
            refused(#"{"name":"coffee","title":"X","commands":[{"name":"../main","title":"M","mode":"no-view"}]}"#),
            "a command that escapes its folder is refused")
        expect(
            refused(#"{"name":"coffee","title":"Coffee","# + command + "}", expectedName: "tea"),
            "an update naming another extension is refused")
        let original = try? String(contentsOf: keep, encoding: .utf8)
        expect(original == "original", "refusals leave the installed extension untouched")
    }

    static func main() {
        bothRaycastChannelsAreSearched()
        sweepTakesOnlyOurWorkspaces()
        cleanTakesOnlyOrphans()
        scopedNamesMatchTheirDirectories()
        reclaimableMatchesClean()
        emptyAndMissingRootsAreSafe()
        workspaceIsSweptByItsOwnPrefix()
        executableAssetsAreRestored()
        bundledDependenciesSurviveInstall()
        unsafeOrForeignManifestsAreRefused()

        print(failures == 0 ? "Extension cleanup tests passed" : "\(failures) tests failed")
        exit(failures == 0 ? 0 : 1)
    }
}
