import SwiftUI

// Command Line Tools 没有 SwiftUIMacros，显式使用 SwiftUI 的属性包装器。
typealias ViewState<Value> = SwiftUI.State<Value>

enum Theme {
    static let ink = color("#09090B")
    static let panel = color("#141519")
    static let control = color("#24262B")
    static let line = Color.white.opacity(0.085)
    static let text = Color.white.opacity(0.94)
    static let muted = color("#A2A5B0")
    static let orange = color("#FF5A26")
    static let peach = color("#FF8858")
    static let ice = color("#93C7FF")
    static let mint = color("#70DFCA")
    static let violet = color("#B6A0FF")
    static let solar = LinearGradient(colors: [color("#FF733B"), color("#FA461B")],
                                      startPoint: .top, endPoint: .bottom)
    static var divider: some View { Rectangle().fill(line).frame(height: 1) }
    static var separator: some View { Rectangle().fill(line).frame(width: 1) }

    static func color(_ hex: String) -> Color {
        let (red, green, blue) = StudioProject.rgb(hex)
        return Color(red: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255)
    }
}

struct Brand: View {
    var body: some View {
        HStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 7).fill(Theme.solar)
                Circle().strokeBorder(.white, lineWidth: 2).padding(5)
                Circle().fill(.white).padding(9)
            }
            .frame(width: 25, height: 25)
            Text("metal-rec").font(.system(size: 16, weight: .bold)).tracking(-0.45)
        }
    }
}

struct StudioButton: ButtonStyle {
    var highlighted = false
    var plain = false
    var height: CGFloat = 31
    var radius: CGFloat = 8
    @ViewState private var hovered = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .lineLimit(1)
            .padding(.horizontal, plain ? 7 : 12)
            .frame(height: height)
            .background {
                if highlighted { shape.fill(Theme.solar) }
                else if !plain { shape.fill(Theme.control) }
                shape.fill(.white.opacity(hovered && enabled ? 0.08 : 0))
            }
            .overlay(shape.strokeBorder(plain ? .clear : Theme.line))
            .contentShape(shape)
            .onHover { hovered = $0 }
            .opacity(!enabled ? 0.38 : configuration.isPressed ? 0.65 : 1)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

struct SymbolButton: View {
    var icon: String
    var title: String
    var action: () -> Void
    var body: some View {
        Button(action: action) { Image(systemName: icon).frame(width: 16) }
            .buttonStyle(StudioButton(plain: true, height: 28))
            .accessibilityLabel(title).help(title)
    }
}

struct Segments<Value: Hashable>: View {
    @Binding var value: Value
    let choices: [(Value, String, String)]
    var height: CGFloat = 30
    var body: some View {
        HStack(spacing: 3) {
            ForEach(choices, id: \.0) { key, name, icon in
                let selected = value == key
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { value = key }
                } label: {
                    HStack(spacing: 6) {
                        if !icon.isEmpty { Image(systemName: icon) }
                        Text(name)
                    }
                    .lineLimit(1)
                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? Theme.text : Theme.muted)
                    .frame(maxWidth: .infinity, minHeight: height)
                    .background(selected ? Theme.color("#303238") : .clear, in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(selected ? Theme.line : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Color.black.opacity(0.34), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line))
    }
}

struct StudioSlider: View {
    @Binding var value: Double
    var range: ClosedRange<Double>
    var color = Theme.orange
    var onEditing: (Bool) -> Void = { _ in }
    @GestureState private var dragging = false

    var body: some View {
        GeometryReader { geometry in
            let fraction = min(1, max(0, (value - range.lowerBound) / (range.upperBound - range.lowerBound)))
            let width = max(1, geometry.size.width - 12)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.13)).frame(height: 4)
                Capsule().fill(color).frame(width: 6 + width * fraction, height: 4)
                Circle().fill(.white).frame(width: 12, height: 12)
                    .shadow(color: .black.opacity(0.38), radius: 2, y: 1)
                    .scaleEffect(dragging ? 1.2 : 1).offset(x: width * fraction)
            }
            .frame(height: 18).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($dragging) { _, active, _ in active = true }
                .onChanged { drag in
                    onEditing(true)
                    let progress = min(1, max(0, (drag.location.x - 6) / width))
                    value = range.lowerBound + progress * (range.upperBound - range.lowerBound)
                }
                .onEnded { _ in onEditing(false) })
        }
        .frame(height: 18)
        .accessibilityElement()
        .accessibilityValue(String(format: "%.2f", value))
        .accessibilityAdjustableAction { direction in
            let step = (range.upperBound - range.lowerBound) / 50
            value = min(range.upperBound, max(range.lowerBound, value + (direction == .increment ? step : -step)))
        }
    }
}
