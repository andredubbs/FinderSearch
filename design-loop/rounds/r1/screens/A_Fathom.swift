import SwiftUI

// Direction A · Fathom (revision 2, after CRITIQUE-1)
// Metaphor: a sounding chart. The disk is charted like water depth: rings are
// depth, soundings (italic sizes) are printed on the water, magenta marks the
// cautions (Levo disagrees), drying-green marks ground you can clear.
// The linework is isobaths traced from the chart's own outline outwards, so the
// texture is the map's shape, not wallpaper (critique: "contour encodes nothing").
// Two families: Iowan Old Style (chart lettering, soundings) and SF Pro (UI).

enum FA {
    static let shallow = Color(red: 0.81, green: 0.89, blue: 0.93)
    static let deep = Color(red: 0.66, green: 0.81, blue: 0.88)
    static let line = Color(red: 0.25, green: 0.45, blue: 0.58)
    static let ink = Color(red: 0.05, green: 0.16, blue: 0.24)
    static let ink2 = Color(red: 0.24, green: 0.36, blue: 0.45)
    static let magenta = Color(red: 0.71, green: 0.09, blue: 0.44)
    static let keep = Color(red: 0.13, green: 0.33, blue: 0.47)
    static let hold = Color(red: 0.84, green: 0.62, blue: 0.20)
    static let clear = Color(red: 0.24, green: 0.55, blue: 0.37)
    static let none = Color(red: 0.55, green: 0.62, blue: 0.67)
    static func tone(_ v: Verdict) -> Color {
        switch v { case .keep: keep; case .hold: hold; case .remove: clear; case .none: none }
    }
    static func word(_ v: Verdict) -> String {
        switch v { case .keep: "Keep"; case .hold: "Hold"; case .remove: "Clear"; case .none: "Uncharted" }
    }
    static let roman = "IowanOldStyle-Roman"
    static let bold = "IowanOldStyle-Bold"
    static let italic = "IowanOldStyle-Italic"
    static let boldItalic = "IowanOldStyle-BoldItalic"
}

