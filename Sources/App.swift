import SwiftUI

@main
enum Main {
    static func main() {
        Scanner.prepareProcess()
        let arguments = CommandLine.arguments
        if arguments.count >= 3, arguments[1] == "--scan" {
            CommandLineTool.scan(arguments[2], depth: arguments.count > 3 ? Int(arguments[3]) ?? 2 : 2)
        } else if arguments.count == 3, arguments[1] == "--icon" {
            MainActor.assumeIsolated { CommandLineTool.writeIcon(to: arguments[2]) }
        } else {
            DiskMapApp.main()
        }
    }
}

struct DiskMapApp: App {
    @StateObject private var model = Model()

    var body: some Scene {
        Window("DiskMap", id: "main") {
            ContentView(model: model).frame(minWidth: 860, minHeight: 560)
        }
        .defaultSize(width: 1100, height: 720)
    }
}

struct ContentView: View {
    @ObservedObject var model: Model

    var body: some View {
        Group {
            switch model.phase {
            case .start: StartView(model: model)
            case .scanning: ScanningView(model: model)
            case .done: if let current = model.current { ResultView(model: model, current: current) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.refresh() }
    }
}

struct StartView: View {
    @ObservedObject var model: Model

    var body: some View {
        VStack(spacing: 16) {
            Text("What do you want to scan?").font(.title.bold())
            if !model.hasFullDiskAccess { AccessBanner(model: model) }
            ForEach(model.volumes) { volume in
                HStack(spacing: 14) {
                    Image(systemName: volume.isStartup ? "internaldrive" : "externaldrive").font(.title)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(volume.name).font(.headline)
                        ProgressView(value: Double(volume.used), total: Double(max(volume.total, 1)))
                            .tint(Double(volume.used) > Double(volume.total) * 0.9 ? .red : .accentColor)
                        Text("\(formatBytes(volume.free)) free of \(formatBytes(volume.total))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Button("Scan") { model.scan(volume) }.accessibilityLabel("Scan \(volume.name)")
                }
                .padding(12)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
            }
            Button("Choose a Folder…") { model.chooseFolder() }
        }
        .frame(maxWidth: 520)
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct AccessBanner: View {
    @ObservedObject var model: Model

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.fill").foregroundStyle(.orange)
            Text("Without Full Disk Access, some folders are counted as hidden space, and macOS may ask for permission several times.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            Button("Open Settings") { model.openFullDiskAccessSettings() }
        }
        .padding(12)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct ScanningView: View {
    @ObservedObject var model: Model

    var body: some View {
        VStack(spacing: 14) {
            if model.expectedBytes > 0 {
                ProgressView(value: min(Double(model.progress.bytes) / Double(model.expectedBytes), 1))
            } else {
                ProgressView().controlSize(.large)
            }
            Text("\(formatBytes(model.progress.bytes)) in \(model.progress.items) items").font(.title3.monospacedDigit())
            Text(model.progress.folder).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            Button("Cancel") { model.cancel() }.keyboardShortcut(.cancelAction)
        }
        .frame(maxWidth: 460)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct ResultView: View {
    @ObservedObject var model: Model
    let current: Node

    var body: some View {
        let layout = SunburstLayout(root: current)
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                SunburstView(model: model, root: current, layout: layout).padding(20)
                Divider()
                NodeList(model: model, current: current, colors: layout.colors).frame(width: 360)
            }
            Divider()
            footer
        }
        .alert("Move to Trash?", isPresented: Binding(get: { model.pendingTrash != nil }, set: { if !$0 { model.pendingTrash = nil } }),
               presenting: model.pendingTrash) { node in
            Button("Move to Trash", role: .destructive) { model.trash(node) }
            Button("Cancel", role: .cancel) {}
        } message: { node in
            let path = model.path(of: node)
            Text("\(path)\n\(formatBytes(node.size))"
                 + (TrashPolicy.isSynced(path) ? "\n\nThis item is synced: it will also be removed from your other devices." : ""))
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Button { model.showStart() } label: { Image(systemName: "house") }.help("Choose another disk").accessibilityLabel("Home")
            Button { model.goUp() } label: { Image(systemName: "chevron.up") }
                .disabled(current.parent == nil).keyboardShortcut(.upArrow, modifiers: .command).help("Up one level").accessibilityLabel("Up")
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(current.ancestors) { node in
                        if node.parent != nil { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary) }
                        Button(node.name) { model.open(node) }.buttonStyle(.plain).fontWeight(node === current ? .semibold : .regular)
                    }
                }
            }
            Spacer()
            Button { model.rescan() } label: { Image(systemName: "arrow.clockwise") }.help("Scan again").accessibilityLabel("Scan again")
        }
        .padding(10)
    }

    private var footer: some View {
        HStack {
            if let node = model.hovered {
                Text(node.isReal ? model.path(of: node) : node.name).lineLimit(1).truncationMode(.middle)
                Spacer()
                Text(formatBytes(node.size)).monospacedDigit()
            } else {
                Text(model.message ?? "Click a folder to open it, the center to go back. Right-click for actions.")
                Spacer()
                if !model.progress.unreadable.isEmpty { Text("\(model.progress.unreadable.count) folders could not be read") }
            }
        }
        .font(.callout).foregroundStyle(.secondary)
        .padding(.horizontal, 12).padding(.vertical, 8)
    }
}

struct NodeList: View {
    @ObservedObject var model: Model
    let current: Node
    let colors: [ObjectIdentifier: Color]

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(current.children) { node in row(node) }
            }
            .padding(6)
        }
        .id(ObjectIdentifier(current))
    }

