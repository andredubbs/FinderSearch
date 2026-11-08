import XCTest
@testable import FinderSearch

/// Synthetic tree description; ids are assigned in preorder so `node.id == index`.
private indirect enum Spec {
    case file(String, allocated: UInt64, logical: UInt64? = nil)
    case dir(String, own: UInt64 = 0, [Spec])
}

private func makeSnapshot(_ root: Spec) -> DiskUsageSnapshot {
    var slots: [DiskUsageNode?] = []
    func add(_ spec: Spec, parent: Int?, parentPath: String) -> (id: Int, allocated: UInt64, logical: UInt64) {
        let id = slots.count
        slots.append(nil)
        switch spec {
        case .file(let name, let allocated, let logical):
            let size = logical ?? allocated
            slots[id] = DiskUsageNode(
                id: id, parentID: parent, path: parentPath + "/" + name, name: name, isDirectory: false,
                logicalBytes: size, allocatedBytes: allocated, children: [])
            return (id, allocated, size)
        case .dir(let name, let own, let kids):
            let path = parentPath + "/" + name
            let results = kids.map { add($0, parent: id, parentPath: path) }
            // The scanner lists children largest-allocated first.
            let ordered = results.sorted {
                $0.allocated != $1.allocated ? $0.allocated > $1.allocated : $0.id < $1.id
            }
            let allocated = own + results.reduce(0) { $0 + $1.allocated }
            let logical = results.reduce(0) { $0 + $1.logical }
            slots[id] = DiskUsageNode(
                id: id, parentID: parent, path: path, name: name, isDirectory: true,
                logicalBytes: logical, allocatedBytes: allocated, children: ordered.map(\.id))
            return (id, allocated, logical)
        }
    }
    _ = add(root, parent: nil, parentPath: "")
    let nodes = slots.map { $0! }
    return DiskUsageSnapshot(
        nodes: nodes, rootID: 0, rootPath: nodes[0].path, scannedEntries: nodes.count - 1,
        skippedEntries: 0, issues: [], capacityBytes: nil, availableBytes: nil)
}

final class DiskUsageChartTests: XCTestCase {
    private func id(_ name: String, in snapshot: DiskUsageSnapshot) throws -> Int {
        try XCTUnwrap(snapshot.nodes.first { $0.name == name }, name).id
    }

    private func segment(_ name: String, in layout: SunburstLayout, _ snapshot: DiskUsageSnapshot) throws
        -> SunburstSegment
    {
        let index = try XCTUnwrap(layout.segmentByNode[try id(name, in: snapshot)], "\(name) not drawn")
        return layout.segments[index]
    }

    /// Bytes of a node not covered by its drawn children (the gap at the end of its arc).
    private func unaccounted(_ layout: SunburstLayout, of index: Int?) -> UInt64 {
        let total = index.map { layout.segments[$0].bytes } ?? layout.focusBytes
        let children = index.map { layout.segments[layout.segments[$0].childRange] }
            ?? layout.segments[layout.ringRanges.first ?? 0..<0]
        return total - children.reduce(UInt64(0)) { $0 + $1.bytes }
    }

    private func assertStructure(
        _ layout: SunburstLayout, file: StaticString = #filePath, line: UInt = #line
    ) {
        for (index, segment) in layout.segments.enumerated() {
            XCTAssertLessThan(segment.start, segment.end, file: file, line: line)
            XCTAssertGreaterThanOrEqual(segment.start, 0, file: file, line: line)
            XCTAssertLessThanOrEqual(segment.end, 1, file: file, line: line)
            XCTAssertTrue(layout.ringRanges[segment.ring].contains(index), file: file, line: line)
            for child in layout.segments[segment.childRange] {
                XCTAssertEqual(child.ring, segment.ring + 1, file: file, line: line)
                XCTAssertGreaterThanOrEqual(child.start, segment.start, file: file, line: line)
                XCTAssertLessThanOrEqual(child.end, segment.end, file: file, line: line)
            }
            // Children never claim more bytes than their parent.
            let covered = layout.segments[segment.childRange].reduce(UInt64(0)) { $0 + $1.bytes }
            XCTAssertLessThanOrEqual(covered, segment.bytes, file: file, line: line)
        }
        for range in layout.ringRanges {
            for pair in zip(layout.segments[range], layout.segments[range].dropFirst()) {
                XCTAssertLessThanOrEqual(pair.0.end, pair.1.start, file: file, line: line)
            }
        }
    }

