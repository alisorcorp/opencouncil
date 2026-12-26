import SwiftUI
import AppKit

extension Color {
    /// `Color(hex: 0x7678ED)` — the palette is written the way the design tool writes it.
    init(hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

/// Neutral reading surfaces. Mint identifies selection and actions, while member
/// colours identify avatars, activity, and exported discussions.
enum Palette {
    // MARK: brand

    static let indigo = Color(hex: 0x3D348B)
    static let periwinkle = Color(hex: 0x7678ED)
    static let amber = Color(hex: 0xF7B801)
    static let orange = Color(hex: 0xF18701)
    static let vermilion = Color(hex: 0xF35B04)

    /// The accent also lives in the asset catalog so AppKit tints system controls with it.
    static let accent = Color("AccentColor")

    // MARK: members
    // Eight slots so a large roster still reads; the palette first, then tints of it. Index = position in the
    // session's member order, as the CLI does it.
    static let memberHex: [UInt32] = [
        0x7678ED,                    // periwinkle
        0xF18701,                    // orange
        0x4FC3C7,                    // teal, a cool counterweight to the warm half
        0xF7B801,                    // amber
        0xB07BE8,                    // violet, between the indigo and the warm end
        0xF35B04,                    // vermilion
        0x9BA2F5,                    // pale periwinkle
        0x5B54A6,                    // deep indigo, lifted enough to read on the canvas
    ]
    /// Defined from `memberHex` so an exported page colours each member exactly as the app does.
    static let members: [Color] = memberHex.map { Color(hex: $0) }
    /// The accent colour asset's two appearances, for places that cannot read the asset (an exported page).
    static let accentHex = (light: UInt32(0x007267), dark: UInt32(0x52DAC7))

    static func css(_ hex: UInt32) -> String { String(format: "#%06X", hex) }

    static func member(_ index: Int) -> Color { members[max(index, 0) % members.count] }

    // MARK: surfaces

    static let canvas = dynamic(light: Color(hex: 0xFAFAFA), dark: Color(hex: 0x0E0E0F))
    static let surface = dynamic(light: Color(hex: 0xF1F2F2), dark: Color(hex: 0x101011))
    static let bubble = dynamic(light: .white, dark: Color(hex: 0x1A1A1B))
    static let bubbleEdge = dynamic(light: Color.black.opacity(0.075), dark: .clear)
    static let selection = dynamic(light: .white, dark: Color(hex: 0x222223))
    static let hairline = dynamic(light: Color.black.opacity(0.10), dark: Color.white.opacity(0.10))
    static let hover = dynamic(light: Color.black.opacity(0.05), dark: Color.white.opacity(0.06))
    static let ink = dynamic(light: Color(hex: 0x141616), dark: Color(hex: 0xF4F4F3))
    static let secondaryText = dynamic(light: Color(hex: 0x55585A), dark: Color(hex: 0xB6B7B9))
    static let prose = dynamic(light: Color(hex: 0x202224), dark: Color(hex: 0xE8E8E9))
    static let mint = Color(hex: 0x52DAC7)
    static let gold = Color(hex: 0xE5B900)
    static let actionInk = Color(hex: 0x082824)
    static let panelTop = dynamic(light: .white, dark: Color(hex: 0x1E1E1F))
    static let panelBase = dynamic(light: Color(hex: 0xFAFAFA), dark: Color(hex: 0x181819))
    static let edgeLight = dynamic(light: Color.black.opacity(0.16), dark: Color.white.opacity(0.21))
    static let deskTop = dynamic(light: .white, dark: Color(hex: 0x161617))
    static let deskBase = dynamic(light: Color(hex: 0xF6F7F7), dark: Color(hex: 0x0C0C0D))
    static func messageText(tintedBy color: Color) -> Color { prose }

    /// A member's state, as both the dot and the words beside it.
    static func status(_ status: AgentStatus) -> Color {
        switch status {
        case .notRunning: return mutedIcon
        case .starting: return secondaryText
        case .ready: return accent
        case .working: return orange
        case .blocked: return amber
        case .error: return vermilion
        case .muted: return mutedIcon.opacity(0.5)
        }
    }

    /// Questions use the same gold and dark ink in both appearances.
    static let user = gold
    static let userText = Color(hex: 0x19170F)

    /// Icons that are not the subject: the sidebar collapse control, inactive glyphs.
    static let mutedIcon = dynamic(light: Color.black.opacity(0.55), dark: Color.white.opacity(0.59))

    /// The quiet text: timestamps, the composer's placeholder, a member's effort, the sidebar's counts.
    /// AppKit's `.tertiary` is about a quarter opacity, which against this canvas reads as nearly absent, so
    /// these are named rather than borrowed — a notch brighter, and still clearly below `.secondary`.
    /// Dark carries slightly more: white on a near-black ground reads dimmer than black on white at the same
    /// opacity.
    static let faintText = dynamic(light: Color.black.opacity(0.59), dark: Color.white.opacity(0.59))
    /// A step quieter still, for the clock on a system note where the note itself is the point.
    static let faintestText = dynamic(light: Color.black.opacity(0.55), dark: Color.white.opacity(0.55))

    /// Unread counts and anything that means "look here".
    static let attention = vermilion

    static func dynamic(light: Color, dark: Color) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(isDark ? dark : light)
        })
    }

    /// "Claude Fable 5.1" → "CF", "codex" → "CO".
    static func initials(_ label: String) -> String {
        let words = label.split(whereSeparator: { $0 == " " || $0 == "·" }).filter { !$0.isEmpty }
        if words.count >= 2, let a = words[0].first, let b = words[1].first, b.isLetter {
            return String([a, b]).uppercased()
        }
        return String(label.prefix(2)).uppercased()
    }

    /// Consensus as a heat ramp through the warm half of the palette.
    static func scoreColor(_ score: Int) -> Color {
        score >= 70 ? amber : score >= 40 ? orange : vermilion
    }
}

