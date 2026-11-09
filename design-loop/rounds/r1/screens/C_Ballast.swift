import SwiftUI

// Direction C · Ballast (revision 2, after CRITIQUE-1)
// Metaphor: weight you carry and can drop. The map is a treemap: every folder is
// a block whose area is its weight, coloured by what can be dropped. Select any
// number of blocks and drop them together; a Sort mode walks the 20 heaviest one
// at a time for a quick pass. Ground: an ordered Bayer dither, like the halftone
// on a cargo manifest. Two families: Rockwell (headings, weights) and SF Pro.

enum CB {
    static let deep = Color(red: 0.07, green: 0.17, blue: 0.15)
    static let deep2 = Color(red: 0.10, green: 0.23, blue: 0.20)
    static let sand = Color(red: 0.92, green: 0.77, blue: 0.45)
    static let foam = Color(red: 0.93, green: 0.95, blue: 0.91)
    static let sea = Color(red: 0.62, green: 0.74, blue: 0.69)
    static let drop = Color(red: 1.00, green: 0.50, blue: 0.37)
    static let keep = Color(red: 0.38, green: 0.53, blue: 0.56)
    static let levo = Color(red: 0.82, green: 0.62, blue: 1.0)
    static let display = "Rockwell-Bold"
    static let displayReg = "Rockwell-Regular"
    static func tone(_ v: Verdict) -> Color {
        switch v { case .keep: keep; case .hold: sand; case .remove: drop; case .none: Color(red: 0.45, green: 0.52, blue: 0.50) }
    }
    static func word(_ v: Verdict) -> String {
        switch v { case .keep: "Keep"; case .hold: "Hold"; case .remove: "Drop"; case .none: "Unsorted" }
    }
}

/// Ordered (Bayer 4×4) dither between two greens, light falling from the top left.
struct Dither: View {
    var a = CB.deep, b = CB.deep2
    var cell: CGFloat = 4
    var body: some View {
        Canvas { ctx, size in
            let m: [[Double]] = [[0, 8, 2, 10], [12, 4, 14, 6], [3, 11, 1, 9], [15, 7, 13, 5]]
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(a))
            var y = 0.0
            var j = 0
            while y < size.height {
                var x = 0.0
                var i = 0
                var row = Path()
                while x < size.width {
                    let g = 1 - min(1, hypot(x / size.width * 0.9, y / size.height) * 0.9)
                    let n = Noise.fbm(x / 300, y / 300, 5) * 0.5
                    let v = g * 0.75 + n * 0.5
                    if v > (m[j % 4][i % 4] + 0.5) / 16 { row.addRect(CGRect(x: x, y: y, width: cell, height: cell)) }
                    x += cell; i += 1
                }
                ctx.fill(row, with: .color(b))
                y += cell; j += 1
            }
        }
    }
}

struct BallastTop: View {
    var active: Int
    var body: some View {
        HStack(spacing: 26) {
            Spacer().frame(width: 64)
            Text("Ballast").font(.f(CB.display, 21)).foregroundStyle(CB.sand)
            ForEach(Array([("Map", "301 GB"), ("Sort", "20 heaviest"), ("Changed", "4"), ("Levo", "4"),
                          ("Basket", gb(Fixture.basketGB))].enumerated()), id: \.offset) { i, t in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(t.0).font(.system(size: 13.5, weight: i == active ? .semibold : .regular))
                        .foregroundStyle(i == active ? CB.foam : CB.sea)
                    Text(t.1).font(.f(CB.displayReg, 13)).foregroundStyle(i == 3 ? CB.levo : i == 4 ? CB.drop : CB.sea)
                }
                .overlay(alignment: .bottom) { if i == active { Rectangle().fill(CB.sand).frame(height: 2.5).offset(y: 16) } }
            }
            Spacer()
            Text("Macintosh HD · 214 GB free").font(.system(size: 12.5)).foregroundStyle(CB.sea)
            Image(systemName: "arrow.clockwise").foregroundStyle(CB.sea)
        }
        .padding(.horizontal, 20).frame(height: 52)
    }
}

