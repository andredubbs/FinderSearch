import Foundation

/// What the storage review says about a folder.
enum StorageVerdict: String, Codable, Sendable, CaseIterable {
    /// Unique work, history or state that cannot be reliably rebuilt.
    case keep
    /// Possibly disposable, but the way to get it back has not been shown.
    case hold
    /// Generated or replaceable, with a known way to get it back.
    case removable

    var title: String {
        switch self {
        case .keep: "Keep"
        case .hold: "Hold"
        case .removable: "OK to remove"
        }
    }
}

/// How far a rule's verdict reaches into the folders beneath it.
enum StorageProtection: Sendable {
    /// Only this folder.
    case none
    /// Nothing inside can be offered for removal, whatever its own rule says.
    /// Used for history, logs, browser state and backups: removing anything
    /// inside changes the record.
    case strict
    /// Caches inside are not offered, but folders that rebuild from inputs that
    /// sit right next to them (node_modules beside package.json) still are.
    case soft
}

/// Facts about a folder's contents gathered while scanning, from entry names
/// only. Nothing is opened or read.
struct StorageMarkers: OptionSet, Sendable, Hashable {
    let rawValue: UInt16
    /// A `.sqlite`, `.sqlite3`, `.db`, `.realm` or `-wal` file: application state may live here.
    static let database = StorageMarkers(rawValue: 1 << 0)
    /// `CACHEDIR.TAG`, the standard marker a tool writes into a cache it owns.
    static let cacheTag = StorageMarkers(rawValue: 1 << 1)
    /// A `.git` entry: a source repository.
    static let git = StorageMarkers(rawValue: 1 << 2)
    static let packageJSON = StorageMarkers(rawValue: 1 << 3)
    static let swiftPackage = StorageMarkers(rawValue: 1 << 4)
    static let cargoManifest = StorageMarkers(rawValue: 1 << 5)
    /// `pyvenv.cfg`: a Python virtual environment.
    static let pythonEnvironment = StorageMarkers(rawValue: 1 << 6)
    /// `.jsonl` files: transcripts and event logs.
    static let transcripts = StorageMarkers(rawValue: 1 << 7)
    /// `Cookies`, `Local Storage`, `IndexedDB`: a browser or Electron profile.
    static let browserState = StorageMarkers(rawValue: 1 << 8)
    /// Set by the scan, never from a name: a folder beneath matched a strictly protecting rule.
    static let containsProtected = StorageMarkers(rawValue: 1 << 9)

    /// Markers that describe a folder from the names of its direct entries.
    static func from(entryName name: String, isDirectory: Bool) -> StorageMarkers {
        switch name {
        case "CACHEDIR.TAG": return .cacheTag
        case ".git": return .git
        case "package.json": return .packageJSON
        case "Package.swift": return .swiftPackage
        case "Cargo.toml": return .cargoManifest
        case "pyvenv.cfg": return .pythonEnvironment
        case "Cookies", "Local Storage", "IndexedDB": return .browserState
        default: break
        }
        if isDirectory { return [] }
        let lower = name.lowercased()
        if lower.hasSuffix(".sqlite") || lower.hasSuffix(".sqlite3") || lower.hasSuffix(".db")
            || lower.hasSuffix(".realm") || lower.hasSuffix(".sqlite-wal")
            || lower.hasSuffix(".db-wal")
        {
            return .database
        }
        if lower.hasSuffix(".jsonl") { return .transcripts }
        return []
    }
}

/// One classification rule. The id is stored per scanned folder, so the set of
/// rules is fixed and ids are never reused.
struct StorageRule: Sendable, Identifiable {
    let id: UInt8
    let verdict: StorageVerdict
    let protection: StorageProtection
    /// Removable only: true when the inputs it rebuilds from were seen next to it.
    /// Such folders stay removable inside softly protected folders.
    let rebuildsFromNeighbours: Bool
    let title: String
    /// Why, in plain words, including how it comes back (or why it doesn't).
    let reason: String
}

/// Everything the rules can look at for one folder.
struct StorageRuleInput {
    /// Path as the user knows it (`/Users/...`, not `/System/Volumes/Data/Users/...`).
    let path: String
    let name: String
    /// Markers from this folder's own entries.
    let markers: StorageMarkers
    /// Markers from anything beneath this folder.
    let subtreeMarkers: StorageMarkers
    let parentMarkers: StorageMarkers
    /// Some ancestor holds a `.git` entry.
    let insideProject: Bool
    /// Some ancestor is generated output (node_modules, Cargo target, DerivedData,
    /// SwiftPM .build, or a folder marked with CACHEDIR.TAG). Names like "logs" or
    /// "backups" inside those are build artefacts, not history.
    var insideGenerated: Bool = false
    let home: String
}

