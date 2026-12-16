import Foundation
import Metrics
import Observation
import SMCKit
import Storage
import Telemetry

/// All hardware samplers, created once. Sampling runs off the main actor.
final class MetricSources: @unchecked Sendable {
    let smc: SMC?
    let cpu = CPUSampler()
    let power: PowerSampler?
    let hid: HIDTemperatureSensors?
    let network = NetworkSampler()
    let disk = DiskSampler()
    let accessories = AccessoryBatterySampler()
    let fans: FanDriver?
    /// The SMC temperature keys, from the same provider the background recorder reads.
    private let temperatureKeys: SMCTemperatureKeys

    /// Walking the SMC key table is slow, so it happens on first use, which is a sample taken
    /// off the main actor. On Apple Silicon `isAvailable` never needs it because HID exists.
    /// The provider retries an incomplete answer, so a first walk that came back empty or
    /// without a GPU key no longer sticks for the rest of the process.
    var smcTemperatureKeys: [FourCC] { temperatureKeys.keys }

    init() {
        let smc = try? SMC()
        let hid = HIDTemperatureSensors()
        self.smc = smc
        self.hid = hid
        temperatureKeys = SMCTemperatureKeys.live(smc: smc, hid: hid)
        power = PowerSampler(smc: smc)
        fans = smc.map { FanDriver(smc: $0) }
        // HID is preferred when it works; when it does not, both writers fall back to the
        // same discovered SMC keys, so the stored temperature column keeps one meaning.
        // Discovery is deferred to `smcTemperatureKeys`.
    }

    func isAvailable(_ m: MonitorModule) -> Bool {
        switch m {
        case .battery: DemoData.battery || BatterySampler.sample() != nil
        // 配件可能之後才連線，而且探測會跑慢的 system_profiler，所以不在啟動時判斷可用性。
        case .accessories: true
        case .fan: (fans?.strategy.fanCount ?? 0) > 0
        case .power: power != nil || smc?.keyExists("PSTR") == true
        case .temperature: hid != nil || !smcTemperatureKeys.isEmpty
        default: true
        }
    }

    func sample(_ m: MonitorModule) -> ModuleSample? {
        switch m {
        case .cpu: return cpu.sample().map(ModuleSample.cpu)
        case .gpu: return GPUSelection.busiest(GPUSampler.sample()).map(ModuleSample.gpu)
        case .memory: return MemorySampler.sample().map(ModuleSample.memory)
        case .disk: return disk.sample().map(ModuleSample.disk)
        case .network: return network.sample().map(ModuleSample.network)
        case .battery:
            if DemoData.battery { return .battery(DemoData.batteryReading()) }
            return BatterySampler.sample().map(ModuleSample.battery)
        case .accessories: return .accessories(accessories.sample() + DemoData.accessories)
        case .fan: return fans.map { .fan($0.readFans()) }
        case .power: return power?.sample().map(ModuleSample.power)
        case .temperature:
            // One merge rule shared with the background recorder: HID first, SMC GPU keys
            // only when HID has no GPU category, and never the same name twice.
            return TemperatureSources.readings(hid: hid, smc: smc, smcKeys: smcTemperatureKeys)
                .map(ModuleSample.temperature)
        }
    }
}

enum ModuleSample: Sendable {
    case cpu(CPUReading)
    case gpu(GPUReading)
    case memory(MemoryReading)
    case disk(DiskReading)
    case network(NetworkReading)
    case battery(BatteryReading)
    case accessories([AccessoryBatteryReading])
    case temperature([TemperatureReading])
    case fan([FanReading])
    case power(PowerReading)
}

enum SeriesKey: String, CaseIterable, Sendable {
    case cpu, cpuP, cpuE, gpu, memory, diskRead, diskWrite, netIn, netOut, battery, accessory, temperature, fan, power
    /// Parts of the power reading, for the power page's chart.
    case cpuPower, gpuPower