    // MARK: Proportions and containment

    func testFirstRingSpansFollowByteProportionsLargestFirst() throws {
        let snapshot = makeSnapshot(.dir("root", [
            .file("c", allocated: 100), .file("a", allocated: 600), .file("b", allocated: 300),
        ]))
        let layout = SunburstLayout.make(snapshot: snapshot, focusID: 0, metric: .allocated)
        let ring = Array(layout.segments[layout.ringRanges[0]])
        XCTAssertEqual(ring.compactMap(\.nodeID), [try id("a", in: snapshot), try id("b", in: snapshot), try id("c", in: snapshot)])
        XCTAssertEqual(ring.count, 3)
        XCTAssertEqual(ring[0].span, 0.6, accuracy: 1e-12)
        XCTAssertEqual(ring[1].span, 0.3, accuracy: 1e-12)
        XCTAssertEqual(ring[2].span, 0.1, accuracy: 1e-12)
        XCTAssertEqual(ring[0].start, 0)
        XCTAssertEqual(ring[2].end, 1, accuracy: 1e-12)
        XCTAssertEqual(layout.focusBytes, 1000)
        assertStructure(layout)
    }

    func testNestedSegmentsSplitTheirParentSpanAndDirectoryOwnBytesBecomeAGap() throws {
        let snapshot = makeSnapshot(.dir("root", [
            .dir("A", own: 100, [.file("x", allocated: 250), .file("y", allocated: 250)]),
            .file("B", allocated: 400),
        ]))
        let layout = SunburstLayout.make(snapshot: snapshot, focusID: 0, metric: .allocated)
        let a = try segment("A", in: layout, snapshot)
        let b = try segment("B", in: layout, snapshot)
        XCTAssertEqual(a.bytes, 600)
        XCTAssertEqual(a.span, 0.6, accuracy: 1e-12)
        XCTAssertEqual(b.span, 0.4, accuracy: 1e-12)
        let x = try segment("x", in: layout, snapshot)
        let y = try segment("y", in: layout, snapshot)
        XCTAssertEqual(x.ring, 1)
        XCTAssertEqual(x.span, 250.0 / 600 * 0.6, accuracy: 1e-12)
        XCTAssertEqual(y.span, x.span, accuracy: 1e-12)
        XCTAssertEqual(x.start, a.start, accuracy: 1e-12)
        // A's own 100 bytes are not children: they stay unfilled at the end of its arc.
        let aIndex = try XCTUnwrap(layout.segmentByNode[a.nodeID!])
        XCTAssertEqual(unaccounted(layout, of: aIndex), 100)
        XCTAssertEqual(y.end, a.start + 500.0 / 600 * a.span, accuracy: 1e-12)
        assertStructure(layout)
    }

    func testMetricDecidesProportionsAndOrder() throws {
        let snapshot = makeSnapshot(.dir("root", [
            .file("a", allocated: 100, logical: 10), .file("b", allocated: 50, logical: 80),
        ]))
        let allocated = SunburstLayout.make(snapshot: snapshot, focusID: 0, metric: .allocated)
        XCTAssertEqual(allocated.segments[0].nodeID, try id("a", in: snapshot))
        XCTAssertEqual(allocated.segments[0].span, 100.0 / 150, accuracy: 1e-12)
        let logical = SunburstLayout.make(snapshot: snapshot, focusID: 0, metric: .logical)
        XCTAssertEqual(logical.focusBytes, 90)
        XCTAssertEqual(logical.segments[0].nodeID, try id("b", in: snapshot))
        XCTAssertEqual(logical.segments[0].span, 80.0 / 90, accuracy: 1e-12)
        XCTAssertEqual(logical.segments[1].span, 10.0 / 90, accuracy: 1e-12)
    }

    // MARK: Zero size

