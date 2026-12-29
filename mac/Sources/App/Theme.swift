import SwiftUI

enum Theme {
    static let ink = Color(red: 0.08, green: 0.09, blue: 0.14)
    static let panel = Color(red: 0.12, green: 0.13, blue: 0.20)
    static let card = Color(red: 0.16, green: 0.18, blue: 0.27)
    static let line = Color.white.opacity(0.08)
    static let blue = Color(red: 0.45, green: 0.52, blue: 0.95)
    static let orange = Color(red: 1.0, green: 0.67, blue: 0.27)
    static let text = Color.white.opacity(0.92)
    static let muted = Color.white.opacity(0.55)
    static let good = Color(red: 0.45, green: 0.82, blue: 0.62)
    static let bad = Color(red: 0.95, green: 0.42, blue: 0.42)

    static func color(_ hex: String) -> Color {
        let rgb = StudioProject.rgb(hex)
        return Color(red: Double(rgb.0) / 255, green: Double(rgb.1) / 255, blue: Double(rgb.2) / 255)
    }
}

struct PanelCard<Content: View>: View {
    var title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.muted)
                .textCase(.uppercase)
                .tracking(0.6)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Theme.line))
    }
}

struct FieldLabel: View {
    var text: String
    var body: some View {
        Text(text).font(.system(size: 12)).foregroundStyle(Theme.muted)
    }
}

struct DuoButton: View {
    var title: String
    var systemImage: String
    var prominent = false
    var tint: Color = Theme.blue
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 13, weight: .semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
        }
        .buttonStyle(.plain)
        .foregroundStyle(prominent ? Color.white : Theme.text)
        .background(prominent ? tint : Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