    /// Column in the persistent minute history, if the series is kept there.
    var historyColumn: String? {
        switch self {
        case .cpu: "cpu"
        case .gpu: "gpu"
        case .memory: "memory"
        case .diskRead: "diskRead"
        case .diskWrite: "diskWrite"
        case .netIn: "networkIn"
        case .netOut: "networkOut"
        case .battery: "battery"
        case .temperature: "temperature"
        case .fan: "fan"
        case .power: "power"
        case .cpuPower: "cpuPower"
        case .gpuPower: "gpuPower"
        case .cpuP, .cpuE, .accessory: nil
        }
    }
}

struct ChartPoint: Hashable, Sendable {
    let date: Date
    let value: Double
}

/// One live series. Each is observed on its own, so a CPU sample only re-renders views that
/// draw the CPU series instead of every chart in the app.
@MainActor
@Observable
final class LiveSeries {
    private var ring: ChartRingBuffer
    var points: [ChartPoint] { ring.ordered }

    init(capacity: Int) {
        ring = ChartRingBuffer(capacity: capacity)
    }

    func append(_ date: Date, _ value: Double, window: TimeInterval) {
        ring.append(ChartPoint(date: date, value: value))
        revision &+= 1
        let cutoff = date.addingTimeInterval(-window)
        while let first = ring.first, first.date < cutoff { ring.removeFirst() }
    }

    var count: Int { ring.count }
    func point(at offset: Int) -> ChartPoint? { ring.point(at: offset) }

    func suffix(_ maxCount: Int) -> [ChartPoint] { ring.suffix(maxCount) }

    func maxValue() -> Double? { ring.maxValue() }

    /// A monotonically increasing version bumped on every append. Cache keys combine it with
    /// the requested window/limit so a redraw that asks for the same slice reuses the result.
    private(set) var revision: UInt64 = 0
}

/// Fixed-capacity ring of chart points. Appending is O(1) and never shifts or copies
/// the window; the capacity must always hold every point inside the time window, so
/// an unexpired point is never overwritten.
private struct ChartRingBuffer {
    private var storage: [ChartPoint?]
    private var head = 0
    private(set) var count = 0

    init(capacity: Int) {
        storage = Array(repeating: nil, count: max(capacity, 1))
    }

    mutating func append(_ point: ChartPoint) {
        if count == storage.count {
            storage[head] = point
            head = (head + 1) % storage.count
        } else {
            storage[(head + count) % storage.count] = point
            count += 1
        }
    }

    mutating func removeFirst() {
        guard count > 0 else { return }
        storage[head] = nil
        head = (head + 1) % storage.count
        count -= 1
    }

    var first: ChartPoint? { count > 0 ? storage[head] : nil }

    /// The newest `maxCount` points in chronological order, read directly from the ring.
    func suffix(_ maxCount: Int) -> [ChartPoint] {
        guard count > 0, maxCount > 0 else { return [] }
        let taken = min(maxCount, count)
        return (0..<taken).compactMap { offset in
            storage[(head + count - taken + offset) % storage.count]
        }
    }

    func point(at offset: Int) -> ChartPoint? {
        guard offset >= 0, offset < count else { return nil }
        return storage[(head + offset) % storage.count]
    }

    /// The largest value in the ring, without materialising the ordered array.
    func maxValue() -> Double? {
        guard count > 0 else { return nil }
        var maximum: Double?
        for offset in 0..<count {
            guard let point = storage[(head + offset) % storage.count] else { continue }
            if maximum == nil || point.value > maximum! { maximum = point.value }
        }
        return maximum
    }

    var ordered: [ChartPoint] {
        (0..<count).compactMap { storage[(head + $0) % storage.count] }
    }
}

/// Read access to the live series: `store.history[.cpu]` (nil until the series has data).
@MainActor
struct LiveHistory {
    fileprivate let series: [SeriesKey: LiveSeries]
    subscript(key: SeriesKey) -> [ChartPoint]? {
        guard let points = series[key]?.points, !points.isEmpty else { return nil }
        return points
    }

