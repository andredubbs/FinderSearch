import AppKit
import SwiftUI
import XCTest
@testable import FinderSearch

// Direct calls to the real marquee handler still call window.makeKey().
// Refuse key/main status even then; these attached test windows are never ordered in.
@MainActor private final class MarqueeTestWindow: NSWindow {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct MarqueeStatusService: SearchService {
    func request(_ fields: [String: Any]) async throws -> Reply {
        guard fields["op"] as? String == "status" else {
            XCTFail("The grid fixture must not send search requests to a daemon")
            throw Engine.Failure.message("Unexpected fixture search request")
        }
        return Reply(
            ok: true, error: nil, hits: nil, took_us: nil, entries: 0,
            full_disk_access: true)
    }

    func grep(_ fields: [String: Any]) async throws -> GrepReply {
        XCTFail("The grid fixture must not send content requests to a daemon")
        throw Engine.Failure.message("Unexpected fixture content request")
    }
}

final class MarqueeSelectionTests: XCTestCase {
    func testRectangleWorksInEveryDirectionAndModifierSelectionIsReversible() {
        let anchor = CGPoint(x: 100, y: 100)
        let plain = MarqueeSelection(anchor: anchor, original: ["old"], modifiers: [])
        XCTAssertEqual(plain.rectangle(to: .zero), CGRect(x: 0, y: 0, width: 100, height: 100))
        XCTAssertEqual(plain.selection(intersecting: ["a", "b"]), ["a", "b"])
        XCTAssertEqual(plain.selection(intersecting: ["a"]), ["a"])
        let adding = MarqueeSelection(anchor: anchor, original: ["old"], modifiers: .shift)
        XCTAssertEqual(adding.selection(intersecting: ["a"]), ["old", "a"])
        let toggling = MarqueeSelection(anchor: anchor, original: ["old"], modifiers: .command)
        XCTAssertEqual(toggling.selection(intersecting: ["old", "a"]), ["a"])
        XCTAssertEqual(toggling.selection(intersecting: []), ["old"])
    }

    @MainActor private func testWindow(content: NSView, size: NSSize) -> NSWindow {
        let window = MarqueeTestWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
        window.contentView = content
        content.frame = NSRect(origin: .zero, size: size)
        content.layoutSubtreeIfNeeded()
        XCTAssertFalse(window.isVisible)
        XCTAssertFalse(window.isKeyWindow)
        XCTAssertFalse(window.isMainWindow)
        return window
    }

    @MainActor private func gridOverlay(in view: NSView) -> MarqueeSelectionView? {
        if let overlay = view as? MarqueeSelectionView { return overlay }
        return view.subviews.lazy.compactMap { self.gridOverlay(in: $0) }.first
    }

    @MainActor private func visibleFrames(
        in overlay: MarqueeSelectionView
    ) -> [String: CGRect] {
        let viewport = overlay.bounds.intersection(overlay.visibleRect)
        return overlay.itemFrames.filter { _, frame in
            !frame.isEmpty && !frame.isInfinite && !frame.isNull
                && frame.origin.x.isFinite && frame.origin.y.isFinite
                && frame.width.isFinite && frame.height.isFinite
                && viewport.intersects(frame)
        }
    }

    @MainActor private func waitForGrid(
        in window: NSWindow, model: SearchModel, expectedPaths: Set<String>
    ) async throws -> MarqueeSelectionView {
        let content = try XCTUnwrap(window.contentView)
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(3))
        var previousFrames: [String: CGRect] = [:]
        repeat {
            content.layoutSubtreeIfNeeded()
            if let overlay = gridOverlay(in: content),
                overlay.window === window, !overlay.isHiddenOrHasHiddenAncestor,
                !model.loading, !model.searching, !model.sorting, !model.busy,
                Set(model.hits.map(\.path)) == expectedPaths,
                Set(model.sortedHits.map(\.path)) == expectedPaths,
                Set(overlay.itemFrames.keys).isSubset(of: expectedPaths),
                visibleFrames(in: overlay).count > 3
            {
                // Preferences and the representable update arrive separately.
                // Require the real visible layout to survive a main-actor yield.
                if previousFrames == overlay.itemFrames { return overlay }
                previousFrames = overlay.itemFrames
            } else {
                previousFrames = [:]
            }
            try await Task.sleep(for: .milliseconds(10))
        } while clock.now < deadline

