import XCTest
@testable import MacFolderView

final class BatchRenamePatternTests: XCTestCase {
    func test_appliesPrefixAndSequentialNumbers() {
        let urls = [
            URL(fileURLWithPath: "/tmp/a.jpg"),
            URL(fileURLWithPath: "/tmp/b.jpg"),
            URL(fileURLWithPath: "/tmp/c.jpg")
        ]
        var pattern = BatchRenamePattern()
        pattern.prefix = "Photo_"
        pattern.startNumber = 1
        pattern.digitCount = 3

        let result = pattern.apply(to: urls)

        XCTAssertEqual(result.map { $0.to.lastPathComponent }, [
            "Photo_001.jpg", "Photo_002.jpg", "Photo_003.jpg"
        ])
    }

    func test_appliesSuffix() {
        let urls = [URL(fileURLWithPath: "/tmp/a.txt")]
        var pattern = BatchRenamePattern()
        pattern.suffix = "_final"
        pattern.startNumber = 1
        pattern.digitCount = 2

        let result = pattern.apply(to: urls)

        XCTAssertEqual(result[0].to.lastPathComponent, "01_final.txt")
    }

    func test_preservesNoExtensionFiles() {
        let urls = [URL(fileURLWithPath: "/tmp/Makefile")]
        var pattern = BatchRenamePattern()
        pattern.prefix = "File"
        pattern.startNumber = 1
        pattern.digitCount = 3

        let result = pattern.apply(to: urls)

        XCTAssertEqual(result[0].to.lastPathComponent, "File001")
    }

    func test_avoidsCollisionWithExistingNames() {
        let urls = [URL(fileURLWithPath: "/tmp/a.jpg")]
        var pattern = BatchRenamePattern()
        pattern.prefix = "Photo"
        pattern.startNumber = 1
        pattern.digitCount = 3

        let result = pattern.apply(to: urls, existingNames: ["Photo001.jpg"])

        XCTAssertEqual(result[0].to.lastPathComponent, "Photo002.jpg")
    }

    func test_preservesSourceURLsAndDirectory() {
        let urls = [
            URL(fileURLWithPath: "/tmp/nested/a.jpg"),
            URL(fileURLWithPath: "/tmp/nested/b.jpg")
        ]
        let pattern = BatchRenamePattern()

        let result = pattern.apply(to: urls)

        XCTAssertEqual(result.map(\.from), urls)
        XCTAssertEqual(result[0].to.deletingLastPathComponent().path, "/tmp/nested")
    }

    func test_sanitizesPathSeparatorsInPrefixAndSuffix() {
        let urls = [URL(fileURLWithPath: "/tmp/nested/a.jpg")]
        var pattern = BatchRenamePattern()
        pattern.prefix = "../../../../etc/evil"
        pattern.startNumber = 1
        pattern.digitCount = 3

        let result = pattern.apply(to: urls)

        // The security property that actually matters: the destination stays inside the
        // original directory, and the generated filename is a single path component (no "/").
        // We deliberately do NOT assert `!path.contains("..")` — a filename that merely
        // contains the substring ".." (e.g. "etcevil001.jpg" from a naively-stripped prefix)
        // is completely inert; only an exact "." or ".." *component* is special, and that's
        // already impossible here since the mandatory numeric segment guarantees at least
        // one digit character in every generated name.
        XCTAssertEqual(result[0].to.deletingLastPathComponent().path, "/tmp/nested")
        XCTAssertFalse(result[0].to.lastPathComponent.contains("/"))
    }

    func test_clampsDigitCountUpperBound() {
        let urls = [URL(fileURLWithPath: "/tmp/a.jpg")]
        var pattern = BatchRenamePattern()
        pattern.startNumber = 1
        pattern.digitCount = 300

        let result = pattern.apply(to: urls)

        XCTAssertEqual(result[0].to.lastPathComponent, "0000000001.jpg")
    }

    func test_clampsNegativeStartNumberToZero() {
        let urls = [URL(fileURLWithPath: "/tmp/a.jpg")]
        var pattern = BatchRenamePattern()
        pattern.startNumber = -5
        pattern.digitCount = 2

        let result = pattern.apply(to: urls)

        XCTAssertEqual(result[0].to.lastPathComponent, "00.jpg")
    }

    func test_handlesStartNumberBeyondInt32RangeWithoutTruncation() {
        let urls = [URL(fileURLWithPath: "/tmp/a.jpg")]
        var pattern = BatchRenamePattern()
        pattern.startNumber = 3_000_000_000
        pattern.digitCount = 10

        let result = pattern.apply(to: urls)

        XCTAssertEqual(result[0].to.lastPathComponent, "3000000000.jpg")
    }
}
