import SwiftUI

// Direction B · Strata
// Metaphor: a drill core. The disk is read top to bottom like a core sample laid
// in its tray: each band is one depth of folders, widths are sizes, each
// top-level folder keeps its own mineral colour down the core, and the verdict
// is shown with geological map hatching (diagonal = can go, stipple = hold,
// plain = keep), so it reads without colour too.
// Layout: tabs across the top (no sidebar); the core fills the upper window; the
// band under the cursor opens into rows on the left and the reading on the right.

enum SB {
    static let shed = Color(red: 0.11, green: 0.12, blue: 0.13)
    static let shed2 = Color(red: 0.15, green: 0.16, blue: 0.17)
    static let chalk = Color(red: 0.93, green: 0.91, blue: 0.86)
    static let dust = Color(red: 0.62, green: 0.61, blue: 0.58)
    static let signal = Color(red: 0.99, green: 0.47, blue: 0.27)   // "can go": the bright vein
    static let hold = Color(red: 0.96, green: 0.78, blue: 0.33)
    static let levo = Color(red: 0.74, green: 0.55, blue: 0.98)
    // Minerals, one per top-level folder.
    // Stone, one per top-level folder, told apart by lightness only, so hue is
    // left for the verdict (critique: hue meant two things at once).
    static let minerals: [Color] = [
        Color(red: 0.36, green: 0.35, blue: 0.33),
        Color(red: 0.45, green: 0.44, blue: 0.41),
        Color(red: 0.30, green: 0.30, blue: 0.29),
        Color(red: 0.52, green: 0.50, blue: 0.46),
        Color(red: 0.40, green: 0.39, blue: 0.37),
        Color(red: 0.33, green: 0.33, blue: 0.32),
        Color(red: 0.48, green: 0.46, blue: 0.43),
        Color(red: 0.38, green: 0.37, blue: 0.35),
    ]
    static let display = "DINCondensed-Bold"
    static let numerals = "DINAlternate-Bold"
    static let body = "AvenirNext-Regular"
    static let bodyMed = "AvenirNext-Medium"
    static let bodyBold = "AvenirNext-DemiBold"
    static func word(_ v: Verdict) -> String {
        switch v { case .keep: "Keep"; case .hold: "Hold"; case .remove: "Can go"; case .none: "Unknown" }
    }
    static func tone(_ v: Verdict) -> Color {
        switch v { case .keep: chalk.opacity(0.7); case .hold: hold; case .remove: signal; case .none: dust }
    }
}

/// Fine grain over everything: the shed floor and the rock.
struct Grain: View {
    var density = 0.10
    var seed = 7
    var body: some View {
        Canvas { ctx, size in
            let step = 3.0
            var y = 0.0
            var i = 0
            while y < size.height {
                var x = 0.0
                while x < size.width {
                    let h = Noise.hash(Int(x), Int(y), seed)
                    if h < density {
                        ctx.fill(Path(CGRect(x: x + h * 9, y: y, width: 1, height: 1)), with: .color(.white.opacity(0.05 + h * 0.4)))
                    }
                    x += step; i += 1
                }
                y += step
            }
        }
        .allowsHitTesting(false)
    }
}

