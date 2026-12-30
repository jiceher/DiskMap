import SwiftUI

struct Segment {
    let node: Node?
    let start: Double
    let end: Double
    let ring: Int
    let color: Color
}

struct SunburstLayout {
    static let rings = 5
    static let centerRatio = 0.26
    private static let minimumAngle = 0.012

    let segments: [Segment]
    let colors: [ObjectIdentifier: Color]

    init(root: Node) {
        var segments: [Segment] = []
        var colors: [ObjectIdentifier: Color] = [:]

        func place(_ parent: Node, from start: Double, to end: Double, ring: Int) {
            guard ring < Self.rings, parent.size > 0 else { return }
            var angle = start
            for child in parent.children {
                let sweep = (end - start) * Double(child.size) / Double(parent.size)
                // Children are sorted by size, so everything after this one is too thin to draw as well.
                if sweep < Self.minimumAngle {
                    if end - angle >= Self.minimumAngle {
                        segments.append(Segment(node: nil, start: angle, end: end, ring: ring, color: Self.gray(ring)))
                    }
                    return
                }
                let color = child.isReal ? Self.color(at: angle + sweep / 2, ring: ring) : Self.gray(ring)
                segments.append(Segment(node: child, start: angle, end: angle + sweep, ring: ring, color: color))
                colors[ObjectIdentifier(child)] = color
                place(child, from: angle, to: angle + sweep, ring: ring + 1)
                angle += sweep
            }
        }
        place(root, from: 0, to: 2 * .pi, ring: 0)
        self.segments = segments
        self.colors = colors
    }

    private static func color(at angle: Double, ring: Int) -> Color {
        Color(hue: angle / (2 * .pi), saturation: 0.72 - Double(ring) * 0.08, brightness: 0.92 - Double(ring) * 0.05)
    }

    private static func gray(_ ring: Int) -> Color { Color(white: 0.55 - Double(ring) * 0.04) }

    static func radii(ring: Int, outer: Double) -> (inner: Double, outer: Double) {
        let center = outer * centerRatio
        let width = (outer - center) / Double(rings)
        return (center + Double(ring) * width, center + Double(ring + 1) * width)
    }

    enum Hit { case center, segment(Node), nothing }

    func hit(_ point: CGPoint, in size: CGSize) -> Hit {
        let outer = min(size.width, size.height) / 2
        let x = point.x - size.width / 2, y = point.y - size.height / 2
        let distance = hypot(x, y)
        if distance < outer * Self.centerRatio { return .center }
        guard distance < outer else { return .nothing }
        // Zero is at the top, angles grow clockwise.
        var angle = atan2(y, x) + .pi / 2
        if angle < 0 { angle += 2 * .pi }
        let ring = Int((distance - outer * Self.centerRatio) / (outer * (1 - Self.centerRatio) / Double(Self.rings)))
        let match = segments.first { $0.ring == ring && $0.start <= angle && angle < $0.end }
        return match?.node.map(Hit.segment) ?? .nothing
    }
}

struct SunburstView: View {
    @ObservedObject var model: Model
    let root: Node
    let layout: SunburstLayout

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack {
                Canvas { context, size in
                    let outer = min(size.width, size.height) / 2
                    let center = CGPoint(x: size.width / 2, y: size.height / 2)
                    for segment in layout.segments {
                        let radii = SunburstLayout.radii(ring: segment.ring, outer: outer)
                        var path = Path()
                        let start = Angle(radians: segment.start - .pi / 2), end = Angle(radians: segment.end - .pi / 2)
                        path.addArc(center: center, radius: radii.outer, startAngle: start, endAngle: end, clockwise: false)
                        path.addArc(center: center, radius: radii.inner, startAngle: end, endAngle: start, clockwise: true)
                        path.closeSubpath()
                        context.fill(path, with: .color(segment.color))
                        if let node = segment.node, node === model.hovered {
                            context.fill(path, with: .color(.white.opacity(0.35)))
                        }
                        context.stroke(path, with: .color(Color(nsColor: .windowBackgroundColor)), lineWidth: 1)
                    }
                }
                VStack(spacing: 3) {
                    if root.parent != nil { Image(systemName: "chevron.up").foregroundStyle(.secondary) }
                    Text(formatBytes(root.size)).font(.title2.bold().monospacedDigit())
                    Text(root.name).font(.callout).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.center)
                }
                .frame(width: min(size.width, size.height) * SunburstLayout.centerRatio * 0.85)
                .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                var target: Node?
                if case .active(let point) = phase, case .segment(let node) = layout.hit(point, in: size) { target = node }
                if case .ended = phase { return }
                if model.hovered !== target { model.hovered = target }
            }
            .gesture(SpatialTapGesture().onEnded { tap in
                switch layout.hit(tap.location, in: size) {
                case .center: model.goUp()
                case .segment(let node): model.open(node)
                case .nothing: break
                }
            })
            .contextMenu { if let node = model.hovered { NodeMenu(model: model, node: node) } }
        }
        .accessibilityLabel("Disk usage chart for \(root.name)")
    }
}
