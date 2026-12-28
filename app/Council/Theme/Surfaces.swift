import SwiftUI

enum ReadingColumn {
    static let width: CGFloat = 760
    static let leading: CGFloat = 42
    static let trailing: CGFloat = 18
    static let fullWidth = leading + width + trailing
}

extension View {
    /// A fine highlight across the top edge keeps the layers distinct at low contrast.
    func councilEdge(radius: CGFloat = 10) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background {
            shape.fill(LinearGradient(colors: [Palette.panelTop, Palette.panelBase],
                                      startPoint: .top, endPoint: .bottom))
        }
        .overlay {
            shape.strokeBorder(LinearGradient(colors: [Palette.edgeLight, Palette.hairline, Palette.hairline.opacity(0.35)],
                                              startPoint: .top, endPoint: .bottom))
                .allowsHitTesting(false)
        }
    }

    func councilReadingWidth() -> some View {
        frame(maxWidth: ReadingColumn.width).frame(maxWidth: .infinity)
            .padding(.leading, ReadingColumn.leading).padding(.trailing, ReadingColumn.trailing)
    }
}

/// The same weight and target size on the title bar, in message headers and in the inspector.
struct QuietButtonStyle: ButtonStyle {
    var active = false
    var size: CGFloat = 28

    func makeBody(configuration: Configuration) -> some View {
        Content(configuration: configuration, style: self)
    }

    private struct Content: View {
        let configuration: ButtonStyleConfiguration
        let style: QuietButtonStyle
        @State private var hovering = false
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            configuration.label
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(style.active ? Palette.accent : hovering ? Palette.ink : Palette.faintText)
                .frame(minWidth: style.size, minHeight: style.size)
                .background(configuration.isPressed ? Palette.hairline : hovering ? Palette.hover : .clear,
                            in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
                .opacity(enabled ? 1 : 0.5)
                .onHover { hovering = $0 }
        }
    }
}

struct MintButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    var iconOnly = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Typography.font(iconOnly ? 16 : 13, .semibold))
            .foregroundStyle(Palette.actionInk)
            .padding(.horizontal, iconOnly ? 0 : 12)
            .frame(minWidth: 32, minHeight: 32)
            .background(LinearGradient(colors: [Color(hex: 0x66E3D1), Color(hex: 0x35BBA8)],
                                       startPoint: .top, endPoint: .bottom),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .opacity(configuration.isPressed ? 0.7 : enabled ? 1 : iconOnly ? 0.76 : 0.55)
            .contentShape(Rectangle())
    }
}

struct CouncilWordmark: View {
    var width: CGFloat = 110
    var body: some View {
        Image("opencouncil-logo").resizable().scaledToFit()
            .frame(width: width, height: width * 44.39 / 281.21)
            .accessibilityLabel("Council")
    }
}