    func testZeroByteNodesTakeNoSpaceAndAllZeroTreeIsEmpty() throws {
        let snapshot = makeSnapshot(.dir("root", [
            .file("a", allocated: 100), .file("zero", allocated: 0),
            .dir("emptyDir", []), .dir("zeroDir", [.file("z2", allocated: 0)]),
        ]))
        let layout = SunburstLayout.make(snapshot: snapshot, focusID: 0, metric: .allocated)
        XCTAssertEqual(layout.segments.compactMap(\.nodeID), [try id("a", in: snapshot)])
        XCTAssertEqual(layout.segments[0].span, 1, accuracy: 1e-12)
        XCTAssertNil(layout.segmentByNode[try id("zeroDir", in: snapshot)])

        let empty = makeSnapshot(.dir("root", [.file("p", allocated: 0), .dir("q", [.file("r", allocated: 0)])]))
        let none = SunburstLayout.make(snapshot: empty, focusID: 0, metric: .allocated)
        XCTAssertTrue(none.segments.isEmpty)
        XCTAssertEqual(none.ringCount, 0)
        XCTAssertEqual(none.focusBytes, 0)
        XCTAssertEqual(unaccounted(none, of: nil), 0)
        let geometry = SunburstGeometry(size: CGSize(width: 200, height: 200), ringCount: 0)
        XCTAssertNil(none.hit(CGPoint(x: 150, y: 100), in: geometry))
    }

    func testInvalidFocusProducesEmptyLayout() {
        let snapshot = makeSnapshot(.dir("root", [.file("a", allocated: 5)]))
        XCTAssertTrue(SunburstLayout.make(snapshot: snapshot, focusID: 99, metric: .allocated).segments.isEmpty)
        XCTAssertTrue(SunburstLayout.make(snapshot: snapshot, focusID: -1, metric: .allocated).segments.isEmpty)
    }

    func testNodeWithNoBytesUnderCurrentMetricHasNoHighlight() throws {
        // Sparse file: no allocated blocks, large logical size.
        let snapshot = makeSnapshot(.dir("root", [
            .file("big", allocated: 1_000_000), .file("tiny1", allocated: 1), .file("tiny2", allocated: 1),
            .file("zero", allocated: 0), .file("sparse", allocated: 0, logical: 500_000),
        ]))
        var options = SunburstOptions()
        options.minSpan = 0.01
        let layout = SunburstLayout.make(snapshot: snapshot, focusID: 0, metric: .allocated, options: options)
        let groupIndex = try XCTUnwrap(layout.groupByParent[0])
        XCTAssertEqual(layout.highlight(for: try id("zero", in: snapshot)), nil)
        XCTAssertNil(layout.highlight(for: try id("sparse", in: snapshot)))
        XCTAssertEqual(
            layout.highlight(for: try id("tiny1", in: snapshot)),
            SunburstHighlight(segment: groupIndex, isExact: false))
        XCTAssertEqual(layout.segments[groupIndex].groupedCount, 2)
        XCTAssertEqual(
            layout.highlight(for: try id("big", in: snapshot)),
            SunburstHighlight(segment: try XCTUnwrap(layout.segmentByNode[try id("big", in: snapshot)]), isExact: true))
        XCTAssertNil(layout.highlight(for: 0), "the layout root has no segment")

        let logical = SunburstLayout.make(snapshot: snapshot, focusID: 0, metric: .logical, options: options)
        let sparse = try XCTUnwrap(logical.highlight(for: try id("sparse", in: snapshot)))
        XCTAssertTrue(sparse.isExact)
        XCTAssertNil(logical.highlight(for: try id("zero", in: snapshot)))
    }

    // MARK: Small-object groups

    private func groupedSnapshot() -> DiskUsageSnapshot {
        var kids: [Spec] = [.file("big", allocated: 10_000)]
        kids += (0..<5).map { .file("mid\($0)", allocated: 500) }
        kids += (0..<30).map { .file("small\($0)", allocated: 10) }
        return makeSnapshot(.dir("root", kids))
    }

