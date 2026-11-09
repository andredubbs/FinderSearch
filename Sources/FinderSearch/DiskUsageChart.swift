import AppKit
import SwiftUI

// MARK: - Layout (pure, testable)

struct SunburstOptions: Equatable, Sendable {
    /// Maximum number of rings drawn around the centre.
    var maxRings = 6
    /// Minimum angular extent, in turns, a node needs to get its own segment.
    /// Smaller siblings are merged into one "smaller objects" segment of the
    /// exact summed size. Together with `maxRings` this bounds the segment
    /// count by `maxRings * 2 / minSpan` regardless of how many nodes exist.
    var minSpan = 0.002
}

/// Zooms the chart into the members of one "smaller objects" group: the
/// non-empty children of `parentID` whose size is below `below`. Membership
/// is implicit in the threshold, so no per-node list is ever built.
struct SunburstScope: Equatable, Sendable {
    let parentID: Int
    let below: Double
}

/// One drawn arc. Angles are in turns (0...1), starting at 12 o'clock and
/// running clockwise.
struct SunburstSegment: Equatable, Sendable {
    /// The real node this segment shows; `nil` for a "smaller objects" group.
    let nodeID: Int?
    /// Directory the segment belongs to (the layout root for ring 0).
    let parentNodeID: Int
    let ring: Int
    let start: Double
    let end: Double
    let bytes: UInt64
    /// Number of merged nodes for a group, 0 for a real node.
    let groupedCount: Int
    let isDirectory: Bool
    /// Directory at the last ring whose contents are not drawn.
    let hasDeeperContent: Bool
    /// Index into the colour palette; -1 for groups.
    let colorIndex: Int
    /// Segments of this node's children (contiguous, in the next ring).
    var childRange: Range<Int> = 0..<0
    /// For a group: members are the non-empty children of `parentNodeID`
    /// smaller than this many bytes. 0 for real nodes.
    var groupBelow: Double = 0

    var isGroup: Bool { nodeID == nil }
    var span: Double { end - start }
}

struct SunburstHighlight: Equatable {
    let segment: Int
    /// `false` when the node is only represented indirectly (grouped into
    /// "smaller objects" or hidden below the last ring).
    let isExact: Bool
}

enum SunburstHit: Equatable {
    case center
    case segment(Int)
}

/// Everything a layout depends on. A rescan always produces a new node
/// buffer, and the layout retains the old one while it is displayed, so the
/// storage address cannot be recycled for a different snapshot.
struct SunburstKey: Equatable, Sendable {
    let nodeStorage: UInt
    let focusID: Int
    let metric: DiskUsageMetric
    var scope: SunburstScope?

    init(nodes: [DiskUsageNode], focusID: Int, metric: DiskUsageMetric, scope: SunburstScope?) {
        nodeStorage = nodes.withUnsafeBufferPointer { UInt(bitPattern: $0.baseAddress) }
        self.focusID = focusID
        self.metric = metric
        self.scope = scope
    }
}

final class SunburstLayout: Sendable {
    let key: SunburstKey
    /// Node whose children form ring 0 (`scope.parentID` when zoomed into a group).
    let rootID: Int
    /// Bytes spanning the full circle: the focus total, or the group's total.
    let focusBytes: UInt64
    let segments: [SunburstSegment]
    /// Segment index range of each ring, ordered by angle.
    let ringRanges: [Range<Int>]
    let segmentByNode: [Int: Int]
    /// Group segment of each expanded directory (the root included).
    let groupByParent: [Int: Int]
    let nodes: [DiskUsageNode]

    var ringCount: Int { ringRanges.count }

    /// Name shown in the centre for the unhovered chart.
    var displayName: String {
        let name = node(rootID)?.name ?? ""
        return key.scope == nil ? name : "Smaller objects in \(name)"
    }