/// The chart and its isobaths in one coordinate space. `centre` and `radius` place
/// the chart; isobaths run outward from its outline to the edges of the canvas.
struct FathomSea: View {
    let root: FNode
    var selected: FNode?
    var levels = 7
    var centre: CGPoint
    var radius: Double
    var names = true
    var body: some View {
        Canvas { ctx, size in
            let c = centre
            let R = radius
            let hole = R * 0.24
            let ring = (R - hole) / Double(levels)
            let arcs = sunburst(root, levels: levels)
            // Outline of the chart, sampled round the circle, then smoothed.
            let n = 360
            var env = [Double](repeating: hole, count: n)
            for a in arcs {
                let r1 = hole + Double(a.depth + 1) * ring
                let i0 = Int(a.start * Double(n)), i1 = max(i0, Int(a.end * Double(n)))
                for i in i0...min(n - 1, i1) where env[i] < r1 { env[i] = r1 }
            }
            var smooth = env
            for i in 0..<n {
                var s = 0.0
                for k in -9...9 { s += env[(i + k + n) % n] }
                smooth[i] = s / 19
            }
            // Isobaths: offsets of the outline, fading with distance, every fifth one heavier.
            for k in 1...40 {
                var p = Path()
                for i in 0...n {
                    let th = Double(i % n) / Double(n) * 2 * .pi - .pi / 2
                    let r = smooth[i % n] + Double(k) * 15 + sin(th * 3 + Double(k) * 0.4) * Double(k) * 0.6
                    let pt = CGPoint(x: c.x + cos(th) * r, y: c.y + sin(th) * r)
                    i == 0 ? p.move(to: pt) : p.addLine(to: pt)
                }
                let major = k % 5 == 0
                let fade = max(0.05, 0.42 - Double(k) * 0.009)
                ctx.stroke(p, with: .color(FA.line.opacity(major ? fade : fade * 0.45)), lineWidth: major ? 1.1 : 0.6)
            }
            // The chart.
            for arc in arcs {
                let r0 = hole + Double(arc.depth) * ring + 1
                let r1 = r0 + ring - 2
                let a0 = Angle(radians: arc.start * 2 * .pi - .pi / 2 + 0.004)
                let a1 = Angle(radians: arc.end * 2 * .pi - .pi / 2 - 0.004)
                guard a1 > a0, (arc.end - arc.start) * 2 * .pi * r1 > 1.2 else { continue }
                var p = Path()
                p.addArc(center: c, radius: r1, startAngle: a0, endAngle: a1, clockwise: false)
                p.addArc(center: c, radius: r0, startAngle: a1, endAngle: a0, clockwise: true)
                p.closeSubpath()
                ctx.fill(p, with: .color(FA.tone(arc.node.verdict).opacity(0.95 - 0.07 * Double(arc.depth))))
                if let l = arc.node.levo, l != "agrees" {
                    ctx.stroke(p, with: .color(FA.magenta), style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
                }
                if arc.node === selected { ctx.stroke(p, with: .color(FA.ink), lineWidth: 3) }
                // Names on the first ring, soundings on any arc with room.
                let span = (arc.end - arc.start) * 2 * .pi * (r0 + r1) / 2
                let mid = (arc.start + arc.end) / 2 * 2 * .pi - .pi / 2
                let rr = (r0 + r1) / 2
                let pt = CGPoint(x: c.x + cos(mid) * rr, y: c.y + sin(mid) * rr)
                let light = arc.node.verdict == .keep
                let fg = light ? Color.white.opacity(0.94) : FA.ink
                let size = sounding(arc.node.total)
                if names && arc.depth == 0 && span > 110, let label = fit(arc.node.name, min(span * 0.75, ring * 2.0), perChar: 7.5) {
                    ctx.draw(Text(label).font(.system(size: 12, weight: .semibold)).foregroundColor(fg),
                             at: CGPoint(x: pt.x, y: pt.y - 9))
                    ctx.draw(Text(size).font(.f(FA.italic, 15)).foregroundColor(fg), at: CGPoint(x: pt.x, y: pt.y + 9))
                } else if span > 40 && ring > 24 {
                    ctx.draw(Text(size).font(.f(FA.italic, 12)).foregroundColor(fg), at: pt)
                }
            }
            ctx.fill(Path(ellipseIn: CGRect(x: c.x - hole + 2, y: c.y - hole + 2, width: 2 * hole - 4, height: 2 * hole - 4)),
                     with: .color(FA.shallow))
            ctx.draw(Text(root.name).font(.f(FA.roman, 18)).foregroundColor(FA.ink), at: CGPoint(x: c.x, y: c.y - 24))
            ctx.draw(Text(gb(root.total)).font(.f(FA.boldItalic, hole > 70 ? 28 : 20)).foregroundColor(FA.ink), at: CGPoint(x: c.x, y: c.y + 6))
            ctx.draw(Text("on disk").font(.system(size: 11)).foregroundColor(FA.ink2), at: CGPoint(x: c.x, y: c.y + 30))
        }
    }
}

struct FathomToolbar: View {
    var crumbs: [String]
    var basket = Fixture.basketLine
    var body: some View {
        HStack(spacing: 14) {
            Spacer().frame(width: 72)
            Text("Fathom").font(.f(FA.bold, 18)).foregroundStyle(FA.ink)
            Rectangle().fill(FA.ink.opacity(0.25)).frame(width: 1, height: 18)
            HStack(spacing: 6) {
                Image(systemName: "chevron.left").foregroundStyle(FA.ink2)
                Image(systemName: "chevron.right").foregroundStyle(FA.ink2.opacity(0.4))
            }.font(.system(size: 13, weight: .semibold))
            HStack(spacing: 6) {
                ForEach(Array(crumbs.enumerated()), id: \.offset) { i, c in
                    if i > 0 { Text("›").foregroundStyle(FA.ink2.opacity(0.6)) }
                    Text(c).font(.system(size: 13, weight: i == crumbs.count - 1 ? .semibold : .regular))
                        .foregroundStyle(i == crumbs.count - 1 ? FA.ink : FA.ink2)
                }
            }
            Spacer()
            HStack(spacing: 14) {
                Text("On disk").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(FA.ink)
                    .overlay(alignment: .bottom) { Rectangle().fill(FA.ink).frame(height: 1.5).offset(y: 4) }
                Text("File size").font(.system(size: 12.5)).foregroundStyle(FA.ink2)
            }
            Rectangle().fill(FA.ink.opacity(0.25)).frame(width: 1, height: 18)
            HStack(spacing: 6) {
                Image(systemName: "shippingbox.fill").foregroundStyle(FA.clear)
                Text("Basket").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(FA.ink)
                Text(basket).font(.f(FA.italic, 14)).foregroundStyle(FA.ink)
            }
            Image(systemName: "arrow.clockwise").font(.system(size: 13, weight: .semibold)).foregroundStyle(FA.ink2)
        }
        .padding(.horizontal, 20).frame(height: 52)
    }
}

/// The reading for the selected thing: top of the right column, not a panel.
struct FathomReading: View {
    let n: FNode
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(n.name).font(.f(FA.bold, 26)).foregroundStyle(FA.ink)
                Text(FA.word(n.verdict)).font(.system(size: 14, weight: .semibold)).foregroundStyle(FA.tone(n.verdict))
                Spacer()
                Text(gb(n.total)).font(.f(FA.boldItalic, 26)).foregroundStyle(FA.ink)
            }
            Text(n.path).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(FA.ink2)
            Text("\(n.why) Comes back with \(n.back). Levo agrees.").font(.system(size: 13.5)).foregroundStyle(FA.ink).padding(.top, 4)
            Text("9.1 GB file size · 214,330 files · shares no blocks, so all 8.6 GB comes back").font(.system(size: 12)).foregroundStyle(FA.ink2)
            HStack(spacing: 18) {
                ForEach([("Keep", "K", FA.keep), ("Hold", "H", FA.hold), ("Clear", "C", FA.clear)], id: \.0) { t in
                    HStack(spacing: 5) {
                        Text(t.0).font(.system(size: 13.5, weight: t.0 == "Clear" ? .semibold : .medium)).foregroundStyle(t.2)
                        KeyCap(key: t.1, color: t.2)
                    }
                    .fixedSize()
                }
                Spacer()
                HStack(spacing: 8) {
                    Image(systemName: "shippingbox.fill")
                    Text("Add to Basket").font(.system(size: 13.5, weight: .semibold))
                    KeyCap(key: "␣", color: .white)
                }
                .fixedSize()
                .foregroundStyle(.white).padding(.horizontal, 14).frame(height: 32)
                .background(FA.clear, in: RoundedRectangle(cornerRadius: 7))
            }
            .padding(.top, 8)
        }
    }
}

