import ArgumentParser
import CleanEngine
import DiskScan
import Foundation
import Metrics
import Diagnostics
import Storage
import SMCKit

struct Analyze: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Scan a folder or volume and show where the space goes.",
        discussion: "Sizes are allocated bytes with hard links and APFS clones counted once. Read-only."
    )

    @OptionGroup var output: OutputOptions

    @Argument(help: "Folder to scan (default: your home folder).")
    var path: String = "~"

    @Option(name: .long, help: "Tree depth to print / include in JSON.")
    var depth = 2

    @Option(name: .long, help: "Children shown per folder.")
    var top = 10

    @Option(name: .long, help: "Largest files to list.")
    var largest = 15

    func validate() throws {
        guard depth >= 0 else { throw ValidationError("--depth must not be negative") }
        guard top >= 0 else { throw ValidationError("--top must not be negative") }
        guard largest >= 0 else { throw ValidationError("--largest must not be negative") }
    }

    func run() throws {
        let url = URL(fileURLWithPath: expandTilde(path))
        let scanner = DiskScanner()
        ScanWatchdog.watch(scanner)
        let result = try scanner.scan(url)
        let root = result.root

        if output.json {
            struct Node: Encodable {
                let name: String; let path: String; let size: UInt64; let files: Int; let isDirectory: Bool
                let unreadable: Bool; let children: [Node]?
            }
            func node(_ n: DiskNode, _ d: Int) -> Node {
                Node(name: n.name, path: n.path, size: n.size, files: n.isDirectory ? n.fileCount : 1,
                     isDirectory: n.isDirectory, unreadable: n.readError != 0,
                     children: d < depth && n.isDirectory ? n.children.prefix(top).map { node($0, d + 1) } : nil)
            }
            struct File: Encodable { let path: String; let size: UInt64; let modified: Date }
            struct Out: Encodable {
                let schemaVersion = 1; let root: Node; let largestFiles: [File]
                let files: Int; let directories: Int; let unreadableDirectories: Int
                /// Of those, folders macOS keeps from every app (SIP, data vaults, other accounts); expected.
                let protectedDirectories: Int; let seconds: Double
                /// "complete", or "partial" when folders other than protected ones could not be read
                /// (usually: grant Full Disk Access).
                let status: String
            }
            try Output.json(Out(root: node(root, 0),
                                largestFiles: root.largestFiles(limit: largest).map { File(path: $0.path, size: $0.size, modified: $0.modified) },
                                files: result.progress.files, directories: result.progress.directories,
                                unreadableDirectories: result.progress.unreadableDirectories,
                                protectedDirectories: result.progress.protectedDirectories,
                                seconds: (result.elapsed * 100).rounded() / 100,
                                status: result.progress.inaccessibleDirectories == 0 ? "complete" : "partial"))
            return
        }

        Output.line("\(Output.shortPath(root.path))  \(Output.bytes(root.size))  (\(result.progress.files) files, \(result.progress.directories) folders, \(String(format: "%.1f", result.elapsed)) s)")
        func printTree(_ n: DiskNode, _ d: Int, _ indent: String) {
            guard d < depth else { return }
            for c in n.children.prefix(top) {
                let pct = root.size > 0 ? Double(c.size) / Double(root.size) * 100 : 0
                Output.line("\(indent)\(Output.lpad(Output.bytes(c.size), 10)) \(Output.lpad(String(format: "%.1f%%", pct), 6))  \(c.name)\(c.isDirectory ? "/" : "")\(c.readError != 0 ? "  (unreadable)" : "")")
                if c.isDirectory { printTree(c, d + 1, indent + "    ") }
            }
        }
        printTree(root, 0, "  ")
        Output.line("\nLargest files:")
        for f in root.largestFiles(limit: largest) {
            Output.line("  \(Output.lpad(Output.bytes(f.size), 10))  \(Output.shortPath(f.path))")
        }
        ScanNotes.print(result.progress)
    }
}