    private init(
        key: SunburstKey, focusBytes: UInt64, segments: [SunburstSegment], ringRanges: [Range<Int>],
        nodes: [DiskUsageNode]
    ) {
        self.key = key
        rootID = key.scope?.parentID ?? key.focusID
        self.focusBytes = focusBytes
        self.segments = segments
        self.ringRanges = ringRanges
        self.nodes = nodes
        var byNode: [Int: Int] = [:]
        var groups: [Int: Int] = [:]
        byNode.reserveCapacity(segments.count)
        for (index, segment) in segments.enumerated() {
            if let id = segment.nodeID { byNode[id] = index } else { groups[segment.parentNodeID] = index }
        }
        segmentByNode = byNode
        groupByParent = groups
    }

    func node(_ id: Int) -> DiskUsageNode? { nodes.indices.contains(id) ? nodes[id] : nil }

    static func make(
        snapshot: DiskUsageSnapshot, focusID: Int, metric: DiskUsageMetric,
        scope: SunburstScope? = nil, options: SunburstOptions = SunburstOptions()
    ) -> SunburstLayout {
        let nodes = snapshot.nodes
        let key = SunburstKey(nodes: nodes, focusID: focusID, metric: metric, scope: scope)
        let rootID = scope?.parentID ?? focusID
        guard nodes.indices.contains(focusID), nodes.indices.contains(rootID) else {
            return SunburstLayout(key: key, focusBytes: 0, segments: [], ringRanges: [], nodes: nodes)
        }
        let maxRings = max(options.maxRings, 0)
        let minSpan = max(options.minSpan, 1e-6)
        let rootUpper = scope?.below ?? Double.infinity

        /// Bytes of `child` when it takes part in an expansion: a real,
        /// non-empty node below `upper`.
        func size(of child: Int, below upper: Double) -> UInt64? {
            guard nodes.indices.contains(child) else { return nil }
            let bytes = metric.bytes(in: nodes[child])
            return bytes > 0 && Double(bytes) < upper ? bytes : nil
        }
        func members(of node: DiskUsageNode, below upper: Double) -> UInt64 {
            node.children.reduce(0) { $0 + (size(of: $1, below: upper) ?? 0) }
        }

        let focusBytes = scope == nil
            ? metric.bytes(in: nodes[rootID]) : members(of: nodes[rootID], below: rootUpper)
        var segments: [SunburstSegment] = []
        var ringRanges: [Range<Int>] = []

        struct Parent { let node: Int; let segment: Int? }

        // Appends the children of one parent covering [start, end]; children
        // of a parent are contiguous and angle-ordered, the group is last.
        // Only members below `upper` take part (ring 0 of a group scope).
        func expand(
            _ parent: Parent, bytes: UInt64, start: Double, end: Double, ring: Int, color: Int,
            upper: Double
        ) {
            let node = nodes[parent.node]
            guard bytes > 0, end > start, !node.children.isEmpty else { return }
            let sum = members(of: node, below: upper)
            guard sum > 0 else { return }
            // A node's total always includes its children; if a snapshot ever
            // violates that, shrink the scale so children still fit inside.
            let denominator = Double(max(bytes, sum))
            let span = end - start
            let threshold = minSpan * denominator / span
            var kept: [(id: Int, bytes: UInt64)] = []
            var smallBytes: UInt64 = 0
            var smallCount = 0
            for child in node.children {
                guard let childBytes = size(of: child, below: upper) else { continue }
                if Double(childBytes) >= threshold {
                    kept.append((child, childBytes))
                } else {
                    smallBytes += childBytes
                    smallCount += 1
                }
            }
            kept.sort { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.id < $1.id }
            let first = segments.count
            var cumulative: UInt64 = 0
            func angle(_ covered: UInt64) -> Double {
                min(end, start + Double(covered) / denominator * span)
            }
            for (position, item) in kept.enumerated() {
                let childNode = nodes[item.id]
                segments.append(
                    SunburstSegment(
                        nodeID: item.id, parentNodeID: parent.node,
                        ring: ring, start: angle(cumulative), end: angle(cumulative + item.bytes),
                        bytes: item.bytes, groupedCount: 0, isDirectory: childNode.isDirectory,
                        hasDeeperContent: ring == maxRings - 1 && childNode.isDirectory
                            && !childNode.children.isEmpty,
                        colorIndex: ring == 0 ? position : color))
                cumulative += item.bytes
            }
            if smallCount > 0 {
                var group = SunburstSegment(
                    nodeID: nil, parentNodeID: parent.node,
                    ring: ring, start: angle(cumulative), end: angle(cumulative + smallBytes),
                    bytes: smallBytes, groupedCount: smallCount, isDirectory: false,
                    hasDeeperContent: false, colorIndex: -1)
                group.groupBelow = min(threshold, upper)
                segments.append(group)
            }
            if let owner = parent.segment { segments[owner].childRange = first..<segments.count }
        }

        var parents = [Parent(node: rootID, segment: nil)]
        for ring in 0..<maxRings {
            let ringStart = segments.count
            for parent in parents {
                if let owner = parent.segment {
                    let segment = segments[owner]
                    expand(parent, bytes: segment.bytes, start: segment.start, end: segment.end,
                           ring: ring, color: segment.colorIndex, upper: .infinity)
                } else {
                    expand(parent, bytes: focusBytes, start: 0, end: 1, ring: ring, color: 0, upper: rootUpper)
                }
            }
            guard segments.count > ringStart else { break }
            ringRanges.append(ringStart..<segments.count)
            parents = (ringStart..<segments.count).compactMap { index in
                let segment = segments[index]
                guard let id = segment.nodeID, segment.isDirectory else { return nil }
                return Parent(node: id, segment: index)
            }
        }
        return SunburstLayout(
            key: key, focusBytes: focusBytes, segments: segments, ringRanges: ringRanges, nodes: nodes)
    }

