import SwiftUI

// One icon per direction, each drawn with that direction's own technique, as
// concepts. The contact sheet checks each at 60 px on a light and a dark ground.

struct Squircle: Shape {
    func path(in r: CGRect) -> Path { Path(roundedRect: r, cornerRadius: r.width * 0.225, style: .continuous) }
}

/// A · Fathom: contour soundings round one deep hole, with the clearable ground lit.
struct IconFathom: View {
    var body: some View {
        GeometryReader { g in
            let s = g.size.width
            ZStack {
                RadialGradient(colors: [FA.shallow, FA.deep, Color(red: 0.36, green: 0.58, blue: 0.70)],
                               center: .init(x: 0.42, y: 0.46), startRadius: 0, endRadius: s * 0.75)
                Canvas { ctx, size in
                    let c = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
                    for i in 0..<9 {
                        let r = size.width * (0.08 + Double(i) * 0.055)
                        var p = Path()
                        for k in 0...120 {
                            let a = Double(k) / 120 * 2 * .pi
                            let wob = 1 + (Noise.value(cos(a) * 2 + Double(i) * 0.3, sin(a) * 2, 9) - 0.5) * 0.22
                            let pt = CGPoint(x: c.x + cos(a) * r * wob, y: c.y + sin(a) * r * wob * 0.92)
                            k == 0 ? p.move(to: pt) : p.addLine(to: pt)
                        }
                        p.closeSubpath()
                        if i == 3 {
                            ctx.drawLayer { l in
                                l.clip(to: Path { q in q.move(to: c); q.addArc(center: c, radius: size.width, startAngle: .degrees(-20), endAngle: .degrees(70), clockwise: false) })
                                l.fill(p, with: .color(FA.clear))
                            }
                        }
                        ctx.stroke(p, with: .color(FA.ink.opacity(i % 3 == 2 ? 0.85 : 0.45)), lineWidth: size.width * (i % 3 == 2 ? 0.012 : 0.006))
                    }
                    ctx.fill(Path(ellipseIn: CGRect(x: c.x - size.width * 0.05, y: c.y - size.width * 0.05, width: size.width * 0.1, height: size.width * 0.1)), with: .color(FA.ink))
                }
            }
            .frame(width: s, height: s)
            .clipShape(Squircle())
        }
    }
}

/// B · Strata: a core section, bands of rock, the bright vein is what can go.
struct IconStrata: View {
    var body: some View {
        GeometryReader { g in
            let s = g.size.width
            Canvas { ctx, size in
                let bands: [(Double, Color, Verdict)] = [(0.17, SB.minerals[1], .keep), (0.12, SB.minerals[0], .keep),
                    (0.2, SB.signal, .remove), (0.1, SB.minerals[3], .hold), (0.22, SB.minerals[2], .keep), (0.19, SB.minerals[5], .keep)]
                var y = 0.0
                for (h, col, v) in bands {
                    let rect = CGRect(x: 0, y: y * size.height, width: size.width, height: h * size.height)
                    ctx.fill(Path(rect), with: .color(col))
                    var lam = Path()
                    var ly = rect.minY + size.height * 0.03
                    while ly < rect.maxY {
                        lam.move(to: CGPoint(x: 0, y: ly))
                        var x = 0.0
                        while x < size.width { x += size.width / 30; lam.addLine(to: CGPoint(x: x, y: ly + (Noise.value(x / 60, ly / 20, 3) - 0.5) * size.height * 0.02)) }
                        ly += size.height * 0.035
                    }
                    ctx.stroke(lam, with: .color(.black.opacity(0.2)), lineWidth: size.width * 0.004)
                    if v == .remove {
                        var hatch = Path()
                        var hx = -rect.height
                        while hx < size.width { hatch.move(to: CGPoint(x: hx, y: rect.maxY)); hatch.addLine(to: CGPoint(x: hx + rect.height, y: rect.minY)); hx += size.width * 0.045 }
                        ctx.drawLayer { l in l.clip(to: Path(rect)); l.stroke(hatch, with: .color(Color(red: 1, green: 0.72, blue: 0.55)), lineWidth: size.width * 0.012) }
                    }
                    y += h
                }
            }
            .frame(width: s, height: s)
            .clipShape(Squircle())
        }
    }
}

