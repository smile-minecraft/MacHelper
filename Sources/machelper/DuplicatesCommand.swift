import ArgumentParser
import CleanEngine
import DiskScan
import Foundation

struct Duplicates: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Find files with identical content (read-only).",
        discussion: """
        Compares size, then the opening 4 KB, then the first and last 64 KB, then a full SHA-256, which \
        alone decides a group. Hard links are one file; APFS clones share storage and are marked, since \
        deleting one of them frees almost nothing.
        """
    )

    @OptionGroup var output: OutputOptions

    @Argument(help: "Folder to search (default: your home folder).")
    var path: String = "~"

    @Option(name: .long, help: "Ignore files smaller than this many MB.")
    var minSize: Double = 1

    @Option(name: .long, help: "Groups to show.")
    var top = 30

    func run() throws {
        let minBytes = UInt64(minSize * 1_048_576)
        var options = ScanOptions()
        options.keepFilesLargerThan = max(minBytes, 1)
        let result = try DiskScanner(options: options).scan(URL(fileURLWithPath: expandTilde(path)))
        var files: [String] = []
        result.root.forEach { if !$0.isDirectory && $0.size >= minBytes / 2 { files.append($0.path) } }
        let start = Date()
        let found: DuplicateSearchResult
        do {
            found = try DuplicateFinder.findChecked(paths: files, minSize: minBytes)
        } catch {
            // Same notice and exit status as before: a protection failure is not a command failure.
            FileHandle.standardError.write(Data("duplicate search aborted: the system would not let it run without downloading cloud-only files; no files were read\n".utf8))
            return
        }
        let seconds = Date().timeIntervalSince(start)
        let groups = found.groups
        let total = groups.reduce(0) { $0 + $1.reclaimable }
        if output.json {
            struct Out: Encodable {
                let schemaVersion = 1; let reclaimable: UInt64; let groups: [DuplicateGroup]
                /// Seconds spent comparing content, after the scan: the part this command's search owns.
                let seconds: Double
            }
            return try Output.json(Out(reclaimable: total, groups: Array(groups.prefix(top)),
                                       seconds: (seconds * 1000).rounded() / 1000))
        }
        Output.line("\(groups.count) groups of duplicates among \(files.count) files ≥ \(minSize) MB; \(Output.bytes(total)) reclaimable. (compared in \(String(format: "%.2f", seconds)) s)")
        for g in groups.prefix(top) {
            Output.line("\n\(Output.bytes(g.size)) × \(g.files.count)  (frees \(Output.bytes(g.reclaimable)))")
            for f in g.files {
                Output.line("  \(f.sharesStorage ? "[clone] " : "")\(Output.shortPath(f.path))")
            }
        }
    }
}