/// The focused folder's contents as rows on the chart.
struct FathomLog: View {
    let folder: FNode
    var selected: FNode?
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(folder.name).font(.f(FA.roman, 19)).foregroundStyle(FA.ink)
                Spacer()
                Text("\(folder.children.count) items · \(gb(folder.total))").font(.f(FA.italic, 14)).foregroundStyle(FA.ink2)
            }.padding(.bottom, 6)
            Rule(color: FA.ink.opacity(0.35))
            ForEach(folder.children.prefix(7)) { n in
                let on = n === selected
                HStack(spacing: 10) {
                    Circle().fill(FA.tone(n.verdict)).frame(width: 8, height: 8)
                    Text(n.name).font(.system(size: 13, weight: on ? .semibold : .regular)).foregroundStyle(FA.ink).lineLimit(1)
                    if let l = n.levo, l != "agrees" {
                        Text("Levo: \(l)").font(.system(size: 11.5, weight: .medium)).foregroundStyle(FA.magenta)
                    }
                    Spacer()
                    Text(FA.word(n.verdict)).font(.system(size: 12)).foregroundStyle(FA.tone(n.verdict))
                    Text(gb(n.total)).font(.f(FA.italic, 15)).foregroundStyle(FA.ink).frame(width: 60, alignment: .trailing)
                }
                .frame(height: 30)
                .padding(.horizontal, 6)
                .background(on ? FA.ink.opacity(0.08) : .clear)
                Rule(color: FA.ink.opacity(0.1))
            }
        }
    }
}

