import SwiftUI

// Fixture data shared by every direction in round r1. Sizes are on-disk GB for a
// developer's home folder (illustrative, shaped like the real scans in this repo).

enum Verdict: String { case keep, hold, remove, none }

final class FNode: Identifiable {
    let id = UUID()
    let name: String
    let gb: Double
    let verdict: Verdict
    let why: String
    let back: String
    let levo: String?
    var children: [FNode]
    weak var parent: FNode?
    init(_ name: String, _ gb: Double, _ verdict: Verdict = .none, why: String = "", back: String = "",
         levo: String? = nil, _ children: [FNode] = []) {
        self.name = name; self.gb = gb; self.verdict = verdict; self.why = why; self.back = back
        self.levo = levo; self.children = children.sorted { $0.gb > $1.gb }
        for c in self.children { c.parent = self }
    }
    var total: Double { children.isEmpty ? gb : max(gb, children.reduce(0) { $0 + $1.total }) }
    var path: String {
        var parts: [String] = []
        var n: FNode? = self
        while let x = n, x.parent != nil { parts.insert(x.name, at: 0); n = x.parent }
        return "~/" + parts.joined(separator: "/")
    }
    var location: String { (path as NSString).deletingLastPathComponent }
    func find(_ name: String) -> FNode? {
        if self.name == name { return self }
        for c in children { if let f = c.find(name) { return f } }
        return nil
    }
    func all() -> [FNode] { [self] + children.flatMap { $0.all() } }
}

enum Fixture {
    static let home: FNode = FNode("andrew", 301, .none, [
        FNode("Library", 118, .keep, why: "Settings, app data and mail live here.", [
            FNode("Developer", 46, .hold, why: "Tool data; some rebuilds, some doesn't.", [
                FNode("CoreSimulator", 21, .hold, why: "Simulator devices hold installed test apps.", [
                    FNode("Devices", 17.5, .hold, why: "Booted devices keep app data."),
                    FNode("Caches", 3.5, .remove, why: "Simulator caches.", back: "Rebuilds on next launch", levo: "agrees"),
                ]),
                FNode("DerivedData", 12.4, .remove, why: "Xcode build products.", back: "Rebuilds on next build", levo: "agrees"),
                FNode("iOS DeviceSupport", 6.1, .remove, why: "Device symbols.", back: "Copied again on next connect", levo: "agrees"),
                FNode("Archives", 6, .keep, why: "Signed builds you shipped."),
            ]),
            FNode("Application Support", 31, .keep, why: "App data with no copy elsewhere.", [
                FNode("MobileSync", 14.2, .keep, why: "iPhone backups: the only copy until checked.", levo: "remove (pre-selected)"),
                FNode("Google", 7.8, .keep, why: "Browser profile."),
                FNode("Code", 4.4, .hold, why: "Editor state and extensions."),
                FNode("Other", 4.6, .keep),
            ]),
            FNode("Caches", 18, .remove, why: "App caches.", back: "Downloads again", [
                FNode("Homebrew", 4.8, .remove, why: "Homebrew download cache.", back: "Downloads again", levo: "agrees"),
                FNode("pip", 2.4, .remove, why: "Python package cache.", back: "Downloads again", levo: "agrees"),
                FNode("com.apple.Safari", 2.1, .remove, why: "Web cache.", back: "Downloads again"),
                FNode("Other", 8.7, .remove, why: "Small caches.", back: "Rebuilds"),
            ]),
            FNode("Containers", 14, .keep, why: "Sandboxed app data."),
            FNode("Mail", 6, .keep, why: "Mail store."),
            FNode("Logs", 3, .hold, why: "Logs can explain a crash later.", levo: "remove"),
        ]),
        FNode("Projects", 112, .keep, why: "Your source code.", [
            FNode("models", 40.1, .hold, why: "Downloaded model weights; some came from paid runs.", [
                FNode("llama-3.3-70b-q4", 22.4, .hold, why: "Can be downloaded again, slowly."),
                FNode("whisper-large", 9.2, .hold, why: "Can be downloaded again."),
                FNode("finetune-ckpt-0611", 8.5, .keep, why: "Your own checkpoint. No copy elsewhere.", levo: "trash"),
            ]),
            FNode("re-lab", 31, .keep, why: "Research evidence.", [
                FNode("targets", 17, .keep, why: "Captured app binaries."),
                FNode("captures", 9, .keep, why: "Evidence captures."),
                FNode("tools", 5, .keep, why: "", [
                    FNode("target", 2.2, .remove, why: "Rust build output.", back: "cargo build"),
                ]),
            ]),
            FNode("findersearch", 14, .keep, why: "Source project.", [
                FNode("web", 9.4, .keep, why: "", [
                    FNode("node_modules", 8.6, .remove, why: "Installed packages for a project you work on.", back: "npm install", levo: "agrees"),
                ]),
                FNode(".build", 3.2, .remove, why: "Swift build output.", back: "swift build", levo: "agrees"),
            ]),
            FNode("cornell-mps", 12, .keep, why: "Coursework."),
            FNode("sandbox", 9, .none, why: "No rule recognises this."),
            FNode("website", 6, .keep, why: "Source project."),
        ]),
        FNode("Movies", 28, .keep, why: "Your media."),
        FNode("Pictures", 22, .keep, why: "Photos Library: the only copy until synced."),
        FNode("Downloads", 11, .hold, why: "Downloads you may still need.", levo: "trash"),
        FNode("Documents", 6, .keep, why: "Your files."),
        FNode("Desktop", 4, .keep, why: "Your files."),
    ])

