import Foundation
import AppKit
import Combine
import QuickLookUI

@MainActor
final class FolderViewModel: ObservableObject {
    @Published var items: [FileItem] = []
    @Published var currentPath: URL
    @Published var pathHistory: [URL] = []
    @Published var forwardHistory: [URL] = []
    @Published var showHiddenFiles = false
    @Published var searchText = ""
    @Published var sortOrder: SortOrder = .name
    @Published var sortAscending = true
    @Published var isLoading = false
    @Published var errorMessage: String?
    @Published var selectedItem: FileItem?
    @Published var showSidebar = true
    @Published var navigationDirection: NavigationDirection = .none
    @Published var renamingItem: FileItem?
    @Published var renameText = ""
    @Published var selectedItems: Set<URL> = []
    @Published var recentFolders: [URL] = []
    @Published var pinnedFolders: [URL] = []
    @Published var clipboardURLs: [URL] = []
    @Published var stagedFiles: [URL] = []
    @Published var showStage = false
    @Published var clipboardHistory: [ClipboardEntry] = []
    @Published var showClipboardHistory = false
    @Published var clipboardSelectedIndex = 0

    private var cancellables = Set<AnyCancellable>()
    let fileOps = FileOperationManager()

    struct ClipboardEntry: Identifiable, Equatable {
        let id = UUID()
        let content: String
        let type: EntryType
        let date: Date
        let isPinned: Bool
        let imageData: Data?  // 画像コピー用
        let fileURLs: [URL]   // ファイルコピー用

        init(content: String, type: EntryType, date: Date, isPinned: Bool = false, imageData: Data? = nil, fileURLs: [URL] = []) {
            self.content = content
            self.type = type
            self.date = date
            self.isPinned = isPinned
            self.imageData = imageData
            self.fileURLs = fileURLs
        }

        enum EntryType: Equatable {
            case text
            case filePath
            case image
            case files
        }

        var icon: String {
            switch type {
            case .text: return "doc.plaintext"
            case .filePath: return "folder"
            case .image: return "photo"
            case .files: return "doc.on.doc"
            }
        }

        var isFilePath: Bool {
            type == .filePath
        }

        var fileURL: URL? {
            guard isFilePath else { return nil }
            let path = content.trimmingCharacters(in: .whitespacesAndNewlines)
            let expanded = NSString(string: path).expandingTildeInPath
            let url = URL(fileURLWithPath: expanded)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }

        var preview: String {
            switch type {
            case .image:
                return "画像"
            case .files:
                if fileURLs.count == 1 {
                    return fileURLs[0].lastPathComponent
                }
                return "\(fileURLs.count) 個のファイル"
            default:
                let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.count > 80 {
                    return String(trimmed.prefix(80)) + "…"
                }
                return trimmed
            }
        }

        var thumbnail: NSImage? {
            if let imageData, let img = NSImage(data: imageData) {
                return img
            }
            if type == .files, let first = fileURLs.first {
                return NSWorkspace.shared.icon(forFile: first.path)
            }
            if let url = fileURL {
                return NSWorkspace.shared.icon(forFile: url.path)
            }
            return nil
        }
    }
    @Published var showQuickOpen = false
    @Published var quickOpenText = ""
    @Published var showPreviewPanel = false
    @Published var showBatchRename = false
    @Published var customApps: [CustomApp] = []

    struct CustomApp: Identifiable, Equatable {
        let id: String
        let name: String
        let bundleId: String

        init(name: String, bundleId: String) {
            self.id = bundleId
            self.name = name
            self.bundleId = bundleId
        }
    }

    enum SortOrder: String, CaseIterable {
        case name = "名前"
        case date = "日付"
        case size = "サイズ"
        case kind = "種類"
    }

    enum NavigationDirection {
        case none, forward, backward
    }

    struct FavoriteFolder: Identifiable, Equatable {
        let id: String  // パスをIDとして使用
        let name: String
        let icon: String
        let url: URL

        init(name: String, icon: String, url: URL) {
            self.id = url.path
            self.name = name
            self.icon = icon
            self.url = url
        }
    }

    @Published var favorites: [FavoriteFolder] = []

    private static let favoritesKey = "customFavorites"
    private static let showHiddenFilesKey = "showHiddenFiles"