/// Treemap layout shared by the view and anything anchored to a tile.
/// Bodies sit strictly inside their parent (critique pass 2: labels collided
/// because child bodies overflowed the parent by 8 pt).
struct Tile { let node: FNode; let rect: CGRect; let level: Int }

func ballastLayout(_ root: FNode, in size: CGSize) -> [Tile] {
    var out: [Tile] = []
    for (n, r) in treemap(root.children, in: CGRect(origin: .zero, size: size)) {
        out.append(Tile(node: n, rect: r, level: 0))
        guard !n.children.isEmpty, r.width > 60, r.height > 60 else { continue }
        let body = CGRect(x: r.minX + 3, y: r.minY + 24, width: r.width - 6, height: r.height - 27)
        for (m, mr) in treemap(n.children, in: body) {
            out.append(Tile(node: m, rect: mr, level: 1))
            guard !m.children.isEmpty, mr.width > 110, mr.height > 76 else { continue }
            let inner = CGRect(x: mr.minX + 4, y: mr.minY + 24, width: mr.width - 8, height: mr.height - 28)
            for (k, kr) in treemap(m.children, in: inner) { out.append(Tile(node: k, rect: kr, level: 2)) }
        }
    }
    return out
}

/// What a tile may print: name and size, size alone, or nothing. A size is never cut.
func tileLabel(_ n: FNode, width: Double, height: Double) -> (String?, String?) {
    guard height > 26 else { return (nil, nil) }
    let size = gb(n.total)
    let sizeW = Double(size.count) * 7 + 16
    if width < sizeW { return (nil, nil) }
    if let name = fit(n.name, width - sizeW - 8), n.name.count <= 3 || name.count >= 4 { return (name, size) }
    return (nil, size)
}

struct BallastTreemap: View {
    let root: FNode
    var selected: Set<String> = []
    var body: some View {
        GeometryReader { geo in
            let tiles = ballastLayout(root, in: geo.size)
            ZStack(alignment: .topLeading) {
                ForEach(Array(tiles.enumerated()), id: \.offset) { _, t in
                    let n = t.node, r = t.rect
                    if t.level == 0 {
                        if n.children.isEmpty {
                            RoundedRectangle(cornerRadius: 6).fill(CB.tone(n.verdict).opacity(n.verdict == .keep ? 0.42 : 0.6))
                                .frame(width: max(0, r.width - 6), height: max(0, r.height - 27))
                                .position(x: r.midX, y: r.minY + 24 + (r.height - 27) / 2)
                        }
                        let (name, size) = tileLabel(n, width: r.width - 6, height: 40)
                        HStack(spacing: 6) {
                            if let name { Text(name).font(.system(size: 13, weight: .bold)) }
                            if let size { Text(size).font(.f(CB.displayReg, 13)).foregroundStyle(CB.sand) }
                        }
                        .foregroundStyle(CB.foam).lineLimit(1)
                        .frame(width: max(0, r.width - 8), alignment: .leading)
                        .position(x: r.midX, y: r.minY + 12)
                    } else {
                        let tone = CB.tone(n.verdict)
                        let dark = n.verdict == .keep || n.verdict == .none
                        ZStack(alignment: .topLeading) {
                            RoundedRectangle(cornerRadius: t.level == 1 ? 6 : 4)
                                .fill(tone.opacity(dark ? (t.level == 1 ? 0.42 : 0.62) : (t.level == 1 ? 0.6 : 0.95)))
                            let (name, size) = tileLabel(n, width: r.width - 3, height: r.height - 3)
                            if name != nil || size != nil {
                                HStack(alignment: .firstTextBaseline, spacing: 6) {
                                    if let name { Text(name).font(.system(size: 12, weight: .semibold)) }
                                    if let size { Text(size).font(.f(CB.displayReg, 12)) }
                                }
                                .lineLimit(1).foregroundStyle(dark ? CB.foam : CB.deep).padding(7)
                            }
                            if let l = n.levo, l != "agrees" {
                                Path { p in p.move(to: .zero); p.addLine(to: CGPoint(x: 16, y: 0)); p.addLine(to: CGPoint(x: 0, y: 16)) }
                                    .fill(CB.levo)
                            }
                            if selected.contains(n.name) { RoundedRectangle(cornerRadius: 5).strokeBorder(CB.foam, lineWidth: 3) }
                        }
                        .frame(width: max(0, r.width - 3), height: max(0, r.height - 3))
                        .position(x: r.midX, y: r.midY)
                    }
                }
            }
        }
    }
}