struct Status: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Show system status: CPU, GPU, memory, disk, network, temperatures, fans, power, battery.",
        discussion: "With --watch, prints one JSON object per line (NDJSON) when combined with --json."
    )

    @OptionGroup var output: OutputOptions

    @Option(name: .long, help: "Keep sampling: number of samples (0 = once).")
    var watch = 0

    @Option(name: .long, help: "Seconds between samples.")
    var interval = 1.0

    func validate() throws {
        guard watch >= 0 else { throw ValidationError("--watch must not be negative") }
        guard interval.isFinite, interval > 0 else { throw ValidationError("--interval must be a positive number") }
    }

    struct Snapshot: Encodable {
        let schemaVersion = 1
        let time: Date
        let chip: String
        let cpu: CPUReading?
        let gpu: [GPUReading]
        let memory: MemoryReading?
        let disk: DiskReading?
        let network: NetworkReading?
        let battery: BatteryReading?
        let power: PowerReading?
        let fans: [FanReading]
        let temperatures: [TemperatureReading]
        let hottestCelsius: Double?
    }

    func run() throws {
        let smc = try? SMC()
        let cpu = CPUSampler(), net = NetworkSampler(), disk = DiskSampler()
        let power = PowerSampler(smc: smc)
        let hid = HIDTemperatureSensors()
        // FanDriver's init reads the SMC. Key discovery is slower and starts only after this,
        // during the rate gap, so the two never use the SMC at the same time.
        let fans = smc.map { FanDriver(smc: $0) }
        // Rates need two samples. Walking the SMC key table is slow and does not use the
        // samplers, so it runs during the gap the rates already have to wait for.
        _ = cpu.sample(); _ = net.sample(); _ = disk.sample(); _ = power?.sample()
        let keyBox = SMCKeyBox()
        let discovery = DispatchGroup()
        discovery.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            keyBox.store(smc.map { SMCTemperatures.discoverKeys($0) } ?? [])
            discovery.leave()
        }

        let samples = max(watch, 1)
        var temperatureKeys: [FourCC] = []
        for i in 0..<samples {
            // A single requested sample (watch == 0) should not idle for a full interval at
            // the top of the loop before the first reading; the rate gap still uses a short
            // 0.25s sampling interval so the second reading is meaningful.
            Thread.sleep(forTimeInterval: i == 0 ? 0.25 : max(interval, 0.2))
            if i == 0 {
                discovery.wait()
                temperatureKeys = keyBox.load()
            }
            // HID when it has sensors; on Intel Macs the SMC keys are the only source.
            let temps = TemperatureSources.readings(hid: hid, smc: smc, smcKeys: temperatureKeys) ?? []
            let snap = Snapshot(time: Date(), chip: ChipFamily.current.description, cpu: cpu.sample(),
                                gpu: GPUSampler.sample(), memory: MemorySampler.sample(), disk: disk.sample(),
                                network: net.sample(), battery: BatterySampler.sample(), power: power?.sample(),
                                fans: fans?.readFans() ?? [], temperatures: temps,
                                hottestCelsius: temps.map(\.celsius).max())
            if output.json {
                if watch > 0 {
                    let e = JSONEncoder()
                    e.dateEncodingStrategy = .iso8601
                    e.outputFormatting = [.sortedKeys]
                    FileHandle.standardOutput.write(try e.encode(snap) + Data("\n".utf8))
                } else {
                    try Output.json(snap)
                }
            } else {
                if i > 0 { Output.line() }
                printHuman(snap)
            }
        }
    }

    private func printHuman(_ s: Snapshot) {
        func pct(_ v: Double?) -> String { v.map { String(format: "%.0f%%", $0 * 100) } ?? "n/a" }
        func w(_ v: Double?) -> String { v.map { String(format: "%.1f W", $0) } ?? "n/a" }
        Output.line("\(s.chip)")
        if let c = s.cpu { Output.line("CPU      \(pct(c.total))  (P \(pct(c.performance)) / E \(pct(c.efficiency)))") }
        for g in s.gpu { Output.line("GPU      \(pct(g.utilization))") }
        if let m = s.memory {
            Output.line("Memory   \(Output.memory(m.usedBytes)) / \(Output.memory(m.totalBytes))  pressure \(m.pressure)  swap \(Output.memory(m.swapUsedBytes))")
        }
        if let d = s.disk {
            Output.line("Disk     \(Output.bytes(UInt64(max(d.availableBytes, 0)))) free  read \(Output.bytes(UInt64(d.readBytesPerSecond)))/s  write \(Output.bytes(UInt64(d.writeBytesPerSecond)))/s")
        }
        if let n = s.network { Output.line("Network  ↓ \(Output.bytes(UInt64(n.inBytesPerSecond)))/s  ↑ \(Output.bytes(UInt64(n.outBytesPerSecond)))/s") }
        if let h = s.hottestCelsius { Output.line(String(format: "Temp     hottest %.0f °C (%d sensors)", h, s.temperatures.count)) }
        for f in s.fans { Output.line("Fan \(f.id)    \(Int(f.actualRPM)) rpm (\(Int(f.minRPM))–\(Int(f.maxRPM)), \(f.mode))") }
        if let p = s.power { Output.line("Power    system \(w(p.systemWatts))  GPU \(w(p.gpuWatts))  CPU \(w(p.cpuWatts))") }
        if let b = s.battery { Output.line("Battery  \(pct(b.charge))  \(String(format: "%+.1f W", b.watts))  cycles \(b.cycleCount)") }
    }
}

