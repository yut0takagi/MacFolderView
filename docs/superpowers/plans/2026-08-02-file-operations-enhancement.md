# ファイル操作強化 (v1.5.0) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add batch rename, zip extraction, full Undo/Redo, cut-and-move paste, and Finder alias creation to MacFolderView, building on the existing single-file rename/duplicate/trash/copy-paste already shipped in v1.4.0.1.

**Architecture:** Introduce a new `@MainActor final class FileOperationManager` that owns an AppKit `UndoManager` and performs all filesystem mutations (rename, move, duplicate, copy, trash, create folder, create alias) while registering symmetric undo/redo closures. `FolderViewModel` keeps its existing public method signatures (so `FileRowView`/`FolderBrowserView` need no changes for those methods) but delegates the actual filesystem work to `FileOperationManager`. New UI (batch rename popover) and new context-menu actions (extract, cut-paste-move, create alias) are added following the app's existing patterns (overlay-style modals, `onX: (() -> Void)?` callback props on `FileRowView`).

**Tech Stack:** Swift 5.9, SwiftUI, AppKit (`UndoManager`, `FileManager`, `NSPasteboard`), `Process` for `/usr/bin/unzip`, XCTest (Swift Package Manager test target, new in this plan).

---

## Spec Coverage Map

| Spec item | Task |
|---|---|
| 一括リネーム | Task 2 (pattern logic), Task 5 (UI + wiring) |
| 圧縮/展開（zip） — 展開のみ新規（圧縮は既存 `compressSelected()` を流用） | Task 6 |
| Undo/Redo（既存操作含む全操作） | Task 3 (core), Task 4 (wiring + shortcuts) |
| カット & 貼り付け（移動） | Task 7 |
| エイリアス作成 | Task 8 |
| バージョン番号・ドキュメント | Task 9 |

**Note on scope correction:** The approved spec called for zip compression via `ditto`. Investigation during planning found `FolderViewModel.compressSelected()` already ships in v1.4.0.1 using `zip -r` via `Process`/`runShellCommand`, wired to the context menu's "圧縮" button. Re-implementing compression with `ditto` would replace working, shipped code for no user-visible benefit, so this plan reuses the existing compress feature unchanged and adds only the missing **extract** half using `/usr/bin/unzip` (same shell-out approach, for consistency).

---

### Task 1: Add a Swift Package test target

**Files:**
- Modify: `Package.swift`
- Create: `Tests/MacFolderViewTests/.gitkeep`

- [ ] **Step 1: Modify Package.swift to add a test target**

Replace the full contents of `Package.swift` with:

```swift
// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MacFolderView",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0")
    ],
    targets: [
        .executableTarget(
            name: "MacFolderView",
            dependencies: [
                .product(name: "Sparkle", package: "Sparkle")
            ],
            path: "MacFolderView"
        ),
        .testTarget(
            name: "MacFolderViewTests",
            dependencies: ["MacFolderView"],
            path: "Tests/MacFolderViewTests"
        )
    ]
)
```

- [ ] **Step 2: Create the test directory placeholder**

Create `Tests/MacFolderViewTests/.gitkeep` with empty content (SPM needs the directory to exist for `swift build` to resolve the target even before test files are added).

- [ ] **Step 3: Verify the package still resolves**

Run: `swift build`
Expected: Builds successfully (the empty test target produces no errors; `swift build` does not compile test targets, only `swift test` does).

- [ ] **Step 4: Commit**

```bash
git add Package.swift Tests/MacFolderViewTests/.gitkeep
git commit -m "Add MacFolderViewTests SPM test target"
```

---

### Task 2: BatchRenamePattern (TDD)

**Files:**
- Create: `MacFolderView/BatchRenamePattern.swift`
- Test: `Tests/MacFolderViewTests/BatchRenamePatternTests.swift`

- [ ] **Step 1: Write the failing tests**

Create `Tests/MacFolderViewTests/BatchRenamePatternTests.swift`:

```swift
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
```

- [ ] **Step 2: Run tests to verify they fail**

Run: `swift test --filter BatchRenamePatternTests`
Expected: FAIL to build — `BatchRenamePattern` is not defined.

- [ ] **Step 3: Write minimal implementation**

Create `MacFolderView/BatchRenamePattern.swift`:

```swift
import Foundation

struct BatchRenamePattern {
    var prefix: String = ""
    var suffix: String = ""
    var startNumber: Int = 1
    var digitCount: Int = 3

    func apply(to urls: [URL], existingNames: Set<String> = []) -> [(from: URL, to: URL)] {
        var usedNames = existingNames
        var number = max(startNumber, 0)
        let safeDigitCount = min(max(digitCount, 1), 10)
        let safePrefix = Self.sanitize(prefix)
        let safeSuffix = Self.sanitize(suffix)
        var result: [(from: URL, to: URL)] = []

        for url in urls {
            let ext = url.pathExtension
            var newName: String
            repeat {
                let numberString = String(format: "%0\(safeDigitCount)ld", number)
                let base = safePrefix + numberString + safeSuffix
                newName = ext.isEmpty ? base : "\(base).\(ext)"
                number += 1
            } while usedNames.contains(newName)
            usedNames.insert(newName)

            let dest = url.deletingLastPathComponent().appending(path: newName)
            result.append((from: url, to: dest))
        }

        return result
    }

    /// Strips path separators so `prefix`/`suffix` can never turn `newName` into more than
    /// one path component — prevents e.g. `prefix = "../../../etc/evil"` from escaping the
    /// target directory when passed to `URL.appending(path:)`.
    private static func sanitize(_ component: String) -> String {
        component.replacingOccurrences(of: "/", with: "")
    }
}
```

**Amendment note (post-Task-5 review):** the original Task 2 implementation used `%0\(max(digitCount, 1))d` (no upper clamp, `%d` format) and passed `prefix`/`suffix` straight through unsanitized. A code quality review of Task 5 (which is what first wires free-text/arbitrary-`Int` user input into this function) found this exploitable: `%d` truncates a 64-bit `Int` to 32 bits (e.g. `Int.max` formats as `"-01"`), and unsanitized `prefix`/`suffix` allow path traversal (e.g. `prefix = "../../../etc/evil"` moves files outside the target directory). The code above is the corrected version — `%ld` for correct 64-bit formatting, `min(max(digitCount, 1), 10)` to keep the padded segment well under filesystem name limits, `max(startNumber, 0)` to avoid a stray `-` in filenames, and `sanitize(_:)` to strip `/` from `prefix`/`suffix`. If you are implementing Task 2 fresh (not fixing it after the fact), use this corrected version directly and skip the fix step called out in Task 5.

