import Foundation
import XCTest

@testable import machelper

final class CLITests: XCTestCase {
    private var tempHome: URL!

    override func setUpWithError() throws {
        tempHome = FileManager.default.temporaryDirectory.appendingPathComponent("machelper-cli-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: tempHome, withIntermediateDirectories: true)
        setenv("HOME", tempHome.path, 1)
    }

    override func tearDownWithError() throws {
        if let tempHome { try? FileManager.default.removeItem(at: tempHome) }
    }

    private func binary() -> URL {
        let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let candidates = [
            packageRoot.appendingPathComponent(".build/debug/machelper"),
            packageRoot.appendingPathComponent(".build/release/machelper"),
        ]
        if let found = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) { return found }
        return candidates[0]
    }

    private func run(_ args: [String]) throws -> (status: Int32, out: String, err: String) {
        let p = Process()
        p.executableURL = binary()
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = tempHome.path
        p.environment = env
        let outPipe = Pipe(); let errPipe = Pipe()
        p.standardOutput = outPipe; p.standardError = errPipe
        try p.run()
        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let out = String(data: outData, encoding: .utf8) ?? ""
        let err = String(data: errData, encoding: .utf8) ?? ""
        return (p.terminationStatus, out, err)
    }

    func testBinaryExists() throws {
        let bin = binary()
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: bin.path), "machelper binary not found at \(bin.path); run swift build --product machelper first")
    }

    func testHelp() throws {
        let r = try run(["--help"])
        XCTAssertEqual(r.status, 0)
        XCTAssertTrue(r.out.contains("USAGE") || r.out.contains("usage"), "help output: \(r.out)")
    }

    func testRulesJSON() throws {
        let r = try run(["rules", "--json"])
        XCTAssertEqual(r.status, 0, "stderr: \(r.err)")
        XCTAssertTrue(r.out.contains("schemaVersion"), "output: \(r.out.prefix(400))")
    }

    func testGuideJSON() throws {
        let r = try run(["guide", "--json"])
        XCTAssertEqual(r.status, 0, "stderr: \(r.err)")
        XCTAssertTrue(r.out.contains("schemaVersion"), "output: \(r.out.prefix(400))")
    }

    func testNegativeTopRejectedWithoutCrash() throws {
        let r = try run(["analyze", "--top", "-1"])
        XCTAssertNotEqual(r.status, 0)
        XCTAssertTrue(r.err.contains("--top") || r.out.contains("--top"), "stderr: \(r.err) stdout: \(r.out)")
    }

    func testNegativeDepthRejected() throws {
        let r = try run(["analyze", "--depth", "-2"])
        XCTAssertNotEqual(r.status, 0)
    }

    func testNegativeLimitRejected() throws {
        let r = try run(["insights", "--limit", "-1"])
        XCTAssertNotEqual(r.status, 0)
    }

    func testNegativeHistoryLimitRejected() throws {
        let r = try run(["history", "--limit", "-5"])
        XCTAssertNotEqual(r.status, 0)
    }

    func testOversizedMinSizeRejectedWithoutCrash() throws {
        let r = try run(["duplicates", "--min-size", "1e30"])
        XCTAssertNotEqual(r.status, 0)
        XCTAssertTrue(r.err.contains("--min-size") || r.out.contains("--min-size"), "stderr: \(r.err)")
    }

    func testUnknownOptionRejected() throws {
        let r = try run(["--no-such-option"])
        XCTAssertNotEqual(r.status, 0)
    }

    func testParseBytesRejectsOverflowAndNonFinite() {
        XCTAssertNil(Output.parseBytes("1e30"))
        XCTAssertNil(Output.parseBytes("inf"))
        XCTAssertNil(Output.parseBytes("nan"))
        XCTAssertNil(Output.parseBytes("-5"))
        XCTAssertNotNil(Output.parseBytes("1gb"))
        XCTAssertEqual(Output.parseBytes("1024"), 1024)
    }

    func testIgnoreAddRemoveJSON() throws {
        let add = try run(["ignore", "add", "--json", "*.log"])
        XCTAssertEqual(add.status, 0, "stderr: \(add.err)")
        XCTAssertTrue(add.out.contains("added"), "output: \(add.out)")
        let remove = try run(["ignore", "remove", "--json", "*.log"])
        XCTAssertEqual(remove.status, 0, "stderr: \(remove.err)")
    }
}