    func testSmallSiblingsMergeIntoOneGroupWithExactBytesAndCount() throws {
        let snapshot = groupedSnapshot()
        var options = SunburstOptions()
        options.minSpan = 0.02  // threshold 0.02 * 12_800 = 256 bytes
        let layout = SunburstLayout.make(snapshot: snapshot, focusID: 0, metric: .allocated, options: options)
        let ring = Array(layout.segments[layout.ringRanges[0]])
        XCTAssertEqual(ring.count, 7, "big, five mids and one group")
        let group = try XCTUnwrap(ring.last)
        XCTAssertTrue(group.isGroup)
        XCTAssertEqual(group.groupedCount, 30)
        XCTAssertEqual(group.bytes, 300)
        XCTAssertEqual(group.parentNodeID, 0)
        XCTAssertEqual(group.groupBelow, 256, accuracy: 1e-9)
        XCTAssertEqual(group.span, 300.0 / 12_800, accuracy: 1e-12)
        XCTAssertEqual(ring.reduce(UInt64(0)) { $0 + $1.bytes }, layout.focusBytes, "grouping loses no bytes")
        XCTAssertEqual(unaccounted(layout, of: nil), 0)
        XCTAssertEqual(layout.groupByParent[0], layout.ringRanges[0].upperBound - 1)
        XCTAssertNil(layout.segmentByNode[try id("small3", in: snapshot)])
        assertStructure(layout)
    }

    func testExpandingGroupScopeShowsOnlyItsMembersAsAFullCircle() throws {
        let snapshot = groupedSnapshot()
        var options = SunburstOptions()
        options.minSpan = 0.02
        let layout = SunburstLayout.make(snapshot: snapshot, focusID: 0, metric: .allocated, options: options)
        let group = layout.segments[try XCTUnwrap(layout.groupByParent[0])]
        let scope = SunburstScope(parentID: group.parentNodeID, below: group.groupBelow)
        let zoomed = SunburstLayout.make(
            snapshot: snapshot, focusID: 0, metric: .allocated, scope: scope, options: options)

        XCTAssertEqual(zoomed.focusBytes, group.bytes)
        XCTAssertEqual(zoomed.rootID, 0)
        XCTAssertEqual(zoomed.key.focusID, 0)
        let ring = Array(zoomed.segments[zoomed.ringRanges[0]])
        XCTAssertEqual(ring.count, 30)
        XCTAssertTrue(ring.allSatisfy { !$0.isGroup && $0.span > 0.03 && $0.span < 0.034 })
        XCTAssertEqual(ring.reduce(0.0) { $0 + $1.span }, 1, accuracy: 1e-9)
        XCTAssertEqual(
            Set(ring.compactMap(\.nodeID)),
            Set(try (0..<30).map { try id("small\($0)", in: snapshot) }))
        XCTAssertNil(zoomed.segmentByNode[try id("big", in: snapshot)])
        XCTAssertNil(zoomed.segmentByNode[try id("mid0", in: snapshot)])
        // Membership: members highlight exactly, nodes outside the group do not.
        XCTAssertEqual(zoomed.highlight(for: try id("small7", in: snapshot))?.isExact, true)
        XCTAssertNil(zoomed.highlight(for: try id("big", in: snapshot)))
        XCTAssertNil(zoomed.highlight(for: try id("mid2", in: snapshot)))
        XCTAssertEqual(zoomed.displayName, "Smaller objects in root")
        XCTAssertEqual(zoomed.key.scope, scope)
        XCTAssertNotEqual(zoomed.key, layout.key)
        assertStructure(zoomed)
    }