struct StrataCore: View {
    let root: FNode
    var selected: FNode?
    var levels = 4
    var bandHeight: CGFloat = 92
    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            var tops: [ObjectIdentifier: Int] = [:]
            for (i, c) in root.children.enumerated() { tops[ObjectIdentifier(c)] = i }
            func mineral(_ a: Arc) -> Color { SB.minerals[(tops[ObjectIdentifier(a.top)] ?? 0) % SB.minerals.count] }
            for arc in sunburst(root, levels: levels) {
                let x0 = arc.start * w + 1, x1 = arc.end * w - 1
                guard x1 - x0 > 1.5 else { continue }
                let y0 = Double(arc.depth) * Double(bandHeight) + 1
                let rect = CGRect(x: x0, y: y0, width: x1 - x0, height: Double(bandHeight) - 2)
                // Rock: mineral body with wavy bedding lines.
                let base = mineral(arc)
                ctx.fill(Path(rect), with: .color(base))
                var lam = Path()
                var ly = y0 + 9
                while ly < y0 + Double(bandHeight) - 4 {
                    lam.move(to: CGPoint(x: x0, y: ly))
                    var x = x0
                    while x < x1 {
                        x = min(x1, x + 12)
                        lam.addLine(to: CGPoint(x: x, y: ly + (Noise.value(x / 40, ly / 9, arc.depth) - 0.5) * 5))
                    }
                    ly += 11
                }
                ctx.stroke(lam, with: .color(.black.opacity(0.07)), lineWidth: 0.7)
                // Verdict hatching.
                var hatch = Path()
                switch arc.node.verdict {
                case .remove:
                    var hx = x0 - Double(bandHeight)
                    while hx < x1 {
                        hatch.move(to: CGPoint(x: hx, y: y0 + Double(bandHeight)))
                        hatch.addLine(to: CGPoint(x: hx + Double(bandHeight), y: y0))
                        hx += 7
                    }
                    ctx.drawLayer { l in
                        l.clip(to: Path(rect))
                        l.fill(Path(rect), with: .color(SB.signal.opacity(0.55)))
                        l.stroke(hatch, with: .color(SB.signal), lineWidth: 1.6)
                    }
                case .hold:
                    var dy = y0 + (x1 - x0 > 58 ? 46 : 4)
                    var row = 0
                    while dy < y0 + Double(bandHeight) {
                        var dx = x0 + (row % 2 == 0 ? 3 : 7)
                        while dx < x1 { hatch.addEllipse(in: CGRect(x: dx, y: dy, width: 3.2, height: 3.2)); dx += 7 }
                        dy += 6; row += 1
                    }
                    ctx.fill(hatch, with: .color(SB.hold.opacity(0.9)))
                default: break
                }
                if let l = arc.node.levo, l != "agrees" {
                    ctx.fill(Path(CGRect(x: x0, y: y0, width: x1 - x0, height: 4)), with: .color(SB.levo))
                }
                if arc.node === selected {
                    ctx.stroke(Path(rect.insetBy(dx: -1.5, dy: -1.5)), with: .color(SB.chalk), lineWidth: 3)
                }
                if x1 - x0 > 58, let label = fit(arc.node.name, x1 - x0 - 14, perChar: 7.5) {
                    ctx.draw(Text(label).font(.f(SB.display, 17)).foregroundColor(SB.chalk),
                             at: CGPoint(x: x0 + 8, y: y0 + 10), anchor: .topLeading)
                    ctx.draw(Text(gb(arc.node.total)).font(.f(SB.numerals, 13)).foregroundColor(SB.chalk.opacity(0.85)),
                             at: CGPoint(x: x0 + 8, y: y0 + 30), anchor: .topLeading)
                }
            }
        }
    }
}

struct StrataTabs: View {
    var active: Int
    var scanning = false
    var body: some View {
        HStack(spacing: 30) {
            Spacer().frame(width: 64)
            Text("Strata").font(.f(SB.display, 26)).foregroundStyle(SB.chalk)
            ForEach(Array([("Core", scanning ? "186 GB…" : "301 GB", SB.chalk), ("Can go", scanning ? "–" : "61.4 GB", SB.signal),
                          ("Levo", scanning ? "–" : "4", SB.levo), ("Changed", scanning ? "–" : "4", SB.hold),
                          ("Basket", gb(Fixture.basketGB), SB.signal)].enumerated()), id: \.offset) { i, t in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(t.0).font(.f(i == active ? SB.bodyBold : SB.bodyMed, 14))
                        .foregroundStyle(i == active ? SB.chalk : SB.dust)
                    Text(t.1).font(.f(SB.numerals, 14)).foregroundStyle(t.2)
                }
                .overlay(alignment: .bottom) {
                    if i == active { Rectangle().fill(t.2).frame(height: 3).offset(y: 17) }
                }
            }
            Spacer()
            HStack(spacing: 16) {
                Text("On disk").font(.f(SB.bodyBold, 13)).foregroundStyle(SB.chalk)
                Text("File size").font(.f(SB.body, 13)).foregroundStyle(SB.dust)
                Image(systemName: "arrow.clockwise").foregroundStyle(SB.dust)
            }
        }
        .padding(.horizontal, 20).frame(height: 56)
    }
}