/// What moved and what conflicts.
struct FathomSide: View {
    var body: some View {
        HStack(alignment: .top, spacing: 32) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Changed since Nov 8").font(.f(FA.roman, 17)).foregroundStyle(FA.ink).padding(.bottom, 6)
                Rule(color: FA.ink.opacity(0.3))
                ForEach(Array(Fixture.changed.enumerated()), id: \.offset) { _, c in
                    HStack {
                        Text(c.0.name).font(.system(size: 13)).foregroundStyle(FA.ink)
                        Spacer()
                        Text(c.1).font(.f(FA.boldItalic, 14)).foregroundStyle(c.1.hasPrefix("−") ? FA.clear : FA.hold)
                    }.frame(height: 28)
                    Rule(color: FA.ink.opacity(0.1))
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                Text("Cautions").font(.f(FA.roman, 17)).foregroundStyle(FA.magenta).padding(.bottom, 6)
                Rule(color: FA.magenta.opacity(0.4))
                ForEach(Fixture.levoDisagree) { n in
                    HStack {
                        Text(n.name).font(.system(size: 13)).foregroundStyle(FA.ink).lineLimit(1)
                        Spacer()
                        Text("Levo: \(n.levo ?? "")").font(.system(size: 11.5)).foregroundStyle(FA.magenta).lineLimit(1)
                    }.frame(height: 28)
                    Rule(color: FA.ink.opacity(0.1))
                }
            }
        }
    }
}

/// The basket as rows at the foot of the column; the sheet only confirms.
struct FathomBasketRows: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Basket").font(.f(FA.roman, 17)).foregroundStyle(FA.ink)
                Text(gb(Fixture.basketGB)).font(.f(FA.boldItalic, 15)).foregroundStyle(FA.clear)
                Spacer()
                Text("Move \(counted(Fixture.basket.count, "Item")) to Trash…").font(.system(size: 12.5, weight: .semibold)).foregroundStyle(FA.clear)
            }.padding(.bottom, 6)
            Rule(color: FA.clear.opacity(0.5))
            HStack(spacing: 22) {
                ForEach(Fixture.basket) { n in
                    HStack(spacing: 6) {
                        Circle().fill(FA.clear).frame(width: 7, height: 7)
                        Text(n.name).font(.system(size: 13)).foregroundStyle(FA.ink)
                        Text(gb(n.total)).font(.f(FA.italic, 14)).foregroundStyle(FA.ink2)
                    }
                }
            }.frame(height: 30)
        }
    }
}

struct FathomStatus: View {
    var left = "Updated the saved chart from Nov 8 · 42 changed folders re-read in 1.3 s"
    var levo: String? = "Levo disagrees on 4"
    var clear = "Clear: 61.4 GB in 128 folders"
    var body: some View {
        HStack(spacing: 16) {
            Text(left)
            Spacer()
            Text(clear).foregroundStyle(FA.clear)
            if let levo { Text(levo).foregroundStyle(FA.magenta) }
        }
        .font(.system(size: 11.5)).foregroundStyle(FA.ink2)
        .padding(.horizontal, 20).frame(height: 30)
    }
}

struct FathomGround: View {
    var body: some View {
        RadialGradient(colors: [FA.shallow, FA.deep], center: .init(x: 0.28, y: 0.52), startRadius: 60, endRadius: 1100)
    }
}