/// Holds SMC keys discovered on a background thread during the status command's rate gap.
private final class SMCKeyBox: @unchecked Sendable {
    private let lock = NSLock()
    private var keys: [FourCC] = []
    func store(_ value: [FourCC]) { lock.lock(); keys = value; lock.unlock() }
    func load() -> [FourCC] { lock.lock(); defer { lock.unlock() }; return keys }
}

struct DockerCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "docker",
        abstract: "Show how much space Docker uses and how much it can reclaim (read-only).",
        discussion: """
        Runs `docker system df`; the engine (Docker Desktop, OrbStack, Colima…) must be running.
        To reclaim space use `machelper optimize --task docker.prune` (or docker.builder.all, docker.images.unused) --yes.
        """
    )

    @OptionGroup var output: OutputOptions

    func run() throws {
        switch DockerUsage.read() {
        case .success(let usage):
            if output.json {
                struct Out: Encodable { let schemaVersion = 1; let usage: DockerUsage; let totalSize, totalReclaimable: UInt64 }
                try Output.json(Out(usage: usage, totalSize: usage.totalSize, totalReclaimable: usage.totalReclaimable))
                return
            }
            Output.line("\(Output.pad("TYPE", 14)) \(Output.lpad("COUNT", 7)) \(Output.lpad("ACTIVE", 7)) \(Output.lpad("SIZE", 10)) \(Output.lpad("RECLAIMABLE", 12))")
            for r in usage.rows {
                Output.line("\(Output.pad(r.type, 14)) \(Output.lpad("\(r.totalCount)", 7)) \(Output.lpad("\(r.active)", 7)) \(Output.lpad(Output.bytes(r.size), 10)) \(Output.lpad(Output.bytes(r.reclaimable), 12))")
            }
            Output.line("\nTotal \(Output.bytes(usage.totalSize)), reclaimable \(Output.bytes(usage.totalReclaimable)) (as reported by Docker).")
        case .failure(let failure):
            let message: String = switch failure {
            case .notInstalled: "Docker CLI not found."
            case .engineNotRunning: "Docker is installed but its engine is not running. Start Docker Desktop, OrbStack or Colima and try again."
            case .unreadable(let text): "Could not read Docker disk usage: \(text)"
            }
            if output.json {
                struct Failure: Encodable { let message: String; let exitCode: Int32 = 1 }
                struct Out: Encodable { let schemaVersion = 1; let error: Failure }
                try Output.json(Out(error: Failure(message: message)))
            } else {
                Output.err(message)
            }
            throw ExitCode(1)
        }
    }
}