    func testGroupScopeRegroupsMembersThatAreStillTooSmall() throws {
        var kids: [Spec] = [.file("big", allocated: 100_000)]
        kids += (0..<10).map { .file("m\($0)", allocated: 100) }
        kids += (0..<10).map { .file("s\($0)", allocated: 1) }
        let snapshot = makeSnapshot(.dir("root", kids))
        var options = SunburstOptions()
        options.minSpan = 0.05
        let layout = SunburstLayout.make(snapshot: snapshot, focusID: 0, metric: .allocated, options: options)
        let outer = layout.segments[try XCTUnwrap(layout.groupByParent[0])]
        XCTAssertEqual(outer.groupedCount, 20)
        XCTAssertEqual(outer.bytes, 1_010)

        let scope = SunburstScope(parentID: 0, below: outer.groupBelow)
        let zoomed = SunburstLayout.make(
            snapshot: snapshot, focusID: 0, metric: .allocated, scope: scope, options: options)
        XCTAssertEqual(zoomed.focusBytes, 1_010)
        let ring = Array(zoomed.segments[zoomed.ringRanges[0]])
        XCTAssertEqual(ring.count, 11, "ten mids plus a nested group")
        let nested = try XCTUnwrap(ring.last)
        XCTAssertTrue(nested.isGroup)
        XCTAssertEqual(nested.groupedCount, 10)
        XCTAssertEqual(nested.bytes, 10)
        XCTAssertEqual(nested.span, 10.0 / 1_010, accuracy: 1e-12)
        XCTAssertLessThan(nested.groupBelow, outer.groupBelow)
        // A tiny member maps to the nested group; a mid member is drawn exactly.
        XCTAssertEqual(
            zoomed.highlight(for: try id("s4", in: snapshot)),
            SunburstHighlight(segment: try XCTUnwrap(zoomed.groupByParent[0]), isExact: false))
        XCTAssertEqual(zoomed.highlight(for: try id("m4", in: snapshot))?.isExact, true)
        // Expanding the nested group leaves exactly the ten 1-byte files.
        let inner = SunburstScope(parentID: 0, below: nested.groupBelow)
        let deepest = SunburstLayout.make(
            snapshot: snapshot, focusID: 0, metric: .allocated, scope: inner, options: options)
        XCTAssertEqual(deepest.focusBytes, 10)
        XCTAssertEqual(Set(deepest.segments[deepest.ringRanges[0]].compactMap(\.nodeID)),
                       Set(try (0..<10).map { try id("s\($0)", in: snapshot) }))
    }

    func testGroupInsideADeeperRingKeepsItsOwnerDirectoryAndScopes() throws {
        var inner: [Spec] = [.file("heavy", allocated: 100_000)]
        inner += (0..<10).map { .file("t\($0)", allocated: 1) }
        let snapshot = makeSnapshot(.dir("root", [
            .dir("D", inner), .file("other", allocated: 100_010),
        ]))
        var options = SunburstOptions()
        options.minSpan = 0.05
        let layout = SunburstLayout.make(snapshot: snapshot, focusID: 0, metric: .allocated, options: options)
        let dID = try id("D", in: snapshot)
        let groupIndex = try XCTUnwrap(layout.groupByParent[dID])
        let group = layout.segments[groupIndex]
        XCTAssertEqual(group.ring, 1)
        XCTAssertEqual(group.parentNodeID, dID)
        XCTAssertEqual(group.groupedCount, 10)
        XCTAssertEqual(layout.highlight(for: try id("t3", in: snapshot)),
                       SunburstHighlight(segment: groupIndex, isExact: false))
        XCTAssertNil(layout.groupByParent[0], "the root has nothing small enough to merge")

        let zoomed = SunburstLayout.make(
            snapshot: snapshot, focusID: 0, metric: .allocated,
            scope: SunburstScope(parentID: dID, below: group.groupBelow), options: options)
        XCTAssertEqual(zoomed.rootID, dID)
        XCTAssertEqual(zoomed.key.focusID, 0)
        XCTAssertEqual(zoomed.focusBytes, 10)
        XCTAssertEqual(zoomed.segments.count, 10)
        XCTAssertTrue(zoomed.segments.allSatisfy { $0.parentNodeID == dID && $0.ring == 0 })
        XCTAssertNil(zoomed.highlight(for: try id("heavy", in: snapshot)))
        XCTAssertNil(zoomed.highlight(for: try id("other", in: snapshot)))
    }

    // MARK: Depth and size bounds

