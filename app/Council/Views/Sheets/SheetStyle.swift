import SwiftUI

/// Sheet titles, section labels and the first column of every group share a leading edge.
enum SheetStyle {
    static let margin: CGFloat = 40
    static let top: CGFloat = 36
    static let sectionGap: CGFloat = 40
    static let fieldGap: CGFloat = 16
    static let inset: CGFloat = 16
    static let background = Palette.dynamic(light: Color(hex: 0xF6F6F7), dark: Color(hex: 0x121214))
    static let panel = Palette.dynamic(light: .white, dark: Color(hex: 0x1B1B1D))
    static let control = Palette.dynamic(light: Color(hex: 0xF3F3F5), dark: Color(hex: 0x252527))
    static let divider = Palette.dynamic(light: .black.opacity(0.085), dark: .white.opacity(0.065))
    static let onTrack = Palette.dynamic(light: Color(hex: 0x007267), dark: Color(hex: 0x138677))
    static let inlineAction = Palette.dynamic(light: Color(hex: 0x007267), dark: Color(hex: 0x097F72))
    static let offTrack = Palette.dynamic(light: Color(hex: 0x818186), dark: Color(hex: 0x74747B))
    static let detail = Palette.dynamic(light: Color(hex: 0x626268), dark: Color(hex: 0xA5A5AA))
    static let warning = Palette.dynamic(light: Color(hex: 0x9E3B0F), dark: Color(hex: 0xFFAA78))
    static let title = Typography.font(24)
    static let section = Typography.font(16, .medium)
    static let label = Typography.font(14)

    static let maximumHeight: CGFloat = 1120
}

extension EnvironmentValues {
    @Entry var councilSheetHeight: CGFloat = SheetStyle.maximumHeight
}

/// Size against the presenting window before AppKit lays out a scrolling sheet.
/// Asking for the whole screen can trigger a second layout inside the first one.
struct SheetBounds: ViewModifier {
    @State private var limit = SheetStyle.maximumHeight

    func body(content: Content) -> some View {
        content
            .environment(\.councilSheetHeight, limit)
            .onGeometryChange(for: CGFloat.self) { proxy in
                let available = proxy.size.height - proxy.safeAreaInsets.top - 48
                return min(SheetStyle.maximumHeight, max(320, available.rounded(.down)))
            } action: { limit = $0 }
    }
}

extension View {
    func sheetSurface() -> some View {
        font(SheetStyle.label)
            .foregroundStyle(Palette.ink)
            .background(SheetStyle.background)
            .tint(Palette.accent)
    }

    func sheetPanel(focused: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        return background(SheetStyle.panel, in: shape)
            .overlay {
                shape.strokeBorder(focused ? Palette.accent : SheetStyle.divider)
                    .allowsHitTesting(false)
            }
    }

    func sheetRow() -> some View {
        frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            .padding(.horizontal, SheetStyle.inset).padding(.vertical, 15)
    }

    func sheetFooter(error: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let error {
                Text(error).font(Typography.body).foregroundStyle(SheetStyle.warning)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            self
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, SheetStyle.margin).padding(.vertical, 20)
        .overlay(alignment: .top) { SheetDivider() }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct SheetDivider: View {
    var body: some View {
        Rectangle().fill(SheetStyle.divider).frame(height: 1).accessibilityHidden(true)
    }
}

struct SheetHeading: View {
    let title: String
    var detail: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(SheetStyle.title).accessibilityAddTraits(.isHeader)
            if let detail {
                Text(detail).font(SheetStyle.label).foregroundStyle(SheetStyle.detail).lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Allow long forms to scroll without moving the action row.
struct SheetForm<Content: View, Actions: View>: View {
    let title: String
    var detail: String? = nil
    var width: CGFloat = 720
    var error: String? = nil
    @ViewBuilder var content: Content
    @ViewBuilder var actions: Actions
    @Environment(\.councilSheetHeight) private var heightLimit

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    SheetHeading(title: title, detail: detail)
                        .padding(.horizontal, SheetStyle.inset)
                    VStack(alignment: .leading, spacing: SheetStyle.sectionGap) { content }
                }
                .padding(.horizontal, SheetStyle.margin)
                .padding(.top, SheetStyle.top).padding(.bottom, 32)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollIndicatorsFlash(onAppear: true)
            actions.sheetFooter(error: error)
        }
        .frame(width: width)
        .frame(maxHeight: heightLimit)
        .sheetSurface()
    }
}

struct SheetGroup<Content: View>: View {
    var title: String? = nil
    var detail: String? = nil
    var trailing: String? = nil
    var showsDividers = true
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: SheetStyle.fieldGap) {
            if let title {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(title).font(SheetStyle.section).accessibilityAddTraits(.isHeader)
                        if let trailing {
                            Spacer()
                            Text(trailing).font(Typography.body).foregroundStyle(SheetStyle.detail)
                        }
                    }
                    if let detail {
                        Text(detail).font(SheetStyle.label).foregroundStyle(SheetStyle.detail).lineSpacing(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.horizontal, SheetStyle.inset)
            }
            Group(subviews: content) { rows in
                VStack(spacing: 0) {
                    ForEach(rows) { row in
                        if showsDividers, row.id != rows.first?.id { SheetDivider().padding(.horizontal, SheetStyle.inset) }
                        row
                    }
                }
                .sheetPanel()
            }
        }
    }
}