    /// Real disks nest 6–9 levels deep with long tails of small folders; the
    /// calibration against DaisyDisk showed a shallow fixture makes every map look
    /// like a toy. This grows deterministic power-law subtrees under each leaf.
    static let deepened: Bool = {
        let pools: [String] = ["src", "build", "cache", "2024", "2025", "raw", "assets", "data", "lib", "tmp", "v2",
                               "exports", "blobs", "index", "shards", "objects", "pack", "img", "logs", "db"]
        func grow(_ n: FNode, _ depth: Int, _ seed: Int) {
            guard depth < 8, n.gb > 0.15 else { return }
            let count = 2 + Int(Noise.hash(seed, depth, 11) * 6)
            var weights = (0..<count).map { i in pow(0.55 + Noise.hash(seed, i, 3) * 0.3, Double(i)) }
            let total = weights.reduce(0, +)
            weights = weights.map { $0 / total * 0.97 }
            var kids: [FNode] = []
            for (i, w) in weights.enumerated() {
                let name = pools[(seed &+ i &* 7 &+ depth) % pools.count]
                let k = FNode(name, n.gb * w, n.verdict, why: n.why, back: n.back)
                k.parent = n
                grow(k, depth + 1, seed &* 31 &+ i &+ 1)
                kids.append(k)
            }
            n.children = kids.sorted { $0.gb > $1.gb }
        }
        var i = 1
        for leaf in home.all() where leaf.children.isEmpty && leaf.parent != nil {
            var d = 0
            var p = leaf.parent
            while p != nil { d += 1; p = p?.parent }
            grow(leaf, d, i * 97)
            i += 1
        }
        return true
    }()

    /// Things a rule says can go, largest first.
    static let removable: [FNode] = ["CoreSimulator/Caches", "DerivedData", "node_modules", "iOS DeviceSupport",
        "Homebrew", ".build", "pip", "target", "com.apple.Safari"]
        .compactMap { key -> FNode? in
            if key == "CoreSimulator/Caches" { return home.find("CoreSimulator")?.children.first { $0.name == "Caches" } }
            return home.find(key)
        }
        .sorted { $0.gb > $1.gb }

    static let removableGB = 61.4
    static let removableCount = 128
    static let basket: [FNode] = [home.find("node_modules")!, home.find("Homebrew")!, home.find("pip")!]
    static let selected = home.find("node_modules")!
    /// The basket's real total, from its rows (never typed in).
    static var basketGB: Double { basket.reduce(0) { $0 + $1.total } }
    static var basketLine: String { "\(basket.count) · \(gb(basketGB))" }
    static let levoDisagree: [FNode] = [home.find("MobileSync")!, home.find("Downloads")!,
                                       home.find("finetune-ckpt-0611")!, home.find("Logs")!]
    static let changed: [(FNode, String, String)] = [
        (home.find("DerivedData")!, "+3.4 GB", "was 9.0 GB"),
        (home.find("models")!, "+2.1 GB", "was 38.0 GB"),
        (home.find("Downloads")!, "−1.2 GB", "was 12.2 GB"),
        (home.find("captures")!, "+640 MB", "new"),
    ]
}

func gb(_ v: Double) -> String {
    v >= 100 ? "\(Int(v.rounded()).formatted()) GB" : v >= 1 ? String(format: "%.1f GB", v) : String(format: "%.0f MB", v * 1000)
}

/// A size without its unit, as printed on a map (grouped above 100).
func sounding(_ v: Double) -> String {
    v >= 100 ? Int(v.rounded()).formatted() : v >= 10 ? String(format: "%.0f", v) : String(format: "%.1f", v)
}

/// Shortens a name to fit roughly `width` points at ~7 pt per character.
func fit(_ name: String, _ width: Double, perChar: Double = 7) -> String? {
    let n = Int(width / perChar)
    if n >= name.count { return name }
    if n < 4 { return nil }
    return String(name.prefix(n - 1)) + "…"
}

// MARK: - Geometry shared by the map forms

struct Arc { let node: FNode; let depth: Int; let start: Double; let end: Double; let top: FNode }