    /// The newest points without copying the whole ring through `subscript`.
    func suffix(_ key: SeriesKey, maxCount: Int) -> [ChartPoint] {
        guard maxCount > 0 else { return [] }
        return series[key]?.suffix(maxCount) ?? []
    }

    /// The largest value in the series without materialising every point.
    func maxValue(_ key: SeriesKey) -> Double? {
        series[key]?.maxValue()
    }

    /// Number of points retained by the series (0 when the series is unknown).
    func count(_ key: SeriesKey) -> Int { series[key]?.count ?? 0 }

    func point(at key: SeriesKey, offset: Int) -> ChartPoint? { series[key]?.point(at: offset) }

    func revision(_ key: SeriesKey) -> UInt64 { series[key]?.revision ?? 0 }

    /// The single shared live-chart thinning rule: keep only points strictly newer than
    /// `now - seconds`, split them into `limit` equal buckets, and average each bucket.
    /// Reads the ring directly instead of copying the full ordered series first.
    func thinned(key: SeriesKey, seconds: TimeInterval, limit: Int, now: Date = Date()) -> [ChartPoint] {
        guard let live = series[key], live.count > 0, limit > 0, seconds > 0 else { return [] }
        let cutoff = now.addingTimeInterval(-seconds)
        var start = 0
        var end = live.count
        // Points are chronological and the window only trims from the front.
        while start < end, let point = live.point(at: start), point.date <= cutoff {
            start += 1
        }
        guard start < end else { return [] }
        let total = end - start
        guard total > limit else {
            return (start..<end).compactMap { live.point(at: $0) }
        }
        let bucket = Double(total) / Double(limit)
        var output: [ChartPoint] = []
        output.reserveCapacity(limit)
        for index in 0..<limit {
            let lo = start + Int(Double(index) * bucket)
            let hi = min(start + Int((Double(index + 1) * bucket).rounded(.up)), end)
            guard lo < hi else { continue }
            var sum = 0.0
            var count = 0
            for offset in lo..<hi {
                guard let point = live.point(at: offset) else { continue }
                sum += point.value
                count += 1
            }
            guard count > 0, let mid = live.point(at: lo + (hi - lo) / 2) else { continue }
            output.append(ChartPoint(date: mid.date, value: sum / Double(count)))
        }
        return output
    }

    /// Downsampled values only, sharing the same bucket rule as `thinned(key:seconds:limit:)`.
    func thinnedValues(key: SeriesKey, seconds: TimeInterval, limit: Int, now: Date = Date()) -> [Double] {
        thinned(key: key, seconds: seconds, limit: limit, now: now).map(\.value)
    }
}

/// Latest readings plus one hour of in-memory history per series.
/// (24 h / 7 d history comes with the GRDB Storage module.)
@MainActor
@Observable
final class MonitorStore {
    private(set) var cpu: CPUReading?
    private(set) var gpu: GPUReading?
    private(set) var memory: MemoryReading?
    private(set) var disk: DiskReading?
    private(set) var network: NetworkReading?
    private(set) var battery: BatteryReading?
    private(set) var accessories: [AccessoryBatteryReading] = []
    private(set) var temperatures: [TemperatureReading] = []
    private(set) var fans: [FanReading] = []
    private(set) var power: PowerReading?
    /// Formatted menu bar contents, refreshed from the latest readings. `StatusItemView`
    /// only observes this cache, so a sample that formats to the same items does not
    /// re-render the menu bar. Assigned only through `refreshMenuBarCache()`.
    private(set) var menuBarItemsCache: [MenuBarItemModel] = []
    @ObservationIgnored nonisolated(unsafe) private var menuBarCacheRefreshScheduled = false
    @ObservationIgnored private let liveSeries: [SeriesKey: LiveSeries] = {
        // The ring must hold every point inside the window: at the shortest sampling
        // interval (0.5 s, see reconfigure) the window fits window / 0.5 points, plus
        // margin. A smaller ring would overwrite unexpired points.
        let capacity = Int(MonitorStore.historyWindow / 0.5) + 128
        return Dictionary(uniqueKeysWithValues: SeriesKey.allCases.map { ($0, LiveSeries(capacity: capacity)) })
    }()
    var history: LiveHistory { LiveHistory(series: liveSeries) }
    private(set) var processes: ProcessSnapshot?
    @ObservationIgnored private let processSampler = ProcessSampler()
    /// Busiest GPU users, sampled with the process list (only while someone is watching).
    private(set) var gpuProcesses: [GPUProcessUsage]?
    @ObservationIgnored private let gpuProcessSampler = GPUProcessSampler()
    /// Persistent per-minute history (nil if the database can't be opened, and always nil for
    /// the synthetic `--snapshot-demo` run, which must never open or write the real database).
    @ObservationIgnored private(set) var persistentHistory: MetricsHistory?
    @ObservationIgnored nonisolated(unsafe) private var historyOpenTask: Task<Void, Never>?
    @ObservationIgnored private var minute = MinuteAccumulator()
    @ObservationIgnored let alerts = AlertCenter()
    @ObservationIgnored nonisolated(unsafe) private var processTask: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var processHistoryTask: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var seriesSwitchTask: Task<Void, Never>?
    @ObservationIgnored nonisolated(unsafe) private var volumeCapacityTask: Task<Void, Never>?
    @ObservationIgnored private var seriesMinute = SeriesMinuteAccumulator()
    @ObservationIgnored private var seriesCollectionEnabled = false