/// C · Ballast: one weight, dithered, on the deep green.
struct IconBallast: View {
    var body: some View {
        GeometryReader { g in
            let s = g.size.width
            ZStack {
                Dither(cell: max(2, s / 90))
                Canvas { ctx, size in
                    let w = size.width
                    var body = Path()
                    body.move(to: CGPoint(x: w * 0.30, y: w * 0.40))
                    body.addLine(to: CGPoint(x: w * 0.70, y: w * 0.40))
                    body.addLine(to: CGPoint(x: w * 0.80, y: w * 0.78))
                    body.addLine(to: CGPoint(x: w * 0.20, y: w * 0.78))
                    body.closeSubpath()
                    var ring = Path()
                    ring.addEllipse(in: CGRect(x: w * 0.41, y: w * 0.22, width: w * 0.18, height: w * 0.18))
                    ctx.stroke(ring, with: .color(CB.drop), lineWidth: w * 0.045)
                    ctx.fill(body, with: .color(CB.drop))
                    // Dither the shadow side of the weight, in the ground's own pattern.
                    let m: [[Double]] = [[0, 8, 2, 10], [12, 4, 14, 6], [3, 11, 1, 9], [15, 7, 13, 5]]
                    let cell = max(2, w / 90)
                    ctx.drawLayer { l in
                        l.clip(to: body)
                        var dots = Path()
                        var yy = w * 0.40, j = 0
                        while yy < w * 0.78 {
                            var xx = w * 0.2, i = 0
                            while xx < w * 0.8 {
                                let t = (xx - w * 0.45) / (w * 0.35)
                                if t > (m[j % 4][i % 4] + 0.5) / 16 { dots.addRect(CGRect(x: xx, y: yy, width: cell, height: cell)) }
                                xx += cell; i += 1
                            }
                            yy += cell; j += 1
                        }
                        l.fill(dots, with: .color(Color(red: 0.72, green: 0.29, blue: 0.20)))
                    }
                }
            }
            .frame(width: s, height: s)
            .clipShape(Squircle())
        }
    }
}

struct IconSheet: View {
    var body: some View {
        HStack(spacing: 0) {
            ForEach(0..<3) { i in
                let name = ["Fathom", "Strata", "Ballast"][i]
                VStack(alignment: .leading, spacing: 22) {
                    Text(name).font(.f(["BigCaslon-Medium", "DINCondensed-Bold", "Rockwell-Bold"][i], 30))
                    icon(i).frame(width: 300, height: 300).shadow(color: .black.opacity(0.25), radius: 14, y: 8)
                    HStack(spacing: 0) {
                        HStack(spacing: 18) {
                            icon(i).frame(width: 60, height: 60)
                            icon(i).frame(width: 32, height: 32)
                        }.padding(18).frame(maxWidth: .infinity).background(Color(red: 0.93, green: 0.94, blue: 0.96))
                        HStack(spacing: 18) {
                            icon(i).frame(width: 60, height: 60)
                            icon(i).frame(width: 32, height: 32)
                        }.padding(18).frame(maxWidth: .infinity).background(Color(red: 0.12, green: 0.12, blue: 0.14))
                    }
                    .frame(width: 300)
                    Text("60 px and 32 px on light and dark").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .padding(40)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .background(Color(red: 0.84, green: 0.85, blue: 0.87))
    }
    @ViewBuilder func icon(_ i: Int) -> some View {
        switch i { case 0: IconFathom(); case 1: IconStrata(); default: IconBallast() }
    }
}