/// The reading for the selected block, as a popover anchored to it (Flighty's
/// card over the map), so the map keeps the whole window.
struct BallastCallout: View {
    let n: FNode
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline) {
                Text(n.name).font(.f(CB.display, 24)).foregroundStyle(CB.foam)
                Spacer()
                Text(gb(n.total)).font(.f(CB.display, 24)).foregroundStyle(CB.drop)
            }
            Text(n.path).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(CB.sea)
            Text("\(n.why) Comes back: \(n.back.lowercased()). Levo agrees.").font(.system(size: 13.5)).foregroundStyle(CB.foam)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Fixture.derivedInside.prefix(4), id: \.0) { r in
                    HStack {
                        Text(r.0).font(.system(size: 12.5, design: .monospaced)).foregroundStyle(CB.foam.opacity(0.85))
                        Spacer()
                        Text(gb(r.1)).font(.f(CB.displayReg, 12.5)).foregroundStyle(CB.foam.opacity(0.85))
                    }.frame(height: 24)
                    Rule(color: CB.foam.opacity(0.08))
                }
                let rest = Fixture.derivedInside.dropFirst(4)
                HStack {
                    Text("\(rest.count) more projects").font(.system(size: 12.5)).foregroundStyle(CB.sea)
                    Spacer()
                    Text(gb(rest.reduce(0) { $0 + $1.1 })).font(.f(CB.displayReg, 12.5)).foregroundStyle(CB.sea)
                }.frame(height: 24)
            }
            HStack(spacing: 8) {
                ForEach([("Keep", "K", CB.keep), ("Hold", "H", CB.sand), ("Drop", "D", CB.drop)], id: \.0) { t in
                    HStack(spacing: 6) {
                        Text(t.0).font(.system(size: 13.5, weight: .semibold))
                        KeyCap(key: t.1, color: t.0 == "Keep" ? CB.foam : CB.deep)
                    }
                    .foregroundStyle(t.0 == "Keep" ? CB.foam : CB.deep)
                    .frame(maxWidth: .infinity).frame(height: 32)
                    .background(t.2, in: RoundedRectangle(cornerRadius: 8))
                }
            }.padding(.top, 4)
        }
        .padding(16)
        .frame(width: 360)
        .background(CB.deep.opacity(0.96), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(CB.foam.opacity(0.18)))
        .shadow(color: .black.opacity(0.5), radius: 22, y: 8)
    }
}

struct BallastLegend: View {
    var body: some View {
        HStack(spacing: 20) {
            HStack(spacing: 6) { RoundedRectangle(cornerRadius: 3).fill(CB.drop).frame(width: 14, height: 9); Text("Drop · 61.4 GB") }
            HStack(spacing: 6) { RoundedRectangle(cornerRadius: 3).fill(CB.sand).frame(width: 14, height: 9); Text("Hold · 92.0 GB") }
            HStack(spacing: 6) { RoundedRectangle(cornerRadius: 3).fill(CB.keep).frame(width: 14, height: 9); Text("Keep") }
            HStack(spacing: 6) { Path { p in p.move(to: .zero); p.addLine(to: CGPoint(x: 10, y: 0)); p.addLine(to: CGPoint(x: 0, y: 10)) }.fill(CB.levo).frame(width: 10, height: 10); Text("Levo disagrees") }
            Spacer()
            Text("Basket \(gb(Fixture.basketGB)) · Homebrew, pip, node_modules").foregroundStyle(CB.drop)
            Text("Shift-click picks several · Space adds to Basket").foregroundStyle(CB.sea)
        }
        .font(.system(size: 12, weight: .medium)).foregroundStyle(CB.foam)
        .padding(.horizontal, 22).frame(height: 32)
    }
}

