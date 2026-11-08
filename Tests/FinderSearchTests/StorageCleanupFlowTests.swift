import Darwin
import XCTest
@testable import FinderSearch

/// The cleanup basket through the window's model, on real folders: what the app
/// does, not only what the review computes.
@MainActor
final class StorageCleanupFlowTests: XCTestCase {
    private var root: URL!
    private var decisionsFile: URL!

    override func setUp() async throws {
        var resolved = [CChar](repeating: 0, count: Int(PATH_MAX))
        XCTAssertNotNil(realpath(FileManager.default.temporaryDirectory.path, &resolved))
        root = URL(fileURLWithPath: String(cString: resolved))
            .appendingPathComponent("FinderSearch-cleanup-\(UUID().uuidString)")
        decisionsFile = root.deletingLastPathComponent()
            .appendingPathComponent("decisions-\(UUID().uuidString).json")
        let project = root.appendingPathComponent("demo-project")
        for folder in [".git", "node_modules/left-pad", "src/__pycache__"] {
            try FileManager.default.createDirectory(
                at: project.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try Data("{}".utf8).write(to: project.appendingPathComponent("package.json"))
        try Data(count: 2_000_000).write(to: project.appendingPathComponent("node_modules/left-pad/index.js"))
        try Data(count: 1_500_000).write(to: project.appendingPathComponent("src/__pycache__/m.pyc"))
        try Data(count: 1_500_000).write(to: project.appendingPathComponent("src/main.py"))
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: decisionsFile)
    }

    private func reviewedModel() async throws -> DiskUsageModel {
        let model = DiskUsageModel(
            root: root, volumeLoader: { [] }, decisions: StorageDecisionStore(fileURL: decisionsFile))
        model.start()
        for _ in 0..<200 where model.phase != .finished { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(model.phase, .finished)
        await model.loadLevo { [:] }
        for _ in 0..<200 where model.reviewing { try await Task.sleep(nanoseconds: 20_000_000) }
        return model
    }

    private func id(_ model: DiskUsageModel, _ relative: String) throws -> Int {
        let path = root.appendingPathComponent(relative).path
        return try XCTUnwrap(model.snapshot?.nodes.first { $0.path == path }?.id, relative)
    }

    func testRemovableItemsGoInTheBasketAndToTheTrash() async throws {
        let model = try await reviewedModel()
        let modules = try id(model, "demo-project/node_modules")
        let cache = try id(model, "demo-project/src/__pycache__")
        XCTAssertEqual(Set(model.candidates), [modules, cache])
        XCTAssertNil(model.removalBlocker(for: modules))
        XCTAssertNotNil(model.removalBlocker(for: try id(model, "demo-project/src")))

        model.addToBasket(model.candidates)
        XCTAssertEqual(Set(model.basket), [modules, cache])

        var sent: [URL] = []
        let actions = StorageFileActions(
            trash: { urls, done in
                sent = urls
                done(urls)
            }, undo: {})
        model.moveBasketToTrash(using: actions)
        XCTAssertEqual(Set(sent.map(\.lastPathComponent)), ["node_modules", "__pycache__"])
        XCTAssertTrue(model.basket.isEmpty)
        XCTAssertEqual(model.trashed, [modules, cache])
        XCTAssertNotNil(model.removalBlocker(for: modules), "already moved")
    }

    func testYourKeepBlocksTheBasketAndPersists() async throws {
        let model = try await reviewedModel()
        let cache = try id(model, "demo-project/src/__pycache__")
        model.decide(.keep, for: cache)
        for _ in 0..<200 where model.reviewing || model.candidates.contains(cache) {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(model.label(for: cache)?.verdict, .keep)
        XCTAssertNotNil(model.removalBlocker(for: cache))
        model.addToBasket([cache])
        XCTAssertTrue(model.basket.isEmpty)
        XCTAssertFalse(model.candidates.contains(cache))

        let reopened = try await reviewedModel()
        XCTAssertEqual(reopened.label(for: try id(reopened, "demo-project/src/__pycache__"))?.verdict, .keep)
    }

    func testBasketRefusesAnItemReplacedSinceTheScan() async throws {
        let model = try await reviewedModel()
        let cache = try id(model, "demo-project/src/__pycache__")
        model.addToBasket([cache])
        let path = root.appendingPathComponent("demo-project/src/__pycache__")
        try FileManager.default.removeItem(at: path)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        let checked = model.verifiedBasket()
        XCTAssertTrue(checked.urls.isEmpty)
        XCTAssertEqual(checked.problems.count, 1)
    }
}