    func testDepthLimitMarksBoundaryDirectoryAndKeepsEveryByteInEachRing() throws {
        let snapshot = makeSnapshot(.dir("root", [
            .dir("d1", [.dir("d2", [.dir("d3", [.dir("d4", [.file("leaf", allocated: 1000)])])])]),
        ]))
        var options = SunburstOptions()
        options.maxRings = 3
        let layout = SunburstLayout.make(snapshot: snapshot, focusID: 0, metric: .allocated, options: options)
        XCTAssertEqual(layout.ringCount, 3)
        XCTAssertTrue(layout.segments.allSatisfy { $0.ring < 3 })
        XCTAssertEqual(layout.segments.filter(\.hasDeeperContent).compactMap(\.nodeID), [try id("d3", in: snapshot)])
        for range in layout.ringRanges {
            XCTAssertEqual(layout.segments[range].reduce(UInt64(0)) { $0 + $1.bytes }, 1000)
        }
        XCTAssertNil(layout.segmentByNode[try id("d4", in: snapshot)])
        let d3 = try XCTUnwrap(layout.segmentByNode[try id("d3", in: snapshot)])
        XCTAssertEqual(layout.highlight(for: try id("leaf", in: snapshot)), SunburstHighlight(segment: d3, isExact: false))
        XCTAssertEqual(layout.highlight(for: try id("d4", in: snapshot)), SunburstHighlight(segment: d3, isExact: false))
        XCTAssertTrue(layout.segments[layout.segments[d3].childRange].isEmpty)
        assertStructure(layout)

        // With room, the whole chain is drawn and nothing is flagged.
        options.maxRings = 6
        let full = SunburstLayout.make(snapshot: snapshot, focusID: 0, metric: .allocated, options: options)
        XCTAssertEqual(full.ringCount, 5)
        XCTAssertFalse(full.segments.contains(where: \.hasDeeperContent))
        XCTAssertEqual(full.highlight(for: try id("leaf", in: snapshot))?.isExact, true)
    }

    func testWideTreeStaysBoundedAndKeepsByteAccounting() throws {
        var kids: [Spec] = (0..<3000).map { .file("f\($0)", allocated: UInt64($0 % 97 + 1) * 4096) }
        for dir in 0..<40 {
            kids.append(.dir("d\(dir)", (0..<50).map { .file("d\(dir)f\($0)", allocated: UInt64(($0 + dir) % 13 + 1) * 4096 * 40) }))
        }
        let snapshot = makeSnapshot(.dir("root", kids))
        var options = SunburstOptions()
        options.minSpan = 0.01
        options.maxRings = 3
        let layout = SunburstLayout.make(snapshot: snapshot, focusID: 0, metric: .allocated, options: options)
        XCTAssertEqual(snapshot.nodes.count, 5041)
        XCTAssertLessThanOrEqual(layout.segments.count, Int(Double(options.maxRings) * 2 / options.minSpan))
        XCTAssertLessThan(layout.segments.count, snapshot.nodes.count / 4)
        XCTAssertTrue(layout.segments.filter { !$0.isGroup }.allSatisfy { $0.span >= options.minSpan - 1e-9 })
        let ring0 = layout.segments[layout.ringRanges[0]]
        XCTAssertEqual(ring0.reduce(UInt64(0)) { $0 + $1.bytes }, layout.focusBytes)
        XCTAssertEqual(unaccounted(layout, of: nil), 0)
        for range in layout.ringRanges {
            XCTAssertLessThanOrEqual(layout.segments[range].reduce(UInt64(0)) { $0 + $1.bytes }, layout.focusBytes)
        }
        let group = try XCTUnwrap(ring0.last)
        XCTAssertTrue(group.isGroup)
        XCTAssertGreaterThan(group.groupedCount, 1000)
        assertStructure(layout)
    }

    // MARK: Focus

    func testFocusedFolderFillsTheCircleAndExcludesTheRest() throws {
        let snapshot = makeSnapshot(.dir("root", [
            .dir("A", [.file("x", allocated: 300), .file("y", allocated: 100)]),
            .file("B", allocated: 600),
        ]))
        let aID = try id("A", in: snapshot)
        let layout = SunburstLayout.make(snapshot: snapshot, focusID: aID, metric: .allocated)
        XCTAssertEqual(layout.focusBytes, 400)
        XCTAssertEqual(layout.rootID, aID)
        let ring = Array(layout.segments[layout.ringRanges[0]])
        XCTAssertEqual(ring.map(\.span).first ?? 0, 0.75, accuracy: 1e-12)
        XCTAssertEqual(ring.last?.end ?? 0, 1, accuracy: 1e-12)
        XCTAssertTrue(ring.allSatisfy { $0.parentNodeID == aID })
        XCTAssertNil(layout.segmentByNode[try id("B", in: snapshot)])
        XCTAssertNil(layout.segmentByNode[aID])
        XCTAssertNil(layout.highlight(for: try id("B", in: snapshot)))
        XCTAssertNil(layout.highlight(for: aID))
        XCTAssertNil(layout.highlight(for: 0))
        XCTAssertEqual(layout.highlight(for: try id("x", in: snapshot))?.isExact, true)

        // A file focus has nothing to lay out.
        let file = SunburstLayout.make(snapshot: snapshot, focusID: try id("B", in: snapshot), metric: .allocated)
        XCTAssertTrue(file.segments.isEmpty)
        XCTAssertEqual(file.focusBytes, 600)
    }