struct LoginItemsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "login-items",
        abstract: "List login items and background items macOS has registered (read-only).",
        discussion: """
        Reads the Background Task Management database (sfltool dumpbtm): the list behind
        System Settings → General → Login Items, including items apps register themselves.
        Change them in System Settings; `machelper startup` manages LaunchAgent plists.
        macOS asks for an administrator password each time sfltool reads the database; the
        MacHelper app reads it through its Helper instead and never asks.
        """
    )

    @OptionGroup var output: OutputOptions

    @Flag(name: .long, help: "Include disabled items.")
    var all = false

    func run() throws {
        switch BackgroundItems.read() {
        case .failure(.unavailable(let message)):
            Output.err("Could not read background items: \(message)")
            throw ExitCode(1)
        case .success(let items):
            let groups = BackgroundItems.groups(items).filter { all || $0.enabled }
            if output.json {
                struct Group: Encodable { let title: String; let enabled: Bool; let parent: BackgroundItem?; let items: [BackgroundItem] }
                struct Out: Encodable { let schemaVersion = 1; let groups: [Group] }
                try Output.json(Out(groups: groups.map { Group(title: $0.title, enabled: $0.enabled, parent: $0.parent, items: $0.items) }))
                return
            }
            for g in groups {
                let developer = g.parent?.developerName.flatMap { $0 == g.title ? nil : " — \($0)" } ?? ""
                Output.line("\(g.enabled ? "[on] " : "[off]") \(g.title)\(developer)")
                for i in g.items where all || i.isActive {
                    let state = i.enabled ? (i.allowed ? "" : " (not allowed)") : " (disabled)"
                    let scope = i.uid == Int(getuid()) ? "" : " [all users]"
                    let path = i.executablePath ?? i.url ?? i.bundleIdentifier ?? ""
                    Output.line("      \(Output.pad(i.kind.rawValue, 13)) \(i.displayName)\(state)\(scope)  \(Output.shortPath(path))")
                }
            }
            let shown = groups.count
            Output.line("\n\(shown) groups\(all ? "" : " with enabled items; add --all to include disabled ones").")
        }
    }
}

struct DoctorCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "doctor",
        abstract: "One-off health report from the monitoring history (read-only).",
        discussion: """
        Looks at the stored history (CPU, memory, temperature, busiest processes, free-space trend)
        plus swap and uptime. Works best with background recording turned on.
        Login items are counted only with --background-items, because reading them (sfltool)
        asks for an administrator password; the app's health check counts them through its Helper.
        Exit code 0 also when problems are found; check "overall" in --json output.
        """
    )

    @OptionGroup var output: OutputOptions

    @Flag(name: .long, help: "Also count login and background items (macOS asks for an administrator password).")
    var backgroundItems = false

    @Option(name: .long, help: "Hours of history to look at (1–720).")
    var hours: Double = 24

    func validate() throws {
        guard (1...720).contains(hours) else { throw ValidationError("--hours must be between 1 and 720") }
    }

    func run() throws {
        let history = try MetricsHistory(readOnly: true)
        let report = try HealthCheck.run(history: history, hours: hours, system: .current(includeBackgroundItems: backgroundItems))
        if output.json {
            struct Out: Encodable { let schemaVersion = 1; let overall: HealthReport.Severity; let report: HealthReport }
            try Output.json(Out(overall: report.overall, report: report))
            return
        }
        let pct = { (v: Double?) in v.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "-" }
        Output.line("Last \(Int(hours)) h, \(pct(report.coverage)) of the time recorded")
        Output.line("CPU avg \(pct(report.cpu.average)) max \(pct(report.cpu.maximum))   Memory avg \(pct(report.memory.average)) max \(pct(report.memory.maximum))")
        if let t = report.temperature.maximum { Output.line("Temperature max \(Int(t)) °C" + (report.power.average.map { String(format: "   Power avg %.1f W", $0) } ?? "")) }
        if let free = report.system.diskFreeBytes {
            var line = "Free space \(Output.bytes(UInt64(free)))"
            if let f = report.diskForecast {
                line += String(format: "   trend %@%@/day", f.bytesPerDay < 0 ? "-" : "+", Output.bytes(UInt64(abs(f.bytesPerDay))))
                if let d = f.daysUntilFull { line += String(format: ", full in ~%.0f days", d) }
            } else {
                line += "   (trend needs 12 h of hourly data)"
            }
            Output.line(line)
        }
        if !report.topByCPU.isEmpty {
            Output.line("Busiest (share of one core × time present): " + report.topByCPU.prefix(3).map { "\($0.name) \(pct($0.averageCPU * $0.presence))" }.joined(separator: ", "))
        }
        Output.line()
        if report.findings.isEmpty { Output.line("No problems found.") }
        for f in report.findings {
            Output.line("[\(f.severity.rawValue.uppercased())] \(f.title)")
            Output.line("    \(f.detail)")
        }
    }
}