/// Sunburst arcs (angles in 0...1) down to `levels` rings.
func sunburst(_ root: FNode, levels: Int) -> [Arc] {
    var out: [Arc] = []
    func walk(_ n: FNode, _ depth: Int, _ start: Double, _ span: Double, _ top: FNode?) {
        var a = start
        let total = n.total
        for c in n.children {
            let s = span * c.total / total
            let t = top ?? c
            out.append(Arc(node: c, depth: depth, start: a, end: a + s, top: t))
            if depth + 1 < levels, s > 0.004 { walk(c, depth + 1, a, s, t) }
            a += s
        }
    }
    walk(root, 0, 0, 1, nil)
    return out
}

/// Squarified treemap rectangles in a unit rect.
func treemap(_ nodes: [FNode], in rect: CGRect) -> [(FNode, CGRect)] {
    var result: [(FNode, CGRect)] = []
    var items = nodes.filter { $0.total > 0 }
    var r = rect
    let total = items.reduce(0) { $0 + $1.total }
    guard total > 0 else { return [] }
    let scale = Double(rect.width * rect.height) / total
    func worst(_ row: [FNode], _ side: Double) -> Double {
        let areas = row.map { $0.total * scale }
        let s = areas.reduce(0, +)
        guard let mx = areas.max(), let mn = areas.min(), s > 0 else { return .infinity }
        return max(side * side * mx / (s * s), s * s / (side * side * mn))
    }
    while !items.isEmpty {
        let side = Double(min(r.width, r.height))
        var row = [items.removeFirst()]
        while let next = items.first, worst(row + [next], side) <= worst(row, side) { row.append(items.removeFirst()) }
        let area = row.reduce(0) { $0 + $1.total * scale }
        if r.width >= r.height {
            let w = area / Double(r.height)
            var y = Double(r.minY)
            for n in row { let h = n.total * scale / w; result.append((n, CGRect(x: Double(r.minX), y: y, width: w, height: h))); y += h }
            r = CGRect(x: r.minX + w, y: r.minY, width: r.width - w, height: r.height)
        } else {
            let h = area / Double(r.width)
            var x = Double(r.minX)
            for n in row { let w = n.total * scale / h; result.append((n, CGRect(x: x, y: Double(r.minY), width: w, height: h))); x += w }
            r = CGRect(x: r.minX, y: r.minY + h, width: r.width, height: r.height - h)
        }
    }
    return result
}

// MARK: - Deterministic noise for textures

struct Noise {
    static func hash(_ x: Int, _ y: Int, _ seed: Int = 0) -> Double {
        var h = UInt64(bitPattern: Int64(x &* 374761393 &+ y &* 668265263 &+ seed &* 2147483647))
        h = (h ^ (h >> 13)) &* 1274126177
        return Double(h & 0xFFFF) / 65535.0
    }
    static func value(_ x: Double, _ y: Double, _ seed: Int = 0) -> Double {
        let xi = Int(floor(x)), yi = Int(floor(y))
        let xf = x - floor(x), yf = y - floor(y)
        func s(_ t: Double) -> Double { t * t * (3 - 2 * t) }
        let a = hash(xi, yi, seed), b = hash(xi + 1, yi, seed), c = hash(xi, yi + 1, seed), d = hash(xi + 1, yi + 1, seed)
        let u = s(xf), v = s(yf)
        return a + (b - a) * u + (c - a) * v + (a - b - c + d) * u * v
    }
    static func fbm(_ x: Double, _ y: Double, _ seed: Int = 0) -> Double {
        var amp = 0.5, f = 1.0, sum = 0.0
        for o in 0..<4 { sum += amp * value(x * f, y * f, seed + o * 17); f *= 2; amp *= 0.5 }
        return sum
    }
}

/// Same rule as the app's `counted`: singular only for exactly one.
func counted(_ n: Int, _ singular: String = "item") -> String { "\(n.formatted()) \(n == 1 ? singular : singular + "s")" }

extension Fixture {
    /// What's inside node_modules, one source for every screen that shows it.
    static let nodeModulesInside: [(String, Double)] = {
        let named: [(String, Double)] = [("@swc", 1.10), ("@next", 0.62), ("typescript", 0.41), ("@babel", 0.38), ("esbuild", 0.29),
            ("react-dom", 0.24), ("@img", 0.22), ("prettier", 0.18), ("@esbuild", 0.17), ("lightningcss", 0.15), ("@types", 0.14),
            ("webpack", 0.12), ("eslint", 0.11), ("rxjs", 0.09)]
        let rest = 8.6 - named.reduce(0) { $0 + $1.1 }
        return named + [("1,186 smaller packages", rest)]
    }()
    /// What's inside DerivedData: one folder per Xcode project.
    static let derivedInside: [(String, Double)] = [("FinderSearch-ahbq", 4.1), ("graftling-dkzr", 3.0), ("PlantJournal-fmxe", 2.2),
        ("rea-xcode-cwlt", 1.4), ("Previews", 0.8), ("SwiftUIShot-qpno", 0.9)]
}