    // MARK: Hit testing

    func testHitTestHonoursAnglesRingsHoleAndBoundaries() throws {
        let snapshot = makeSnapshot(.dir("root", [.file("a", allocated: 500), .file("b", allocated: 500)]))
        let layout = SunburstLayout.make(snapshot: snapshot, focusID: 0, metric: .allocated)
        let geometry = SunburstGeometry(
            size: CGSize(width: 200, height: 200), ringCount: layout.ringCount)
        let a = try XCTUnwrap(layout.segmentByNode[try id("a", in: snapshot)])
        let b = try XCTUnwrap(layout.segmentByNode[try id("b", in: snapshot)])
        XCTAssertEqual(layout.hit(CGPoint(x: 130, y: 100), in: geometry), .segment(a), "3 o'clock is clockwise 0.25")
        XCTAssertEqual(layout.hit(CGPoint(x: 100, y: 70), in: geometry), .segment(a), "12 o'clock starts the first arc")
        XCTAssertEqual(layout.hit(CGPoint(x: 70, y: 100), in: geometry), .segment(b))
        XCTAssertEqual(layout.hit(CGPoint(x: 100.001, y: 130), in: geometry), .segment(a), "just before 6 o'clock")
        XCTAssertEqual(layout.hit(CGPoint(x: 100, y: 130), in: geometry), .segment(b), "6 o'clock belongs to the second arc")
        XCTAssertEqual(layout.hit(CGPoint(x: 100, y: 110), in: geometry), .center)
        XCTAssertNil(layout.hit(CGPoint(x: 160, y: 100), in: geometry), "outside the last ring")
        XCTAssertNil(layout.hit(CGPoint(x: 5, y: 5), in: geometry))
    }

    func testHitTestFindsNestedRingAndReportsGapsAsMisses() throws {
        // root own 500 bytes: arcs of 1000 total cover only the first half.
        let snapshot = makeSnapshot(.dir("root", own: 500, [
            .dir("A", [.file("x", allocated: 250), .file("y", allocated: 250)]),
        ]))
        let layout = SunburstLayout.make(snapshot: snapshot, focusID: 0, metric: .allocated)
        XCTAssertEqual(unaccounted(layout, of: nil), 500)
        let geometry = SunburstGeometry(
            size: CGSize(width: 400, height: 400), ringCount: layout.ringCount)
        let x = try XCTUnwrap(layout.segmentByNode[try id("x", in: snapshot)])
        let y = try XCTUnwrap(layout.segmentByNode[try id("y", in: snapshot)])
        let midRing1 = geometry.holeRadius + geometry.ringThickness * 1.5
        // Turn 0.1 lies in x (0...0.25), turn 0.4 in y (0.25...0.5).
        XCTAssertEqual(
            layout.hit(geometry.point(turn: 0.1, radius: midRing1), in: geometry), .segment(x))
        XCTAssertEqual(
            layout.hit(geometry.point(turn: 0.4, radius: midRing1), in: geometry), .segment(y))
        XCTAssertNil(layout.hit(geometry.point(turn: 0.75, radius: midRing1), in: geometry), "gap")
        let midRing0 = geometry.holeRadius + geometry.ringThickness * 0.5
        XCTAssertEqual(
            layout.hit(geometry.point(turn: 0.4, radius: midRing0), in: geometry),
            .segment(try XCTUnwrap(layout.segmentByNode[try id("A", in: snapshot)])))
    }