struct SheetButtonStyle: ButtonStyle {
    enum Kind { case secondary, primary, quiet, inline }
    var kind: Kind = .secondary
    @Environment(\.isEnabled) private var enabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let primary = kind == .primary
        let inline = kind == .inline
        let shape = RoundedRectangle(cornerRadius: inline ? 14 : 8, style: .continuous)
        let fill: Color = switch kind {
        case .primary: Palette.mint
        case .secondary: SheetStyle.control
        case .inline: SheetStyle.inlineAction
        case .quiet: .clear
        }
        configuration.label
            .font(primary ? Typography.bodyMedium : Typography.body)
            .foregroundStyle(primary ? Palette.actionInk : inline ? .white : Palette.ink)
            .padding(.horizontal, primary ? 16 : 11)
            .frame(minHeight: inline ? 26 : primary || kind == .quiet ? 34 : 30)
            .background(fill, in: shape)
            .overlay {
                shape.fill(configuration.isPressed ? Palette.hairline : hovered && enabled ? Palette.hover : .clear)
                    .strokeBorder(kind == .secondary ? SheetStyle.divider : .clear)
                    .allowsHitTesting(false)
            }
            .contentShape(shape)
            .opacity(enabled ? 1 : 0.5)
            .onHover { hovered = $0 }
    }
}

struct SheetActions: View {
    let title: String
    var summary: String? = nil
    var busy = false
    var disabled = false
    let action: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        HStack(spacing: 8) {
            if busy {
                ProgressView().controlSize(.small)
            } else if let summary {
                Text(summary).font(Typography.body).foregroundStyle(SheetStyle.detail)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Button("Cancel") { dismiss() }
                .buttonStyle(SheetButtonStyle(kind: .quiet))
                .keyboardShortcut(.cancelAction).disabled(busy).fixedSize()
            Button(title, action: action)
                .buttonStyle(SheetButtonStyle(kind: .primary))
                .keyboardShortcut(.defaultAction).disabled(disabled || busy).fixedSize()
        }
    }
}

/// Use the system menu for keyboard navigation, selected values and accessibility.
struct SheetPicker<Value: Hashable, Options: View>: View {
    let label: String
    let value: String
    @Binding var selection: Value
    @ViewBuilder var options: Options

    var body: some View {
        HStack(spacing: 12) {
            Text(label).fixedSize()
            Spacer(minLength: 0)
            Menu {
                Picker(label, selection: $selection) { options }
                    .pickerStyle(.inline).labelsHidden()
            } label: {
                HStack(spacing: 8) {
                    Text(verbatim: value).lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .medium)).foregroundStyle(SheetStyle.detail)
                }
            }
            .menuStyle(.button).menuIndicator(.hidden)
            .buttonStyle(SheetButtonStyle())
            .accessibilityLabel(label).accessibilityValue(value)
            .help(value)
        }
        .sheetRow()
    }
}

struct SheetStepper: View {
    let label: String
    @Binding var value: Int
    let range: ClosedRange<Int>

    var body: some View {
        HStack(spacing: 9) {
            Text(label)
            Spacer(minLength: 4)
            Text(value.formatted()).font(Typography.tabular(14, .medium)).accessibilityHidden(true)
            Stepper(label, value: $value, in: range).labelsHidden()
                .accessibilityLabel(label).accessibilityValue(value.formatted())
        }
        .sheetRow()
    }
}
