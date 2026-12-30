import AppKit
import SwiftUI

@MainActor
final class Model: ObservableObject {
    enum Phase { case start, scanning, done }

    @Published var phase = Phase.start
    @Published var volumes = Volume.all()
    @Published var progress = Scanner.Progress()
    @Published var current: Node?
    @Published var hovered: Node?
    @Published var message: String?
    @Published var pendingTrash: Node?
    @Published var hasFullDiskAccess = Model.checkFullDiskAccess()

    private(set) var expectedBytes: Int64 = 0
    private var root: Node?
    private var rootPath = ""
    private var rootTitle = ""
    private var scanner: Scanner?

    // MARK: Scanning

    func refresh() {
        volumes = Volume.all()
        hasFullDiskAccess = Self.checkFullDiskAccess()
    }

    func scan(_ volume: Volume) {
        expectedBytes = Volume.usedByVolume(at: volume.isStartup ? Volume.startupDataPath : volume.path) ?? volume.used
        start(path: volume.path, title: volume.name)
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Scan"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        expectedBytes = 0
        start(path: url.path, title: url.lastPathComponent)
    }

    func rescan() { start(path: rootPath, title: rootTitle) }

    func cancel() { scanner?.cancel() }

    func showStart() {
        refresh()
        phase = .start
        current = nil
        hovered = nil
        root = nil
    }

    private func start(path: String, title: String) {
        let scanner = Scanner()
        self.scanner = scanner
        rootPath = path
        rootTitle = title
        message = nil
        hovered = nil
        current = nil
        root = nil
        progress = Scanner.Progress()
        phase = .scanning

        Task {
            let timer = Task {
                while !Task.isCancelled {
                    progress = scanner.progress
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
            let result = await Task.detached(priority: .userInitiated) { SendableNode(node: scanner.scan(path: path, title: title)) }.value.node
            timer.cancel()
            progress = scanner.progress
            guard let result else { return showStart() }
            root = result
            current = result
            phase = .done
        }
    }

    private static func checkFullDiskAccess() -> Bool {
        // This file is readable only with Full Disk Access.
        let descriptor = Darwin.open(NSHomeDirectory() + "/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY)
        guard descriptor >= 0 else { return false }
        close(descriptor)
        return true
    }

    func openFullDiskAccessSettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
    }

    // MARK: Navigation

    func open(_ node: Node) {
        guard node.kind == .folder, !node.children.isEmpty else { return }
        hovered = nil
        current = node
    }

    func goUp() {
        guard let parent = current?.parent else { return }
        hovered = nil
        current = parent
    }

    // MARK: Files

    func path(of node: Node) -> String {
        let base = rootPath == "/" ? Volume.startupDataPath : rootPath
        let names = node.ancestors.dropFirst().map(\.name)
        let full = ([base] + names).joined(separator: "/")
        guard rootPath == "/", !names.isEmpty else { return full }
        // Prefer /Users/... over /System/Volumes/Data/Users/... when both are the same item.
        let short = "/" + names.joined(separator: "/")
        var a = stat(), b = stat()
        return lstat(full, &a) == 0 && lstat(short, &b) == 0 && a.st_ino == b.st_ino && a.st_dev == b.st_dev ? short : full
    }

    func reveal(_ node: Node) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path(of: node))])
    }

    func canTrash(_ node: Node) -> Bool {
        guard node.isReal, node.parent != nil else { return false }
        return TrashPolicy.allows(path(of: node))
    }

    func trash(_ node: Node) {
        let path = path(of: node)
        guard canTrash(node) else { return }
        do {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
            node.removeFromTree()
            hovered = nil
            message = "“\(node.name)” is in the Trash. Empty the Trash to free \(formatBytes(node.size))."
            objectWillChange.send()
        } catch {
            message = "Could not move “\(node.name)” to the Trash: \(error.localizedDescription)"
        }
    }
}

private struct SendableNode: @unchecked Sendable { let node: Node? }

enum TrashPolicy {
    private static let standardFolders: Set = [
        "Applications", "Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "Pictures", "Public",
    ]
    private static let protectedLibraryFolders: Set = ["Keychains", "Preferences"]

    static func allows(_ path: String, home: String = NSHomeDirectory()) -> Bool {
        let parts = path.split(separator: "/").map(String.init)
        guard !parts.contains(".Trash"), !parts.contains(".Trashes") else { return false }

        if path.hasPrefix(home + "/") {
            let inside = Array(parts.dropFirst(home.split(separator: "/").count))
            if inside.count == 1 { return !standardFolders.contains(inside[0]) }
            guard inside[0] == "Library" else { return true }
            return inside.count > 2 && !protectedLibraryFolders.contains(inside[1])
        }
        if parts.first == "Applications" { return parts.count == 2 }
        if parts.first == "Volumes" {
            return parts.count > 2 && !parts.contains("Backups.backupdb") && !parts[2].hasSuffix(".backup")
                && !parts[2].hasSuffix(".previous") && !parts[2].hasPrefix(".")
        }
        return false
    }

    static func isSynced(_ path: String) -> Bool {
        path.contains("/Library/Mobile Documents/") || path.contains("/Library/CloudStorage/")
    }
}