struct Insights: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Find big files that look unused and folders that look bloated (read-only).",
        discussion: """
        Unused: files of at least --min-size not opened (Spotlight), changed or added for --unused-days, outside
        app data (Library folders), packages (photo libraries, apps) and the Trash.
        Bloated: folders that grew by at least 1 GB and 50 % since the previous scan of the same path, cache folders
        over 5 GB, log folders over 1 GB, and folders with over 50,000 files directly inside.
        Each run saves a size snapshot of the path (shared with the app's Disk Analysis "Changes") so the next run
        can report growth; pass --no-save to leave it untouched. Nothing is removed: to act on a finding, move the
        file to the Trash yourself or use `clean` / `uninstall`.
        """
    )

    @OptionGroup var output: OutputOptions

    @Argument(help: "Folder to scan (default: your home folder).")
    var path: String = "~"

    @Option(name: .long, help: "Days without use before a file counts as unused.")
    var unusedDays = 180

    @Option(name: .long, help: "Smallest file to check, e.g. 100MB, 1GB.")
    var minSize = "100MB"

    @Option(name: .long, help: "Findings listed per kind.")
    var limit = 50

    @Flag(name: .long, help: "Don't save this scan as the baseline for growth.")
    var noSave = false

    func validate() throws {
        guard unusedDays >= 0 else { throw ValidationError("--unused-days must not be negative") }
        guard limit >= 0 else { throw ValidationError("--limit must not be negative") }
    }

    func run() throws {
        guard let minBytes = Output.parseBytes(minSize) else {
            throw ValidationError("--min-size must look like 500MB or 2GB")
        }
        let url = URL(fileURLWithPath: expandTilde(path)).standardizedFileURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else {
            throw ValidationError("Not a folder: \(path)")
        }
        let scanner = DiskScanner()
        ScanWatchdog.watch(scanner)
        let result = try scanner.scan(url)
        let previous = ScanSnapshot.load(root: result.root.path)
        var options = SpaceInsights.Options()
        options.unusedDays = unusedDays
        options.minFileSize = minBytes
        options.limit = limit
        let insights = SpaceInsights.find(in: result.root, previous: previous, options: options)
        if !noSave { try? ScanSnapshot(root: result.root).save() }
        let partial = result.progress.inaccessibleDirectories > 0

        if output.json {
            struct Out: Encodable {
                let schemaVersion = 1
                let status: String
                let unreadableDirectories: Int
                let protectedDirectories: Int
                let previousScan: Date?
                let insights: SpaceInsights
            }
            try Output.json(Out(status: partial ? "partial" : "complete", unreadableDirectories: result.progress.unreadableDirectories,
                                protectedDirectories: result.progress.protectedDirectories,
                                previousScan: previous?.date, insights: insights))
            return
        }
        Output.line("Unused for \(unusedDays)+ days (\(Output.bytes(insights.unusedBytes)) in \(insights.unusedFiles.count) files):")
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        for u in insights.unusedFiles {
            Output.line("  \(Output.lpad(Output.bytes(u.size), 10))  last used \(f.string(from: u.lastUsed))  \(Output.shortPath(u.path))")
        }
        if insights.unusedFiles.isEmpty { Output.line("  none") }
        Output.line("\nBloated folders:")
        for b in insights.bloatedFolders {
            var why: [String] = []
            for r in b.reasons {
                switch r {
                case .grew: why.append("grew \(Output.bytes(b.grownBy ?? 0))\(b.since.map { " since " + f.string(from: $0) } ?? "")")
                case .largeCache: why.append("large cache")
                case .largeLogs: why.append("large logs")
                case .manyFiles: why.append("\(b.directFiles ?? 0) files directly inside")
                }
            }
            if let c = b.largestChild, let s = b.largestChildSize { why.append("mostly \(c) (\(Output.bytes(s)))") }
            Output.line("  \(Output.lpad(Output.bytes(b.size), 10))  \(Output.shortPath(b.path)): \(why.joined(separator: "; "))")
        }
        if insights.bloatedFolders.isEmpty { Output.line("  none") }
        if previous == nil { Output.line("\nNo earlier scan of this path: run again later to see which folders grew.") }
        ScanNotes.print(result.progress)
    }
}

