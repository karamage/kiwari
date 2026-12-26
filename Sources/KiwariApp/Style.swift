import SwiftUI
import KiwariCore

/// English / Japanese, picked from the system language.
let isJapanese = Locale.preferredLanguages.first?.hasPrefix("ja") ?? false
func L(_ en: String, _ ja: String) -> String { isJapanese ? ja : en }

/// Colours. Blue is always the person, vermilion always the agent: the colour
/// Japanese offices have used to mark up drawings for centuries.
enum Palette {
    static let agent = Color(red: 0.91, green: 0.36, blue: 0.20)
    static let human = Color(red: 0.18, green: 0.55, blue: 1.0)
    static let added = Color(red: 0.21, green: 0.76, blue: 0.42)
    static let changed = Color(red: 0.95, green: 0.64, blue: 0.23)
    static let removed = Color(red: 0.94, green: 0.32, blue: 0.31)
    static func panel(_ s: ColorScheme) -> Color { s == .dark ? Color(red: 0.105, green: 0.118, blue: 0.137) : Color(red: 0.965, green: 0.965, blue: 0.955) }
    static func bar(_ s: ColorScheme) -> Color { s == .dark ? Color(red: 0.082, green: 0.094, blue: 0.110) : Color(red: 0.93, green: 0.93, blue: 0.915) }
    static func line(_ s: ColorScheme) -> Color { s == .dark ? .white.opacity(0.08) : .black.opacity(0.10) }
}

extension Kind {
    var symbol: String {
        switch self {
        case .project: "house"; case .param: "slider.horizontal.3"; case .site: "map"; case .level: "square.3.layers.3d"; case .grid: "grid"
        case .wall: "rectangle.portrait.split.2x1"; case .door: "door.left.hand.open"; case .window: "window.vertical.closed"; case .column: "square.fill"; case .beam: "minus"
        case .slab: "square.dashed"; case .roof: "triangle"; case .stair: "stairs"; case .rail: "line.3.horizontal"; case .block: "cube"
        case .room: "rectangle.inset.filled"; case .item: "sofa"; case .note: "text.bubble"
        }
    }
    var title: String { isJapanese ? Schema.spec(self).ja : rawValue.capitalized }
}
extension Diagnostic.Severity {
    var color: Color { self == .error ? Palette.removed : self == .warning ? Palette.changed : .secondary }
    var symbol: String { self == .error ? "xmark.octagon.fill" : self == .warning ? "exclamationmark.triangle.fill" : "info.circle" }
}
extension Change.Status { var color: Color { self == .added ? Palette.added : self == .removed ? Palette.removed : Palette.changed } }

/// Small flat button used in bars.
struct BarButton: View {
    var symbol: String, help: String, active = false, tint: Color = Palette.human
    var action: () -> Void
    @State private var hover = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium)).frame(width: 28, height: 26)
                .foregroundStyle(active ? Color.white : hover ? Color.primary : Color.secondary)
                .background(RoundedRectangle(cornerRadius: 6).fill(active ? tint : hover ? Color.primary.opacity(0.08) : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hover = $0 }.help(help).accessibilityLabel(help)
    }
}
struct Pill: View {
    var text: String, color: Color
    var body: some View {
        Text(text).font(.system(size: 10, weight: .semibold)).padding(.horizontal, 6).padding(.vertical, 2)
            .foregroundStyle(color).background(Capsule().fill(color.opacity(0.16)))
    }
}
struct SectionTitle: View {
    var text: String
    init(_ t: String) { text = t }
    var body: some View { Text(text).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary) }
}

/// Runs `body` now and again after any observable value it read has changed, for as long as `owner` lives.
@MainActor func track<T: AnyObject & Sendable>(_ owner: T, _ body: @escaping @MainActor (T) -> Void) {
    withObservationTracking { body(owner) } onChange: { [weak owner] in
        Task { @MainActor in if let owner { track(owner, body) } }
    }
}