    // MARK: Lookup

    /// Segment covering `turn` in `ring`, found by binary search.
    func segmentIndex(ring: Int, turn: Double) -> Int? {
        guard ringRanges.indices.contains(ring) else { return nil }
        let range = ringRanges[ring]
        var low = range.lowerBound
        var high = range.upperBound
        while low < high {
            let mid = (low + high) / 2
            if segments[mid].start <= turn { low = mid + 1 } else { high = mid }
        }
        let candidate = low - 1
        guard candidate >= range.lowerBound, turn < segments[candidate].end else { return nil }
        return candidate
    }

    func hit(_ point: CGPoint, in geometry: SunburstGeometry) -> SunburstHit? {
        let dx = Double(point.x - geometry.center.x)
        let dy = Double(point.y - geometry.center.y)
        let radius = hypot(dx, dy)
        if radius < geometry.holeRadius { return geometry.holeRadius > 0 ? .center : nil }
        guard let ring = geometry.ring(atRadius: radius) else { return nil }
        var turn = atan2(dx, -dy) / (2 * Double.pi)
        if turn < 0 { turn += 1 }
        if turn >= 1 { turn = 0 }
        return segmentIndex(ring: ring, turn: turn).map(SunburstHit.segment)
    }

    /// Segment that represents `nodeID`: the node itself, the "smaller
    /// objects" group it is a member of, or the deepest drawn ancestor.
    /// Nodes that take no space under the current metric, or lie outside the
    /// layout (other folders, other group scopes), have no highlight.
    func highlight(for nodeID: Int) -> SunburstHighlight? {
        guard nodeID != rootID, nodes.indices.contains(nodeID),
            key.metric.bytes(in: nodes[nodeID]) > 0
        else { return nil }
        if let index = segmentByNode[nodeID] { return SunburstHighlight(segment: index, isExact: true) }
        var previous = nodeID
        var current = nodes[nodeID].parentID
        var steps = 0
        while let id = current, nodes.indices.contains(id), steps <= nodes.count {
            let owner = segmentByNode[id]
            if id == rootID || owner != nil {
                // `previous` is an undrawn child of `id`: either a member of
                // its group or hidden below the last ring (or outside a scope).
                if let group = groupByParent[id],
                    Double(key.metric.bytes(in: nodes[previous])) < segments[group].groupBelow
                {
                    return SunburstHighlight(segment: group, isExact: false)
                }
                return owner.map { SunburstHighlight(segment: $0, isExact: false) }
            }
            previous = id
            current = nodes[id].parentID
            steps += 1
        }
        return nil
    }
}

