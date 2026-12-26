import SwiftUI
import AppKit

/// Golos Text ships in `Resources/Fonts` with its SIL OFL 1.1 licence.
/// `ATSApplicationFontsPath` registers it for Council. The terminal and code stay monospaced.
enum Typography {
    static let family = "Golos Text"

    /// Named weights on the bundled font's `wght` axis.
    enum Weight: Int, CaseIterable {
        case regular = 400, medium = 500, semibold = 600, bold = 700, extraBold = 800, black = 900

        var axis: Double { Double(rawValue) }

        var system: Font.Weight {
            switch self {
            case .regular: return .regular
            case .medium: return .medium
            case .semibold: return .semibold
            case .bold: return .bold
            case .extraBold: return .heavy
            case .black: return .black
            }
        }
    }

    // MARK: the app's text styles

    static let largeTitle = font(26, .bold)
    static let title = font(22, .bold)
    static let title2 = font(17, .semibold)
    static let title3 = font(15, .semibold)
    static let headline = font(13, .semibold)
    static let body = font(13)
    static let bodyMedium = font(13, .medium)
    static let callout = font(12)
    static let calloutMedium = font(12, .medium)
    static let calloutSemibold = font(12, .semibold)
    static let subheadline = font(11)
    static let subheadlineSemibold = font(11, .semibold)
    static let caption = font(10)
    static let captionMedium = font(10, .medium)
    static let captionSemibold = font(10, .semibold)
    static let caption2 = font(9)
    static let caption2Semibold = font(9, .semibold)
    static let caption2Bold = font(9, .bold)

    /// Digits that do not jitter as they change (scores, counters, budgets).
    static func tabular(_ size: CGFloat, _ weight: Weight = .regular) -> Font {
        font(size, weight, tabularFigures: true)
    }

    static func font(_ size: CGFloat, _ weight: Weight = .regular, tabularFigures: Bool = false) -> Font {
        if let font = nsFont(size, weight, tabularFigures: tabularFigures) { return Font(font) }
        return .system(size: size, weight: weight.system)
    }

    /// `true` once the bundled font is registered; false in a plain SwiftPM context or if the file is missing.
    static var isAvailable: Bool { NSFont(name: family, size: 12) != nil }

    /// Set `wght` directly so weights work even when CoreText hides named instances.
    static func nsFont(_ size: CGFloat, _ weight: Weight, tabularFigures: Bool = false) -> NSFont? {
        guard isAvailable else { return nil }
        let key = Key(size: size, axis: weight.axis, tabular: tabularFigures)
        lock.lock()
        let hit = cache[key]
        lock.unlock()
        if let hit { return hit }
        var attributes: [NSFontDescriptor.AttributeName: Any] = [
            .family: family,
            NSFontDescriptor.AttributeName(kCTFontVariationAttribute as String):
                [NSNumber(value: wghtTag): NSNumber(value: weight.axis)],
        ]
        if tabularFigures {
            attributes[.featureSettings] = [[
                NSFontDescriptor.FeatureKey.typeIdentifier: kNumberSpacingType,
                NSFontDescriptor.FeatureKey.selectorIdentifier: kMonospacedNumbersSelector,
            ]]
        }
        guard let font = NSFont(descriptor: NSFontDescriptor(fontAttributes: attributes), size: size) else { return nil }
        lock.lock()
        cache[key] = font
        lock.unlock()
        return font
    }

    private struct Key: Hashable { let size: CGFloat; let axis: Double; let tabular: Bool }
    /// Descriptor resolution is not free and these run inside view bodies. NSFont is not Sendable, so the
    /// cache is guarded by a lock rather than held in an actor.
    nonisolated(unsafe) private static var cache: [Key: NSFont] = [:]
    private static let lock = NSLock()
    /// FourCharCode for `wght`.
    private static let wghtTag: UInt32 = 0x7767_6874
}

extension View {
    /// Golos Text at an explicit size, e.g. `.appFont(17, .bold)`.
    func appFont(_ size: CGFloat, _ weight: Typography.Weight = .regular) -> some View {
        font(Typography.font(size, weight))
    }
}
