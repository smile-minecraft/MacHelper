import Foundation
import Testing
@testable import DiskScan

@Suite struct LargestFilesTopKTests {
    private func makeFile(_ name: String, _ size: UInt64) -> DiskNode {
        let node = DiskNode(name: name, isDirectory: false, modified: Date(), parent: nil)
        node.size = size
        return node
    }

    private func makeRoot(_ children: [DiskNode]) -> DiskNode {
        let root = DiskNode(name: "root", isDirectory: true, modified: Date(), parent: nil, rootPath: "/tmp/root")
        for child in children {
            child.parent = root
        }
        root.children = children
        return root
    }

    private func names(_ nodes: [DiskNode]) -> [String] {
        nodes.map { $0.name }
    }

    @Test func keepsOnlyTheLimitLargestInSizeOrder() {
        let root = makeRoot([
            makeFile("a", 10),
            makeFile("b", 50),
            makeFile("c", 30),
            makeFile("d", 90),
            makeFile("e", 70),
            makeFile("f", 20),
        ])
        let top = root.largestFiles(limit: 3)
        #expect(names(top) == ["d", "e", "b"])
        #expect(top.map { $0.size } == [90, 70, 50])
    }

    @Test func tiesBreakDeterministicallyByNameThenPath() {
        let root = makeRoot([
            makeFile("zebra", 100),
            makeFile("alpha", 100),
            makeFile("mike", 100),
            makeFile("beta", 50),
        ])
        let top = root.largestFiles(limit: 2)
        #expect(names(top) == ["alpha", "mike"])
    }

    @Test func zeroAndNegativeLimitsReturnEmpty() {
        let root = makeRoot([makeFile("big", 100)])
        #expect(root.largestFiles(limit: 0).isEmpty)
        #expect(root.largestFiles(limit: -3).isEmpty)
    }

    @Test func limitAboveCountReturnsAllFilesSorted() {
        let root = makeRoot([
            makeFile("small", 1),
            makeFile("large", 999),
            makeFile("mid", 500),
        ])
        let top = root.largestFiles(limit: 100)
        #expect(names(top) == ["large", "mid", "small"])
    }

    @Test func directoriesAreExcludedAndNestedFilesAreFound() {
        let deep = makeFile("deep", 400)
        let sub = DiskNode(name: "sub", isDirectory: true, modified: Date(), parent: nil)
        deep.parent = sub
        sub.children = [deep]
        let root = makeRoot([makeFile("shallow", 300), sub])
        let top = root.largestFiles(limit: 5)
        #expect(names(top) == ["deep", "shallow"])
        #expect(!top.contains { $0.isDirectory })
    }
}