/// What a scan couldn't read, in the text output.
enum ScanNotes {
    static func print(_ p: ScanProgress) {
        if p.inaccessibleDirectories > 0 {
            Output.line("\n\(p.inaccessibleDirectories) folders could not be read. Grant Full Disk Access to your terminal for a complete scan.")
        }
        if p.protectedDirectories > 0 {
            Output.line("\(p.inaccessibleDirectories > 0 ? "" : "\n")\(p.protectedDirectories) system folders are protected by macOS (SIP, data vaults, other accounts) and were not measured; this is normal.")
        }
    }
}

/// How agents should call this tool: `machelper` when the link is on the PATH, else the full path.
enum AgentCommand {
    static var appCopy: String? {
        var size: UInt32 = 0
        _NSGetExecutablePath(nil, &size)
        var buf = [CChar](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&buf, &size) == 0, let real = realpath(buf, nil) else { return nil }
        defer { free(real) }
        let p = String(cString: real)
        return p.contains(".app/Contents/MacOS/") ? p : nil
    }

    static var onPath: Bool {
        (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").contains { dir in
            FileManager.default.isExecutableFile(atPath: String(dir) + "/machelper")
        }
    }

    static var command: String { onPath ? "machelper" : (appCopy ?? "machelper") }
    static var fallback: String? { onPath ? appCopy : nil }
}

struct Guide: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Print the guide for AI agents (the same text as the agent skill).",
        discussion: "With --json, prints the machine-readable tool catalog instead of the text. For every option: machelper --experimental-dump-help")

    @OptionGroup var output: OutputOptions

    func run() throws {
        if output.json {
            struct Out: Encodable {
                let schemaVersion = 1
                let skillVersion: Int
                let tools: [SystemReport.ToolCapability]
                let guide: String
            }
            try Output.json(Out(skillVersion: AgentSkill.version,
                                 tools: SystemReport.toolCatalog(),
                                 guide: AgentSkill.markdown(command: AgentCommand.command, fallback: AgentCommand.fallback)))
            return
        }
        Output.line(AgentSkill.markdown(command: AgentCommand.command, fallback: AgentCommand.fallback))
    }
}

