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
