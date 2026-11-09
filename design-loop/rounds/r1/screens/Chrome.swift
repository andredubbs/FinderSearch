import SwiftUI

/// The window frame every direction sits in: a full-size-content Mac window, so
/// the direction owns its toolbar area. Traffic lights are drawn at the system
/// positions because a headless render has no real window.
struct MacWindow<Content: View>: View {
    var dark = false
    @ViewBuilder var content: Content
    var body: some View {
        ZStack(alignment: .topLeading) {
            content
            HStack(spacing: 8) {
                Circle().fill(Color(red: 1, green: 0.37, blue: 0.34))
                Circle().fill(Color(red: 1, green: 0.74, blue: 0.18))
                Circle().fill(Color(red: 0.16, green: 0.78, blue: 0.25))
            }
            .frame(width: 52, height: 12)
            .padding(.leading, 20).padding(.top, 20)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .environment(\.colorScheme, dark ? .dark : .light)
    }
}

/// A keyboard key cap, used next to the command it triggers.
struct KeyCap: View {
    let key: String
    var color: Color = .primary
    var body: some View {
        Text(key).font(.system(size: 10.5, weight: .semibold, design: .rounded))
            .foregroundStyle(color.opacity(0.75))
            .frame(minWidth: 17, minHeight: 17)
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(color.opacity(0.35), lineWidth: 1))
    }
}

/// A hairline rule.
struct Rule: View {
    var color: Color
    var body: some View { Rectangle().fill(color).frame(height: 1) }
}

extension Font {
    static func f(_ name: String, _ size: CGFloat) -> Font { .custom(name, fixedSize: size) }
}
