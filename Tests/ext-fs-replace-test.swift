import Foundation
import os

/// `fs.rename`, `copyFile` and `writeFile` over a file that exists, checked against real Node's answers.
@main
struct ExtensionFileReplaceTests {
    nonisolated(unsafe) static var failures = 0
    static let shims = ExtensionNodeShims()
    static var files: FileManager { .default }
    static let root = files.temporaryDirectory.appendingPathComponent("ext-fs-replace-\(UUID().uuidString)")

    static func main() throws {
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        try readersNeverSeeAGap(method: "rename", rounds: 5_000)
        try readersNeverSeeAGap(method: "copyFile", rounds: 1_000)
        try failuresLeaveBothSidesAlone()
        try renamesOntoItself()
        try renamesLinks()
        try renamesDirectories()
        try copiesLikeNode()
        try writesThroughLinks()
        if failures > 0 {
            print("\(failures) failed")
            exit(1)
        }
        print("all extension file replacement checks passed")
    }

    // MARK: - Checks

    /// One thread reopens the file throughout; a gap shows as ENOENT, a partial write as mixed bytes.
    static func readersNeverSeeAGap(method: String, rounds: Int) throws {
        let folder = try scratch()
        let target = folder + "/state.json"
        let size = 32 * 1_024
        try put(target, Data(repeating: 0, count: size))
        let tally = OSAllocatedUnfairLock(initialState: (reads: 0, missing: 0, partial: 0, stop: false))
        let finished = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            var buffer = [UInt8](repeating: 0, count: size + 1)
            while !tally.withLock({ $0.stop }) {
                let descriptor = open(target, O_RDONLY)
                guard descriptor >= 0 else {
                    tally.withLock { $0.missing += 1 }
                    continue
                }
                let count = read(descriptor, &buffer, size + 1)
                close(descriptor)
                // Each version repeats one byte, so a whole file equals itself shifted by one.
                let uniform = buffer.withUnsafeBytes { memcmp($0.baseAddress!, $0.baseAddress! + 1, size - 1) == 0 }
                let whole = count == size && uniform
                tally.withLock {
                    $0.reads += 1
                    if !whole { $0.partial += 1 }
                }
            }
            finished.signal()
        }
        var refused = 0
        for round in 1...rounds {
            let next = folder + "/next"
            try put(next, Data(repeating: UInt8(round % 251), count: size))
            if call(method, [next, target]) != nil { refused += 1 }
        }
        tally.withLock { $0.stop = true }
        finished.wait()
        let seen = tally.withLock { $0 }
        print("\(method): \(rounds) replacements, \(seen.reads) reads, "
            + "\(seen.missing) missing, \(seen.partial) partial")
        expect(refused == 0, "\(method): every replacement succeeds")
        expect(seen.reads > rounds / 10, "\(method): the reader ran alongside")
        expect(seen.missing == 0, "\(method): the file is never missing")
        expect(seen.partial == 0, "\(method): the file is never partial")
    }

    static func failuresLeaveBothSidesAlone() throws {
        let folder = try scratch()
        let kept = folder + "/kept", absent = folder + "/absent"
        for method in ["rename", "copyFile"] {
            try put(kept, "keep me")
            expect(call(method, [absent, kept]) == "ENOENT", "\(method): a missing source is ENOENT")
            expect(text(kept) == "keep me", "\(method): a missing source leaves the target alone")
            expect(
                call(method, [kept, folder + "/nowhere/x"]) == "ENOENT",
                "\(method): a missing parent is ENOENT")
            expect(call(method, [kept, kept + "/x"]) == "ENOTDIR", "\(method): a file as parent is ENOTDIR")
            expect(call(method, [kept, ""]) == "EINVAL", "\(method): an empty path is refused")
            expect(call(method, [kept + "\0tail", absent]) == "EINVAL", "\(method): a null byte is refused")
            expect(text(kept) == "keep me", "\(method): refusals leave the source alone")
        }
        expect(call("rename", [kept, "/dev/tinycast-test"]) == "EXDEV", "another volume is EXDEV")
        expect(text(kept) == "keep me", "a cross-volume refusal leaves the source alone")
        expect(
            message("rename", [absent, kept])
                == "ENOENT: no such file or directory, rename '\(absent)' -> '\(kept)'",
            "the message names both paths, as Node's does")

        let locked = folder + "/locked"
        try files.createDirectory(atPath: locked, withIntermediateDirectories: true)
        try put(locked + "/old", "old")
        chmod(locked, 0o555)
        defer { chmod(locked, 0o755) }
        for method in ["rename", "copyFile"] {
            expect(
                call(method, [kept, locked + "/old"]) == "EACCES", "\(method): a locked folder is EACCES")
            expect(text(locked + "/old") == "old", "\(method): a locked folder keeps its file")
        }
        expect(text(kept) == "keep me", "a locked folder leaves the source alone")
    }

    static func renamesOntoItself() throws {
        let folder = try scratch()
        let file = folder + "/notes.txt"
        try put(file, "still here")
        expect(call("rename", [file, file]) == nil, "a rename onto itself succeeds")
        expect(text(file) == "still here", "a rename onto itself keeps the file")
        let sensitive = try URL(fileURLWithPath: folder)
            .resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
            .volumeSupportsCaseSensitiveNames
        try put(file, "still here")
        expect(call("rename", [file, folder + "/Notes.txt"]) == nil, "a case-only rename succeeds")
        expect(text(folder + "/Notes.txt") == "still here", "a case-only rename keeps the file")
        if sensitive == false { expect(names(folder) == ["Notes.txt"], "a case-only rename changes the name") }
    }

    static func renamesLinks() throws {
        let folder = try scratch()
        let pointee = folder + "/pointee", link = folder + "/link", fresh = folder + "/fresh"
        try put(pointee, "pointee")
        symlink("pointee", link)
        try put(fresh, "fresh")
        expect(call("rename", [fresh, link]) == nil, "a rename over a link succeeds")
        expect(destination(link) == nil && text(link) == "fresh", "the link itself is replaced")
        expect(text(pointee) == "pointee", "the file the link named is untouched")

        symlink("gone", folder + "/dangling")
        try put(fresh, "fresh")
        expect(call("rename", [fresh, folder + "/dangling"]) == nil, "a rename over a dangling link succeeds")
        expect(text(folder + "/dangling") == "fresh", "a dangling link is replaced")

        symlink("pointee", folder + "/source")
        expect(call("rename", [folder + "/source", folder + "/moved"]) == nil, "a link can be renamed")
        expect(destination(folder + "/moved") == "pointee", "a renamed link is still that link")
    }

    static func renamesDirectories() throws {
        let folder = try scratch()
        let file = folder + "/file", empty = folder + "/empty", full = folder + "/full"
        try put(file, "file")
        for path in [empty, full] {
            try files.createDirectory(atPath: path, withIntermediateDirectories: true)
        }
        try put(full + "/inside", "inside")
        expect(call("rename", [file, empty]) == "EISDIR", "a file over a folder is EISDIR")
        expect(call("rename", [file, full]) == "EISDIR", "a file over a full folder is EISDIR")
        expect(call("rename", [empty, file]) == "ENOTDIR", "a folder over a file is ENOTDIR")
        expect(call("rename", [empty, full]) == "ENOTEMPTY", "a folder over a full one is ENOTEMPTY")
        expect(call("rename", [full, full + "/child"]) == "EINVAL", "a folder into itself is EINVAL")
        expect(
            names(folder) == ["empty", "file", "full"] && text(file) == "file"
                && text(full + "/inside") == "inside",
            "every refused folder rename leaves both sides alone")
        expect(call("rename", [full, empty]) == nil, "a folder over an empty one succeeds")
        expect(names(folder) == ["empty", "file"], "the moved folder leaves its old name")
        expect(text(empty + "/inside") == "inside", "the moved folder keeps its contents")
    }

    static func copiesLikeNode() throws {
        let folder = try scratch()
        let source = folder + "/source", target = folder + "/target"
        try put(source, "source")
        chmod(source, 0o640)
        try put(target, "a longer target")
        expect(call("copyFile", [source, target]) == nil, "a copy over a file succeeds")
        expect(text(target) == "source" && text(source) == "source", "the copy has the source's bytes")
        expect(mode(target) == 0o640, "the copy has the source's permissions")
        expect(call("copyFile", [source, source]) == nil, "a copy onto itself succeeds")
        expect(text(source) == "source", "a copy onto itself keeps the file")

        symlink("pointee", folder + "/link")
        try put(folder + "/pointee", "pointee")
        expect(call("copyFile", [source, folder + "/link"]) == nil, "a copy over a link succeeds")
        expect(destination(folder + "/link") == "pointee", "a copy writes through the link")
        expect(text(folder + "/pointee") == "source", "the file the link names gets the bytes")
        expect(call("copyFile", [folder + "/link", folder + "/plain"]) == nil, "a link can be copied from")
        expect(
            destination(folder + "/plain") == nil && text(folder + "/plain") == "source",
            "copying from a link copies the file it names")
        symlink("loop", folder + "/loop")
        expect(call("copyFile", [source, folder + "/loop"]) == "ELOOP", "a copy onto a looping link is ELOOP")

        let directory = folder + "/directory"
        try files.createDirectory(atPath: directory, withIntermediateDirectories: true)
        expect(call("copyFile", [directory, target]) == "ENOTSUP", "copying a folder is ENOTSUP")
        expect(call("copyFile", [source, directory]) == "EISDIR", "copying onto a folder is EISDIR")
        expect(text(target) == "source", "a refused copy keeps the target")
        chmod(target, 0o444)
        try put(source, "newer")
        expect(call("copyFile", [source, target]) == "EACCES", "a read-only target is EACCES")
        expect(text(target) == "source", "a read-only target keeps its bytes")

        let system = "/System/Library/CoreServices/SystemVersion.plist"
        expect(call("copyFile", [system, folder + "/version"]) == nil, "a copy from another volume succeeds")
        expect(text(folder + "/version") == text(system), "a copy from another volume has its bytes")

        chflags(source, UInt32(UF_IMMUTABLE))
        defer { chflags(source, 0) }
        expect(call("copyFile", [source, folder + "/plain"]) == nil, "a locked source can be copied")
        expect(text(folder + "/plain") == "newer", "a locked source's bytes arrive")
        expect(
            names(folder) == ["directory", "link", "loop", "plain", "pointee", "source", "target", "version"],
            "no copy leaves a temporary file behind")
    }

    static func writesThroughLinks() throws {
        let folder = try scratch()
        try files.createDirectory(atPath: folder + "/dotfiles", withIntermediateDirectories: true)
        try put(folder + "/dotfiles/config", "old")
        symlink("dotfiles/config", folder + "/config")
        let data = Data("new".utf8).base64EncodedString()
        expect(call("writeFile", [folder + "/config", data, false]) == nil, "a write to a link succeeds")
        expect(destination(folder + "/config") == "dotfiles/config", "the link survives a write")
        expect(text(folder + "/dotfiles/config") == "new", "the write reaches the file the link names")
        symlink("later", folder + "/pending")
        expect(call("writeFile", [folder + "/pending", data, false]) == nil, "a write to a dangling link succeeds")
        expect(text(folder + "/later") == "new", "a write creates the file a dangling link names")
    }

    // MARK: - Plumbing

    static func call(_ method: String, _ arguments: [Any]) -> String? {
        reply(method, arguments)["code"] as? String
    }

    static func message(_ method: String, _ arguments: [Any]) -> String? {
        reply(method, arguments)["error"] as? String
    }

    static func reply(_ method: String, _ arguments: [Any]) -> [String: Any] {
        guard let data = try? JSONSerialization.data(withJSONObject: arguments) else { return [:] }
        let reply = shims.perform(api: "fs", method: method, argsJSON: String(decoding: data, as: UTF8.self))
        return (try? JSONSerialization.jsonObject(with: Data(reply.utf8))) as? [String: Any] ?? [:]
    }

    static func scratch() throws -> String {
        let folder = root.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.path
    }

    static func put(_ path: String, _ data: Data) throws {
        try data.write(to: URL(fileURLWithPath: path))
    }

    static func put(_ path: String, _ text: String) throws { try put(path, Data(text.utf8)) }

    static func text(_ path: String) -> String? {
        files.contents(atPath: path).map { String(decoding: $0, as: UTF8.self) }
    }

    static func names(_ folder: String) -> [String] {
        ((try? files.contentsOfDirectory(atPath: folder)) ?? []).sorted()
    }

    static func destination(_ path: String) -> String? {
        try? files.destinationOfSymbolicLink(atPath: path)
    }

    static func mode(_ path: String) -> Int? {
        (try? files.attributesOfItem(atPath: path))?[.posixPermissions] as? Int
    }

    static func expect(_ condition: Bool, _ what: String) {
        guard !condition else { return }
        failures += 1
        print("FAIL: \(what)")
    }
}
