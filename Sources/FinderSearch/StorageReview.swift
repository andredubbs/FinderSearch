import Foundation
import SQLite3

// MARK: - Your decisions

/// A verdict you set on a path. It overrides the rules for that path, and a Keep
/// or Hold also protects everything inside it.
struct StorageDecision: Codable, Equatable, Sendable {
    var verdict: StorageVerdict
    var decidedAt: Date
}

/// Decisions by normal path (`/Users/...`), saved as JSON so they survive rescans
/// and restarts.
@MainActor final class StorageDecisionStore: ObservableObject {
    @Published private(set) var decisions: [String: StorageDecision] = [:]
    @Published private(set) var error: String?
    let fileURL: URL

    nonisolated static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("FinderSearch", isDirectory: true)
            .appendingPathComponent("storage-decisions.json")
    }

    init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? Self.defaultURL
        load()
    }

    private func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            let data = try Data(contentsOf: fileURL)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            decisions = try decoder.decode([String: StorageDecision].self, from: data)
        } catch {
            // Never overwrite a file we could not read: keep it for inspection.
            self.error = "Your saved decisions could not be read (\(error.localizedDescription)). Nothing will be saved over them."
        }
    }

    func set(_ verdict: StorageVerdict?, for path: String) {
        guard error == nil else { return }
        var updated = decisions
        if let verdict {
            updated[path] = StorageDecision(verdict: verdict, decidedAt: Date())
        } else {
            updated[path] = nil
        }
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(updated).write(to: fileURL, options: .atomic)
            decisions = updated
        } catch {
            self.error = "Could not save your decision: \(error.localizedDescription)"
        }
    }
}

// MARK: - Levo

/// One of Levo's checked findings, read from its own database.
struct LevoFinding: Equatable, Sendable {
    let path: String
    /// "remove", "trash" or "review".
    let recommendation: String
    let title: String
    let group: String
    /// Levo's own claim about recovery: "gone", "downloads" or "rebuilds".
    let comesBack: String
    /// Levo pre-selected it for deletion.
    let selected: Bool

    var wantsRemoval: Bool { recommendation == "remove" || recommendation == "trash" }

    var comesBackText: String {
        switch comesBack {
        case "gone": "Levo says it does not come back"
        case "downloads": "Levo says it downloads again"
        case "rebuilds": "Levo says it rebuilds"
        default: "Levo gives no recovery route"
        }
    }

    var recommendationText: String {
        switch recommendation {
        case "remove": selected ? "Levo: remove (pre-selected)" : "Levo: remove"
        case "trash": "Levo: move to Trash"
        case "review": "Levo: review"
        default: "Levo: \(recommendation)"
        }
    }
}

enum LevoImportError: Error, LocalizedError {
    case missing(String)
    case unreadable(String)

    var errorDescription: String? {
        switch self {
        case .missing(let path): "Levo's database was not found at \(path)."
        case .unreadable(let message): "Levo's database could not be read: \(message)"
        }
    }
}

/// Reads Levo's verified findings. The database is opened read-only; Levo's
/// files are never written.
enum LevoImport {
    static var defaultDatabase: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Levo/verdicts.sqlite")
    }

    static func load(from url: URL = defaultDatabase) throws -> [String: LevoFinding] {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw LevoImportError.missing(url.path)
        }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "mode", value: "ro")]
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(components.url!.absoluteString, &db, flags, nil) == SQLITE_OK,
            let db
        else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            sqlite3_close(db)
            throw LevoImportError.unreadable(message)
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, 2_000)
        var statement: OpaquePointer?
        guard
            sqlite3_prepare_v2(
                db, "SELECT path, verified FROM items WHERE verified IS NOT NULL", -1, &statement,
                nil) == SQLITE_OK
        else { throw LevoImportError.unreadable(String(cString: sqlite3_errmsg(db))) }
        defer { sqlite3_finalize(statement) }
        var findings: [String: LevoFinding] = [:]
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else {
                throw LevoImportError.unreadable(String(cString: sqlite3_errmsg(db)))
            }
            guard let rawPath = sqlite3_column_text(statement, 0),
                let rawJSON = sqlite3_column_blob(statement, 1)
            else { continue }
            let path = String(cString: rawPath)
            let data = Data(bytes: rawJSON, count: Int(sqlite3_column_bytes(statement, 1)))
            guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { continue }
            findings[path] = LevoFinding(
                path: path,
                recommendation: object["recommendation"] as? String ?? "",
                title: object["title"] as? String ?? (path as NSString).lastPathComponent,
                group: object["group"] as? String ?? "",
                comesBack: object["comesBack"] as? String ?? "",
                selected: (object["smartlySelected"] as? Bool) ?? false)
        }
        return findings
    }
}