struct StrataReading: View {
    let n: FNode
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(n.name).font(.f(SB.display, 34)).foregroundStyle(SB.chalk)
                Text(SB.word(n.verdict)).font(.f(SB.bodyBold, 15)).foregroundStyle(SB.tone(n.verdict))
            }
            Text(n.path).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(SB.dust)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("8.6 GB").font(.f(SB.numerals, 30)).foregroundStyle(SB.chalk)
                Text("on disk · 9.1 GB file size · 214,330 files").font(.f(SB.body, 13)).foregroundStyle(SB.dust)
            }
            Rule(color: SB.chalk.opacity(0.15)).padding(.vertical, 4)
            Text("\(n.why) Comes back with \(n.back).").font(.f(SB.body, 14.5)).foregroundStyle(SB.chalk)
            Text("Levo agrees: remove, it rebuilds.").font(.f(SB.body, 13)).foregroundStyle(SB.dust)
            HStack(spacing: 22) {
                ForEach([("Keep", "K", SB.chalk), ("Hold", "H", SB.hold), ("Can go", "G", SB.signal)], id: \.0) { t in
                    HStack(spacing: 6) {
                        Text(t.0).font(.f(SB.bodyMed, 14)).foregroundStyle(t.2)
                        KeyCap(key: t.1, color: t.2)
                    }
                }
                Spacer()
                Text("Add to Basket").font(.f(SB.bodyBold, 14)).foregroundStyle(SB.shed)
                    .padding(.horizontal, 18).frame(height: 36)
                    .background(SB.signal, in: RoundedRectangle(cornerRadius: 6))
            }.padding(.top, 6)
        }
    }
}

struct StrataRows: View {
    let title: String
    let rows: [FNode]
    var selected: FNode?
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.f(SB.display, 24)).foregroundStyle(SB.chalk)
                Spacer()
                Text("\(rows.count) items").font(.f(SB.body, 12.5)).foregroundStyle(SB.dust)
            }.padding(.bottom, 8)
            ForEach(rows) { n in
                HStack(spacing: 10) {
                    Text(n.name).font(.f(n === selected ? SB.bodyBold : SB.body, 13.5)).foregroundStyle(SB.chalk)
                    Spacer()
                    Text(SB.word(n.verdict)).font(.f(SB.body, 12.5)).foregroundStyle(SB.tone(n.verdict))
                    Text(gb(n.total)).font(.f(SB.numerals, 14)).foregroundStyle(SB.chalk).frame(width: 64, alignment: .trailing)
                }
                .frame(height: 32)
                .background(n === selected ? SB.chalk.opacity(0.07) : .clear)
                Rule(color: SB.chalk.opacity(0.08))
            }
        }
    }
}

struct StrataMain: View {
    var compact = false
    var body: some View {
        MacWindow(dark: true) {
            ZStack {
                LinearGradient(colors: [SB.shed2, SB.shed], startPoint: .top, endPoint: .bottom)
                Grain()
                VStack(spacing: 0) {
                    StrataTabs(active: 0)
                    HStack(alignment: .top, spacing: 12) {
                        // Depth scale, like the marks on a core tray.
                        VStack(alignment: .trailing, spacing: 0) {
                            ForEach(["~", "1", "2", "3", "4", "5"], id: \.self) { d in
                                Text(d).font(.f(SB.numerals, 13)).foregroundStyle(SB.dust).frame(height: compact ? 50 : 76, alignment: .top)
                            }
                        }.frame(width: 18)
                        StrataCore(root: Fixture.home, selected: Fixture.home.find("findersearch"), levels: 6, bandHeight: compact ? 50 : 76)
                            .frame(height: compact ? 300 : 456)
                    }
                    .padding(.horizontal, 20).padding(.top, 14)
                    HStack(alignment: .top, spacing: 48) {
                        StrataRows(title: "findersearch", rows: Fixture.home.find("findersearch")!.children
                                   + Fixture.home.find("web")!.children, selected: Fixture.selected)
                            .frame(width: compact ? 340 : 440)
                        StrataReading(n: Fixture.selected)
                    }
                    .padding(.horizontal, 50).padding(.top, 26)
                    Spacer(minLength: 0)
                    HStack {
                        Text("Updated from the saved core of Nov 8 · 42 changed folders re-read in 1.3 s")
                        Spacer()
                        HStack(spacing: 14) {
                            HStack(spacing: 5) { Rectangle().fill(SB.signal).frame(width: 14, height: 8); Text("Can go") }
                            HStack(spacing: 5) { Rectangle().fill(SB.hold).frame(width: 14, height: 8); Text("Hold") }
                            HStack(spacing: 5) { Rectangle().fill(SB.chalk.opacity(0.6)).frame(width: 14, height: 8); Text("Keep") }
                            HStack(spacing: 5) { Rectangle().fill(SB.levo).frame(width: 14, height: 3); Text("Levo disagrees") }
                        }
                    }
                    .font(.f(SB.body, 11.5)).foregroundStyle(SB.dust)
                    .padding(.horizontal, 20).frame(height: 32)
                }
            }
        }
    }
}