struct FathomMain: View {
    let focus = Fixture.home.find("Projects")!
    var compact = false
    var body: some View {
        MacWindow {
            ZStack(alignment: .topLeading) {
                FathomGround()
                GeometryReader { g in
                    let r = compact ? 285.0 : 372.0
                    FathomSea(root: focus, selected: Fixture.selected, levels: 7,
                              centre: CGPoint(x: (compact ? 24 : 34) + r, y: 52 + (g.size.height - 82) / 2), radius: r)
                }
                VStack(spacing: 0) {
                    FathomToolbar(crumbs: ["andrew", "Projects"])
                    Rule(color: FA.ink.opacity(0.18))
                    HStack(alignment: .top, spacing: 0) {
                        Spacer().frame(width: compact ? 610 : 800)
                        VStack(alignment: .leading, spacing: compact ? 18 : 26) {
                            FathomReading(n: Fixture.selected)
                            FathomLog(folder: focus, selected: Fixture.home.find("findersearch"))
                            if !compact { FathomSide(); FathomBasketRows() }
                        }
                        .padding(.trailing, 28).padding(.top, 22)
                    }
                    Spacer(minLength: 0)
                    FathomStatus()
                }
            }
        }
    }
}

/// The removable list: soundings of everything that can be cleared.
struct FathomRemovable: View {
    var body: some View {
        MacWindow {
            ZStack(alignment: .topLeading) {
                FathomGround()
                FathomSea(root: Fixture.home, selected: nil, levels: 7, centre: CGPoint(x: 230, y: 300), radius: 190, names: false)
                    .opacity(0.9)
                VStack(spacing: 0) {
                    FathomToolbar(crumbs: ["andrew", "Clear to remove"])
                    Rule(color: FA.ink.opacity(0.18))
                    HStack(alignment: .top, spacing: 44) {
                        VStack(alignment: .leading, spacing: 8) {
                            Spacer().frame(height: 440)
                            Text("61.4 GB").font(.f(FA.boldItalic, 40)).foregroundStyle(FA.clear)
                            Text("in 128 folders that rebuild or download again.").font(.system(size: 14)).foregroundStyle(FA.ink)
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach([("Build output", 23.8), ("Package caches", 17.9), ("Simulators and devices", 9.6), ("Other caches", 10.1)], id: \.0) { k in
                                    HStack {
                                        Text(k.0).font(.system(size: 13)).foregroundStyle(FA.ink)
                                        Spacer()
                                        Text(gb(k.1)).font(.f(FA.italic, 15)).foregroundStyle(FA.clear)
                                    }.frame(height: 30)
                                    Rule(color: FA.ink.opacity(0.12))
                                }
                            }.padding(.top, 14)
                        }
                        .frame(width: 360, alignment: .leading)
                        VStack(alignment: .leading, spacing: 0) {
                            HStack {
                                Image(systemName: "square").frame(width: 22)
                                Text("Name").frame(width: 230, alignment: .leading)
                                Text("Why, and how it comes back").frame(width: 330, alignment: .leading)
                                Text("Levo").frame(width: 70, alignment: .leading)
                                Spacer()
                                Text("On disk")
                            }
                            .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(FA.ink2).frame(height: 30)
                            Rule(color: FA.ink.opacity(0.35))
                            ForEach(Array(Fixture.removable.enumerated()), id: \.offset) { i, n in
                                HStack(alignment: .center) {
                                    Image(systemName: i < 3 ? "checkmark.square.fill" : "square")
                                        .foregroundStyle(i < 3 ? FA.clear : FA.ink2.opacity(0.6)).frame(width: 22)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(n.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(FA.ink).lineLimit(1)
                                        Text(n.location).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(FA.ink2).lineLimit(1).truncationMode(.middle)
                                    }.frame(width: 230, alignment: .leading)
                                    HStack(spacing: 6) {
                                        Text(n.why).font(.system(size: 12.5)).foregroundStyle(FA.ink).lineLimit(1)
                                        Text(n.back.isEmpty ? "rebuilds" : n.back).font(.f(FA.italic, 13)).foregroundStyle(FA.clear).lineLimit(1)
                                    }.frame(width: 330, alignment: .leading)
                                    Text(n.levo == "agrees" ? "agrees" : "—").font(.system(size: 12))
                                        .foregroundStyle(n.levo == "agrees" ? FA.clear : FA.ink2.opacity(0.6)).frame(width: 70, alignment: .leading)
                                    Spacer()
                                    Text(gb(n.total)).font(.f(FA.italic, 16)).foregroundStyle(FA.ink)
                                }
                                .frame(height: 44)
                                Rule(color: FA.ink.opacity(0.1))
                            }
                            ForEach([("Previews", "~/Library/Developer/Xcode/UserData", "SwiftUI preview builds.", "rebuilds", 1.9),
                                     ("Yarn", "~/Library/Caches", "Yarn package cache.", "downloads again", 1.7),
                                     ("go-build", "~/Library/Caches", "Go build cache.", "go build", 1.5),
                                     ("caches", "~/.gradle", "Gradle dependency cache.", "downloads again", 1.3),
                                     ("electron", "~/Library/Caches", "Electron downloads.", "downloads again", 1.1),
                                     ("CocoaPods", "~/Library/Caches", "Pod download cache.", "pod install", 0.9),
                                     ("_cacache", "~/.npm", "npm download cache.", "downloads again", 0.6)], id: \.0) { r in
                                HStack {
                                    Image(systemName: "square").foregroundStyle(FA.ink2.opacity(0.6)).frame(width: 22)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(r.0).font(.system(size: 13, weight: .semibold)).foregroundStyle(FA.ink)
                                        Text(r.1).font(.system(size: 10.5, design: .monospaced)).foregroundStyle(FA.ink2).lineLimit(1).truncationMode(.middle)
                                    }.frame(width: 230, alignment: .leading)
                                    HStack(spacing: 6) {
                                        Text(r.2).font(.system(size: 12.5)).foregroundStyle(FA.ink)
                                        Text(r.3).font(.f(FA.italic, 13)).foregroundStyle(FA.clear)
                                    }.frame(width: 330, alignment: .leading)
                                    Text("—").font(.system(size: 12)).foregroundStyle(FA.ink2.opacity(0.6)).frame(width: 70, alignment: .leading)
                                    Spacer()
                                    Text(gb(r.4)).font(.f(FA.italic, 16)).foregroundStyle(FA.ink)
                                }.frame(height: 40)
                                Rule(color: FA.ink.opacity(0.1))
                            }
                            HStack {
                                Text("112 more · 7.1 GB, sorted by size").font(.system(size: 12.5)).foregroundStyle(FA.ink2)
                                Spacer()
                                Text("Add 3 to Basket").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(.white)
                                    .padding(.horizontal, 14).frame(height: 32).background(FA.clear, in: RoundedRectangle(cornerRadius: 7))
                            }.padding(.top, 12)
                        }
                        .padding(.top, 16)
                    }
                    .padding(.horizontal, 36)
                    Spacer(minLength: 0)
                    FathomStatus()
                }
            }
        }
    }
}

