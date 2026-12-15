import Foundation
import Testing
@testable import Theming

/// A theme's `include` must stay inside the extension folder: a sibling folder that merely
/// shares the folder's name prefix, or a symlink pointing out of it, must never be followed.
@Suite struct VSCodeThemeIncludeBoundaryTests {
    private func tempRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "VSCodeIncludeTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func write(_ url: URL, _ json: String) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                  withIntermediateDirectories: true)
        try Data(json.utf8).write(to: url)
    }

    private func hasColor(_ merged: [String: Any], _ key: String) -> Bool {
        ((merged["colors"] as? [String: Any])?[key] as? String) != nil
    }

    @Test func includeInsideTheExtensionFolderIsFollowed() throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let ext = root.appending(path: "ext/themes")
        let parent = root.appending(path: "ext/parent.json")
        let child = ext.appending(path: "child.json")
        try write(parent, ##"{"colors":{"editor.background":"#112233"}}"##)
        try write(child, ##"{"include":"../parent.json","colors":{"editor.foreground":"#445566"}}"##)

        let merged = try VSCodeTheme.loadMerged(url: child, depth: 0)
        #expect(hasColor(merged, "editor.background"), "parent color merged in")
        #expect(hasColor(merged, "editor.foreground"), "child color kept")
    }

    @Test func siblingFolderSharingTheNamePrefixIsNotFollowed() throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let ext = root.appending(path: "ext/themes")
        let evil = root.appending(path: "ext-evil/secret.json")
        let child = ext.appending(path: "child.json")
        try write(evil, ##"{"colors":{"editor.background":"#BADBAD"}}"##)
        try write(child, ##"{"include":"../../ext-evil/secret.json","colors":{"editor.foreground":"#445566"}}"##)

        let merged = try VSCodeTheme.loadMerged(url: child, depth: 0)
        #expect(!hasColor(merged, "editor.background"), "ext-evil is outside ext: not merged")
        #expect(hasColor(merged, "editor.foreground"))
    }

    @Test func symlinkEscapingTheExtensionFolderIsNotFollowed() throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let ext = root.appending(path: "ext/themes")
        let outside = try tempRoot()
        defer { try? FileManager.default.removeItem(at: outside) }
        let secret = outside.appending(path: "secret.json")
        try write(secret, ##"{"colors":{"editor.background":"#BADBAD"}}"##)
        let link = ext.appending(path: "escape.json")
        try write(ext.appending(path: "child.json"),
                  ##"{"include":"escape.json","colors":{"editor.foreground":"#445566"}}"##)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: secret)

        let merged = try VSCodeTheme.loadMerged(url: ext.appending(path: "child.json"), depth: 0)
        #expect(!hasColor(merged, "editor.background"), "a symlink out of the folder is not followed")
        #expect(hasColor(merged, "editor.foreground"))
    }
}