        let overlay = gridOverlay(in: content)
        let frames = overlay?.itemFrames.sorted { $0.key < $1.key }
            .map { "\($0.key): \($0.value)" }.joined(separator: ", ") ?? "none"
        let diagnostics = """
            Icon grid did not publish >3 stable, visible fixture frames within 3 seconds.
            expected=\(expectedPaths.sorted())
            hits=\(model.hits.map(\.path).sorted())
            sortedHits=\(model.sortedHits.map(\.path).sorted())
            route=\(model.route), viewMode=\(model.viewMode), loading=\(model.loading), \
            searching=\(model.searching), sorting=\(model.sorting), busy=\(model.busy), \
            error=\(model.error ?? "none")
            hostFrame=\(content.frame), hostBounds=\(content.bounds), \
            windowVisible=\(window.isVisible), key=\(window.isKeyWindow), main=\(window.isMainWindow)
            overlayBounds=\(String(describing: overlay?.bounds)), \
            visibleRect=\(String(describing: overlay?.visibleRect)), \
            hidden=\(String(describing: overlay?.isHiddenOrHasHiddenAncestor)), \
            visibleFrameCount=\(overlay.map { visibleFrames(in: $0).count } ?? 0)
            frames=[\(frames)]
            """
        return try XCTUnwrap(nil as MarqueeSelectionView?, diagnostics)
    }