// MARK: - Labels

/// The review's verdict on one scanned item, with where it came from.
struct StorageLabel: Equatable, Sendable {
    enum Source: Equatable, Sendable {
        /// You decided this path.
        case you
        /// A rule matched this folder.
        case rule
        /// Inherited from a folder above, by your decision there or its rule.
        case inherited(path: String, byYou: Bool)
        /// The folder's own rule says removable, but something inside is protected.
        case containsProtected
    }

    let verdict: StorageVerdict
    let title: String
    let reason: String
    let source: Source

    var isInherited: Bool {
        if case .inherited = source { return true }
        return false
    }
}

/// Pure combination of one scan, your decisions and Levo's findings. Order of
/// precedence, nearest first:
/// 1. Keep or Hold you set on a folder above: protects everything inside.
/// 2. Your decision on the item itself.
/// 3. OK to remove you set on a folder above.
/// 4. A strictly protecting rule above (history, logs, profiles, backups).
/// 5. The item's own rule. A removable folder with protected data inside becomes
///    Hold; a cache inside one of your folders follows that folder.
/// 6. The nearest rule above that is removable or protects softly.
/// Anything else is unlabelled and never offered for removal.
struct StorageReview: Sendable {
    let snapshot: DiskUsageSnapshot
    let decisions: [String: StorageDecision]
    let levo: [String: LevoFinding]

    func node(_ id: Int) -> DiskUsageNode? {
        snapshot.nodes.indices.contains(id) ? snapshot.nodes[id] : nil
    }

    /// The path decisions and Levo use for a node.
    func logicalPath(_ node: DiskUsageNode) -> String { StorageRules.logicalPath(node.path) }

    private func ancestors(of node: DiskUsageNode) -> [DiskUsageNode] {
        var chain: [DiskUsageNode] = []
        var current = node.parentID
        while let id = current, let parent = self.node(id) {
            chain.append(parent)
            current = parent.parentID
        }
        return chain
    }