/// The fixed rule set. Rules are deliberately specific: a folder that no rule
/// recognises is left unlabelled and is never offered for removal. A folder's
/// name, location or age alone is not treated as proof that it is disposable.
enum StorageRules {
    /// Bump whenever a rule changes: saved scans built with other rules are rescanned.
    static let version = 3

    // Keep and hold.
    static let conversationHistory = StorageRule(
        id: 1, verdict: .keep, protection: .strict, rebuildsFromNeighbours: false,
        title: "Conversation history",
        reason:
            "Claude or Codex conversations and agent work records. They are not stored anywhere else and do not come back once deleted."
    )
    static let logs = StorageRule(
        id: 2, verdict: .keep, protection: .strict, rebuildsFromNeighbours: false,
        title: "Logs",
        reason:
            "Records of past events. Running the app again writes new logs; it cannot recreate these."
    )
    static let browserProfile = StorageRule(
        id: 3, verdict: .keep, protection: .strict, rebuildsFromNeighbours: false,
        title: "Browser or app profile",
        reason:
            "Holds cookies, sign-ins, history and site storage. Deleting it signs you out and loses that state."
    )
    static let backup = StorageRule(
        id: 4, verdict: .hold, protection: .strict, rebuildsFromNeighbours: false,
        title: "Backup",
        reason:
            "A backup or recovery copy. Retire it deliberately, once you know which copy replaces it. Nothing inside is offered, because removing part of a backup changes what it can restore."
    )
    static let personalFiles = StorageRule(
        id: 5, verdict: .keep, protection: .soft, rebuildsFromNeighbours: false,
        title: "Your files",
        reason:
            "A folder for your own documents, media, mail or messages. Only build output that rebuilds from files beside it is offered from inside."
    )
    static let sourceProject = StorageRule(
        id: 6, verdict: .keep, protection: .none, rebuildsFromNeighbours: false,
        title: "Source project",
        reason:
            "A Git repository. Uncommitted work, local data and ignored files are not in Git, so the folder itself is never offered. Build output inside can be."
    )
    static let xcodeArchives = StorageRule(
        id: 7, verdict: .keep, protection: .strict, rebuildsFromNeighbours: false,
        title: "Xcode archives",
        reason:
            "Shipped builds and their debug symbols, needed to read crash reports from those versions. Rebuilding does not produce identical symbols."
    )
    static let pythonEnvironment = StorageRule(
        id: 8, verdict: .hold, protection: .strict, rebuildsFromNeighbours: false,
        title: "Python environment",
        reason:
            "An installed Python environment. It can usually be rebuilt from a requirements file, but that has not been checked here and a tool may depend on it."
    )
    static let cacheWithDatabase = StorageRule(
        id: 9, verdict: .hold, protection: .strict, rebuildsFromNeighbours: false,
        title: "Cache holding a database",
        reason:
            "Called a cache, but it contains database files, which often hold app state, memory or history rather than throwaway copies. Check before removing."
    )
    static let projectDataCache = StorageRule(
        id: 10, verdict: .hold, protection: .strict, rebuildsFromNeighbours: false,
        title: "Project data",
        reason:
            "A cache or data folder inside a project, with no cache marker. Collected data is often not committed, and downloading again may not give the same result."
    )