struct SkillCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "skill",
        abstract: "Install the machelper skill for Claude Code and Codex (~/.claude/skills, ~/.codex/skills).",
        subcommands: [Status.self, Install.self, Uninstall.self], defaultSubcommand: Status.self)

    static func targets(_ ids: [String]) throws -> [AgentSkill.Target] {
        let all = AgentSkill.targets()
        if ids.isEmpty { return all.filter(\.detected) }
        return try ids.map { id in
            guard let t = all.first(where: { $0.id == id }) else { throw ValidationError("Unknown agent \(id); use claude or codex") }
            return t
        }
    }

    struct Status: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show where the skill is installed.")
        @OptionGroup var output: OutputOptions

        func run() throws {
            let rows = AgentSkill.targets().map { t in (t, AgentSkill.state(t)) }
            if output.json {
                struct Row: Encodable { let agent: String; let file: String; let detected: Bool; let state: String }
                struct Out: Encodable { let schemaVersion = 1; let version: Int; let targets: [Row] }
                try Output.json(Out(version: AgentSkill.version, targets: rows.map {
                    Row(agent: $0.0.id, file: $0.0.file.path, detected: $0.0.detected, state: "\($0.1)")
                }))
                return
            }
            for (t, s) in rows {
                let text = switch s {
                case .installed: "installed"
                case .outdated: "outdated (run: machelper skill install)"
                case .notInstalled: t.detected ? "not installed" : "not installed (agent not found)"
                case .foreign: "a different skill named machelper exists; left alone"
                }
                Output.line("\(Output.pad(t.title, 12)) \(text)  \(Output.shortPath(t.file.path))")
            }
        }
    }

    struct Install: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Install or update the skill (default: every agent found).")
        @OptionGroup var output: OutputOptions
        @Argument(help: "claude, codex (default: those found on this Mac).") var agents: [String] = []

        func run() throws {
            let ts = try SkillCommand.targets(agents)
            if ts.isEmpty {
                if output.json {
                    struct Row: Encodable { let agent: String; let title: String; let file: String }
                    struct Out: Encodable { let schemaVersion = 1; let installed: [Row] }
                    try Output.json(Out(installed: []))
                } else {
                    Output.line("No agent found (~/.claude or ~/.codex). Name one: machelper skill install claude")
                }
                return
            }
            var rows: [(agent: String, title: String, file: String)] = []
            for t in ts {
                try AgentSkill.install(t, command: AgentCommand.command, fallback: AgentCommand.fallback)
                rows.append((agent: t.id, title: t.title, file: t.file.path))
                if !output.json { Output.line("Installed for \(t.title): \(Output.shortPath(t.file.path))") }
            }
            if output.json {
                struct Row: Encodable { let agent: String; let title: String; let file: String }
                struct Out: Encodable { let schemaVersion = 1; let installed: [Row] }
                try Output.json(Out(installed: rows.map { Row(agent: $0.agent, title: $0.title, file: $0.file) }))
            }
        }
    }

    struct Uninstall: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Remove the skill MacHelper installed.")
        @OptionGroup var output: OutputOptions
        @Argument(help: "claude, codex (default: all).") var agents: [String] = []

        func run() throws {
            let ts = agents.isEmpty ? AgentSkill.targets() : try SkillCommand.targets(agents)
            var rows: [(agent: String, title: String, file: String)] = []
            for t in ts where AgentSkill.state(t) == .installed || AgentSkill.state(t) == .outdated {
                try AgentSkill.uninstall(t)
                rows.append((agent: t.id, title: t.title, file: t.file.path))
                if !output.json { Output.line("Removed from \(t.title)") }
            }
            if output.json {
                struct Row: Encodable { let agent: String; let title: String; let file: String }
                struct Out: Encodable { let schemaVersion = 1; let removed: [Row] }
                try Output.json(Out(removed: rows.map { Row(agent: $0.agent, title: $0.title, file: $0.file) }))
            }
        }
    }
}

/// A blocked scan usually means macOS is showing a permission dialog for the terminal (Documents,
/// Downloads, other apps' data…). Says so on stderr once, so a person or an agent knows what to do.
enum ScanWatchdog {
    static func watch(_ scanner: DiskScanner, quietSeconds: Int = 10) {
        Thread.detachNewThread {
            var last = scanner.progress.files + scanner.progress.directories
            var quiet = 0
            while true {
                Thread.sleep(forTimeInterval: 1)
                let now = scanner.progress.files + scanner.progress.directories
                if now == last { quiet += 1 } else { quiet = 0; last = now }
                if quiet == quietSeconds {
                    Output.err("The scan has been waiting for \(quietSeconds) s. macOS may be showing a permission dialog for this terminal (for example access to Documents, Downloads or other apps' data); answer it, or give the terminal Full Disk Access in System Settings → Privacy & Security and run again.")
                    return
                }
            }
        }
    }
}