    let settings: MonitorSettingsStore
    let availableModules: Set<MonitorModule>
    /// Nil for the synthetic `--snapshot-demo` run: no sampler, SMC or fan driver is created.
    @ObservationIgnored private let sources: MetricSources?
    @ObservationIgnored nonisolated(unsafe) private var tasks: [MonitorModule: (config: ModuleConfig, task: Task<Void, Never>)] = [:]
    /// Every live chart shows at most the last five minutes; keep a little more for edge points.
    @ObservationIgnored private static let historyWindow: TimeInterval = 330

    init(settings: MonitorSettingsStore, sources: MetricSources? = nil) {
        self.settings = settings
        #if DEBUG
        if DemoData.snapshot {
            self.sources = nil
            persistentHistory = nil
            availableModules = DemoData.modules
            loadDemoReadings()
            return
        }
        #endif
        let sources = sources ?? MetricSources()
        self.sources = sources
        persistentHistory = nil
        availableModules = Set(MonitorModule.allCases.filter(sources.isAvailable))
        reconfigure()
        observeSettings()
        let store = self
        historyOpenTask = Task.detached(priority: .utility) {
            let history = Self.openHistory()
            await MainActor.run { [weak store] in
                guard let store, !Task.isCancelled else { return }
                store.persistentHistory = history
                store.startProcessHistoryCollection()
                store.startSeriesCollection()
                store.startVolumeCapacityCollection()
            }
        }
    }

    #if DEBUG
    /// A store for the hosted unit tests: no hardware samplers, no history database and no
    /// background loops. Tests fill it with fixed readings, and nothing here reads the Mac or
    /// the person's data. Production always uses `init(settings:)`.
    static func makeForTests(settings: MonitorSettingsStore = MonitorSettingsStore(),
                             modules: Set<MonitorModule> = [],
                             history: MetricsHistory? = nil) -> MonitorStore {
        MonitorStore(settings: settings, modules: modules, history: history)
    }

    /// Delivers a reading through the same path a real sample takes, so the live series and the
    /// menu bar cache fill in exactly as they do in the app.
    func seed(_ sample: ModuleSample) {
        apply(sample)
    }

    /// `true` calls minus `false` calls a view made to `watchProcesses`; 0 while nothing observes.
    var processWatchBalance: Int {
        processWatchers
    }

    /// Test seam: feeds a process snapshot through the same stabilisation the live sampler uses.
    func testing_stabilizeProcesses(_ snapshot: ProcessSnapshot) {
        processes = stabilized(snapshot)
    }