struct BallastMain: View {
    var compact = false
    var body: some View {
        MacWindow(dark: true) {
            ZStack {
                Dither()
                VStack(spacing: 0) {
                    BallastTop(active: 0)
                    GeometryReader { g in
                        let tiles = ballastLayout(Fixture.home, in: g.size)
                        let sel = tiles.first { $0.node.name == "DerivedData" }?.rect ?? .zero
                        ZStack(alignment: .topLeading) {
                            BallastTreemap(root: Fixture.home, selected: ["DerivedData"])
                            // Callout below the selected block, over kept folders, with a pointer up to it.
                            let x = max(4, min(g.size.width - 370, sel.midX - 120))
                            let y = min(g.size.height - 400, sel.maxY + 12)
                            Path { p in
                                p.move(to: CGPoint(x: sel.midX, y: sel.maxY - 2))
                                p.addLine(to: CGPoint(x: sel.midX - 10, y: y + 1))
                                p.addLine(to: CGPoint(x: sel.midX + 10, y: y + 1))
                                p.closeSubpath()
                            }.fill(CB.deep.opacity(0.96))
                            BallastCallout(n: Fixture.home.find("DerivedData")!)
                                .scaleEffect(compact ? 0.86 : 1, anchor: .topLeading)
                                .offset(x: x, y: y)
                        }
                    }
                    .padding(.horizontal, 20).padding(.top, 4)
                    BallastLegend()
                }
            }
        }
    }
}

/// Sort mode: the 20 heaviest, one at a time, for a quick pass.
struct BallastSort: View {
    var body: some View {
        MacWindow(dark: true) {
            ZStack {
                Dither()
                VStack(spacing: 0) {
                    BallastTop(active: 1)
                    HStack(alignment: .top, spacing: 56) {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(Array(Fixture.removable.enumerated()), id: \.offset) { i, n in
                                HStack(spacing: 8) {
                                    RoundedRectangle(cornerRadius: 3)
                                        .fill(i == 0 ? CB.drop.opacity(0.35) : i == 1 ? CB.drop : CB.foam.opacity(0.2))
                                        .frame(width: max(8, CGFloat(n.total) * 10), height: 16)
                                    Text(n.name).font(.system(size: 12.5, weight: i == 1 ? .bold : .regular))
                                        .foregroundStyle(i == 1 ? CB.foam : CB.sea).lineLimit(1)
                                    if i == 0 { Text("dropped").font(.system(size: 11.5)).foregroundStyle(CB.drop).fixedSize() }
                                }
                                .frame(height: 24)
                            }
                            ForEach(["Xcode Previews", "Yarn cache", "go-build", "Gradle caches", "Electron cache", "CocoaPods",
                                     "huggingface .locks", "npm _cacache", "Playwright browsers", "Docker buildx", "conda pkgs"], id: \.self) { name in
                                HStack(spacing: 8) {
                                    RoundedRectangle(cornerRadius: 3).fill(CB.foam.opacity(0.2)).frame(width: max(8, CGFloat(22 - name.count) * 1.2), height: 16)
                                    Text(name).font(.system(size: 12.5)).foregroundStyle(CB.sea).lineLimit(1)
                                }.frame(height: 24)
                            }
                        }
                        .frame(width: 280, alignment: .leading)
                        VStack(alignment: .leading, spacing: 10) {
                            Text("2 of 20").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(CB.sea)
                            Text("node_modules").font(.f(CB.display, 34)).foregroundStyle(CB.foam)
                            Text("~/Projects/findersearch/web").font(.system(size: 12.5, design: .monospaced)).foregroundStyle(CB.sea)
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(gb(8.6)).font(.f(CB.display, 40)).foregroundStyle(CB.drop)
                                Text("on disk · 214,330 files · last touched 3 weeks ago").font(.system(size: 13)).foregroundStyle(CB.sea)
                            }
                            Text("Installed packages for a project you work on. Comes back with npm install. Levo agrees.")
                                .font(.system(size: 15)).foregroundStyle(CB.foam).padding(.top, 4)
                            HStack(spacing: 10) {
                                ForEach([("Keep", "K", CB.keep), ("Hold", "H", CB.sand), ("Drop", "D", CB.drop)], id: \.0) { t in
                                    HStack(spacing: 8) {
                                        Text(t.0).font(.system(size: 14, weight: .semibold))
                                        KeyCap(key: t.1, color: t.0 == "Keep" ? CB.foam : CB.deep)
                                    }
                                    .foregroundStyle(t.0 == "Keep" ? CB.foam : CB.deep)
                                    .frame(width: 130, height: 38)
                                    .background(t.2, in: RoundedRectangle(cornerRadius: 8))
                                }
                                Text("Skip").font(.system(size: 13, weight: .medium)).foregroundStyle(CB.sea).padding(.leading, 10)
                            }.padding(.top, 10)
                            // The thing on the table, drawn: its own treemap.
                            BallastTreemap(root: FNode("node_modules", 8.6, .remove, Fixture.nodeModulesInside.map { FNode($0.0, $0.1, .remove) }))
                                .frame(height: 360).padding(.top, 18)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 40).padding(.top, 26)
                    Spacer(minLength: 0)
                }
            }
        }
    }
}