    private func display(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    func label(for id: Int) -> StorageLabel? {
        guard let node = node(id) else { return nil }
        let chain = ancestors(of: node)
        let ownDecision = node.kind == .smallFiles ? nil : decisions[logicalPath(node)]

        for ancestor in chain {
            let path = logicalPath(ancestor)
            if let decision = decisions[path], decision.verdict != .removable {
                return StorageLabel(
                    verdict: decision.verdict, title: "Inside a folder you marked \(decision.verdict.title)",
                    reason: "You marked \(display(path)) \(decision.verdict.title), which covers everything inside it.",
                    source: .inherited(path: path, byYou: true))
            }
        }
        if let ownDecision {
            return StorageLabel(
                verdict: ownDecision.verdict, title: "Your decision",
                reason: "You marked this \(ownDecision.verdict.title) on \(ownDecision.decidedAt.formatted(date: .abbreviated, time: .shortened)).",
                source: .you)
        }
        for ancestor in chain {
            let path = logicalPath(ancestor)
            if decisions[path]?.verdict == .removable {
                return StorageLabel(
                    verdict: .removable, title: "Inside a folder you marked OK to remove",
                    reason: "You marked \(display(path)) OK to remove.",
                    source: .inherited(path: path, byYou: true))
            }
        }
        for ancestor in chain {
            if let rule = ancestor.rule, rule.protection == .strict {
                return inherited(rule, from: ancestor)
            }
        }
        if node.kind != .smallFiles, let rule = node.rule {
            if rule.verdict == .removable {
                if node.subtreeMarkers.contains(.containsProtected) { return containsProtected(rule) }
                if !rule.rebuildsFromNeighbours,
                    let soft = chain.first(where: { $0.rule?.protection == .soft }), let softRule = soft.rule
                {
                    return inherited(softRule, from: soft)
                }
            }
            return StorageLabel(verdict: rule.verdict, title: rule.title, reason: rule.reason, source: .rule)
        }
        for ancestor in chain {
            guard let rule = ancestor.rule else { continue }
            if rule.verdict == .removable {
                if node.subtreeMarkers.contains(.containsProtected) { return containsProtected(rule) }
                return inherited(rule, from: ancestor)
            }
            if rule.protection == .soft { return inherited(rule, from: ancestor) }
        }
        return nil
    }

    private func inherited(_ rule: StorageRule, from ancestor: DiskUsageNode) -> StorageLabel {
        let path = logicalPath(ancestor)
        return StorageLabel(
            verdict: rule.verdict, title: "Inside \(rule.title.lowercased())",
            reason: "\(display(path)): \(rule.reason)", source: .inherited(path: path, byYou: false))
    }

    private func containsProtected(_ rule: StorageRule) -> StorageLabel {
        StorageLabel(
            verdict: .hold, title: "\(rule.title), with kept data inside",
            reason:
                "\(rule.reason) But something inside it is protected (history, logs, a profile or a backup), so the folder as a whole is not offered. Open it to remove the parts that can go.",
            source: .containsProtected)
    }

    /// Why an item cannot go in the cleanup basket, or nil when it can.
    func removalBlocker(for id: Int) -> String? {
        guard let node = node(id) else { return "This item is no longer in the scan." }
        if node.parentID == nil { return "This is the folder you scanned." }
        if node.kind == .smallFiles {
            return "Grouped small files can't be removed as a group. Browse the folder to pick them."
        }
        if node.inode == 0 { return "This item can't be checked before removal." }
        guard let label = label(for: id) else {
            return "No rule recognises this, so it isn't offered. Mark it OK to remove if you know it is safe."
        }
        guard label.verdict == .removable else { return "Marked \(label.verdict.title): \(label.title)." }
        let prefix = logicalPath(node) + "/"
        if decisions.contains(where: { $0.key.hasPrefix(prefix) && $0.value.verdict != .removable }) {
            return "You marked something inside it Keep or Hold."
        }
        return nil
    }

    /// Top-most items that can go in the basket, largest first.
    func candidates() -> [Int] {
        var chosen = Set<Int>()
        var ordered: [Int] = []
        for node in snapshot.nodes where node.parentID != nil && node.kind != .smallFiles {
            let ownRemovable =
                node.rule?.verdict == .removable
                || decisions[logicalPath(node)]?.verdict == .removable
            guard ownRemovable else { continue }
            var ancestorChosen = false
            var current = node.parentID
            while let id = current {
                if chosen.contains(id) { ancestorChosen = true; break }
                current = snapshot.nodes[id].parentID
            }
            guard !ancestorChosen, removalBlocker(for: node.id) == nil else { continue }
            chosen.insert(node.id)
            ordered.append(node.id)
        }
        return ordered.sorted {
            snapshot.nodes[$0].allocatedBytes > snapshot.nodes[$1].allocatedBytes
        }
    }

    /// The node for a normal path, if the scan kept one.
    func nodeID(forLogicalPath path: String) -> Int? {
        guard let root = node(snapshot.rootID) else { return nil }
        // A scan of the Data volume (or of /) covers normal paths from the top.
        let wholeDisk = root.path == DiskUsageRoots.dataVolumePath || root.path == "/"
        let rootPath = wholeDisk ? "" : logicalPath(root)
        let base = rootPath + "/"
        if path == rootPath || (wholeDisk && path == "/") { return root.id }
        guard path.hasPrefix(base) else { return nil }
        var current = root
        for component in path.dropFirst(base.count).split(separator: "/") {
            guard
                let next = current.children.lazy.compactMap({ self.node($0) })
                    .first(where: { $0.kind != .smallFiles && $0.name == component })
            else { return nil }
            current = next
        }
        return current.id
    }

    func levoFinding(for id: Int) -> LevoFinding? {
        guard let node = node(id), node.kind != .smallFiles else { return nil }
        return levo[logicalPath(node)]
    }

    struct Disagreement: Identifiable, Sendable {
        let id: Int
        let finding: LevoFinding
        let label: StorageLabel
    }

    /// Levo would remove these; this review keeps or holds them.
    func levoDisagreements() -> (rows: [Disagreement], outsideScan: Int) {
        var rows: [Disagreement] = []
        var outside = 0
        for finding in levo.values where finding.wantsRemoval {
            guard let id = nodeID(forLogicalPath: finding.path) else { outside += 1; continue }
            if let label = label(for: id), label.verdict != .removable {
                rows.append(Disagreement(id: id, finding: finding, label: label))
            }
        }
        rows.sort { snapshot.nodes[$0.id].allocatedBytes > snapshot.nodes[$1.id].allocatedBytes }
        return (rows, outside)
    }
}