    /// Test seam: feeds a GPU process list through the same stabilisation the live sampler uses.
    func testing_stabilizeGPUProcesses(_ list: [GPUProcessUsage]) {
        gpuProcesses = stabilizedGPU(list)
    }

    private init(settings: MonitorSettingsStore, modules: Set<MonitorModule>, history: MetricsHistory?) {
        self.settings = settings
        sources = nil
        persistentHistory = history
        availableModules = modules
        observeSettings()
    }
    #endif

    func stop() {
        for (_, running) in tasks { running.task.cancel() }
        tasks = [:]
        processTask?.cancel()
        processTask = nil
        historyOpenTask?.cancel()
        historyOpenTask = nil
        processHistoryTask?.cancel()
        processHistoryTask = nil
        seriesSwitchTask?.cancel()
        seriesSwitchTask = nil
        volumeCapacityTask?.cancel()
        volumeCapacityTask = nil
    }

    nonisolated func cancelResidentTasks() {
        for running in tasks.values.map({ $0.task }) { running.cancel() }
        processTask?.cancel()
        historyOpenTask?.cancel()
        processHistoryTask?.cancel()
        seriesSwitchTask?.cancel()
        volumeCapacityTask?.cancel()
    }

    deinit { cancelResidentTasks() }

    private nonisolated static func openHistory() -> MetricsHistory? {
        do {
            return try MetricsHistory()
        } catch {
            NSLog("MacHelper history database unavailable: %@", error.localizedDescription)
            return nil
        }
    }

    #if DEBUG
    /// Fills the live series with the synthetic Mac's last few minutes and leaves its readings
    /// on screen. Nothing samples afterwards, so the numbers stay exactly the demo's.
    private func loadDemoReadings() {
        let now = Date()
        for offset in stride(from: -DemoData.liveSpan, through: 0, by: 1) {
            for sample in DemoData.samples(offset: Double(offset)) {
                apply(sample, at: now.addingTimeInterval(Double(offset)))
            }
        }
        processes = DemoData.processes
        gpuProcesses = []
        refreshMenuBarCache()
    }
    #endif

    /// Hottest CPU-die sensor, the number shown for "temperature".
    var cpuCelsius: Double? {
        MonitorHistorySample.cpuCelsius(temperatures)
    }

    var hottestCelsius: Double? { temperatures.map(\.celsius).max() }

    func isActive(_ m: MonitorModule) -> Bool {
        availableModules.contains(m) && settings[m].enabled
    }

    // MARK: Sampling lifecycle

