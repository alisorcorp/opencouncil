import SwiftUI

/// Start in dark mode. The sidebar cycles through system, light and dark and remembers the choice.
enum Appearance: String, CaseIterable {
    case system, light, dark

    static let storageKey = "appearance"
    static let defaultValue = Appearance.dark

    var next: Appearance {
        switch self {
        case .system: return .light
        case .light: return .dark
        case .dark: return .system
        }
    }

    /// `nil` means "whatever the system says", which is what `preferredColorScheme` wants for it.
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    var icon: Icon {
        switch self {
        case .system: return .themeSystem
        case .light: return .themeLight
        case .dark: return .themeDark
        }
    }

    var help: String {
        switch self {
        case .system: return "Appearance: following the system — click for light"
        case .light: return "Appearance: light — click for dark"
        case .dark: return "Appearance: dark — click to follow the system"
        }
    }
}