- [ ] **Step 4: Run tests to verify they pass**

Run: `swift test --filter BatchRenamePatternTests`
Expected: All 5 tests PASS.

- [ ] **Step 5: Commit**

```bash
git add MacFolderView/BatchRenamePattern.swift Tests/MacFolderViewTests/BatchRenamePatternTests.swift
git commit -m "Add BatchRenamePattern with prefix/suffix/sequence-number logic"
```

---

### Task 3: FileOperationManager core (rename, move, duplicate, copy, createFolder, alias, trash, undo/redo)

**Files:**
- Create: `MacFolderView/FileOperationManager.swift`

No automated tests for this task per the approved spec (real filesystem operations are verified manually, not via XCTest). This task is verified by `swift build` + the manual check in Step 3.

- [ ] **Step 1: Create FileOperationManager.swift**

Create `MacFolderView/FileOperationManager.swift`:

```swift
import Foundation

@MainActor
final class FileOperationManager {
    let undoManager = UndoManager()

    // MARK: - Rename / Move (symmetric: each undo re-registers its own inverse)

    @discardableResult
    func rename(_ url: URL, to newName: String) -> URL? {
        let dest = url.deletingLastPathComponent().appending(path: newName)
        guard dest != url else { return nil }
        return performMove(from: url, to: dest, actionName: "名前を変更")
    }

    @discardableResult
    func move(_ url: URL, to destinationFolder: URL) -> URL? {
        let dest = destinationFolder.appending(path: url.lastPathComponent)
        guard dest != url, !FileManager.default.fileExists(atPath: dest.path) else { return nil }
        return performMove(from: url, to: dest, actionName: "移動")
    }

    @discardableResult
    private func performMove(from source: URL, to destination: URL, actionName: String) -> URL? {
        do {
            try FileManager.default.moveItem(at: source, to: destination)
        } catch {
            return nil
        }
        registerMoveUndo(current: destination, previous: source, actionName: actionName)
        return destination
    }

    private func registerMoveUndo(current: URL, previous: URL, actionName: String) {
        undoManager.registerUndo(withTarget: self) { manager in
            guard (try? FileManager.default.moveItem(at: current, to: previous)) != nil else { return }
            manager.registerMoveUndo(current: previous, previous: current, actionName: actionName)
        }
        undoManager.setActionName(actionName)
    }

    // MARK: - Create-type operations (duplicate / copy / createFolder / alias)

    @discardableResult
    func duplicate(_ url: URL) -> URL? {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        let name = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var dest: URL
        var counter = 2
        repeat {
            let newName = ext.isEmpty ? "\(name) \(counter)" : "\(name) \(counter).\(ext)"
            dest = dir.appending(path: newName)
            counter += 1
        } while fm.fileExists(atPath: dest.path)

        do {
            try fm.copyItem(at: url, to: dest)
        } catch {
            return nil
        }
        registerCreateUndo(
            at: dest,
            recreate: { try FileManager.default.copyItem(at: url, to: dest) },
            actionName: "複製"
        )
        return dest
    }

    @discardableResult
    func copy(_ url: URL, into directory: URL) -> URL? {
        let fm = FileManager.default
        var dest = directory.appending(path: url.lastPathComponent)
        var counter = 2
        let name = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        while fm.fileExists(atPath: dest.path) {
            let newName = ext.isEmpty ? "\(name) \(counter)" : "\(name) \(counter).\(ext)"
            dest = directory.appending(path: newName)
            counter += 1
        }

        do {
            try fm.copyItem(at: url, to: dest)
        } catch {
            return nil
        }
        registerCreateUndo(
            at: dest,
            recreate: { try FileManager.default.copyItem(at: url, to: dest) },
            actionName: "貼り付け"
        )
        return dest
    }

    @discardableResult
    func createFolder(in directory: URL, name: String) -> URL? {
        let dest = directory.appending(path: name)
        do {
            try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: false)
        } catch {
            return nil
        }
        registerCreateUndo(
            at: dest,
            recreate: { try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: false) },
            actionName: "新規フォルダ"
        )
        return dest
    }

    @discardableResult
    func createAlias(for url: URL, in directory: URL) -> URL? {
        let baseName = url.deletingPathExtension().lastPathComponent
        var dest = directory.appending(path: "\(baseName) のエイリアス")
        var counter = 2
        while FileManager.default.fileExists(atPath: dest.path) {
            dest = directory.appending(path: "\(baseName) のエイリアス \(counter)")
            counter += 1
        }

        func writeAlias() throws {
            let bookmarkData = try url.bookmarkData(options: [.suitableForBookmarkFile])
            try URL.writeBookmarkData(bookmarkData, to: dest)
        }

        do {
            try writeAlias()
        } catch {
            return nil
        }
        registerCreateUndo(at: dest, recreate: writeAlias, actionName: "エイリアスを作成")
        return dest
    }

    private func registerCreateUndo(at url: URL, recreate: @escaping () throws -> Void, actionName: String) {
        undoManager.registerUndo(withTarget: self) { manager in
            guard (try? FileManager.default.removeItem(at: url)) != nil else { return }
            manager.registerRecreateUndo(at: url, recreate: recreate, actionName: actionName)
        }
        undoManager.setActionName(actionName)
    }

    private func registerRecreateUndo(at url: URL, recreate: @escaping () throws -> Void, actionName: String) {
        undoManager.registerUndo(withTarget: self) { manager in
            guard (try? recreate()) != nil else { return }
            manager.registerCreateUndo(at: url, recreate: recreate, actionName: actionName)
        }
        undoManager.setActionName(actionName)
    }

    // MARK: - Trash (symmetric: trash <-> restore)

    /// Returns the URLs that were actually trashed (a prefix of `urls` — the loop stops at the
    /// first failure). Undo is registered for whatever succeeded before the failure, so a partial
    /// trash is never silently un-undoable. Callers should compare the result count to `urls.count`
    /// to detect a partial failure and refresh the UI whenever the result is non-empty.
    @discardableResult
    func trash(_ urls: [URL]) -> [URL] {
        var items: [(original: URL, trashed: URL)] = []
        for url in urls {
            var trashedURL: NSURL?
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: &trashedURL)
            } catch {
                break
            }
            if let trashed = trashedURL as URL? {
                items.append((original: url, trashed: trashed))
            }
        }
        if !items.isEmpty {
            registerTrashUndo(items)
        }
        return items.map(\.original)
    }

    // Amendment note (post-whole-branch review): the original version returned `Bool` and
    // `return false`'d immediately on the first failure, which skipped `registerTrashUndo` entirely
    // for any items that had already succeeded — the same "silent partial-batch failure" bug class
    // already fixed for `batchRename`/`moveMany`, but missed here since `trash` defers its single
    // undo registration to after the whole loop instead of per-item. The version above returns the
    // succeeded-prefix (mirroring `batchRename`/`moveMany`) so undo is always registered for whatever
    // actually got trashed, and the caller (`moveItemsToTrash`, below) can tell a partial failure
    // from a total one and refresh the UI whenever anything actually changed on disk.

    private func registerTrashUndo(_ items: [(original: URL, trashed: URL)]) {
        undoManager.registerUndo(withTarget: self) { manager in
            var restored: [(original: URL, trashed: URL)] = []
            for item in items {
                if (try? FileManager.default.moveItem(at: item.trashed, to: item.original)) != nil {
                    restored.append(item)
                }
            }
            manager.registerRestoreUndo(restored)
        }
        undoManager.setActionName("ゴミ箱に入れる")
    }

    private func registerRestoreUndo(_ items: [(original: URL, trashed: URL)]) {
        undoManager.registerUndo(withTarget: self) { manager in
            var trashedAgain: [(original: URL, trashed: URL)] = []
            for item in items {
                var trashedURL: NSURL?
                if (try? FileManager.default.trashItem(at: item.original, resultingItemURL: &trashedURL)) != nil,
                   let trashed = trashedURL as URL? {
                    trashedAgain.append((original: item.original, trashed: trashed))
                }
            }
            manager.registerTrashUndo(trashedAgain)
        }
        undoManager.setActionName("ゴミ箱に入れる")
    }

    // MARK: - Grouped operations (batch rename / move-many), one Undo per user action

    /// Returns the pairs that were actually renamed (a prefix of `pairs` — the loop stops at the
    /// first failure). Callers should compare `result.count` to `pairs.count` to detect a partial
    /// failure, and use `result` (not `pairs`) to reconcile UI state against what really happened on disk.
    @discardableResult
    func batchRename(_ pairs: [(from: URL, to: URL)]) -> [(from: URL, to: URL)] {
        guard !pairs.isEmpty else { return [] }
        undoManager.beginUndoGrouping()
        var succeeded: [(from: URL, to: URL)] = []
        for pair in pairs {
            if rename(pair.from, to: pair.to.lastPathComponent) != nil {
                succeeded.append(pair)
            } else {
                break
            }
        }
        undoManager.setActionName("一括リネーム")
        undoManager.endUndoGrouping()
        return succeeded
    }

    /// Returns the URLs that were actually moved (a prefix of the filtered input — the loop stops
    /// at the first failure). Empty return means nothing moved (including the "nothing to do" case).
    @discardableResult
    func moveMany(_ urls: [URL], into directory: URL) -> [URL] {
        let toMove = urls.filter { $0.deletingLastPathComponent() != directory }
        guard !toMove.isEmpty else { return [] }
        undoManager.beginUndoGrouping()
        var succeeded: [URL] = []
        for url in toMove {
            if move(url, to: directory) != nil {
                succeeded.append(url)
            } else {
                break
            }
        }
        undoManager.setActionName("移動")
        undoManager.endUndoGrouping()
        return succeeded
    }

    // MARK: - Extract (not undoable — matches approved spec scope, same as existing compress)

    func extractZip(_ url: URL, into directory: URL, completion: @escaping (Result<Void, Error>) -> Void) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-o", url.path, "-d", directory.path]
        process.terminationHandler = { proc in
            DispatchQueue.main.async {
                if proc.terminationStatus == 0 {
                    completion(.success(()))
                } else {
                    completion(.failure(NSError(
                        domain: "MacFolderView.FileOperationManager",
                        code: Int(proc.terminationStatus),
                        userInfo: [NSLocalizedDescriptionKey: "展開に失敗しました"]
                    )))
                }
            }
        }
        do {
            try process.run()
        } catch {
            completion(.failure(error))
        }
    }
}
```