    @MainActor private func mouse(
        _ type: NSEvent.EventType, at point: CGPoint, in view: NSView,
        modifiers: NSEvent.ModifierFlags = []
    ) throws -> NSEvent {
        try XCTUnwrap(
            NSEvent.mouseEvent(
                with: type, location: view.convert(point, to: nil), modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: try XCTUnwrap(view.window).windowNumber,
                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    @MainActor func testBackgroundDragSelectsShrinksCancelsAndLeavesFileDragsAlone() throws {
        let model = SearchModel()
        let view = MarqueeSelectionView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        let window = testWindow(content: view, size: view.frame.size)
        defer { view.stop(); window.contentView = nil; window.close() }
        view.configure(model: model, identity: "test")
        view.itemFrames = [
            "a": CGRect(x: 20, y: 20, width: 80, height: 80),
            "b": CGRect(x: 120, y: 20, width: 80, height: 80),
        ]
        model.selection = ["original"]
        XCTAssertNotNil(view.handle(try mouse(.leftMouseDown, at: CGPoint(x: 30, y: 30), in: view)))
        XCTAssertFalse(model.marqueeSelecting)
        XCTAssertNil(view.handle(try mouse(.leftMouseDown, at: .zero, in: view)))
        XCTAssertNil(
            view.handle(try mouse(.leftMouseDragged, at: CGPoint(x: 210, y: 110), in: view)))
        XCTAssertEqual(model.selection, ["a", "b"])
        XCTAssertTrue(model.marqueeSelecting)
        _ = view.handle(try mouse(.leftMouseDragged, at: CGPoint(x: 110, y: 110), in: view))
        XCTAssertEqual(model.selection, ["a"])
        let escape = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        XCTAssertNil(view.handle(escape))
        XCTAssertEqual(model.selection, ["original"])
        XCTAssertFalse(model.marqueeSelecting)
        _ = view.handle(try mouse(.leftMouseDown, at: .zero, in: view, modifiers: .shift))
        _ = view.handle(try mouse(.leftMouseDragged, at: CGPoint(x: 110, y: 110), in: view))
        _ = view.handle(try mouse(.leftMouseUp, at: CGPoint(x: 110, y: 110), in: view))
        XCTAssertEqual(model.selection, ["original", "a"])
        XCTAssertFalse(model.marqueeSelecting)
        // A background click clears selection, without starting a file drag.
        _ = view.handle(try mouse(.leftMouseDown, at: .zero, in: view))
        _ = view.handle(try mouse(.leftMouseUp, at: .zero, in: view))
        XCTAssertTrue(model.selection.isEmpty)
    }

    @MainActor func testDraggingPastViewportAutoscrollsAndRouteChangeEndsGesture() throws {
        let model = SearchModel()
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 300, height: 150))
        let view = MarqueeSelectionView(frame: NSRect(x: 0, y: 0, width: 300, height: 2000))
        scroll.documentView = view
        let window = testWindow(content: scroll, size: scroll.frame.size)
        defer { view.stop(); window.contentView = nil; window.close() }
        scroll.layoutSubtreeIfNeeded()
        view.configure(model: model, identity: "before")
        view.itemFrames = ["a": CGRect(x: 20, y: 20, width: 80, height: 80)]
        _ = view.handle(try mouse(.leftMouseDown, at: CGPoint(x: 2, y: 2), in: view))
        _ = view.handle(try mouse(.leftMouseDragged, at: CGPoint(x: 120, y: 180), in: view))
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertGreaterThan(scroll.contentView.bounds.minY, 0)
        XCTAssertTrue(model.marqueeSelecting)
        view.configure(model: model, identity: "after")
        XCTAssertFalse(model.marqueeSelecting)
    }

    @MainActor func testListBackgroundDragSelectsRowsAndPreservesNativeRowDrag() throws {
        let model = SearchModel()
        model.hits = (0..<6).map {
            Hit(
                path: "/fixture/row-\($0).txt", kind: "file", size: 0, mtime: 0,
                score: 0, metadataPending: true)
        }
        let list = FileList(model: model, focusFiles: {}, newTab: { _ in })
        let coordinator = list.makeCoordinator()
        let scroll = list.makeView(coordinator: coordinator)
        let window = testWindow(content: scroll, size: NSSize(width: 800, height: 400))
        defer { window.contentView = nil; window.close() }
        coordinator.update()
        scroll.layoutSubtreeIfNeeded()
        let table = try XCTUnwrap(scroll.documentView as? BrowserTable)
        let overlay = table.marquee
        XCTAssertNotNil(
            overlay.handle(try mouse(.leftMouseDown, at: CGPoint(x: 20, y: 12), in: overlay)))
        let start = CGPoint(x: 20, y: 200)
        XCTAssertTrue(overlay.visibleRect.contains(start))
        XCTAssertNil(overlay.handle(try mouse(.leftMouseDown, at: start, in: overlay)))
        _ = overlay.handle(try mouse(.leftMouseDragged, at: CGPoint(x: 250, y: 80), in: overlay))
        XCTAssertEqual(model.selection, Set(model.hits.suffix(3).map(\.path)))
        _ = overlay.handle(try mouse(.leftMouseUp, at: CGPoint(x: 250, y: 80), in: overlay))
        XCTAssertFalse(model.marqueeSelecting)
    }

    @MainActor func testIconGridPublishesBoundsAndSelectsVisibleFiles() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(
            "MarqueeSelectionTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let files = (1...18).map { folder.appendingPathComponent("Document-\($0).txt") }
        for file in files { try Data("grid fixture".utf8).write(to: file) }
        let expectedPaths = Set(files.map(\.path))
        let model = SearchModel(engine: MarqueeStatusService(), diskAccessCheck: { true })
        // Keep appearance/watch refreshes on the same real 18-file directory.
        // Default home-folder changes must never replace the seeded grid.
        model.location = folder
        model.route = folder.path
        model.hits = try await LocalFiles.load(folder, hidden: false)
        let oldViewMode = UserDefaults.standard.object(forKey: "viewMode")
        defer {
            if let oldViewMode { UserDefaults.standard.set(oldViewMode, forKey: "viewMode") }
            else { UserDefaults.standard.removeObject(forKey: "viewMode") }
        }
        model.viewMode = .icons
        let workspace = BrowserWorkspace(volumeLoader: { [] }, volumeEjector: { _ in })
        workspace.tabs = [model]
        workspace.selectedTab = model.id
        let host = NSHostingView(rootView: BrowserView(workspace: workspace, model: model))
        let window = testWindow(content: host, size: NSSize(width: 1050, height: 680))
        defer { window.contentView = nil; window.close() }
        let overlay = try await waitForGrid(in: window, model: model, expectedPaths: expectedPaths)
        defer { overlay.stop() }
        XCTAssertGreaterThan(overlay.itemFrames.count, 3)
        // SwiftUI can report a visibleRect extending left of the overlay's
        // bounds into the sidebar. Those clicks must reach native navigation.
        let sidebarPoint = CGPoint(x: -100, y: 40)
        XCTAssertFalse(overlay.bounds.contains(sidebarPoint))
        XCTAssertNotNil(
            overlay.handle(try mouse(.leftMouseDown, at: sidebarPoint, in: overlay)))
        XCTAssertNotNil(
            overlay.handle(try mouse(.leftMouseUp, at: sidebarPoint, in: overlay)))
        let frames = visibleFrames(in: overlay).values.sorted {
            $0.minY == $1.minY ? $0.minX < $1.minX : $0.minY < $1.minY
        }
        XCTAssertGreaterThan(frames.count, 3)
        guard frames.count > 3 else { return }
        let end = CGPoint(x: frames[2].maxX + 2, y: frames[2].maxY + 2)
        _ = overlay.handle(try mouse(.leftMouseDown, at: CGPoint(x: 2, y: 2), in: overlay))
        _ = overlay.handle(try mouse(.leftMouseDragged, at: end, in: overlay))
        XCTAssertGreaterThanOrEqual(model.selection.count, 3)
        XCTAssertLessThan(model.selection.count, model.hits.count)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(model.marqueeSelecting)
        _ = overlay.handle(try mouse(.leftMouseUp, at: end, in: overlay))
        XCTAssertFalse(model.marqueeSelecting)
        XCTAssertFalse(window.isVisible)
        XCTAssertFalse(window.isKeyWindow)
        XCTAssertFalse(window.isMainWindow)
    }
}
