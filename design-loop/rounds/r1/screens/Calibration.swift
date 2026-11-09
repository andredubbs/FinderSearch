import SwiftUI

// Calibration: DaisyDisk's main window rebuilt in our stack with our fixture data,
// to check the renderer and our craft can sit next to the reference before any
// original direction is judged. Not a direction; never shown as one.

struct CalDaisy: View {
    let root = Fixture.home
    var body: some View {
        MacWindow(dark: true) {
            ZStack(alignment: .topLeading) {
                Color(red: 0.165, green: 0.176, blue: 0.204)
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 14) {
                        Spacer().frame(width: 84)
                        Image(systemName: "chevron.left").foregroundStyle(.white.opacity(0.8))
                        Image(systemName: "chevron.right").foregroundStyle(.white.opacity(0.3))
                        HStack(spacing: 0) {
                            ForEach(Array(["Disks and Folders", "Macintosh HD", "Users", "andrew"].enumerated()), id: \.offset) { i, t in
                                Text(t).font(.system(size: 13)).foregroundStyle(.white.opacity(0.92))
                                    .padding(.horizontal, 10).frame(height: 24)
                                    .background(i == 0 ? Color(red: 0.24, green: 0.47, blue: 0.85) : Color.white.opacity(0.07))
                                    .overlay(alignment: .trailing) { Rectangle().fill(.black.opacity(0.35)).frame(width: 1) }
                            }
                        }.clipShape(RoundedRectangle(cornerRadius: 4))
                    }.frame(height: 46)
                    HStack(alignment: .top, spacing: 0) {
                        Canvas { ctx, size in
                            let c = CGPoint(x: size.width / 2, y: size.height / 2)
                            let hole = 44.0, ring = 30.0
                            for arc in sunburst(root, levels: 8) {
                                let r0 = hole + Double(arc.depth) * ring + 0.5
                                let r1 = r0 + ring - 1
                                let a0 = Angle(radians: arc.start * 2 * .pi - .pi / 2 + 0.003)
                                let a1 = Angle(radians: arc.end * 2 * .pi - .pi / 2 - 0.003)
                                guard a1 > a0 else { continue }
                                var p = Path()
                                p.addArc(center: c, radius: r1, startAngle: a0, endAngle: a1, clockwise: false)
                                p.addArc(center: c, radius: r0, startAngle: a1, endAngle: a0, clockwise: true)
                                p.closeSubpath()
                                // Hue runs round the circle; deeper rings get lighter.
                                let hue = (0.16 + (arc.start + arc.end) / 2 * 0.62).truncatingRemainder(dividingBy: 1)
                                let col = Color(hue: hue, saturation: 0.62 - 0.05 * Double(arc.depth), brightness: 0.86 + 0.02 * Double(arc.depth))
                                ctx.fill(p, with: .color(col))
                            }
                            ctx.fill(Path(ellipseIn: CGRect(x: c.x - hole + 2, y: c.y - hole + 2, width: 2 * hole - 4, height: 2 * hole - 4)),
                                     with: .color(Color(red: 0.13, green: 0.14, blue: 0.16)))
                            ctx.draw(Text("301\nGB").font(.system(size: 18, weight: .regular)).foregroundColor(Color(red: 0.4, green: 0.95, blue: 0.6)), at: c)
                        }
                        .frame(width: 600, height: 600)
                        VStack(alignment: .leading, spacing: 9) {
                            HStack {
                                Circle().fill(Color(red: 0.35, green: 0.9, blue: 0.55)).frame(width: 13, height: 13)
                                Text("andrew").font(.system(size: 20, weight: .light))
                                Spacer()
                                Text("301 GB").font(.system(size: 20, weight: .light))
                            }.padding(.bottom, 4)
                            ForEach(Array(root.children.enumerated()), id: \.offset) { i, n in
                                HStack {
                                    Circle().fill(Color(hue: 0.16 + Double(i) * 0.08, saturation: 0.6, brightness: 0.9)).frame(width: 7, height: 7)
                                    Text(n.name).font(.system(size: 15, weight: .light))
                                    Spacer()
                                    Text(gb(n.total)).font(.system(size: 15, weight: .light)).monospacedDigit()
                                }
                            }
                            HStack {
                                Circle().fill(.white.opacity(0.2)).frame(width: 7, height: 7)
                                Text("smaller objects…").font(.system(size: 15, weight: .light)).foregroundStyle(.white.opacity(0.4))
                                Spacer()
                                Text("697 MB").font(.system(size: 15, weight: .light)).foregroundStyle(.white.opacity(0.4))
                            }
                        }
                        .foregroundStyle(.white.opacity(0.9))
                        .frame(width: 300).padding(.top, 10)
                    }
                    Spacer(minLength: 0)
                }
                VStack {
                    Spacer()
                    HStack(spacing: 10) {
                        Text("10.9").font(.system(size: 15)).foregroundStyle(.white.opacity(0.8))
                            .frame(width: 54, height: 54)
                            .overlay(Circle().strokeBorder(Color(red: 0.24, green: 0.47, blue: 0.85), lineWidth: 2.5))
                        HStack {
                            Text("GB collected").font(.system(size: 15)).foregroundStyle(.white.opacity(0.6))
                            Spacer()
                            Text("Delete").font(.system(size: 14, weight: .medium)).foregroundStyle(.white)
                                .padding(.horizontal, 16).frame(height: 24)
                                .background(Color(red: 0.75, green: 0.1, blue: 0.13), in: Capsule())
                        }
                        .padding(.leading, 12).padding(.trailing, 4).frame(height: 30)
                        .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 5))
                        .frame(width: 560)
                    }
                    .padding(.leading, 16).padding(.bottom, 14)
                }
            }
        }
    }
}