/// Dropping the basket: a sheet over the map.
struct BallastBasket: View {
    var body: some View {
        ZStack(alignment: .top) {
            BallastMain()
            Color.black.opacity(0.3).padding(.top, 52)
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Move \(counted(Fixture.basket.count)) to the Trash?").font(.f(CB.display, 22)).foregroundStyle(CB.foam)
                    Spacer()
                    Text(gb(Fixture.basketGB)).font(.f(CB.display, 22)).foregroundStyle(CB.drop)
                }.padding(.bottom, 12)
                ForEach(Fixture.basket) { n in
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 3).fill(CB.drop).frame(width: CGFloat(n.total) * 12, height: 12)
                        Text(n.name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(CB.foam)
                        Text(n.location).font(.system(size: 11, design: .monospaced)).foregroundStyle(CB.sea)
                        Spacer()
                        Text(gb(n.total)).font(.f(CB.displayReg, 15)).foregroundStyle(CB.foam)
                    }.frame(height: 34)
                    Rule(color: CB.foam.opacity(0.1))
                }
                Text("Each is weighed again first. Edit ▸ Undo brings them back.").font(.system(size: 12.5)).foregroundStyle(CB.sea).padding(.top, 12)
                HStack(spacing: 10) {
                    Spacer()
                    Text("Cancel").font(.system(size: 13.5, weight: .medium)).foregroundStyle(CB.foam)
                        .padding(.horizontal, 16).frame(height: 32)
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(CB.foam.opacity(0.4)))
                    HStack(spacing: 8) {
                        Text("Drop \(counted(Fixture.basket.count, "Item"))").font(.system(size: 13.5, weight: .semibold))
                        KeyCap(key: "↩", color: CB.deep)
                    }
                    .foregroundStyle(CB.deep).padding(.horizontal, 16).frame(height: 32)
                    .background(CB.drop, in: RoundedRectangle(cornerRadius: 8))
                }.padding(.top, 14)
            }
            .padding(24).frame(width: 620)
            .background(CB.deep)
            .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10))
            .shadow(color: .black.opacity(0.45), radius: 24, y: 10)
            .padding(.top, 53)
        }
    }
}