/// The Levo tab: where Levo and this review disagree.
struct StrataLevo: View {
    var body: some View {
        MacWindow(dark: true) {
            ZStack {
                LinearGradient(colors: [SB.shed2, SB.shed], startPoint: .top, endPoint: .bottom)
                Grain()
                VStack(alignment: .leading, spacing: 0) {
                    StrataTabs(active: 2)
                    HStack(alignment: .top, spacing: 56) {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Levo would remove 4 things we keep or hold").font(.f(SB.display, 28)).foregroundStyle(SB.chalk)
                            Text("218 Levo removals checked · 31 are outside this scan")
                                .font(.f(SB.body, 14)).foregroundStyle(SB.dust)
                            HStack {
                                Text("").frame(width: 260, alignment: .leading)
                                Text("Levo says").frame(width: 190, alignment: .leading)
                                Text("We say").frame(width: 360, alignment: .leading)
                                Spacer()
                                Text("On disk")
                            }
                            .font(.f(SB.bodyMed, 12)).foregroundStyle(SB.dust).padding(.top, 14)
                            Rule(color: SB.chalk.opacity(0.25))
                            ForEach(Fixture.levoDisagree) { n in
                                HStack(alignment: .top) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(n.name).font(.f(SB.bodyBold, 15)).foregroundStyle(SB.chalk)
                                        Text(n.path).font(.system(size: 11, design: .monospaced)).foregroundStyle(SB.dust).lineLimit(1).truncationMode(.middle)
                                    }.frame(width: 260, alignment: .leading)
                                    Text(n.levo ?? "").font(.f(SB.bodyMed, 14)).foregroundStyle(SB.levo).frame(width: 190, alignment: .leading)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(SB.word(n.verdict)).font(.f(SB.bodyBold, 14)).foregroundStyle(SB.tone(n.verdict))
                                        Text(n.why).font(.f(SB.body, 13)).foregroundStyle(SB.chalk.opacity(0.85))
                                    }.frame(width: 360, alignment: .leading)
                                    Spacer()
                                    VStack(alignment: .trailing, spacing: 6) {
                                        Text(gb(n.total)).font(.f(SB.numerals, 17)).foregroundStyle(SB.chalk)
                                        HStack(spacing: 12) {
                                            Text("Keep ours").font(.f(SB.bodyMed, 12)).foregroundStyle(SB.chalk.opacity(0.8)).fixedSize()
                                            Text("Side with Levo").font(.f(SB.bodyMed, 12)).foregroundStyle(SB.levo).fixedSize()
                                        }
                                    }
                                }
                                .padding(.vertical, 4)
                                Rule(color: SB.chalk.opacity(0.08))
                            }
                            // Where Levo and the review agree, so the disagreements read against them.
                            HStack(alignment: .firstTextBaseline) {
                                Text("Where Levo agrees").font(.f(SB.display, 22)).foregroundStyle(SB.chalk)
                                Spacer()
                                Text("14 folders · 38.6 GB").font(.f(SB.numerals, 14)).foregroundStyle(SB.signal)
                            }.padding(.top, 26)
                            Rule(color: SB.chalk.opacity(0.25))
                            ForEach(Fixture.removable.filter { $0.levo == "agrees" }.prefix(4)) { n in
                                HStack {
                                    Text(n.name).font(.f(SB.bodyMed, 13.5)).foregroundStyle(SB.chalk).frame(width: 260, alignment: .leading)
                                    Text("remove").font(.f(SB.bodyMed, 13)).foregroundStyle(SB.levo).frame(width: 190, alignment: .leading)
                                    Text("Can go · \(n.back)").font(.f(SB.body, 13)).foregroundStyle(SB.signal).frame(width: 360, alignment: .leading)
                                    Spacer()
                                    Text(gb(n.total)).font(.f(SB.numerals, 15)).foregroundStyle(SB.chalk)
                                }.frame(height: 30)
                                Rule(color: SB.chalk.opacity(0.08))
                            }
                            Spacer(minLength: 0)
                        }
                        // The core again, narrow, with only the disagreements lit.
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Where they sit in the core").font(.f(SB.display, 19)).foregroundStyle(SB.dust)
                            StrataCore(root: Fixture.home, selected: Fixture.home.find("MobileSync"), levels: 4, bandHeight: 120)
                                .frame(width: 330, height: 480)
                                .saturation(0.5)
                        }
                    }
                    .padding(.horizontal, 50).padding(.top, 22)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
    }
}