    /// Checks every segment's drawn path against its layout sector. CGPath stores
    /// Float coordinates and arcs are 3-degree chords (under 0.04 px off a true arc),
    /// so samples stay a clear margin (10% of a ring, 5% of an arc) from each edge
    /// instead of comparing coordinates for equality.
    private func assertPathsMatchSectors(
        _ layout: SunburstLayout, _ geometry: SunburstGeometry,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        func wrapped(_ turn: Double) -> Double {
            let value = turn.truncatingRemainder(dividingBy: 1)
            return value < 0 ? value + 1 : value
        }
        for (index, segment) in layout.segments.enumerated() {
            let path = geometry.path(for: segment)
            let inner = geometry.innerRadius(ring: segment.ring)
            let thickness = geometry.ringThickness
            let span = segment.span
            let inside: [(turn: Double, radius: Double)] = [
                (segment.start + span * 0.5, inner + thickness * 0.5),
                (segment.start + span * 0.05, inner + thickness * 0.1),
                (segment.start + span * 0.05, inner + thickness * 0.9),
                (segment.end - span * 0.05, inner + thickness * 0.1),
                (segment.end - span * 0.05, inner + thickness * 0.9),
            ]
            for sample in inside {
                let point = geometry.point(turn: sample.turn, radius: sample.radius)
                XCTAssertTrue(path.contains(point, eoFill: true), "segment \(index) at \(sample)", file: file, line: line)
                XCTAssertEqual(layout.hit(point, in: geometry), .segment(index), "segment \(index) at \(sample)", file: file, line: line)
            }
            let mid = segment.start + span * 0.5
            var outside: [(turn: Double, radius: Double)] = [
                (mid, inner - thickness * 0.1), (mid, inner + thickness * 1.1),
            ]
            if span < 0.9 {
                outside.append((wrapped(segment.start - span * 0.05), inner + thickness * 0.5))
                outside.append((wrapped(segment.end + span * 0.05), inner + thickness * 0.5))
            }
            for sample in outside {
                let point = geometry.point(turn: sample.turn, radius: sample.radius)
                XCTAssertFalse(path.contains(point, eoFill: true), "segment \(index) at \(sample)", file: file, line: line)
                XCTAssertNotEqual(layout.hit(point, in: geometry), .segment(index), "segment \(index) at \(sample)", file: file, line: line)
            }
        }
    }

    func testDrawnPathsCoverExactlyTheirSectorsAndAgreeWithHitTesting() throws {
        let snapshot = makeSnapshot(.dir("root", [
            .dir("A", own: 100, [.file("x", allocated: 300), .file("y", allocated: 200)]),
            .file("b", allocated: 300), .file("c", allocated: 100),
        ]))
        let layout = SunburstLayout.make(snapshot: snapshot, focusID: 0, metric: .allocated)
        XCTAssertEqual(layout.ringCount, 2)
        let geometry = SunburstGeometry(
            size: CGSize(width: 300, height: 300), ringCount: layout.ringCount)
        assertPathsMatchSectors(layout, geometry)
    }

    func testSoleChildDrawsAsAFullRingWithAHole() throws {
        let snapshot = makeSnapshot(.dir("root", [.dir("only", [.file("f", allocated: 10)])]))
        let layout = SunburstLayout.make(snapshot: snapshot, focusID: 0, metric: .allocated)
        XCTAssertEqual(layout.segments.count, 2)
        for segment in layout.segments { XCTAssertEqual(segment.span, 1, accuracy: 1e-12) }
        let geometry = SunburstGeometry(
            size: CGSize(width: 300, height: 300), ringCount: layout.ringCount)
        assertPathsMatchSectors(layout, geometry)
        // Float path storage: sub-pixel (1/1000 px) tolerance on the outline's extent.
        for segment in layout.segments {
            let bounds = geometry.path(for: segment).boundingRect
            XCTAssertEqual(bounds.width, geometry.outerRadius(ring: segment.ring) * 2, accuracy: 1e-3)
            XCTAssertEqual(bounds.midX, 150, accuracy: 1e-3)
            XCTAssertEqual(bounds.midY, 150, accuracy: 1e-3)
        }
    }
}