// MARK: - Geometry (pure)

struct SunburstGeometry: Equatable {
    /// Rings the radial scale reserves room for, so shallow folders do not
    /// get absurdly thick rings.
    private static let minimumRingDivisions = 4
    private static let padding = 10.0

    let center: CGPoint
    let holeRadius: Double
    let ringThickness: Double
    let ringCount: Int

    init(size: CGSize, ringCount: Int) {
        let outer = max(0, Double(min(size.width, size.height)) / 2 - Self.padding)
        center = CGPoint(x: size.width / 2, y: size.height / 2)
        holeRadius = outer * 0.26
        self.ringCount = ringCount
        ringThickness = (outer - holeRadius) / Double(max(ringCount, Self.minimumRingDivisions, 1))
    }

    func innerRadius(ring: Int) -> Double { holeRadius + Double(ring) * ringThickness }
    func outerRadius(ring: Int) -> Double { holeRadius + Double(ring + 1) * ringThickness }

    func ring(atRadius radius: Double) -> Int? {
        guard ringThickness > 0, radius >= holeRadius else { return nil }
        let ring = Int(((radius - holeRadius) / ringThickness).rounded(.down))
        return ring < ringCount ? ring : nil
    }

    func point(turn: Double, radius: Double) -> CGPoint {
        let angle = turn * 2 * Double.pi
        return CGPoint(x: Double(center.x) + radius * sin(angle), y: Double(center.y) - radius * cos(angle))
    }

    /// Closed annular sector. Fill with the even-odd rule so the full-circle
    /// case (a single child owning every byte) renders as a ring.
    func annularSector(inner: Double, outer: Double, start: Double, end: Double) -> Path {
        var path = Path()
        guard outer > inner, end > start else { return path }
        if end - start >= 0.9999 {
            path.addEllipse(in: CGRect(
                x: Double(center.x) - outer, y: Double(center.y) - outer, width: outer * 2, height: outer * 2))
            if inner > 0 {
                path.addEllipse(in: CGRect(
                    x: Double(center.x) - inner, y: Double(center.y) - inner, width: inner * 2, height: inner * 2))
            }
            return path
        }
        let steps = max(1, Int(((end - start) * 120).rounded(.up)))  // at most 3 degrees per chord
        func turn(_ step: Int) -> Double { start + (end - start) * Double(step) / Double(steps) }
        path.move(to: point(turn: start, radius: outer))
        for step in 1...steps { path.addLine(to: point(turn: turn(step), radius: outer)) }
        for step in stride(from: steps, through: 0, by: -1) {
            path.addLine(to: point(turn: turn(step), radius: inner))
        }
        path.closeSubpath()
        return path
    }

    func path(for segment: SunburstSegment) -> Path {
        annularSector(
            inner: innerRadius(ring: segment.ring), outer: outerRadius(ring: segment.ring),
            start: segment.start, end: segment.end)
    }
}

// MARK: - Appearance

private enum SunburstStyle {
    static let palette: [Color] = [
        .blue, .purple, .pink, .red, .orange, .yellow, .green, .mint, .teal, .cyan, .indigo,
    ]

    /// The fade saturates at 0.5 from this ring on, so deeper rings share colours.
    private static let lastFadeRing = 8

    /// Every (palette colour, ring, directory/file) fill, built once.
    private static let fills: [Color] = palette.flatMap { base in
        (0...lastFadeRing).flatMap { ring in
            [true, false].map { isDirectory in
                base.mix(with: .white, by: min(0.5, 0.07 * Double(ring) + (isDirectory ? 0 : 0.14)))
            }
        }
    }