    // Removable.
    static let nodeModules = StorageRule(
        id: 20, verdict: .removable, protection: .none, rebuildsFromNeighbours: true,
        title: "Node packages",
        reason: "Installed npm packages in a Git project. Run npm, pnpm or yarn install next to package.json to get them back."
    )
    static let cargoTarget = StorageRule(
        id: 21, verdict: .removable, protection: .none, rebuildsFromNeighbours: true,
        title: "Rust build output",
        reason: "Cargo build output, marked with CACHEDIR.TAG. cargo build recreates it."
    )
    static let swiftBuild = StorageRule(
        id: 22, verdict: .removable, protection: .none, rebuildsFromNeighbours: true,
        title: "Swift build output",
        reason: "SwiftPM build output beside Package.swift. swift build recreates it."
    )
    static let pythonBytecode = StorageRule(
        id: 23, verdict: .removable, protection: .none, rebuildsFromNeighbours: true,
        title: "Python bytecode",
        reason: "Compiled .pyc files. Python recreates them the next time the code runs."
    )
    static let derivedData = StorageRule(
        id: 24, verdict: .removable, protection: .none, rebuildsFromNeighbours: false,
        title: "Xcode build data",
        reason: "Xcode's DerivedData: build products and indexes. Xcode rebuilds them on the next build."
    )
    static let taggedCache = StorageRule(
        id: 25, verdict: .removable, protection: .none, rebuildsFromNeighbours: true,
        title: "Marked cache",
        reason: "The tool that made it marked it as a cache (CACHEDIR.TAG). The tool recreates it as needed."
    )
    static let packageCache = StorageRule(
        id: 26, verdict: .removable, protection: .none, rebuildsFromNeighbours: false,
        title: "Package download cache",
        reason: "Downloaded packages kept to speed up installs. They download again when needed (this needs a network)."
    )
    static let appCache = StorageRule(
        id: 27, verdict: .removable, protection: .none, rebuildsFromNeighbours: false,
        title: "App cache",
        reason: "An app's cache folder with no databases inside. The app recreates what it needs, and may be slower until it does."
    )
    static let simulatorCache = StorageRule(
        id: 28, verdict: .removable, protection: .none, rebuildsFromNeighbours: false,
        title: "Simulator caches",
        reason: "Cached data for iOS simulators. Recreated when simulators run."
    )
    static let toolCache = StorageRule(
        id: 29, verdict: .removable, protection: .none, rebuildsFromNeighbours: true,
        title: "Tool cache",
        reason: "Build or test tool cache beside a project file. The tool recreates it on the next run."
    )

    static let all: [StorageRule] = [
        conversationHistory, logs, browserProfile, backup, personalFiles, sourceProject,
        xcodeArchives, pythonEnvironment, cacheWithDatabase, projectDataCache,
        nodeModules, cargoTarget, swiftBuild, pythonBytecode, derivedData, taggedCache,
        packageCache, appCache, simulatorCache, toolCache,
    ]

    private static let byID: [UInt8: StorageRule] = Dictionary(
        uniqueKeysWithValues: all.map { ($0.id, $0) })

    static func rule(_ id: UInt8) -> StorageRule? { id == 0 ? nil : byID[id] }

    /// Strips the Data volume prefix so rules and decisions use normal paths.
    static func logicalPath(_ path: String) -> String {
        let data = DiskUsageRoots.dataVolumePath
        if path.hasPrefix(data + "/") { return String(path.dropFirst(data.count)) }
        return path
    }

    private static let packageCachePaths = [
        ".npm/_cacache", "Library/Caches/pip", "Library/Caches/Homebrew",
        ".cargo/registry/cache", "Library/Caches/Yarn", ".gradle/caches",
        "Library/Caches/go-build", ".cache/uv", ".cache/pip", "Library/pnpm/store",
        "Library/Caches/pnpm", ".bun/install/cache", "Library/Caches/CocoaPods",
        ".cache/huggingface/xet", "Library/Caches/ms-playwright",
    ]

    private static let personalFolders = [
        "Documents", "Desktop", "Pictures", "Movies", "Music", "Library/Mobile Documents",
        "Library/Mail", "Library/Messages", "Library/CloudStorage",
    ]

    private static let browserProfiles = [
        "Library/Application Support/Google/Chrome",
        "Library/Application Support/BraveSoftware",
        "Library/Application Support/Firefox", "Library/Application Support/Microsoft Edge",
        "Library/Application Support/Arc", "Library/Safari",
    ]

    private static let toolCacheNames: Set<String> = [
        ".next", ".turbo", ".parcel-cache", ".pytest_cache", ".mypy_cache", ".ruff_cache",
    ]

    /// True when a folder is generated output whose contents are rebuilt with it, so
    /// rules that protect by name do not apply beneath it. Decided from the folder's own
    /// entries and its parent's, before anything beneath it is scanned.
    static func isGeneratedRoot(
        path: String, name: String, markers: StorageMarkers, parentMarkers: StorageMarkers,
        home: String
    ) -> Bool {
        if markers.contains(.cacheTag) { return true }
        if name == "node_modules" && parentMarkers.contains(.packageJSON) { return true }
        if name == ".build" && parentMarkers.contains(.swiftPackage) { return true }
        if name == "__pycache__" { return true }
        return path == home + "/Library/Developer/Xcode/DerivedData"
    }