/// Moving the basket to the Trash: a sheet over the chart, not a page.
struct FathomBasket: View {
    var body: some View {
        ZStack(alignment: .top) {
            FathomMain()
            Color.black.opacity(0.18).padding(.top, 52)
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Move \(counted(Fixture.basket.count)) to the Trash?").font(.f(FA.bold, 24)).foregroundStyle(FA.ink)
                    Spacer()
                    Text(gb(Fixture.basketGB)).font(.f(FA.boldItalic, 24)).foregroundStyle(FA.clear)
                }.padding(.bottom, 12)
                Rule(color: FA.ink.opacity(0.35))
                ForEach(Fixture.basket) { n in
                    HStack {
                        Circle().fill(FA.clear).frame(width: 8, height: 8)
                        Text(n.name).font(.system(size: 13.5, weight: .semibold)).foregroundStyle(FA.ink)
                        Text(n.location).font(.system(size: 11, design: .monospaced)).foregroundStyle(FA.ink2)
                        Spacer()
                        Text(gb(n.total)).font(.f(FA.italic, 16)).foregroundStyle(FA.ink)
                        Image(systemName: "minus.circle").foregroundStyle(FA.ink2).padding(.leading, 8)
                    }.frame(height: 34)
                    Rule(color: FA.ink.opacity(0.1))
                }
                Text("Each is checked against the chart first. Edit ▸ Undo puts them back.")
                    .font(.system(size: 12.5)).foregroundStyle(FA.ink2).padding(.top, 12)
                HStack(spacing: 10) {
                    Spacer()
                    Text("Cancel").font(.system(size: 13.5, weight: .medium)).foregroundStyle(FA.ink)
                        .padding(.horizontal, 16).frame(height: 32)
                        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(FA.ink.opacity(0.35)))
                    Text("Move \(counted(Fixture.basket.count, "Item")) to Trash").font(.system(size: 13.5, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 16).frame(height: 32)
                        .background(FA.clear, in: RoundedRectangle(cornerRadius: 7))
                }.padding(.top, 14)
            }
            .padding(24)
            .frame(width: 600)
            .background(FA.shallow)
            .clipShape(UnevenRoundedRectangle(bottomLeadingRadius: 10, bottomTrailingRadius: 10))
            .shadow(color: .black.opacity(0.25), radius: 20, y: 10)
            .padding(.top, 53)
        }
    }
}

