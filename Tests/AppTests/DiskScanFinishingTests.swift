import DiskScan
import Foundation
@testable import MacHelper
import Testing

/// How the Disk page moves from a running scan to its results. The scanner stopping is not the
/// end of a scan: its results are compared with the previous scan of the same location, saved,
/// and the volume's figures read, which on a large volume takes as long again as a quick scan.
/// The page says what it is waiting for, and the volume's figures never hold the results back.
@Suite("Disk scan finishing", .serialized)
@MainActor
struct DiskScanFinishingTests {
    /// A small scanned temporary folder and a scan cache of its own, so a test never touches the
    /// saved scans or the preferences of the person running the tests.
    struct Fixture {
        let base: URL
        let folder: URL
        let cache: ScanResultCache

        init() throws {
            base = FileManager.default.temporaryDirectory
                .appending(path: "disk-scan-finishing-\(UUID().uuidString)")
            folder = base.appending(path: "Scanned")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(repeating: 7, count: 4096).write(to: folder.appending(path: "file.bin"))
            cache = ScanResultCache(directory: base.appending(path: "scan-results"))
        }

        var target: ScanTarget {
            ScanTarget(id: "fixture-\(base.lastPathComponent)", title: "Fixture", url: folder,
                       symbol: "internaldrive")
        }

        func remove() { try? FileManager.default.removeItem(at: base) }
    }

    /// Sorting a finished scan's results out is the model's own work, off the main actor. These
    /// tests replace it so they decide when it ends, and so a scan never writes the snapshots the
    /// person running the tests would find in the app.
    static let sortsNothingOut: DiskAnalysisModel.ScanOrganiser = { _, _, _ in
        DiskAnalysisModel.OrganisedScan()
    }

    /// The condition `DiskAnalysisView.content` draws the scan's results for.
    static func showsResults(_ model: DiskAnalysisModel) -> Bool {
        model.phase == .done && model.focus != nil
    }

    /// Polls until `condition` holds, failing the test when it never does.
    func waitUntil(_ description: String, timeout: Duration = .seconds(10),
                   _ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            if ContinuousClock.now > deadline {
                Issue.record("timed out waiting for: \(description)")
                return
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    /// A model on the fixture, settled on its empty state so the next state it enters is the
    /// scan's own.
    func settledModel(
        for fixture: Fixture,
        volumeLoader: @escaping DiskAnalysisModel.VolumeLoader,
        organiser: @escaping DiskAnalysisModel.ScanOrganiser
    ) async -> DiskAnalysisModel {
        let model = DiskAnalysisModel(cache: fixture.cache, volumeLoader: volumeLoader,
                                      organiser: organiser)
        model.targets = [fixture.target]
        model.target = fixture.target
        await waitUntil("the saved-scan check settles") { model.phase != .loadingSavedScan }
        return model
    }

    @Test func aScanSaysItIsFinishingBeforeItShowsItsResults() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let sortingOut = StepGate(DiskAnalysisModel.OrganisedScan())

        let model = await settledModel(for: fixture, volumeLoader: { _ in nil },
                                       organiser: { _, _, _ in await sortingOut.step() })

        model.scan()
        #expect(model.phase == .scanning, "a scan starts on the scanning state")
        #expect(model.root == nil)

        await sortingOut.waitUntilStarted()
        // The scanner counted its last file: the page says what it is waiting for, and the
        // figures it shows are the scan's final ones.
        #expect(model.phase == .finishing)
        #expect(model.root == nil, "the results stay off screen until they have been sorted out")
        #expect(model.progress.files == 1)

        await sortingOut.release()
        await waitUntil("the scan is done") { model.phase == .done }
        #expect(model.root != nil)
        #expect(Self.showsResults(model))
    }

    @Test func theResultsAppearBeforeTheVolumeSummaryIsRead() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }
        let summary = VolumeSummary(total: 1_000_000, available: 400_000,
                                    availableForImportant: 300_000, identifier: "fixture-volume",
                                    mountPath: "/Volumes/Fixture", snapshots: .none)
        let reading = StepGate<VolumeSummary?>(summary)

        let model = await settledModel(for: fixture, volumeLoader: { _ in await reading.step() },
                                       organiser: Self.sortsNothingOut)

        model.scan()
        await waitUntil("the scan is done") { model.phase == .done }

        // The results are on screen while the volume's figures are still being read.
        #expect(Self.showsResults(model))
        #expect(model.volume == nil)
        #expect(model.scanVolumeIdentifier == nil)
        #expect(model.isReadingVolume)

        await reading.release()
        await waitUntil("the volume's figures arrive") { model.volume != nil }
        #expect(model.scanVolumeIdentifier == "fixture-volume")
        #expect(model.scanCoversVolume == false, "a folder is not the volume it sits in")
        #expect(model.isReadingVolume == false)
        if case .subfolder = model.spaceAccounting {} else {
            Issue.record("the volume figures that arrived must be read against the scan")
        }
    }

    @Test func aVolumeSummaryThatCannotBeReadLeavesTheResultsUsable() async throws {
        let fixture = try Fixture()
        defer { fixture.remove() }

        // A read that comes back empty is what a `tmutil` that timed out, or a volume that could
        // not be described, looks like to the model.
        let model = await settledModel(for: fixture, volumeLoader: { _ in nil },
                                       organiser: Self.sortsNothingOut)

        model.scan()
        await waitUntil("the scan is done") { model.phase == .done }
        await waitUntil("the volume read is over") { !model.isReadingVolume }

        #expect(Self.showsResults(model), "the results must not wait for the volume's figures")
        #expect(model.root != nil)
        #expect(model.volume == nil)
        #expect(model.scanVolumeIdentifier == nil)
        #expect(model.scanCoversVolume == false)
        guard case .unmeasured(let unmeasured) = model.spaceAccounting else {
            Issue.record("a scan without the volume's figures must not be compared with them")
            return
        }
        #expect(unmeasured.reason == .volumeUnavailable)
    }

    @Test func theFinishingLineIsTranslatedIntoEveryLanguageTheAppShips() throws {
        let key = "Organizing the results…"
        for language in ["es", "ja", "ko", "zh-Hans", "zh-Hant"] {
            let strings = try AppTestResources.localization(language)
            let line = strings.localizedString(forKey: key, value: nil, table: "Localizable")
            #expect(line != key, "\(language) has no translation for \(key)")
        }
        let traditional = try AppTestResources.localization("zh-Hant")
        let line = traditional.localizedString(forKey: key, value: nil, table: "Localizable")
        #expect(line == "正在整理結果…")
    }
}

/// A hold on one step of a scan: the step announces that it started and waits until the test
/// lets it through, so a test sees the page in between instead of racing the work.
private actor StepGate<Value: Sendable> {
    private let value: Value
    private var announcing: [CheckedContinuation<Void, Never>] = []
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var hasStarted = false
    private var released = false

    init(_ value: Value) { self.value = value }

    /// The model's side of the step.
    func step() async -> Value {
        hasStarted = true
        let announcers = announcing
        announcing = []
        for continuation in announcers { continuation.resume() }
        if !released { await withCheckedContinuation { waiting.append($0) } }
        return value
    }

    /// Waits until the step has started.
    func waitUntilStarted() async {
        if hasStarted { return }
        await withCheckedContinuation { announcing.append($0) }
    }

    /// Lets the step finish.
    func release() {
        released = true
        let held = waiting
        waiting = []
        for continuation in held { continuation.resume() }
    }
}