- [ ] **Step 2: Verify it compiles**

Run: `swift build`
Expected: Builds successfully with no errors.

- [ ] **Step 3: Manual verification checklist (record results, no code changes expected)**

This class isn't wired into the UI yet (that's Task 4+), so verification here is limited to confirming the build succeeds and there are no warnings about the `UndoManager` closure-based API (Swift's `registerUndo(withTarget:handler:)` requires `TargetType: AnyObject`, and `FileOperationManager` is a class, so this should be clean).

- [ ] **Step 4: Commit**

```bash
git add MacFolderView/FileOperationManager.swift
git commit -m "Add FileOperationManager with symmetric Undo/Redo for file operations"
```

---

### Task 4: Wire FileOperationManager into FolderViewModel + Undo/Redo shortcuts

**Files:**
- Modify: `MacFolderView/FolderViewModel.swift`
- Modify: `MacFolderView/FolderBrowserView.swift`

- [ ] **Step 1: Add the `fileOps` property to FolderViewModel**

In `MacFolderView/FolderViewModel.swift`, find:

```swift
    private var cancellables = Set<AnyCancellable>()
```

Replace with:

```swift
    private var cancellables = Set<AnyCancellable>()
    let fileOps = FileOperationManager()
```

- [ ] **Step 2: Delegate `moveItem` to FileOperationManager**

Find:

```swift
    func moveItem(_ sourceURL: URL, to destinationFolder: URL) {
        let dest = destinationFolder.appending(path: sourceURL.lastPathComponent)
        do {
            try FileManager.default.moveItem(at: sourceURL, to: dest)
            loadItems()
        } catch {
            errorMessage = "移動できません: \(error.localizedDescription)"
        }
    }
```

Replace with:

```swift
    func moveItem(_ sourceURL: URL, to destinationFolder: URL) {
        guard fileOps.move(sourceURL, to: destinationFolder) != nil else {
            errorMessage = "移動できません"
            return
        }
        loadItems()
    }
```

- [ ] **Step 3: Delegate `copyItemsHere` to FileOperationManager with an undo group**

Find:

```swift
    func copyItemsHere(_ urls: [URL]) {
        let fm = FileManager.default
        for url in urls {
            // 同一フォルダ内の場合はスキップ
            if url.deletingLastPathComponent() == currentPath { continue }
            var dest = currentPath.appending(path: url.lastPathComponent)
            // 名前が重複する場合はリネーム
            var counter = 2
            let name = url.deletingPathExtension().lastPathComponent
            let ext = url.pathExtension
            while fm.fileExists(atPath: dest.path) {
                let newName = ext.isEmpty ? "\(name) \(counter)" : "\(name) \(counter).\(ext)"
                dest = currentPath.appending(path: newName)
                counter += 1
            }
            do {
                try fm.copyItem(at: url, to: dest)
            } catch {
                errorMessage = "コピーできません: \(error.localizedDescription)"
                break
            }
        }
        loadItems()
    }
```

Replace with:

```swift
    func copyItemsHere(_ urls: [URL]) {
        let toCopy = urls.filter { $0.deletingLastPathComponent() != currentPath }
        guard !toCopy.isEmpty else { return }
        fileOps.undoManager.beginUndoGrouping()
        for url in toCopy {
            if fileOps.copy(url, into: currentPath) == nil {
                errorMessage = "コピーできません"
                break
            }
        }
        fileOps.undoManager.setActionName("貼り付け")
        fileOps.undoManager.endUndoGrouping()
        loadItems()
    }
```

- [ ] **Step 4: Delegate `moveItemsToTrash` to FileOperationManager**

Find:

```swift
    func moveItemsToTrash(_ urls: [URL]) {
        for url in urls {
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            } catch {
                errorMessage = "ゴミ箱に入れられません"
                return
            }
        }
        selectedItem = nil
        loadItems()
    }
```

Replace with (amended post-whole-branch-review to match `trash`'s corrected succeeded-prefix return — see the amendment note on `FileOperationManager.trash` above):

```swift
    func moveItemsToTrash(_ urls: [URL]) {
        let trashed = fileOps.trash(urls)
        guard !trashed.isEmpty else {
            errorMessage = "ゴミ箱に入れられません"
            return
        }
        if trashed.count < urls.count {
            errorMessage = "ゴミ箱に入れられません"
        }
        selectedItem = nil
        loadItems()
    }
```

- [ ] **Step 5: Delegate `duplicateItem` to FileOperationManager**

Find:

```swift
    func duplicateItem(_ url: URL) {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        let name = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension

        var dest: URL
        var counter = 2
        repeat {
            let newName = ext.isEmpty ? "\(name) \(counter)" : "\(name) \(counter).\(ext)"
            dest = dir.appending(path: newName)
            counter += 1
        } while fm.fileExists(atPath: dest.path)

        do {
            try fm.copyItem(at: url, to: dest)
            loadItems()
        } catch {
            errorMessage = "複製できません"
        }
    }
```

Replace with:

```swift
    func duplicateItem(_ url: URL) {
        guard fileOps.duplicate(url) != nil else {
            errorMessage = "複製できません"
            return
        }
        loadItems()
    }
```

- [ ] **Step 6: Delegate `commitRename` to FileOperationManager**

Find:

```swift
    func commitRename() {
        guard let item = renamingItem else { return }
        let newName: String
        if !item.isDirectory && !item.url.pathExtension.isEmpty {
            newName = renameText + "." + item.url.pathExtension
        } else {
            newName = renameText
        }
        let dest = item.url.deletingLastPathComponent().appending(path: newName)
        guard dest != item.url else {
            renamingItem = nil
            return
        }
        do {
            try FileManager.default.moveItem(at: item.url, to: dest)
            renamingItem = nil
            loadItems()
            // 新しいURLで選択状態を維持
            selectedItem = filteredItems.first { $0.url == dest }
        } catch {
            errorMessage = "名前を変更できません"
            renamingItem = nil
        }
    }
```

Replace with (the `guard newName != item.name` check preserves the original's no-op-rename early-return — `FileOperationManager.rename` also returns `nil` for a same-name rename, which would otherwise be misreported as a failure):

```swift
    func commitRename() {
        guard let item = renamingItem else { return }
        let newName: String
        if !item.isDirectory && !item.url.pathExtension.isEmpty {
            newName = renameText + "." + item.url.pathExtension
        } else {
            newName = renameText
        }
        guard newName != item.name else {
            renamingItem = nil
            return
        }
        guard let dest = fileOps.rename(item.url, to: newName) else {
            errorMessage = "名前を変更できません"
            renamingItem = nil
            return
        }
        renamingItem = nil
        loadItems()
        // 新しいURLで選択状態を維持
        selectedItem = filteredItems.first { $0.url == dest }
    }
```

- [ ] **Step 7: Delegate `createNewFolder` to FileOperationManager**

Find:

```swift
    func createNewFolder() {
        let fm = FileManager.default
        var name = "新規フォルダ"
        var dest = currentPath.appending(path: name)
        var counter = 2
        while fm.fileExists(atPath: dest.path) {
            name = "新規フォルダ \(counter)"
            dest = currentPath.appending(path: name)
            counter += 1
        }
        do {
            try fm.createDirectory(at: dest, withIntermediateDirectories: false)
            loadItems()
            // 作成したフォルダを選択してリネームモードに
            selectedItem = filteredItems.first { $0.url == dest }
            if let newItem = selectedItem {
                renamingItem = newItem
                renameText = name
            }
        } catch {
            errorMessage = "フォルダを作成できません"
        }
    }
```

Replace with:

```swift
    func createNewFolder() {
        let fm = FileManager.default
        var name = "新規フォルダ"
        var dest = currentPath.appending(path: name)
        var counter = 2
        while fm.fileExists(atPath: dest.path) {
            name = "新規フォルダ \(counter)"
            dest = currentPath.appending(path: name)
            counter += 1
        }
        guard let created = fileOps.createFolder(in: currentPath, name: name) else {
            errorMessage = "フォルダを作成できません"
            return
        }
        loadItems()
        // 作成したフォルダを選択してリネームモードに
        selectedItem = filteredItems.first { $0.url == created }
        if let newItem = selectedItem {
            renamingItem = newItem
            renameText = name
        }
    }
```

- [ ] **Step 8: Add Undo/Redo keyboard shortcuts**

In `MacFolderView/FolderBrowserView.swift`, find:

```swift
        .onKeyPress(characters: CharacterSet(charactersIn: "i"), phases: .down) { press in
            if press.modifiers.contains(.command) {
                viewModel.showPreviewPanel.toggle()
                return .handled
            }
            return .ignored
        }
```

Add immediately after it (before the next `.onKeyPress(characters: CharacterSet(charactersIn: "v")` block that handles ⌘⇧V):

```swift
        .onKeyPress(characters: CharacterSet(charactersIn: "z"), phases: .down) { press in
            guard press.modifiers.contains(.command) else { return .ignored }
            if press.modifiers.contains(.shift) {
                guard viewModel.fileOps.undoManager.canRedo else { return .handled }
                viewModel.fileOps.undoManager.redo()
            } else {
                guard viewModel.fileOps.undoManager.canUndo else { return .handled }
                viewModel.fileOps.undoManager.undo()
            }
            viewModel.loadItems()
            return .handled
        }
```

- [ ] **Step 9: Verify it compiles**

Run: `swift build`
Expected: Builds successfully with no errors.

- [ ] **Step 10: Manual verification**

Run: `./run.sh`
Then in the app:
1. Select a file, press `F2`, rename it, press Enter. Press `⌘Z` — confirm the file reverts to its original name. Press `⌘⇧Z` — confirm the new name comes back.
2. Select a file, `⌘D` to duplicate. Press `⌘Z` — confirm the duplicate disappears.
3. Select a file, `⌘⌫` to trash it. Press `⌘Z` — confirm it reappears in the same location (check it's out of the Trash, not just visually).
4. `⌘⇧N` to create a new folder. Press `⌘Z` — confirm it's removed.
5. Copy a file (`⌘C`) into another folder and paste (`⌘V`). Press `⌘Z` — confirm the pasted copy is removed.

- [ ] **Step 11: Commit**

```bash
git add MacFolderView/FolderViewModel.swift MacFolderView/FolderBrowserView.swift
git commit -m "Wire FileOperationManager into FolderViewModel; add Undo/Redo shortcuts"
```

---

### Task 5: Batch rename UI

**Files:**
- Create: `MacFolderView/BatchRenamePopoverView.swift`
- Modify: `MacFolderView/FolderViewModel.swift`
- Modify: `MacFolderView/FileRowView.swift`
- Modify: `MacFolderView/FolderBrowserView.swift`

- [ ] **Step 1: Add batch-rename state and methods to FolderViewModel**

In `MacFolderView/FolderViewModel.swift`, find:

```swift
    @Published var showPreviewPanel = false
```

Replace with:

```swift
    @Published var showPreviewPanel = false
    @Published var showBatchRename = false
```

Then find the `// MARK: - Multi-selection` section and add the following methods right before it:

```swift
    // MARK: - Batch Rename

    func batchRenameTargets() -> [FileItem] {
        filteredItems.filter { selectedItems.contains($0.url) }
    }

    /// Names already on disk in `currentPath`, excluding `urls`' own current names. Used both by
    /// `performBatchRename` (to actually avoid collisions) and by `BatchRenamePopoverView`'s live
    /// preview (so the preview matches what will really happen) — a single source of truth for
    /// this computation prevents the two from silently disagreeing.
    func existingNamesExcluding(_ urls: [URL]) -> Set<String> {
        let existingOnDisk = Set((try? FileManager.default.contentsOfDirectory(atPath: currentPath.path)) ?? [])
        return existingOnDisk.subtracting(urls.map(\.lastPathComponent))
    }

    func performBatchRename(_ pattern: BatchRenamePattern) {
        let targets = batchRenameTargets().map(\.url)
        guard targets.count > 1 else { return }
        let pairs = pattern.apply(to: targets, existingNames: existingNamesExcluding(targets))
        let succeeded = fileOps.batchRename(pairs)
        if succeeded.count < pairs.count {
            errorMessage = "一括リネームに失敗しました"
        }
        selectedItems = Set(succeeded.map(\.to))
        showBatchRename = false
        loadItems()
    }

```

- [ ] **Step 2: Add the `onBatchRename` callback to FileRowView**

In `MacFolderView/FileRowView.swift`, find:

```swift
    var onNewFolder: (() -> Void)?
```

Replace with:

```swift
    var onNewFolder: (() -> Void)?
    var onBatchRename: (() -> Void)?
```

Then find:

```swift
            Button { onStartRename() } label: {
                Label("名前を変更", systemImage: "pencil")
            }
```

Replace with:

```swift
            Button { onStartRename() } label: {
                Label("名前を変更", systemImage: "pencil")
            }
            if let onBatchRename {
                Button { onBatchRename() } label: {
                    Label("一括リネーム...", systemImage: "textformat.abc.dottedunderline")
                }
            }
```

- [ ] **Step 3: Wire onBatchRename in FolderBrowserView**

In `MacFolderView/FolderBrowserView.swift`, find:

```swift
                                    onNewFolder: {
                                        viewModel.createNewFolder()
                                    },
```

Replace with:

```swift
                                    onNewFolder: {
                                        viewModel.createNewFolder()
                                    },
                                    onBatchRename: (viewModel.selectedItems.count > 1 && viewModel.selectedItems.contains(item.url)) ? {
                                        viewModel.showBatchRename = true
                                    } : nil,
```

- [ ] **Step 4: Create BatchRenamePopoverView**

Create `MacFolderView/BatchRenamePopoverView.swift`:

```swift
import SwiftUI

struct BatchRenamePopoverView: View {
    @ObservedObject var viewModel: FolderViewModel
    @State private var prefix = ""
    @State private var suffix = ""
    @State private var startNumber = 1
    @State private var digitCount = 3
    @FocusState private var isPrefixFocused: Bool

    private var targets: [FileItem] {
        viewModel.batchRenameTargets()
    }

    private var pattern: BatchRenamePattern {
        var p = BatchRenamePattern()
        p.prefix = prefix
        p.suffix = suffix
        p.startNumber = startNumber
        p.digitCount = digitCount
        return p
    }

    // Amended post-whole-branch-review: the preview must pass the same `existingNames` that
    // `performBatchRename` will actually use, or the preview can silently disagree with the real
    // result whenever a non-selected sibling file's name collides with a generated name.
    private var previewPairs: [(from: URL, to: URL)] {
        let urls = targets.map(\.url)
        return pattern.apply(to: urls, existingNames: viewModel.existingNamesExcluding(urls))
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.3)
                .onTapGesture { viewModel.showBatchRename = false }

            VStack(alignment: .leading, spacing: 12) {
                Text("一括リネーム (\(targets.count)件)")
                    .font(.system(size: 14, weight: .semibold))

                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("接頭辞").font(.system(size: 11)).foregroundStyle(.secondary)
                        TextField("Photo_", text: $prefix)
                            .textFieldStyle(.roundedBorder)
                            .focused($isPrefixFocused)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("接尾辞").font(.system(size: 11)).foregroundStyle(.secondary)
                        TextField("_final", text: $suffix)
                            .textFieldStyle(.roundedBorder)
                    }
                }

                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("開始番号").font(.system(size: 11)).foregroundStyle(.secondary)
                        TextField("1", value: $startNumber, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 80)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("桁数").font(.system(size: 11)).foregroundStyle(.secondary)
                        TextField("3", value: $digitCount, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 80)
                    }
                }

                Divider()

                Text("プレビュー").font(.system(size: 11)).foregroundStyle(.secondary)

                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(previewPairs.enumerated()), id: \.offset) { _, pair in
                            HStack(spacing: 6) {
                                Text(pair.from.lastPathComponent)
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Image(systemName: "arrow.right")
                                    .font(.system(size: 9))
                                    .foregroundStyle(.tertiary)
                                Text(pair.to.lastPathComponent)
                                    .font(.system(size: 11, weight: .medium))
                                    .lineLimit(1)
                            }
                        }
                    }
                }
                .frame(maxHeight: 160)

                HStack {
                    Spacer()
                    Button("キャンセル") { viewModel.showBatchRename = false }
                        .keyboardShortcut(.escape, modifiers: [])
                    Button("リネーム") {
                        viewModel.performBatchRename(pattern)
                    }
                    .keyboardShortcut(.return, modifiers: [.command])
                    .buttonStyle(.borderedProminent)
                    .disabled(digitCount < 1 || digitCount > 10 || targets.count < 2)
                }
            }
            .padding(16)
            .frame(width: 360)
            .background(.ultraThickMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .shadow(color: .black.opacity(0.2), radius: 20, y: 10)
        }
        .onAppear { isPrefixFocused = true }
    }
}
```

- [ ] **Step 5: Present the popover as an overlay**

In `MacFolderView/FolderBrowserView.swift`, find:

```swift
        .overlay {
            if viewModel.showQuickOpen {
                quickOpenOverlay
            }
        }
```

Replace with:

```swift
        .overlay {
            if viewModel.showQuickOpen {
                quickOpenOverlay
            }
            if viewModel.showBatchRename {
                BatchRenamePopoverView(viewModel: viewModel)
            }
        }
```

- [ ] **Step 6: Verify it compiles**

Run: `swift build`
Expected: Builds successfully with no errors.

- [ ] **Step 7: Manual verification**

Run: `./run.sh`
Then in the app:
1. Select 3+ files (⌘-click each), right-click one of them, choose "一括リネーム...".
2. Confirm the popover shows a live preview list that updates as you type a prefix/suffix/start number/digit count.
3. Click "リネーム" and confirm all selected files are renamed as previewed, with the renamed files remaining selected.
4. Press `⌘Z` and confirm all renames revert together in a single Undo (not one Undo per file).

- [ ] **Step 8: Commit**

```bash
git add MacFolderView/BatchRenamePopoverView.swift MacFolderView/FolderViewModel.swift MacFolderView/FileRowView.swift MacFolderView/FolderBrowserView.swift
git commit -m "Add batch rename popover UI with live preview"
```

---

### Task 6: Zip extraction ("展開")

**Files:**
- Modify: `MacFolderView/FolderViewModel.swift`
- Modify: `MacFolderView/FileRowView.swift`
- Modify: `MacFolderView/FolderBrowserView.swift`

- [ ] **Step 1: Add `extractItem` to FolderViewModel**

In `MacFolderView/FolderViewModel.swift`, find:

```swift
    func compressSelected() {
```

Add immediately before it:

```swift
    func extractItem(_ url: URL) {
        let destination = url.deletingLastPathComponent()
        fileOps.extractZip(url, into: destination) { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                switch result {
                case .success:
                    self.loadItems()
                case .failure(let error):
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

```

- [ ] **Step 2: Add the `onExtract` callback to FileRowView**

In `MacFolderView/FileRowView.swift`, find:

```swift
    var onCompress: (() -> Void)?
```

Replace with:

```swift
    var onCompress: (() -> Void)?
    var onExtract: (() -> Void)?
```

Then find:

```swift
            if let onCompress {
                Button { onCompress() } label: {
                    Label("圧縮", systemImage: "archivebox")
                }
            }
```

Replace with:

```swift
            if let onCompress {
                Button { onCompress() } label: {
                    Label("圧縮", systemImage: "archivebox")
                }
            }
            if let onExtract {
                Button { onExtract() } label: {
                    Label("展開", systemImage: "archivebox.fill")
                }
            }
```

- [ ] **Step 3: Wire onExtract in FolderBrowserView**

In `MacFolderView/FolderBrowserView.swift`, find:

```swift
                                    onCompress: {
                                        viewModel.selectedItem = item
                                        viewModel.compressSelected()
                                    },
```

Replace with:

```swift
                                    onCompress: {
                                        viewModel.selectedItem = item
                                        viewModel.compressSelected()
                                    },
                                    onExtract: (!item.isDirectory && item.url.pathExtension.lowercased() == "zip") ? {
                                        viewModel.extractItem(item.url)
                                    } : nil,
```

- [ ] **Step 4: Verify it compiles**

Run: `swift build`
Expected: Builds successfully with no errors.

- [ ] **Step 5: Manual verification**

Run: `./run.sh`
Then in the app:
1. Select a non-zip file/folder, right-click — confirm "展開" does NOT appear, "圧縮" does.
2. Use "圧縮" on a file to produce a `.zip`.
3. Right-click the resulting `.zip` — confirm "展開" appears (and "圧縮" also still appears, since zip files aren't excluded from compress).
4. Click "展開" and confirm the contents are extracted into the same folder.
5. Try a corrupted/renamed-to-.zip non-zip file and confirm a Japanese error message ("展開に失敗しました") appears rather than a silent failure or crash.

- [ ] **Step 6: Commit**

```bash
git add MacFolderView/FolderViewModel.swift MacFolderView/FileRowView.swift MacFolderView/FolderBrowserView.swift
git commit -m "Add zip extraction alongside existing compress"
```

---

### Task 7: Cut & move-paste (⌥⌘V)

**Files:**
- Modify: `MacFolderView/FolderViewModel.swift`
- Modify: `MacFolderView/FolderBrowserView.swift`
- Modify: `MacFolderView/FileRowView.swift`

- [ ] **Step 1: Add `pasteFilesAsMove` to FolderViewModel**

In `MacFolderView/FolderViewModel.swift`, find:

```swift
    func pasteFiles() {
        guard !clipboardURLs.isEmpty else { return }
        copyItemsHere(clipboardURLs)
    }
```

Replace with:

```swift
    func pasteFiles() {
        guard !clipboardURLs.isEmpty else { return }
        copyItemsHere(clipboardURLs)
    }

    func pasteFilesAsMove() {
        let toMove = clipboardURLs.filter { $0.deletingLastPathComponent() != currentPath }
        guard !toMove.isEmpty else { return }
        let moved = fileOps.moveMany(toMove, into: currentPath)
        if moved.count < toMove.count {
            errorMessage = "移動できません"
        }
        clipboardURLs = clipboardURLs.filter { !moved.contains($0) }
        if !moved.isEmpty { loadItems() }
    }
```

**Amendment note (post-review):** the version above is corrected from an earlier draft that only checked `!moved.isEmpty` before clearing `clipboardURLs` entirely and calling `loadItems()`. A code quality review found that violated `moveMany`'s own documented partial-failure contract (it returns a prefix, stopping at the first failure) — a partial move (e.g. 3 of 5 files, because one had a name collision at the destination) was silently reported as full success, with `clipboardURLs` cleared and no error shown, discarding the retry path for the files that were left behind. It also showed a spurious "移動できません" for the legitimate no-op of move-pasting into the same folder. The corrected version pre-filters same-folder items (mirroring `copyItemsHere`'s existing pattern) so a pure no-op returns silently, compares `moved.count` to the *attempted* count (not the raw clipboard count) to detect a genuine partial failure, and retains any un-moved URLs in `clipboardURLs` for a future retry — matching how `performBatchRename` (Task 5) already handles the identical "prefix array" shape from the same `FileOperationManager` design pattern.

- [ ] **Step 2: Add the ⌥⌘V keyboard shortcut**

In `MacFolderView/FolderBrowserView.swift`, find:

```swift
        .onKeyPress(characters: CharacterSet(charactersIn: "v"), phases: .down) { press in
            if press.modifiers.contains(.command) {
                viewModel.pasteFiles()
                return .handled
            }
            return .ignored
        }
```

Replace with:

```swift
        .onKeyPress(characters: CharacterSet(charactersIn: "v"), phases: .down) { press in
            guard press.modifiers.contains(.command), !press.modifiers.contains(.shift) else { return .ignored }
            if press.modifiers.contains(.option) {
                viewModel.pasteFilesAsMove()
            } else {
                viewModel.pasteFiles()
            }
            return .handled
        }
```

- [ ] **Step 3: Add a discoverable context-menu entry**

In `MacFolderView/FileRowView.swift`, find:

```swift
    var onPaste: (() -> Void)?
```

Replace with:

```swift
    var onPaste: (() -> Void)?
    var onPasteAsMove: (() -> Void)?
```

Then find:

```swift
            if let onPaste {
                Button { onPaste() } label: {
                    Label("ペースト", systemImage: "clipboard")
                }
            }
```

Replace with:

```swift
            if let onPaste {
                Button { onPaste() } label: {
                    Label("ペースト", systemImage: "clipboard")
                }
            }
            if let onPasteAsMove {
                Button { onPasteAsMove() } label: {
                    Label("移動として貼り付け", systemImage: "arrow.right.doc.on.clipboard")
                }
            }
```

- [ ] **Step 4: Wire onPasteAsMove in FolderBrowserView**

In `MacFolderView/FolderBrowserView.swift`, find:

```swift
                                    onPaste: {
                                        viewModel.pasteFiles()
                                    },
```

Replace with:

```swift
                                    onPaste: {
                                        viewModel.pasteFiles()
                                    },
                                    onPasteAsMove: {
                                        viewModel.pasteFilesAsMove()
                                    },
```

- [ ] **Step 5: Verify it compiles**

Run: `swift build`
Expected: Builds successfully with no errors.

- [ ] **Step 6: Manual verification**

Run: `./run.sh`
Then in the app:
1. Select a file, `⌘C` to copy, navigate to a different folder, press `⌥⌘V`.
2. Confirm the file is moved (no longer present at the source folder, present at the destination).
3. Confirm plain `⌘V` still copies (does not delete the source) in a separate test with a different file.
4. Confirm `⌘⇧V` still opens the clipboard history popup (unaffected by the ⌘V handler change).
5. Press `⌘Z` after a move-paste — confirm the file moves back to its original folder.

- [ ] **Step 7: Commit**

```bash
git add MacFolderView/FolderViewModel.swift MacFolderView/FolderBrowserView.swift MacFolderView/FileRowView.swift
git commit -m "Add cut-and-move paste via Option-Command-V"
```

---

### Task 8: Finder alias creation

**Files:**
- Modify: `MacFolderView/FolderViewModel.swift`
- Modify: `MacFolderView/FileRowView.swift`
- Modify: `MacFolderView/FolderBrowserView.swift`

- [ ] **Step 1: Add `createAlias` to FolderViewModel**

In `MacFolderView/FolderViewModel.swift`, find:

```swift
    func getInfo(_ url: URL) {
```

Add immediately before it:

```swift
    func createAlias(for url: URL) {
        guard fileOps.createAlias(for: url, in: currentPath) != nil else {
            errorMessage = "エイリアスを作成できません"
            return
        }
        loadItems()
    }

```

- [ ] **Step 2: Add the `onCreateAlias` callback to FileRowView**

In `MacFolderView/FileRowView.swift`, find:

```swift
    var onGetInfo: (() -> Void)?
```

Replace with:

```swift
    var onGetInfo: (() -> Void)?
    var onCreateAlias: (() -> Void)?
```

Then find:

```swift
            if let onGetInfo {
                Button { onGetInfo() } label: {
                    Label("情報を見る", systemImage: "info.circle")
                }
            }
```

Replace with:

```swift
            if let onGetInfo {
                Button { onGetInfo() } label: {
                    Label("情報を見る", systemImage: "info.circle")
                }
            }
            if let onCreateAlias {
                Button { onCreateAlias() } label: {
                    Label("エイリアスを作成", systemImage: "link")
                }
            }
```

- [ ] **Step 3: Wire onCreateAlias in FolderBrowserView**

In `MacFolderView/FolderBrowserView.swift`, find:

```swift
                                    onGetInfo: {
                                        viewModel.getInfo(item.url)
                                    },
```

Replace with:

```swift
                                    onGetInfo: {
                                        viewModel.getInfo(item.url)
                                    },
                                    onCreateAlias: {
                                        viewModel.createAlias(for: item.url)
                                    },
```

- [ ] **Step 4: Verify it compiles**

Run: `swift build`
Expected: Builds successfully with no errors.

- [ ] **Step 5: Manual verification**

Run: `./run.sh`
Then in the app:
1. Right-click a file, choose "エイリアスを作成".
2. Confirm a new item named "<元の名前> のエイリアス" appears in the same folder.
3. Open it in Finder (via "Finderで表示") — confirm Finder shows it with the alias badge/arrow icon and double-clicking it opens the original file.
4. Press `⌘Z` — confirm the alias file is removed.

- [ ] **Step 6: Commit**

```bash
git add MacFolderView/FolderViewModel.swift MacFolderView/FileRowView.swift MacFolderView/FolderBrowserView.swift
git commit -m "Add Finder alias creation"
```

---

### Task 9: Documentation and final verification

**Files:**
- Modify: `README.md`

- [ ] **Step 1: Update the feature table**

In `README.md`, find:

```markdown
| **👁** | **隠しファイル表示** | ワンクリックで隠しファイルの表示/非表示を切替（設定永続化） |
| **📖** | **アプリ内ドキュメント** | メニューバー右クリックから使い方・ショートカット一覧を確認 |
```

Replace with:

```markdown
| **👁** | **隠しファイル表示** | ワンクリックで隠しファイルの表示/非表示を切替（設定永続化） |
| **📖** | **アプリ内ドキュメント** | メニューバー右クリックから使い方・ショートカット一覧を確認 |
| **🔢** | **一括リネーム** | 複数選択したファイルを接頭辞/接尾辞+連番でまとめてリネーム（ライブプレビュー付き） |
| **📦** | **圧縮/展開** | 右クリックからzip圧縮・展開 |
| **↩️** | **Undo/Redo** | ファイル操作全般（リネーム・複製・移動・ゴミ箱・コピペ等）を ⌘Z / ⌘⇧Z で取り消し・やり直し |
| **✂️** | **カット&移動貼り付け** | ⌘C でコピーし、⌥⌘V で移動として貼り付け（Finder標準の操作感） |
| **🔗** | **エイリアス作成** | 右クリックからFinder互換のエイリアスファイルを作成 |
```

- [ ] **Step 2: Update the keyboard shortcuts table**

In `README.md`, find:

```markdown
| `Esc` | 検索クリア / 選択解除 / 戻る |
```

Replace with:

```markdown
| `Esc` | 検索クリア / 選択解除 / 戻る |
| `⌘Z` | 取り消し（Undo） |
| `⌘⇧Z` | やり直し（Redo） |
| `⌥⌘V` | 移動として貼り付け |
```

- [ ] **Step 3: Full build verification**

Run: `swift build`
Expected: Builds successfully with no errors or warnings introduced by this plan's changes.

Run: `swift test`
Expected: All tests pass (`BatchRenamePatternTests`, 5 tests).

- [ ] **Step 4: Full manual regression pass**

Run: `./run.sh`
Re-run every manual verification checklist from Tasks 4–8 in a single sitting to confirm nothing regressed when combined:
1. Rename, duplicate, trash, new folder, copy-paste — each individually undoable/redoable.
2. Batch rename on 3+ files with a grouped single Undo.
3. Compress then extract a zip.
4. Cut (⌘C) then move-paste (⌥⌘V), confirm plain ⌘V still copies.
5. Create an alias, confirm it opens the original in Finder.

- [ ] **Step 5: Commit**

```bash
git add README.md
git commit -m "Document v1.5.0 file operations enhancements in README"
```

**Not part of this plan:** Bumping the published version and cutting a release (`./release.sh 1.5.0`, tagging, GitHub release, Sparkle appcast update) is a separate, user-directed release action — do not run it as part of this implementation plan. Once all tasks above are verified, ask the user whether they want to proceed with a release.