/// Worst case (break-ui): a 2 TB external disk, one folder with a very long name,
/// Levo not installed, nothing a rule recognises.
struct FathomWorst: View {
    static let longName = "Final Cut Library – wedding edit for Sam and Priya, all camera originals plus proxies and render files (DO NOT DELETE until client signs off).fcpbundle"
    static let disk: FNode = FNode("LaCie 2TB", 1948, .none, [
        FNode(longName, 1840, .none, why: "No rule recognises this."),
        FNode("写真アーカイブ 2019–2024", 96, .none, why: "No rule recognises this."),
        FNode(".Spotlight-V100", 8, .none),
        FNode("Backups.backupdb", 4, .keep, why: "Time Machine backup."),
    ])
    var body: some View {
        MacWindow {
            ZStack(alignment: .topLeading) {
                FathomGround()
                FathomSea(root: Self.disk, selected: Self.disk.children[0], levels: 3, centre: CGPoint(x: 406, y: 470), radius: 372)
                VStack(spacing: 0) {
                    FathomToolbar(crumbs: ["LaCie 2TB"], basket: "empty")
                    Rule(color: FA.ink.opacity(0.18))
                    HStack(alignment: .top, spacing: 0) {
                        Spacer().frame(width: 800)
                        VStack(alignment: .leading, spacing: 22) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(Self.longName).font(.f(FA.bold, 20)).foregroundStyle(FA.ink).lineLimit(2).truncationMode(.middle)
                                HStack(alignment: .firstTextBaseline) {
                                    Text("Uncharted").font(.system(size: 14, weight: .semibold)).foregroundStyle(FA.none)
                                    Spacer()
                                    Text(gb(1840)).font(.f(FA.boldItalic, 26)).foregroundStyle(FA.ink)
                                }
                                Text("No rule recognises this, so it is never offered for removal. Mark it yourself if you know.")
                                    .font(.system(size: 13.5)).foregroundStyle(FA.ink)
                                HStack(spacing: 18) {
                                    ForEach([("Keep", "K", FA.keep), ("Hold", "H", FA.hold), ("Clear", "C", FA.clear)], id: \.0) { t in
                                        HStack(spacing: 5) { Text(t.0).font(.system(size: 13.5, weight: .medium)).foregroundStyle(t.2); KeyCap(key: t.1, color: t.2) }
                                    }
                                }.padding(.top, 6)
                            }
                            FathomLog(folder: Self.disk, selected: Self.disk.children[0])
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Nothing to clear here").font(.f(FA.roman, 17)).foregroundStyle(FA.ink)
                                Text("No folder on this disk matches a rebuild or download rule.").font(.system(size: 13)).foregroundStyle(FA.ink2)
                                Text("Levo isn't installed, so there's nothing to compare.").font(.system(size: 13)).foregroundStyle(FA.ink2)
                            }
                        }
                        .padding(.trailing, 28).padding(.top, 22)
                    }
                    Spacer(minLength: 0)
                    FathomStatus(left: "First chart of this disk · 1,948 GB in 3.1 million items · 2 folders unreadable", levo: nil, clear: "Clear: nothing")
                }
            }
        }
    }
}