    static func fill(colorIndex: Int, ring: Int, isDirectory: Bool) -> Color {
        let slot = (max(colorIndex, 0) % palette.count) * (lastFadeRing + 1) * 2
            + min(ring, lastFadeRing) * 2 + (isDirectory ? 0 : 1)
        return fills[slot]
    }

    static let group = Color(nsColor: .tertiaryLabelColor).opacity(0.55)

    private static let formatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    static func size(_ bytes: UInt64) -> String {
        formatter.string(fromByteCount: Int64(clamping: bytes))
    }

    static func percent(_ bytes: UInt64, of total: UInt64) -> String {
        guard total > 0 else { return "" }
        let value = Double(bytes) / Double(total) * 100
        return value < 0.1 ? "<0.1%" : String(format: "%.1f%%", value)
    }
}

/// Static ring drawing. Equatable so hover and selection changes in the
/// parent never re-run the (potentially thousand-segment) draw.
private struct SunburstBaseLayer: View, Equatable {
    let layout: SunburstLayout
    let geometry: SunburstGeometry
    @Environment(\.colorScheme) private var colorScheme

    static func == (lhs: SunburstBaseLayer, rhs: SunburstBaseLayer) -> Bool {
        lhs.layout === rhs.layout && lhs.geometry == rhs.geometry
    }

    var body: some View {
        let separator = colorScheme == .dark ? Color.black.opacity(0.45) : Color.white.opacity(0.7)
        Canvas { context, _ in
            for segment in layout.segments {
                let path = geometry.path(for: segment)
                let color = segment.isGroup
                    ? SunburstStyle.group
                    : SunburstStyle.fill(
                        colorIndex: segment.colorIndex, ring: segment.ring, isDirectory: segment.isDirectory)
                context.fill(path, with: .color(color), style: FillStyle(eoFill: true))
                context.stroke(path, with: .color(separator), lineWidth: 0.6)
                if segment.hasDeeperContent {
                    let marker = geometry.annularSector(
                        inner: geometry.outerRadius(ring: segment.ring) + 1.5,
                        outer: geometry.outerRadius(ring: segment.ring) + 4,
                        start: segment.start, end: segment.end)
                    context.fill(marker, with: .color(color.opacity(0.6)), style: FillStyle(eoFill: true))
                }
            }
        }
        .allowsHitTesting(false)
    }
}

private struct SunburstHighlightLayer: View {
    let layout: SunburstLayout
    let geometry: SunburstGeometry
    let hovered: Int?
    let selected: SunburstHighlight?