    private static var defaultFavorites: [FavoriteFolder] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            FavoriteFolder(name: "ホーム", icon: "house.fill", url: home),
            FavoriteFolder(name: "デスクトップ", icon: "menubar.dock.rectangle", url: home.appending(path: "Desktop")),
            FavoriteFolder(name: "書類", icon: "doc.fill", url: home.appending(path: "Documents")),
            FavoriteFolder(name: "ダウンロード", icon: "arrow.down.circle.fill", url: home.appending(path: "Downloads")),
            FavoriteFolder(name: "開発", icon: "chevron.left.forwardslash.chevron.right", url: home.appending(path: "Develop")),
            FavoriteFolder(name: "ピクチャ", icon: "photo.fill", url: home.appending(path: "Pictures")),
        ].filter { FileManager.default.fileExists(atPath: $0.url.path) }
    }

    private func loadFavorites() {
        guard let saved = UserDefaults.standard.array(forKey: Self.favoritesKey) as? [[String: String]] else {
            favorites = Self.defaultFavorites
            return
        }
        favorites = saved.compactMap { dict in
            guard let name = dict["name"], let icon = dict["icon"], let path = dict["path"] else { return nil }
            let url = URL(fileURLWithPath: path)
            guard FileManager.default.fileExists(atPath: path) else { return nil }
            return FavoriteFolder(name: name, icon: icon, url: url)
        }
        if favorites.isEmpty { favorites = Self.defaultFavorites }
    }

    private func saveFavorites() {
        let data = favorites.map { ["name": $0.name, "icon": $0.icon, "path": $0.url.path] }
        UserDefaults.standard.set(data, forKey: Self.favoritesKey)
    }

    func moveFavorite(from source: IndexSet, to destination: Int) {
        favorites.move(fromOffsets: source, toOffset: destination)
        saveFavorites()
    }

    func removeFavorite(_ fav: FavoriteFolder) {
        favorites.removeAll { $0.id == fav.id }
        saveFavorites()
    }

    func addFavorite(_ url: URL) {
        guard !favorites.contains(where: { $0.url == url }) else { return }
        favorites.append(FavoriteFolder(name: url.lastPathComponent, icon: "folder.fill", url: url))
        saveFavorites()
    }

    func isFavorite(_ url: URL) -> Bool {
        favorites.contains { $0.url == url }
    }

    func resetFavorites() {
        UserDefaults.standard.removeObject(forKey: Self.favoritesKey)
        favorites = Self.defaultFavorites
    }

    var filteredItems: [FileItem] {
        var result = items
        if !showHiddenFiles {
            result = result.filter { !$0.isHidden }
        }
        if !searchText.isEmpty {
            result = result.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
        }
        return result.sorted { a, b in
            if a.isDirectory != b.isDirectory {
                return a.isDirectory
            }
            let asc = sortAscending
            switch sortOrder {
            case .name:
                let cmp = a.name.localizedStandardCompare(b.name) == .orderedAscending
                return asc ? cmp : !cmp
            case .date:
                let cmp = a.modificationDate > b.modificationDate
                return asc ? cmp : !cmp
            case .size:
                let cmp = a.size > b.size
                return asc ? cmp : !cmp
            case .kind:
                if a.kindDescription == b.kindDescription {
                    return a.name.localizedStandardCompare(b.name) == .orderedAscending
                }
                let cmp = a.kindDescription < b.kindDescription
                return asc ? cmp : !cmp
            }
        }
    }

    var canGoBack: Bool { !pathHistory.isEmpty }
    var canGoForward: Bool { !forwardHistory.isEmpty }
    var canGoUp: Bool { currentPath.path != "/" }

    var itemCount: (folders: Int, files: Int) {
        let folders = filteredItems.filter(\.isDirectory).count
        return (folders, filteredItems.count - folders)
    }

    var totalSize: Int64 {
        filteredItems.filter { !$0.isDirectory }.reduce(0) { $0 + $1.size }
    }

    var formattedTotalSize: String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: totalSize)
    }

    private static let pinnedFoldersKey = "pinnedFolders"

    init(path: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.currentPath = path
        self.showHiddenFiles = UserDefaults.standard.bool(forKey: Self.showHiddenFilesKey)
        if let paths = UserDefaults.standard.stringArray(forKey: Self.pinnedFoldersKey) {
            self.pinnedFolders = paths.map { URL(fileURLWithPath: $0) }
        }
        loadFavorites()
        loadCustomApps()
        loadItems()
        startClipboardMonitoring()
        $showHiddenFiles
            .dropFirst()
            .sink { UserDefaults.standard.set($0, forKey: Self.showHiddenFilesKey) }
            .store(in: &cancellables)
    }

    func loadItems() {
        isLoading = true
        errorMessage = nil
        let fm = FileManager.default
        do {
            let keys: Set<URLResourceKey> = [
                .isDirectoryKey, .fileSizeKey, .contentModificationDateKey,
                .isHiddenKey, .isSymbolicLinkKey, .isPackageKey
            ]
            let urls = try fm.contentsOfDirectory(
                at: currentPath,
                includingPropertiesForKeys: Array(keys),
                options: []
            )
            items = urls.compactMap { url in
                guard let r = try? url.resourceValues(forKeys: keys) else { return nil }
                return FileItem(
                    url: url,
                    name: url.lastPathComponent,
                    isDirectory: r.isDirectory ?? false,
                    size: Int64(r.fileSize ?? 0),
                    modificationDate: r.contentModificationDate ?? Date.distantPast,
                    isHidden: r.isHidden ?? false,
                    isSymlink: r.isSymbolicLink ?? false,
                    isPackage: r.isPackage ?? false
                )
            }
        } catch {
            items = []
            errorMessage = "読み取れません"
        }
        isLoading = false
    }

    func navigateTo(_ url: URL) {
        navigationDirection = .forward
        pathHistory.append(currentPath)
        forwardHistory.removeAll()
        addToRecent(currentPath)
        currentPath = url
        selectedItem = nil
        selectedItems.removeAll()
        searchText = ""
        loadItems()
    }

    func goBack() {
        guard let previous = pathHistory.popLast() else { return }
        navigationDirection = .backward
        forwardHistory.append(currentPath)
        currentPath = previous
        selectedItem = nil
        searchText = ""
        loadItems()
    }

    func goForward() {
        guard let next = forwardHistory.popLast() else { return }
        navigationDirection = .forward
        pathHistory.append(currentPath)
        currentPath = next
        selectedItem = nil
        searchText = ""
        loadItems()
    }

    func goUp() {
        let parent = currentPath.deletingLastPathComponent()
        navigateTo(parent)
    }

    func goHome() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        if currentPath != home {
            navigateTo(home)
        }
    }

    func selectNext() {
        let list = filteredItems
        guard !list.isEmpty else { return }
        if let current = selectedItem, let idx = list.firstIndex(of: current) {
            let next = min(idx + 1, list.count - 1)
            selectedItem = list[next]
        } else {
            selectedItem = list.first
        }
    }

    func selectPrevious() {
        let list = filteredItems
        guard !list.isEmpty else { return }
        if let current = selectedItem, let idx = list.firstIndex(of: current) {
            let prev = max(idx - 1, 0)
            selectedItem = list[prev]
        } else {
            selectedItem = list.last
        }
    }

    func openSelected() {
        guard let item = selectedItem else { return }
        if item.isDirectory {
            navigateTo(item.url)
        } else {
            openFile(item.url)
        }
    }

    func openInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func openFile(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    // MARK: - File Operations

    func moveItem(_ sourceURL: URL, to destinationFolder: URL) {
        guard fileOps.move(sourceURL, to: destinationFolder) != nil else {
            errorMessage = "移動できません"
            return
        }
        loadItems()
    }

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

    func trashSelected() {
        guard let item = selectedItem else { return }
        moveItemsToTrash([item.url])
    }

    func duplicateItem(_ url: URL) {
        guard fileOps.duplicate(url) != nil else {
            errorMessage = "複製できません"
            return
        }
        loadItems()
    }

    func startRename() {
        guard let item = selectedItem else { return }
        renamingItem = item
        // 拡張子を除いた名前を初期値にする
        if item.isDirectory {
            renameText = item.name
        } else {
            let ext = item.url.pathExtension
            renameText = ext.isEmpty ? item.name : String(item.name.dropLast(ext.count + 1))
        }
    }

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

    func cancelRename() {
        renamingItem = nil
    }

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

    func createAlias(for url: URL) {
        guard fileOps.createAlias(for: url, in: currentPath) != nil else {
            errorMessage = "エイリアスを作成できません"
            return
        }
        loadItems()
    }

    func getInfo(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
        let script = """
        tell application "Finder"
            activate
            open information window of (POSIX file "\(url.path)" as alias)
        end tell
        """
        if let appleScript = NSAppleScript(source: script) {
            var error: NSDictionary?
            appleScript.executeAndReturnError(&error)
        }
    }

    func openTerminalAt(_ url: URL) {
        let path = url.path
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "tell application \"Terminal\"\nactivate\ndo script \"cd \\\"" + path + "\\\"\"\nend tell"
        if let appleScript = NSAppleScript(source: script) {
            var error: NSDictionary?
            appleScript.executeAndReturnError(&error)
            if error != nil {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                process.arguments = ["-a", "Terminal", url.path]
                try? process.run()
            }
        }
    }

    func openInCursor(_ url: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-a", "Cursor", url.path]
        try? process.run()
    }

    func openTerminalHere() {
        let path = currentPath.path
        let escaped = path
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "tell application \"Terminal\"\nactivate\ndo script \"cd \\\"" + escaped + "\\\"\"\nend tell"
        if let appleScript = NSAppleScript(source: script) {
            var error: NSDictionary?
            appleScript.executeAndReturnError(&error)
            if let error {
                // AppleScript失敗時はopen -aでフォールバック
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                process.arguments = ["-a", "Terminal", currentPath.path]
                try? process.run()
            }
        }
    }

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

    // MARK: - Multi-selection

    func toggleSelection(_ item: FileItem) {
        if selectedItems.contains(item.url) {
            selectedItems.remove(item.url)
        } else {
            selectedItems.insert(item.url)
        }
        selectedItem = item
    }

    func extendSelection(to item: FileItem) {
        let list = filteredItems
        guard let targetIdx = list.firstIndex(of: item) else { return }
        let anchorIdx: Int
        if let current = selectedItem, let idx = list.firstIndex(of: current) {
            anchorIdx = idx
        } else {
            anchorIdx = 0
        }
        let range = min(anchorIdx, targetIdx)...max(anchorIdx, targetIdx)
        selectedItems = Set(range.map { list[$0].url })
        selectedItem = item
    }

    func trashSelectedItems() {
        if !selectedItems.isEmpty {
            moveItemsToTrash(Array(selectedItems))
            selectedItems.removeAll()
        } else {
            trashSelected()
        }
    }

    // MARK: - Pinned Folders

    func isPinned(_ url: URL) -> Bool {
        pinnedFolders.contains(url)
    }

    func togglePin(_ url: URL) {
        if let idx = pinnedFolders.firstIndex(of: url) {
            pinnedFolders.remove(at: idx)
        } else {
            pinnedFolders.append(url)
        }
        savePinnedFolders()
    }

    func movePinnedFolder(from source: IndexSet, to destination: Int) {
        pinnedFolders.move(fromOffsets: source, toOffset: destination)
        savePinnedFolders()
    }

    private func savePinnedFolders() {
        UserDefaults.standard.set(pinnedFolders.map(\.path), forKey: Self.pinnedFoldersKey)
    }

    // MARK: - Recent Folders

    private func addToRecent(_ url: URL) {
        recentFolders.removeAll { $0 == url }
        recentFolders.insert(url, at: 0)
        if recentFolders.count > 5 {
            recentFolders = Array(recentFolders.prefix(5))
        }
    }

    // MARK: - Clipboard

    func copySelectedFiles() {
        var urls: [URL] = []
        if !selectedItems.isEmpty {
            urls = Array(selectedItems)
        } else if let item = selectedItem {
            urls = [item.url]
        }
        guard !urls.isEmpty else { return }
        clipboardURLs = urls
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects(urls as [NSURL])
    }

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

    // MARK: - Clipboard History

    private var clipboardChangeCount = 0
    private var clipboardTimer: Timer?

    func startClipboardMonitoring() {
        clipboardChangeCount = NSPasteboard.general.changeCount
        clipboardTimer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.checkClipboard()
            }
        }
    }

    private func checkClipboard() {
        let pb = NSPasteboard.general

        guard pb.changeCount != clipboardChangeCount else { return }
        clipboardChangeCount = pb.changeCount

        let types = pb.types ?? []

        // 1. ファイルコピー — 複数の形式に対応
        let fileURLs = detectFileURLs(from: pb, types: types)
        if !fileURLs.isEmpty {
            if fileURLs.count == 1 {
                let entry = ClipboardEntry(content: fileURLs[0].lastPathComponent, type: .files, date: Date(), fileURLs: fileURLs)
                addClipboardEntry(entry)
            } else {
                let names = fileURLs.map(\.lastPathComponent).joined(separator: ", ")
                let entry = ClipboardEntry(content: names, type: .files, date: Date(), fileURLs: fileURLs)
                addClipboardEntry(entry)
            }
            return
        }

        // 2. 画像コピー（スクショ、デザインツール等）— テキストが無い場合のみ画像として扱う
        if !types.contains(.string),
           let imgData = pb.data(forType: .tiff) ?? pb.data(forType: .png) {
            let thumbData: Data?
            if let img = NSImage(data: imgData) {
                let thumbSize = NSSize(width: 64, height: 64)
                let thumb = NSImage(size: thumbSize)
                thumb.lockFocus()
                img.draw(in: NSRect(origin: .zero, size: thumbSize),
                         from: NSRect(origin: .zero, size: img.size),
                         operation: .copy, fraction: 1.0)
                thumb.unlockFocus()
                thumbData = thumb.tiffRepresentation
            } else {
                thumbData = nil
            }
            let sizeStr = ByteCountFormatter.string(fromByteCount: Int64(imgData.count), countStyle: .file)
            let entry = ClipboardEntry(content: "画像 (\(sizeStr))", type: .image, date: Date(), imageData: thumbData)
            addClipboardEntry(entry)
            return
        }

        // 3. テキスト（常にテキストとして記録）
        if let text = pb.string(forType: .string), !text.isEmpty {
            let entry = ClipboardEntry(content: text, type: .text, date: Date())
            addClipboardEntry(entry)
        }
    }

    private func detectFileURLs(from pb: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> [URL] {
        // 1. NSFilenamesPboardType (Finder)
        let filenamesType = NSPasteboard.PasteboardType("NSFilenamesPboardType")
        if types.contains(filenamesType),
           let filenames = pb.propertyList(forType: filenamesType) as? [String] {
            let urls = filenames.map { URL(fileURLWithPath: $0) }
                .filter { FileManager.default.fileExists(atPath: $0.path) }
            if !urls.isEmpty { return urls }
        }

        // 2. public.file-url / .fileURL
        if types.contains(.fileURL),
           let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            let existing = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
            if !existing.isEmpty { return existing }
        }

        // 3. code/file-list (Cursor/VS Code) — file:// URL形式
        let codeFileList = NSPasteboard.PasteboardType("code/file-list")
        if types.contains(codeFileList),
           let data = pb.data(forType: codeFileList),
           let text = String(data: data, encoding: .utf8) {
            let lines = text.components(separatedBy: "\n").filter { !$0.isEmpty }
            let urls = lines.compactMap { line -> URL? in
                // file:///... 形式
                if line.hasPrefix("file://"), let url = URL(string: line), url.isFileURL {
                    return url
                }
                // /Users/... 形式
                if line.hasPrefix("/") {
                    return URL(fileURLWithPath: line)
                }
                return nil
            }.filter { FileManager.default.fileExists(atPath: $0.path) }
            if !urls.isEmpty { return urls }
        }

        // 4. dyn.* タイプで中身がファイルパスっぽいか試す
        for type in types where type.rawValue.hasPrefix("dyn.") {
            if let data = pb.data(forType: type),
               let text = String(data: data, encoding: .utf8) {
                let paths = text.components(separatedBy: "\n").filter { !$0.isEmpty }
                let urls = paths.map { URL(fileURLWithPath: $0) }
                    .filter { FileManager.default.fileExists(atPath: $0.path) }
                if !urls.isEmpty { return urls }
            }
        }

        return []
    }

    private func looksLikePath(_ text: String) -> Bool {
        if text.contains("\n") { return false }
        let expanded = NSString(string: text).expandingTildeInPath
        if expanded.hasPrefix("/") && FileManager.default.fileExists(atPath: expanded) {
            return true
        }
        return false
    }

    private func addClipboardEntry(_ entry: ClipboardEntry) {
        // ピン留めは除外して重複チェック
        clipboardHistory.removeAll { !$0.isPinned && $0.content == entry.content }
        // ピン留めの後に挿入
        let insertIndex = clipboardHistory.firstIndex(where: { !$0.isPinned }) ?? clipboardHistory.count
        clipboardHistory.insert(entry, at: insertIndex)
        // ピン以外が50件を超えたら削除
        let unpinned = clipboardHistory.filter { !$0.isPinned }
        if unpinned.count > 50 {
            if let last = unpinned.last {
                clipboardHistory.removeAll { $0.id == last.id }
            }
        }
    }

    func copyFromHistory(_ entry: ClipboardEntry) {
        let pb = NSPasteboard.general
        pb.clearContents()
        switch entry.type {
        case .files:
            let paths = entry.fileURLs.map(\.path)
            pb.setPropertyList(paths, forType: NSPasteboard.PasteboardType("NSFilenamesPboardType"))
        case .image:
            if let data = entry.imageData {
                pb.setData(data, forType: .tiff)
            }
        case .text, .filePath:
            pb.setString(entry.content, forType: .string)
        }
        clipboardChangeCount = pb.changeCount
    }

    func togglePinEntry(_ entry: ClipboardEntry) {
        guard let idx = clipboardHistory.firstIndex(where: { $0.id == entry.id }) else { return }
        let old = clipboardHistory[idx]
        let updated = ClipboardEntry(
            content: old.content, type: old.type, date: old.date,
            isPinned: !old.isPinned, imageData: old.imageData, fileURLs: old.fileURLs
        )
        clipboardHistory.remove(at: idx)
        if updated.isPinned {
            // ピン留めは先頭に
            clipboardHistory.insert(updated, at: 0)
        } else {
            let insertIndex = clipboardHistory.firstIndex(where: { !$0.isPinned }) ?? clipboardHistory.count
            clipboardHistory.insert(updated, at: insertIndex)
        }
    }

    func removeClipboardEntry(_ entry: ClipboardEntry) {
        clipboardHistory.removeAll { $0.id == entry.id }
    }

    func clearClipboardHistory() {
        clipboardHistory.removeAll { !$0.isPinned }
    }

    func navigateToEntry(_ entry: ClipboardEntry) {
        if let url = entry.fileURL {
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
            if isDir.boolValue {
                navigateTo(url)
            } else {
                navigateTo(url.deletingLastPathComponent())
            }
        }
    }

    func searchClipboardHistory(_ query: String) -> [ClipboardEntry] {
        if query.isEmpty { return clipboardHistory }
        return clipboardHistory.filter {
            $0.content.localizedCaseInsensitiveContains(query) ||
            $0.preview.localizedCaseInsensitiveContains(query)
        }
    }

    // MARK: - Stage (一時格納)

    func stageSelected() {
        if !selectedItems.isEmpty {
            for url in selectedItems where !stagedFiles.contains(url) {
                stagedFiles.append(url)
            }
        } else if let item = selectedItem, !stagedFiles.contains(item.url) {
            stagedFiles.append(item.url)
        }
        showStage = true
    }

    func stageFile(_ url: URL) {
        guard !stagedFiles.contains(url) else { return }
        stagedFiles.append(url)
        showStage = true
    }

    func unstageFile(_ url: URL) {
        stagedFiles.removeAll { $0 == url }
        if stagedFiles.isEmpty { showStage = false }
    }

    func clearStage() {
        stagedFiles.removeAll()
        showStage = false
    }

    func pasteStageHere() {
        guard !stagedFiles.isEmpty else { return }
        copyItemsHere(stagedFiles)
        clearStage()
    }

    func moveStageHere() {
        guard !stagedFiles.isEmpty else { return }
        let fm = FileManager.default
        for url in stagedFiles {
            let dest = currentPath.appending(path: url.lastPathComponent)
            if url.deletingLastPathComponent() == currentPath { continue }
            do {
                try fm.moveItem(at: url, to: dest)
            } catch {
                errorMessage = "移動できません: \(error.localizedDescription)"
                break
            }
        }
        clearStage()
        loadItems()
    }

    // MARK: - Quick Open

    func performQuickOpen() {
        let path = quickOpenText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return }
        let expanded = NSString(string: path).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded)
        if FileManager.default.fileExists(atPath: url.path) {
            var isDir: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
            if isDir.boolValue {
                navigateTo(url)
            } else {
                navigateTo(url.deletingLastPathComponent())
            }
        }
        showQuickOpen = false
        quickOpenText = ""
    }

    // MARK: - Custom Apps

    private static let customAppsKey = "customApps"

    private func loadCustomApps() {
        guard let saved = UserDefaults.standard.array(forKey: Self.customAppsKey) as? [[String: String]] else {
            customApps = defaultCustomApps()
            return
        }
        customApps = saved.compactMap { dict in
            guard let name = dict["name"], let bundleId = dict["bundleId"] else { return nil }
            return CustomApp(name: name, bundleId: bundleId)
        }
        if customApps.isEmpty { customApps = defaultCustomApps() }
    }

    private func defaultCustomApps() -> [CustomApp] {
        var apps: [CustomApp] = []
        // 検出できるアプリだけ追加
        let candidates: [(String, String)] = [
            ("Cursor", "com.todesktop.230313mzl4w4u92"),
            ("VS Code", "com.microsoft.VSCode"),
            ("Terminal", "com.apple.Terminal"),
        ]
        for (name, bundleId) in candidates {
            if NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId) != nil {
                apps.append(CustomApp(name: name, bundleId: bundleId))
            }
        }
        return apps
    }

    func saveCustomApps() {
        let data = customApps.map { ["name": $0.name, "bundleId": $0.bundleId] }
        UserDefaults.standard.set(data, forKey: Self.customAppsKey)
    }

    func addCustomApp(name: String, bundleId: String) {
        guard !customApps.contains(where: { $0.bundleId == bundleId }) else { return }
        customApps.append(CustomApp(name: name, bundleId: bundleId))
        saveCustomApps()
    }

    func removeCustomApp(_ app: CustomApp) {
        customApps.removeAll { $0.id == app.id }
        saveCustomApps()
    }

    func openWith(_ app: CustomApp, url: URL) {
        if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.bundleId) {
            NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    // MARK: - Shell Commands

    func runShellCommand(_ command: String, on urls: [URL]) {
        let paths = urls.map { $0.path }
        let joined = paths.map { "\"\($0)\"" }.joined(separator: " ")
        let fullCommand = command.replacingOccurrences(of: "{}", with: joined)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-c", "cd \"\(currentPath.path)\" && \(fullCommand)"]
        try? process.run()
        // リロードして結果を反映
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.loadItems()
        }
    }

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

    func compressSelected() {
        var urls: [URL] = []
        if !selectedItems.isEmpty {
            urls = Array(selectedItems)
        } else if let item = selectedItem {
            urls = [item.url]
        }
        guard !urls.isEmpty else { return }
        let names = urls.map { "\"\($0.lastPathComponent)\"" }.joined(separator: " ")
        let archiveName = urls.count == 1 ? urls[0].deletingPathExtension().lastPathComponent + ".zip" : "Archive.zip"
        runShellCommand("zip -r \"\(archiveName)\" \(names)", on: [])
    }

    // MARK: - Quick Look

    func quickLookSelected() {
        guard let item = selectedItem else { return }
        let url = item.url as NSURL
        let urls = [url] as [QLPreviewItem]
        let panel = QLPreviewPanel.shared()!
        QuickLookCoordinator.shared.items = urls
        panel.dataSource = QuickLookCoordinator.shared
        if panel.isVisible {
            panel.reloadData()
        } else {
            panel.makeKeyAndOrderFront(nil)
        }
    }
}

final class QuickLookCoordinator: NSObject, QLPreviewPanelDataSource {
    static let shared = QuickLookCoordinator()
    var items: [QLPreviewItem] = []

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        items.count
    }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        items[index]
    }
}