/// The avatar images in `Icons.xcassets` (`avatar-<name>`), generated from `app/Icons/avatars`.
enum AvatarCatalog {
    static let user = "avatar-user"

    /// The image for a member: by member name first (claude, codex, deepseek, gemini), then by the model it runs,
    /// then by backend. Nil when no image exists, so the caller falls back to initials — which is what a kimi
    /// member gets until an `avatar-kimi` image is dropped into `Icons.xcassets`.
    static func imageName(member: String?, backend: String? = nil, model: String? = nil) -> String? {
        var candidates: [String] = []
        if let member { candidates.append(member.lowercased()) }
        if let model = model?.lowercased() {
            for known in ["deepseek", "gemini", "claude", "codex", "gpt", "kimi"] where model.contains(known) {
                candidates.append(known == "gpt" ? "codex" : known)
            }
        }
        if let backend = backend?.lowercased(), ["claude", "codex", "kimi"].contains(backend) { candidates.append(backend) }
        return candidates.lazy.map { "avatar-\($0)" }.first { exists($0) }
    }

    nonisolated(unsafe) private static var cache: [String: Bool] = [:]
    private static func exists(_ name: String) -> Bool {
        if let hit = cache[name] { return hit }
        let found = NSImage(named: name) != nil
        cache[name] = found
        return found
    }
}

/// A round avatar: the member's image when the catalog has one, otherwise initials on the member colour; the
/// user gets their image or the accent colour with a person glyph.
struct Avatar: View {
    let label: String
    let color: Color
    var size: CGFloat = 34
    var isUser = false
    var image: String? = nil

    var body: some View {
        ZStack {
            if let image {
                Image(image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipShape(Circle())
            } else {
                Circle().fill(color)
                if isUser {
                    Image(systemName: "person.fill").font(Typography.font(size * 0.45, .semibold)).foregroundStyle(.white)
                } else {
                    Text(Palette.initials(label))
                        .font(Typography.font(size * 0.38, .bold))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel(label)
    }
}

enum Formatters {
    /// "2m", "3h", "Yesterday", "Sep 8", "Mar 2, 2025"
    static func relative(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "" }
        let s = now.timeIntervalSince(date)
        if s < 60 { return "now" }
        if s < 3600 { return "\(Int(s / 60))m" }
        if s < 86_400, Calendar.current.isDateInToday(date) { return "\(Int(s / 3600))h" }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        let f = DateFormatter()
        f.dateFormat = Calendar.current.isDate(date, equalTo: now, toGranularity: .year) ? "MMM d" : "MMM d, yyyy"
        return f.string(from: date)
    }

    /// "Today, Sep 10" / "Yesterday, Sep 9" / "Tue, Sep 2"
    static func dayLabel(_ date: Date, now: Date = Date()) -> String {
        let f = DateFormatter()
        f.dateFormat = "MMM d"
        if Calendar.current.isDateInToday(date) { return "Today, " + f.string(from: date) }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday, " + f.string(from: date) }
        f.dateFormat = Calendar.current.isDate(date, equalTo: now, toGranularity: .year) ? "EEE, MMM d" : "EEE, MMM d, yyyy"
        return f.string(from: date)
    }

    static func clock(_ date: Date?) -> String {
        guard let date else { return "" }
        return date.formatted(date: .omitted, time: .shortened)
    }
}
