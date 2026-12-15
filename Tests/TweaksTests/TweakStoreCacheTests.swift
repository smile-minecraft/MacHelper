import Foundation
import Testing
@testable import Tweaks

/// tweaks.json is polled once a second by the engine on the main thread. load() must serve
/// an unchanged file from its (mtime, size) cache instead of re-reading and re-decoding it,
/// while a changed file is always picked up, including a same-size edit with a newer mtime.
@Suite struct TweakStoreCacheTests {
    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "TweakStoreCacheTests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func loadCachesUnchangedAndReloadsChanged() throws {
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = TweakStore(directory: dir)

        #expect(store.load() == TweakSettings())
        #expect(store.load() == TweakSettings())

        var on = TweakSettings()
        let enabled = on.setEnabled(.musicBlockAutolaunch, true)
        #expect(enabled)
        try store.save(on)
        #expect(store.load().isEnabled(.musicBlockAutolaunch))
        #expect(store.load().isEnabled(.musicBlockAutolaunch))

        var off = TweakSettings()
        let disabled = off.setEnabled(.musicBlockAutolaunch, false)
        #expect(disabled)
        try store.save(off)
        let future = Date(timeIntervalSinceNow: 60)
        try FileManager.default.setAttributes([.modificationDate: future], ofItemAtPath: store.settingsURL.path)
        #expect(!store.load().isEnabled(.musicBlockAutolaunch))

        try TweakStore.writeAtomic(Data("payload".utf8), to: dir.appending(path: "other.json"))
        #expect(try Data(contentsOf: dir.appending(path: "other.json")) == Data("payload".utf8))
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(names.allSatisfy { !$0.contains(".tmp") })
    }
}