/// First run: the core is drilled band by band while the scan reads folders.
struct StrataScanning: View {
    var body: some View {
        MacWindow(dark: true) {
            ZStack {
                LinearGradient(colors: [SB.shed2, SB.shed], startPoint: .top, endPoint: .bottom)
                Grain()
                VStack(alignment: .leading, spacing: 0) {
                    StrataTabs(active: 0, scanning: true)
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .trailing, spacing: 0) {
                            ForEach(["~", "1", "2", "3", "4"], id: \.self) { d in
                                Text(d).font(.f(SB.numerals, 13)).foregroundStyle(SB.dust).frame(height: 76, alignment: .top)
                            }
                        }.frame(width: 18)
                        // Bands appear as their folders finish; the unread part of the core stays dark.
                        StrataCore(root: Fixture.home, selected: nil, levels: 5, bandHeight: 76)
                            .frame(height: 380)
                            .mask(alignment: .leading) { Rectangle().frame(width: 1400 * 0.62) }
                            .overlay(alignment: .leading) {
                                Rectangle().fill(SB.signal).frame(width: 2, height: 380).offset(x: 1400 * 0.62)
                            }
                    }
                    .padding(.horizontal, 20).padding(.top, 14)
                    HStack(alignment: .top, spacing: 60) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Reading ~/ · 62%").font(.f(SB.display, 30)).foregroundStyle(SB.chalk)
                            Text("1,284,330 items · 186 GB so far").font(.f(SB.numerals, 17)).foregroundStyle(SB.signal)
                            Text("~/Library/Developer/CoreSimulator/Devices/7F1C…/data/Containers").font(.system(size: 11.5, design: .monospaced)).foregroundStyle(SB.dust)
                            Text("First read of this folder. Later opens re-read only what changed.")
                                .font(.f(SB.body, 13.5)).foregroundStyle(SB.chalk.opacity(0.8)).padding(.top, 6)
                            Text("Stop").font(.f(SB.bodyBold, 14)).foregroundStyle(SB.chalk)
                                .padding(.horizontal, 18).frame(height: 32)
                                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(SB.chalk.opacity(0.4))).padding(.top, 6)
                        }
                        .frame(width: 520, alignment: .leading)
                        StrataRows(title: "Largest so far", rows: (Array(Fixture.home.find("Library")!.children.prefix(3))
                                   + Array(Fixture.home.find("Projects")!.children.prefix(3))).sorted { $0.total > $1.total }, selected: nil)
                    }
                    .padding(.horizontal, 50).padding(.top, 30)
                    Spacer()
                }
            }
        }
    }
}