    /// The most specific rule for one folder, or nil when none applies.
    static func match(_ input: StorageRuleInput) -> StorageRule? {
        if input.insideGenerated {
            // Only rules that describe generated output apply here.
            guard let rule = matchAnywhere(input), rule.verdict == .removable else { return nil }
            return rule
        }
        return matchAnywhere(input)
    }

    private static func matchAnywhere(_ input: StorageRuleInput) -> StorageRule? {
        let home = input.home
        let path = input.path
        let name = input.name
        let relative: String? = path.hasPrefix(home + "/") ? String(path.dropFirst(home.count + 1)) : nil

        func under(_ prefix: String) -> Bool {
            guard let relative else { return false }
            return relative == prefix || relative.hasPrefix(prefix + "/")
        }

        // Exact, well-known locations first.
        if let relative {
            if packageCachePaths.contains(relative) { return packageCache }
            if relative == "Library/Developer/Xcode/DerivedData" { return derivedData }
            if relative == "Library/Developer/CoreSimulator/Caches" { return simulatorCache }
            if relative == "Library/Developer/Xcode/Archives" { return xcodeArchives }
            if relative == "Library/Application Support/MobileSync/Backup" { return backup }
            if personalFolders.contains(relative) { return personalFiles }
            if browserProfiles.contains(relative) { return browserProfile }
            let parts = relative.split(separator: "/", omittingEmptySubsequences: true)
            // ~/.claude*/projects and ~/.codex/{sessions,archived_sessions}.
            if parts.count == 2, parts[0].hasPrefix(".claude"), parts[1] == "projects" {
                return conversationHistory
            }
            if parts.count >= 2, parts[0].hasPrefix(".claude"), parts.contains("projects"),
                parts.last == "projects"
            {
                return conversationHistory
            }
            if parts.count == 2, parts[0] == ".codex",
                parts[1] == "sessions" || parts[1] == "archived_sessions"
            {
                return conversationHistory
            }
            // ~/Library/Caches/<app>: a cache unless it holds databases.
            if parts.count == 3, parts[0] == "Library", parts[1] == "Caches" {
                return input.subtreeMarkers.contains(.database) || input.markers.contains(.database)
                    ? cacheWithDatabase : appCache
            }
            if parts.count == 2, parts[0] == ".cache" {
                if input.markers.contains(.browserState) || input.subtreeMarkers.contains(.browserState) {
                    return browserProfile
                }
                if input.subtreeMarkers.contains(.database) || input.markers.contains(.database) {
                    return cacheWithDatabase
                }
                if input.markers.contains(.cacheTag) { return taggedCache }
                // Other ~/.cache folders: unknown tools, left unlabelled.
            }
            if parts.first == "Backups" && parts.count == 1 { return backup }
        }

        // By name, with the evidence that makes the name meaningful.
        // Build folders count as rebuildable only inside a source project you work on.
        // The same names inside an app's own data (~/Library, ~/.vscode/extensions)
        // belong to that app, which may not reinstall them.
        let inWorkingProject = input.insideProject || input.parentMarkers.contains(.git)
        if name == "node_modules" && input.parentMarkers.contains(.packageJSON) && inWorkingProject {
            return nodeModules
        }
        if name == "target" && input.markers.contains(.cacheTag)
            && input.parentMarkers.contains(.cargoManifest)
        {
            return cargoTarget
        }
        if name == ".build" && input.parentMarkers.contains(.swiftPackage) && inWorkingProject {
            return swiftBuild
        }
        if name == "__pycache__" { return pythonBytecode }
        if toolCacheNames.contains(name)
            && (input.parentMarkers.contains(.packageJSON) || input.parentMarkers.contains(.git)
                || input.insideProject)
        {
            return toolCache
        }
        if input.markers.contains(.pythonEnvironment) { return pythonEnvironment }
        if name == "logs" || name == "Logs" || name == "log" { return logs }
        if name == "Backups" || name == "backups" || name.hasSuffix(".sparsebundle")
            || name.hasSuffix(".backup")
        {
            return backup
        }
        if input.markers.contains(.browserState) && under("Library/Application Support") {
            return browserProfile
        }
        if input.markers.contains(.cacheTag) { return taggedCache }
        if input.insideProject && (name == "cache" || name == ".cache" || name == "data") {
            return projectDataCache
        }
        if input.markers.contains(.git) { return sourceProject }
        return nil
    }
}