    var body: some View {
        Canvas { context, _ in
            func mark(_ index: Int, fill: Double, stroke: Double, width: Double) {
                let path = geometry.path(for: layout.segments[index])
                context.fill(path, with: .color(.white.opacity(fill)), style: FillStyle(eoFill: true))
                context.stroke(path, with: .color(Color.accentColor.opacity(stroke)), lineWidth: width)
            }
            if let selected, selected.segment != hovered {
                mark(selected.segment, fill: selected.isExact ? 0.22 : 0.12,
                     stroke: selected.isExact ? 1 : 0.6, width: selected.isExact ? 2.5 : 1.5)
            }
            if let hovered { mark(hovered, fill: 0.28, stroke: 1, width: 2.5) }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - View

/// Interactive sunburst. Clicking a directory calls `navigate`; clicking a
/// "smaller objects" group zooms the chart into that group (centre click, or
/// the "Go back" accessibility action, zooms out again). Zoom state is local
/// and resets whenever the snapshot, focus or metric changes.
struct DiskUsageChart: View {
    let snapshot: DiskUsageSnapshot
    let focusID: Int
    let metric: DiskUsageMetric
    @Binding var selection: Int?
    let navigate: (Int) -> Void

    /// Group scopes entered so far, valid only while `owner` is the base state.
    private struct Zoom {
        let owner: SunburstKey
        var stack: [SunburstScope]
    }

    /// While the pointer is over a real node the list selection follows it;
    /// `saved` is restored when the pointer leaves.
    private struct HoverSelection {
        let saved: Int?
        let target: Int
    }

    @State private var layout: SunburstLayout?
    @State private var hit: SunburstHit?
    @State private var zoom: Zoom?
    @State private var hoverSelection: HoverSelection?

    private var baseKey: SunburstKey {
        SunburstKey(nodes: snapshot.nodes, focusID: focusID, metric: metric, scope: nil)
    }

    private var scope: SunburstScope? {
        guard let zoom, zoom.owner == baseKey else { return nil }
        return zoom.stack.last
    }

    private var key: SunburstKey {
        var key = baseKey
        key.scope = scope
        return key
    }

    /// The previous focus/metric/scope layout stays on screen until the new
    /// one is ready, but a layout of a different snapshot is never shown.
    private var activeLayout: SunburstLayout? {
        guard let layout, layout.key.nodeStorage == baseKey.nodeStorage else { return nil }
        return layout
    }

    /// Only a layout built for exactly the requested state may drive input.
    private func isCurrent(_ layout: SunburstLayout) -> Bool { layout.key == key }

    private func currentHit(_ layout: SunburstLayout) -> SunburstHit? {
        guard isCurrent(layout) else { return nil }
        if case .segment(let index)? = hit, !layout.segments.indices.contains(index) { return nil }
        return hit
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                if let layout = activeLayout {
                    chart(layout, size: proxy.size)
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .task(id: key) {
            let snapshot = snapshot, focusID = focusID, metric = metric, scope = scope
            let expected = key
            let made = await Task.detached(priority: .userInitiated) {
                SunburstLayout.make(snapshot: snapshot, focusID: focusID, metric: metric, scope: scope)
            }.value
            guard !Task.isCancelled, made.key == expected else { return }
            // Segment indices belong to the old layout; drop them first.
            resetHover()
            // The displayed layout still retains the old node buffer here, so
            // a stale zoom can never match a new snapshot by recycled address.
            if zoom?.owner != baseKey { zoom = nil }
            layout = made
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Disk usage chart")
        .accessibilityValue(accessibilityValue)
        .accessibilityHint("Use the list next to the chart to browse and select items.")
        .accessibilityAction(named: "Go back") { goBack() }
    }

    private var accessibilityValue: String {
        guard let layout = activeLayout else { return "" }
        return "\(layout.displayName), \(SunburstStyle.size(layout.focusBytes)), "
            + "\(layout.ringRanges.first?.count ?? 0) segments in the first ring"
    }

    @ViewBuilder
    private func chart(_ layout: SunburstLayout, size: CGSize) -> some View {
        let geometry = SunburstGeometry(size: size, ringCount: layout.ringCount)
        let shownHit = currentHit(layout)
        if !layout.segments.isEmpty {
            SunburstBaseLayer(layout: layout, geometry: geometry).equatable()
            SunburstHighlightLayer(
                layout: layout, geometry: geometry, hovered: Self.segmentIndex(of: shownHit),
                selected: selection.flatMap { layout.highlight(for: $0) })
        }
        centerLabel(layout, hit: shownHit, geometry: geometry)
        if isCurrent(layout) {
            Color.clear
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point): setHit(layout.hit(point, in: geometry), layout: layout)
                    case .ended: setHit(nil, layout: layout)
                    }
                }
                .gesture(SpatialTapGesture().onEnded { value in
                    tap(layout.hit(value.location, in: geometry), layout: layout)
                })
                .pointerStyle(isNavigable(shownHit, layout: layout) ? .link : .default)
                .help(tooltip(for: shownHit, layout: layout))
        }
    }

    private static func segmentIndex(of hit: SunburstHit?) -> Int? {
        if case .segment(let index)? = hit { return index }
        return nil
    }

    private func centerLabel(_ layout: SunburstLayout, hit: SunburstHit?, geometry: SunburstGeometry) -> some View {
        let title: String
        let detail: String
        if let index = Self.segmentIndex(of: hit) {
            let segment = layout.segments[index]
            if let id = segment.nodeID, let node = layout.node(id) {
                title = node.name
            } else {
                title = counted(segment.groupedCount, "smaller object")
            }
            detail = SunburstStyle.size(segment.bytes)
        } else if case .center? = hit, canGoBack(layout) {
            title = layout.key.scope != nil ? "Back" : "Up one level"
            detail = SunburstStyle.size(layout.focusBytes)
        } else {
            title = layout.displayName
            detail = layout.segments.isEmpty && layout.focusBytes == 0
                ? "Empty" : SunburstStyle.size(layout.focusBytes)
        }
        let width = max(geometry.holeRadius * 1.6, 0)
        return VStack(spacing: 2) {
            Text(detail)
                .font(.system(size: max(12, geometry.holeRadius * 0.34), weight: .light))
                .monospacedDigit()
            Text(title).font(.caption).foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.5)
        .frame(width: width)
        .position(geometry.center)
        .allowsHitTesting(false)
    }

    // MARK: Interaction

    private func canGoBack(_ layout: SunburstLayout) -> Bool {
        layout.key.scope != nil
            || (layout.key.focusID != snapshot.rootID && layout.node(layout.key.focusID)?.parentID != nil)
    }

    private func isNavigable(_ hit: SunburstHit?, layout: SunburstLayout) -> Bool {
        switch hit {
        case .segment(let index)?: return layout.segments[index].isDirectory || layout.segments[index].isGroup
        case .center?: return canGoBack(layout)
        case nil: return false
        }
    }

    private func tooltip(for hit: SunburstHit?, layout: SunburstLayout) -> String {
        guard let index = Self.segmentIndex(of: hit) else { return "" }
        let segment = layout.segments[index]
        let size = SunburstStyle.size(segment.bytes)
        let share = SunburstStyle.percent(segment.bytes, of: layout.focusBytes)
        if let id = segment.nodeID, let node = layout.node(id) {
            return "\(node.name) — \(size) (\(share))"
        }
        return "\(counted(segment.groupedCount, "smaller object")) — \(size) (\(share)). Click to expand."
    }

    /// Hovering selects the real node under the pointer so the list follows;
    /// leaving restores whatever was selected before the hover began.
    private func setHit(_ new: SunburstHit?, layout: SunburstLayout) {
        guard isCurrent(layout) else { return resetHover() }
        guard new != hit else { return }
        hit = new
        if let index = Self.segmentIndex(of: new), let id = layout.segments[index].nodeID {
            let saved: Int?
            if let hoverSelection { saved = hoverSelection.saved } else { saved = selection }
            hoverSelection = HoverSelection(saved: saved, target: id)
            selection = id
        } else {
            endHoverSelection()
        }
    }

    private func endHoverSelection() {
        guard let hoverSelection else { return }
        self.hoverSelection = nil
        if selection == hoverSelection.target { selection = hoverSelection.saved }
    }

    private func resetHover() {
        hit = nil
        endHoverSelection()
    }

    private func tap(_ target: SunburstHit?, layout: SunburstLayout) {
        guard isCurrent(layout) else { return }
        switch target {
        case .segment(let index)?:
            let segment = layout.segments[index]
            if let id = segment.nodeID {
                if segment.isDirectory {
                    resetHover()
                    navigate(id)
                } else {
                    hoverSelection = nil
                    selection = id
                }
            } else {
                resetHover()
                push(SunburstScope(parentID: segment.parentNodeID, below: segment.groupBelow))
            }
        case .center?:
            goBack()
        case nil:
            break
        }
    }

    private func push(_ scope: SunburstScope) {
        let owner = baseKey
        if zoom?.owner == owner {
            zoom?.stack.append(scope)
        } else {
            zoom = Zoom(owner: owner, stack: [scope])
        }
    }

    /// Leaves a group scope, or goes to the enclosing folder when not zoomed.
    private func goBack() {
        guard let layout = activeLayout, isCurrent(layout), canGoBack(layout) else { return }
        resetHover()
        if layout.key.scope != nil {
            zoom?.stack.removeLast()
        } else if let parent = layout.node(layout.key.focusID)?.parentID {
            navigate(parent)
        }
    }
}
