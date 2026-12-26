import XCTest
@testable import BloomCore

final class AdvisorTests: XCTestCase {
    private let home = NSHomeDirectory()

    func testKnownToolDirectoriesAreRecognized() throws {
        let derived = try XCTUnwrap(Advisor.advice(for: home + "/Library/Developer/Xcode/DerivedData"))
        XCTAssertEqual(derived.safety, .regenerable)
        XCTAssertNotNil(derived.command)

        let backups = try XCTUnwrap(Advisor.advice(for: home + "/Library/Application Support/MobileSync/Backup"))
        // Device backups can be the only copy, so they must never read as safe.
        XCTAssertEqual(backups.safety, .review)
        XCTAssertNil(backups.command)
    }

    func testUnknownPathsGetNoAdvice() {
        XCTAssertNil(Advisor.advice(for: home + "/Documents/taxes-2026"))
        XCTAssertNil(Advisor.advice(for: "not-an-absolute-path"))
    }

    func testPrefixRuleMatchesContentsOfAContainer() throws {
        let inside = home + "/Library/Group Containers/HUAQ24HBR6.dev.orbstack/data/data.img.raw"
        let advice = try XCTUnwrap(Advisor.advice(for: inside))
        XCTAssertEqual(advice.id, "orbstack.vm")
        // The reclaim step is a Docker command, not deleting the image file.
        XCTAssertTrue(try XCTUnwrap(advice.command).contains("docker"))
    }

    func testNamedRuleMatchesAnywhere() throws {
        let advice = try XCTUnwrap(Advisor.advice(for: "/srv/projects/app/node_modules"))
        XCTAssertEqual(advice.id, "node.modules")
        XCTAssertEqual(advice.safety, .regenerable)
    }

    func testMixedCacheFolderIsNotPresentedAsSafe() throws {
        let caches = try XCTUnwrap(Advisor.advice(for: home + "/Library/Caches"))
        XCTAssertEqual(caches.safety, .review)
        XCTAssertNil(caches.command)
    }

    func testMoreSpecificRuleWinsOverTheGeneralCacheRule() throws {
        let brew = try XCTUnwrap(Advisor.advice(for: home + "/Library/Caches/Homebrew"))
        XCTAssertEqual(brew.id, "homebrew.cache")
    }

    func testDataVolumeSpellingMatchesTheSameRules() throws {
        let path = "/System/Volumes/Data" + home + "/Library/Developer/Xcode/DerivedData"
        XCTAssertEqual(Advisor.advice(for: path)?.id, "xcode.deriveddata")
        XCTAssertEqual(Exclusions.normalize("/System/Volumes/Data/tmp/foo"), "/tmp/foo")
    }

    private func dir(_ name: String, _ children: [FileNode], root: String? = nil) -> FileNode {
        FileNode(name: name, isDirectory: true, size: 0, children: children, rootPath: root)
    }

    private func file(_ megabytes: Int64) -> FileNode {
        FileNode(name: "blob-\(megabytes)", isDirectory: false, size: megabytes << 20)
    }

    func testOutermostMatchOnlyLargestGroupFirst() {
        let tree = dir("root", [
            dir("node_modules", [dir("sub", [dir("node_modules", [file(300)])])]),
            dir("__pycache__", [file(700)]),
        ], root: "/tmp/project")

        let groups = Advisor.groups(tree: tree)
        XCTAssertEqual(groups.map(\.id), ["python.pycache", "node.modules"])
        // The nested node_modules is inside a match already counted.
        XCTAssertEqual(groups[1].items.count, 1)
        XCTAssertEqual(groups[1].bytes, 300 << 20)
    }

    func testManySmallFoldersAddUpToOneGroup() throws {
        let projects = (0..<5).map { dir("app\($0)", [dir("node_modules", [file(40)])]) }
        let group = try XCTUnwrap(Advisor.groups(tree: dir("root", projects, root: "/tmp/work")).first)
        XCTAssertEqual(group.id, "node.modules")
        XCTAssertEqual(group.items.count, 5)
        XCTAssertEqual(group.bytes, 200 << 20)
    }

    func testSmallGroupsAreLeftOut() {
        let tree = dir("root", [dir("node_modules", [file(20)])], root: "/tmp/project")
        XCTAssertTrue(Advisor.groups(tree: tree).isEmpty)
        XCTAssertEqual(Advisor.groups(tree: tree, minimumBytes: 10 << 20).count, 1)
    }

    func testKnownToolInsideCachesIsSplitFromTheRest() throws {
        let tree = dir("Data", [dir("Users", [dir((home as NSString).lastPathComponent, [
            dir("Library", [dir("Caches", [
                dir("Homebrew", [file(300)]), dir("com.example.app", [file(200)]), dir("com.example.other", [file(150)]),
            ])]),
        ])])], root: "/System/Volumes/Data")
        try XCTSkipUnless(home == "/Users/" + (home as NSString).lastPathComponent)

        let groups = Advisor.groups(tree: tree)
        XCTAssertEqual(groups.map(\.id), ["user.caches", "homebrew.cache"])
        // The remainder excludes Homebrew, so no byte is counted twice.
        XCTAssertEqual(groups[0].bytes, 350 << 20)
        XCTAssertEqual(groups[1].bytes, 300 << 20)
        XCTAssertEqual(groups.reduce(0) { $0 + $1.bytes }, tree.size)
    }
}