    private func row(_ node: Node) -> some View {
        HStack(spacing: 8) {
            Circle().fill(colors[ObjectIdentifier(node)] ?? .gray).frame(width: 10, height: 10)
            Image(systemName: icon(node)).foregroundStyle(.secondary).frame(width: 18)
            Text(node.name).lineLimit(1).truncationMode(.middle)
            Spacer()
            Text(formatBytes(node.size)).monospacedDigit().foregroundStyle(.secondary)
            Image(systemName: "chevron.right").font(.caption2).opacity(node.kind == .folder ? 0.5 : 0)
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background(node === model.hovered ? AnyShapeStyle(.selection.opacity(0.35)) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onHover { if $0 { model.hovered = node } }
        .onTapGesture { model.open(node) }
        .contextMenu { NodeMenu(model: model, node: node) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { model.open(node) }
    }

    private func icon(_ node: Node) -> String {
        switch node.kind {
        case .folder: node.name.hasSuffix(".app") ? "app" : "folder"
        case .file: "doc"
        case .small: "ellipsis.circle"
        case .special: "lock"
        }
    }
}

struct NodeMenu: View {
    let model: Model
    let node: Node

    var body: some View {
        if node.isReal {
            Button("Show in Finder") { model.reveal(node) }
            if model.canTrash(node) {
                Divider()
                Button("Move to Trash…", role: .destructive) { model.pendingTrash = node }
            }
        }
    }
}

enum CommandLineTool {
    static func scan(_ path: String, depth: Int) {
        let scanner = Scanner()
        let started = Date()
        guard let root = scanner.scan(path: path, title: path) else {
            print("Cannot read \(path)")
            exit(1)
        }
        func show(_ node: Node, level: Int) {
            print(String(repeating: "  ", count: level) + formatBytes(node.size) + "  " + node.name)
            if level < depth { node.children.prefix(12).forEach { show($0, level: level + 1) } }
        }
        show(root, level: 0)
        let progress = scanner.progress
        print("\(root.size) bytes, \(progress.items) items, \(progress.unreadable.count) unreadable, "
              + String(format: "%.1f s", Date().timeIntervalSince(started)))
    }

    @MainActor
    static func writeIcon(to path: String) {
        let root = Node(name: "", kind: .folder)
        for (index, share) in [34, 24, 18, 14, 10].enumerated() {
            let child = Node(name: "", kind: .folder)
            for part in [5, 3, 2].prefix(3 - index % 2) {
                let inner = Node(name: "", kind: .folder)
                (0..<(1 + (index + part) % 3)).forEach { _ in inner.add(Node(name: "", kind: .file, size: Int64(share * part))) }
                child.add(inner)
            }
            root.add(child)
        }
        let layout = SunburstLayout(root: root)
        let icon = Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size).insetBy(dx: 100, dy: 100)
            context.fill(Path(roundedRect: bounds, cornerRadius: 185), with: .color(Color(white: 0.13)))
            for segment in layout.segments where segment.ring < 3 {
                let inner = 130 + Double(segment.ring) * 78
                var path = Path()
                let start = Angle(radians: segment.start - .pi / 2), end = Angle(radians: segment.end - .pi / 2)
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                path.addArc(center: center, radius: inner + 78, startAngle: start, endAngle: end, clockwise: false)
                path.addArc(center: center, radius: inner, startAngle: end, endAngle: start, clockwise: true)
                path.closeSubpath()
                context.fill(path, with: .color(segment.color))
                context.stroke(path, with: .color(Color(white: 0.13)), lineWidth: 8)
            }
        }
        .frame(width: 1024, height: 1024)
        guard let image = ImageRenderer(content: icon).cgImage,
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { exit(1) }
        try? data.write(to: URL(fileURLWithPath: path))
    }
}