    private func observeSettings() {
        withObservationTracking {
            _ = settings.configuration
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.reconfigure()
                self?.observeSettings()
            }
        }
    }

    /// Starts, stops or restarts module loops so that exactly the enabled modules are sampled.
    func reconfigure() {
        for m in MonitorModule.allCases {
            let config = settings[m]
            let shouldRun = config.enabled && availableModules.contains(m)
            if let running = tasks[m], !shouldRun || running.config.interval != config.interval {
                running.task.cancel()
                tasks[m] = nil
            }
            if shouldRun, tasks[m] == nil {
                tasks[m] = (config, startLoop(m, interval: max(config.interval, 0.5)))
            }
        }
        // Settings changes (menu bar selection, module start/stop, intervals) can change the
        // formatted items without a new sample arriving, so refresh now instead of waiting
        // for one.
        refreshMenuBarCache()
    }

    @ObservationIgnored private var processWatchers = 0

    /// Keeps rows from swapping places on every sample: a process already listed holds its place unless
    /// another one is clearly ahead (25 % more, plus a small absolute margin).
    private func stabilized(_ new: ProcessSnapshot) -> ProcessSnapshot {
        func rank(_ items: [ProcessUsage], previous: [ProcessUsage]?, value: (ProcessUsage) -> Double, margin: Double) -> [ProcessUsage] {
            let incumbents = Set(previous?.map(\.pid) ?? [])
            func score(_ p: ProcessUsage) -> Double { incumbents.contains(p.pid) ? value(p) * 1.25 + margin : value(p) }
            // A sampler can report the same pid twice (a process that ends between two reads).
            // The first position wins, so a duplicate never traps the dictionary and never moves
            // a row that was already on screen.
            let position = Dictionary((previous ?? []).enumerated().map { ($1.pid, $0) },
                                      uniquingKeysWith: { first, _ in first })
            return Array(items.sorted { a, b in
                let sa = score(a), sb = score(b)
                if abs(sa - sb) < margin, let pa = position[a.pid], let pb = position[b.pid] { return pa < pb }
                return sa > sb
            }.prefix(10))
        }
        return ProcessSnapshot(byCPU: rank(new.byCPU, previous: processes?.byCPU, value: \.cpu, margin: 0.02),
                               byMemory: rank(new.byMemory, previous: processes?.byMemory, value: { Double($0.memoryBytes) }, margin: 20_000_000),
                               hiddenCount: new.hiddenCount)
    }

    private nonisolated static func privilegedCounters() async -> [Int32: (cpuNanos: UInt64, footprint: UInt64)]? {
        guard HelperClient.shared.status == .enabled,
              let counters = try? await HelperClient.shared.processCounters() else { return nil }
        return Dictionary(counters.map { ($0.pid, (cpuNanos: $0.cpuNanos, footprint: $0.footprint)) }, uniquingKeysWith: { a, _ in a })
    }

    /// GPU shares are small and jumpy: rows under 0.5 % (shown as 0 %) are dropped, and the previous
    /// order is kept only between rows less than one percentage point apart, so a clearly busier
    /// process always moves up.
    private func stabilizedGPU(_ new: [GPUProcessUsage]) -> [GPUProcessUsage] {
        let position = Dictionary((gpuProcesses ?? []).enumerated().map { ($1.pid, $0) },
                                  uniquingKeysWith: { first, _ in first })
        return Array(new.filter { $0.gpu >= 0.005 }.sorted { a, b in
            if abs(a.gpu - b.gpu) < 0.01, let pa = position[a.pid], let pb = position[b.pid] { return pa < pb }
            return a.gpu > b.gpu
        }.prefix(10))
    }

    /// Process history is collected whether or not a view is open. Each cycle re-reads the
    /// shared switch from the database; while it is off the sampler is never called, so no
    /// process name is read at all.
    private func startProcessHistoryCollection() {
        guard let db = persistentHistory, let store = try? HistoryStore(readOnly: true) else { return }
        processHistoryTask = Task.detached(priority: .utility) {
            var accumulator = ProcessMinuteAccumulator()
            let sampler = ProcessSampler()
            while !Task.isCancelled {
                if (try? store.isProcessCollectionEnabled()) == true {
                    let readings = Self.processReadings(sampler.sample(top: 20, privileged: await Self.privilegedCounters()))
                    if let finished = accumulator.add(readings) {
                        do {
                            try db.recordProcessMinute(finished)
                        } catch {
                            NSLog("MacHelper process history write failed: %@", error.localizedDescription)
                        }
                    }
                } else {
                    accumulator = ProcessMinuteAccumulator()
                }
                try? await Task.sleep(for: .seconds(MonitorAgentRecorder.processSampleInterval))
            }
        }
    }

    /// The series switch lives in the shared database. It is polled on the same cadence as
    /// the process switch; once it is off the open minute is dropped, and the store refuses
    /// a series write inside its transaction, so a stale flag cannot persist anything.
    private func startSeriesCollection() {
        guard persistentHistory != nil, let store = try? HistoryStore(readOnly: true) else { return }
        seriesSwitchTask = Task.detached(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                let enabled = (try? store.isSeriesCollectionEnabled()) == true
                await self?.setSeriesCollectionEnabled(enabled)
                try? await Task.sleep(for: .seconds(MonitorAgentRecorder.processSampleInterval))
            }
        }
    }

    private func setSeriesCollectionEnabled(_ enabled: Bool) {
        guard enabled != seriesCollectionEnabled else { return }
        seriesCollectionEnabled = enabled
        if !enabled { seriesMinute = SeriesMinuteAccumulator() }
    }

    /// Per-volume capacity history is recorded whether or not any menu bar module is on: the
    /// recorder is not part of the module plan. Sampling reads mounted-volume metadata and
    /// asks Disk Arbitration, so it runs off the main actor and at most once an hour; the
    /// recorder itself skips every tick in an hour that already has its point. A volume
    /// without both stable identifiers or without a capacity reading is skipped, never
    /// stored as zero and never merged into another volume's row.
    private func startVolumeCapacityCollection() {
        guard let db = persistentHistory else { return }
        volumeCapacityTask = Task.detached(priority: .utility) {
            var recorder = VolumeCapacityRecorder(
                history: VolumeCapacityHistory(history: db),
                sampler: {
                    DiskVolumeSampler().sample().compactMap {
                        VolumeCapacityReading(volumeID: $0.persistentID?.rawValue,
                                              totalBytes: $0.totalBytes,
                                              availableBytes: $0.availableBytes)
                    }
                })
            while !Task.isCancelled {
                do {
                    try recorder.tick()
                } catch {
                    NSLog("MacHelper volume capacity history write failed: %@", error.localizedDescription)
                }
                try? await Task.sleep(for: .seconds(VolumeCapacityRecorder.retryInterval))
            }
        }
    }

    private nonisolated static func processReadings(_ snapshot: ProcessSnapshot) -> ProcessUsageReadings {
        func reading(_ usage: ProcessUsage) -> ProcessUsageReading {
            ProcessUsageReading(pid: usage.pid, name: usage.name, cpu: usage.cpu, memoryBytes: usage.memoryBytes)
        }
        return ProcessUsageReadings(byCPU: snapshot.byCPU.map(reading),
                                    byMemory: snapshot.byMemory.map(reading),
                                    hiddenCount: snapshot.hiddenCount)
    }

    /// Per-process sampling runs only while someone looks at it (panel open, overview or monitor shown).
    /// Calls are counted: every `true` needs a matching `false`.
    func watchProcesses(_ on: Bool) {
        // The demo's process list is fixed; nothing is sampled.
        guard sources != nil else { return }
        processWatchers = max(processWatchers + (on ? 1 : -1), 0)
        if processWatchers == 0 {
            processTask?.cancel()
            processTask = nil
            return
        }
        guard processTask == nil else { return }
        let sampler = processSampler
        let gpuSampler = gpuProcessSampler
        processTask = Task { [weak self] in
            while !Task.isCancelled {
                // Root and other users' processes: counters from the Helper when it runs.
                let privileged = await Self.privilegedCounters()
                let (snapshot, gpu) = await Task.detached(priority: .utility) {
                    (sampler.sample(top: 20, privileged: privileged), gpuSampler.sample(top: 10))
                }.value
                guard let self, !Task.isCancelled else { return }
                self.processes = self.stabilized(snapshot)
                self.gpuProcesses = self.stabilizedGPU(gpu)
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func startLoop(_ m: MonitorModule, interval: Double) -> Task<Void, Never> {
        guard let sources else { return Task {} }
        return Task { [weak self] in
            let signpost = PerfSignpost.ui
            while !Task.isCancelled {
                let tick = signpost.beginInterval("monitor.sample.tick")
                let sample = await Task.detached(priority: .utility) { sources.sample(m) }.value
                signpost.endInterval("monitor.sample.tick", tick)
                guard let self, !Task.isCancelled else { return }
                if let sample { self.apply(sample) }
                try? await Task.sleep(for: .seconds(interval))
            }
        }
    }

    private func apply(_ sample: ModuleSample, at now: Date = Date()) {
        switch sample {
        case .cpu(let r):
            cpu = r
            recordHistory(MonitorHistorySample.cpu(r), now)
            if let p = r.performance { record(.cpuP, p, now) }
            if let e = r.efficiency { record(.cpuE, e, now) }
            recordSeries(SeriesValues.cpu(performance: r.performance, efficiency: r.efficiency), now)
        case .gpu(let r):
            gpu = r
            recordHistory(MonitorHistorySample.gpu(r), now)
        case .memory(let r):
            memory = r
            if sources != nil { alerts.check(cpuCelsius: nil, memory: r, disk: nil) }
            recordHistory(MonitorHistorySample.memory(r), now)
        case .disk(let r):
            disk = r
            if sources != nil { alerts.check(cpuCelsius: nil, memory: nil, disk: r) }
            recordHistory(MonitorHistorySample.disk(r), now)
        case .network(let r):
            network = r
            recordHistory(MonitorHistorySample.network(r), now)
        case .battery(let r):
            battery = r
            recordHistory(MonitorHistorySample.battery(r), now)
        case .accessories(let r):
            accessories = r
            if let low = r.map(\.charge).min() { record(.accessory, low, now) }
        case .temperature(let r):
            temperatures = r
            if sources != nil { alerts.check(cpuCelsius: cpuCelsius, memory: nil, disk: nil) }
            recordHistory(MonitorHistorySample.temperature(r), now)
            recordSeries(SeriesValues.temperature(r.map { (name: $0.name, celsius: $0.celsius) }), now)
        case .fan(let r):
            fans = r
            recordHistory(MonitorHistorySample.fan(r), now)
        case .power(let r):
            power = r
            // The shared mapping carries `power`, `cpuPower` and `gpuPower`; recording it here
            // fills the live series and the minute history in one pass.
            recordHistory(MonitorHistorySample.power(r), now)
        }
        scheduleMenuBarCacheRefresh()
    }

    /// Coalesces samples from one round into a single cache refresh, so several modules
    /// sampled the same turn only refresh the menu bar once.
    private func scheduleMenuBarCacheRefresh() {
        guard !menuBarCacheRefreshScheduled else { return }
        menuBarCacheRefreshScheduled = true
        Task { @MainActor [weak self] in
            self?.refreshMenuBarCache()
        }
    }

    /// Recomputes the formatted menu bar items from the current readings. Only assigns
    /// when they changed, so an unchanged sample leaves the menu bar view alone.
    private func refreshMenuBarCache() {
        menuBarCacheRefreshScheduled = false
        let items = menuBarItems()
        if items != menuBarItemsCache {
            menuBarItemsCache = items
        }
    }

    /// Persists the columns produced by the shared mapping. The in-memory series mirrors
    /// them for the live charts.
    private func recordHistory(_ values: [String: Double], _ date: Date) {
        for (column, value) in values {
            guard let key = Self.seriesByHistoryColumn[column] else { continue }
            record(key, value, date)
        }
    }

    /// Stores the individual values for the sensor and core charts. The values come from the
    /// same reading that produced the overview column, so nothing samples the hardware twice.
    private func recordSeries(_ values: [String: Double], _ date: Date) {
        guard seriesCollectionEnabled, let db = persistentHistory else { return }
        guard let finished = seriesMinute.add(values, at: date) else { return }
        Task.detached(priority: .background) {
            do {
                try db.recordSeriesMinute(finished)
            } catch {
                NSLog("MacHelper sensor series write failed: %@", error.localizedDescription)
            }
        }
    }

    private static let seriesByHistoryColumn: [String: SeriesKey] = Dictionary(
        uniqueKeysWithValues: SeriesKey.allCases.compactMap { key in
            key.historyColumn.map { ($0, key) }
        })

    private func record(_ key: SeriesKey, _ value: Double, _ date: Date) {
        guard let series = liveSeries[key] else { return }
        series.append(date, value, window: Self.historyWindow)
        // Demo readings stay on screen only; the database keeps real measurements.
        if DemoData.battery, key == .battery { return }
        if let column = key.historyColumn,
           let finished = minute.addTracked(column, value, at: date),
           let db = persistentHistory {
            Task.detached(priority: .background) {
                do {
                    try db.recordMinute(finished)
                    try? db.recordDiskSpaceIfNeeded()
                } catch {
                    NSLog("MacHelper history write failed: %@", error.localizedDescription)
                }
            }
        }
    }
}
