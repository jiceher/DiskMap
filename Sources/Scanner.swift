import Darwin
import Foundation

final class Node: Identifiable {
    enum Kind { case folder, file, small, special }

    let name: String
    let kind: Kind
    var size: Int64
    var children: [Node] = []
    unowned(unsafe) var parent: Node?

    init(name: String, kind: Kind, size: Int64 = 0) {
        self.name = name
        self.kind = kind
        self.size = size
    }

    var isReal: Bool { kind == .folder || kind == .file }

    var ancestors: [Node] {
        var result = [self]
        while let parent = result[0].parent { result.insert(parent, at: 0) }
        return result
    }

    func add(_ child: Node) {
        child.parent = self
        children.append(child)
        size += child.size
    }

    func removeFromTree() {
        guard let parent else { return }
        parent.children.removeAll { $0 === self }
        parent.ancestors.forEach { $0.size -= size }
        self.parent = nil
    }
}

struct Volume: Identifiable {
    let name: String
    let path: String
    let isStartup: Bool
    let total: Int64
    let free: Int64

    var id: String { path }
    var used: Int64 { total - free }

    static let startupDataPath = "/System/Volumes/Data"

    static func all() -> [Volume] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsBrowsableKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: .skipHiddenVolumes) ?? []
        return urls.compactMap { url in
            let isStartup = url.path == "/"
            guard isStartup || url.path.hasPrefix("/Volumes/"),
                  url.path != "/Volumes/Recovery",
                  let values = try? url.resourceValues(forKeys: Set(keys)),
                  let space = space(at: url.path) else { return nil }
            return Volume(name: values.volumeName ?? url.lastPathComponent, path: url.path,
                          isStartup: isStartup, total: space.total, free: space.free)
        }
    }

    static func space(at path: String) -> (total: Int64, free: Int64)? {
        var info = statfs()
        guard statfs(path, &info) == 0 else { return nil }
        let block = Int64(info.f_bsize)
        return (Int64(info.f_blocks) * block, Int64(info.f_bavail) * block)
    }

    /// Space used by this volume alone; `statfs` reports the whole APFS container.
    static func usedByVolume(at path: String) -> Int64? {
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.volattr = attrgroup_t(0x8000_0000) | attrgroup_t(0x0080_0000) // ATTR_VOL_INFO | ATTR_VOL_SPACEUSED
        var buffer = [UInt8](repeating: 0, count: 64)
        guard getattrlist(path, &request, &buffer, buffer.count, 0) == 0 else { return nil }
        return buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: Int64.self) }
    }
}

final class Scanner: @unchecked Sendable {
    struct Progress {
        var items = 0
        var bytes: Int64 = 0
        var folder = ""
        var unreadable: [String] = []
    }

    private struct FileID: Hashable { let device: dev_t, inode: ino_t }

    private static let minimumNodeSize: Int64 = 1_000_000
    private static let parallelDepth = 5

    private let lock = NSLock()
    private var state = Progress()
    private var cancelled = false
    private var hardLinks = Set<FileID>()
    private var device: dev_t = 0

    var progress: Progress { lock.withLock { state } }
    func cancel() { lock.withLock { cancelled = true } }

    static func prepareProcess() {
        var limit = rlimit()
        getrlimit(RLIMIT_NOFILE, &limit)
        limit.rlim_cur = min(limit.rlim_max, 8192)
        setrlimit(RLIMIT_NOFILE, &limit)
        // Never download iCloud files just to measure them.
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
    }

    /// Returns nil when cancelled or when the folder cannot be opened.
    func scan(path: String, title: String) -> Node? {
        let isStartup = path == "/"
        let scanPath = isStartup ? Volume.startupDataPath : path
        var info = stat()
        guard stat(scanPath, &info) == 0 else { return nil }
        device = info.st_dev

        let descriptor = open(scanPath, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let root = scanFolder(descriptor, name: title, path: scanPath, depth: 0)
        guard !lock.withLock({ cancelled }) else { return nil }

        var parentInfo = stat()
        let isVolume = isStartup || (stat(scanPath + "/..", &parentInfo) == 0 && parentInfo.st_dev != info.st_dev)
        if isVolume, let volumeUsed = Volume.usedByVolume(at: scanPath) {
            let hidden = volumeUsed - root.size
            if hidden > Self.minimumNodeSize {
                root.add(Node(name: "Hidden space (snapshots, protected files)", kind: .special, size: hidden))
            }
            if isStartup, let space = Volume.space(at: scanPath) {
                let system = space.total - space.free - volumeUsed
                if system > 0 { root.add(Node(name: "macOS and system volumes", kind: .special, size: system)) }
            }
            root.children.sort { $0.size > $1.size }
        }
        return root
    }

    private func scanFolder(_ descriptor: Int32, name: String, path: String, depth: Int) -> Node {
        let node = Node(name: name, kind: .folder)
        guard let stream = fdopendir(descriptor) else {
            close(descriptor)
            return node
        }
        defer { closedir(stream) }

        var folders: [String] = []
        var smallSize: Int64 = 0
        var smallCount = 0
        var items = 0

        while let entry = readdir(stream) {
            let entryName = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if entryName == "." || entryName == ".." { continue }
            var info = stat()
            guard fstatat(descriptor, entryName, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_dev == device else { continue }
            items += 1
            if info.st_mode & S_IFMT == S_IFDIR {
                if info.st_flags & UInt32(SF_DATALESS) == 0 { folders.append(entryName) }
                continue
            }
            if info.st_nlink > 1, !lock.withLock({ hardLinks.insert(FileID(device: info.st_dev, inode: info.st_ino)).inserted }) {
                continue
            }
            let size = Int64(info.st_blocks) * 512
            if size >= Self.minimumNodeSize {
                node.add(Node(name: entryName, kind: .file, size: size))
            } else {
                smallSize += size
                smallCount += 1
            }
        }

        let stop = lock.withLock {
            state.items += items
            state.bytes += node.size + smallSize
            state.folder = path
            return cancelled
        }
        if stop { return node }

        var results = [Node?](repeating: nil, count: folders.count)
        results.withUnsafeMutableBufferPointer { buffer in
            let output = UncheckedBuffer(pointer: buffer)
            let visit = { (index: Int) in
                output.pointer[index] = self.scanChild(folders[index], in: descriptor, parentPath: path, depth: depth + 1)
            }
            if depth < Self.parallelDepth, folders.count > 1 {
                DispatchQueue.concurrentPerform(iterations: folders.count, execute: visit)
            } else {
                folders.indices.forEach(visit)
            }
        }

        for child in results.compactMap({ $0 }) {
            if child.size >= Self.minimumNodeSize {
                node.add(child)
            } else {
                smallSize += child.size
                smallCount += 1
            }
        }
        if smallSize > 0 {
            node.add(Node(name: "\(smallCount.formatted()) small items", kind: .small, size: smallSize))
        }
        node.children.sort { $0.size > $1.size }
        return node
    }

    private func scanChild(_ name: String, in parent: Int32, parentPath: String, depth: Int) -> Node? {
        let path = parentPath + "/" + name
        let descriptor = openat(parent, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else {
            lock.withLock { state.unreadable.append(path) }
            return nil
        }
        return scanFolder(descriptor, name: name, path: path, depth: depth)
    }
}

/// Each index is written by exactly one iteration, so concurrent writes never overlap.
private struct UncheckedBuffer: @unchecked Sendable {
    let pointer: UnsafeMutableBufferPointer<Node?>
}

func formatBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}
