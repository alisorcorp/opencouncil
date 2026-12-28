import XCTest
import SwiftUI
import AppKit
@testable import Council

/// The app has three levels of quiet text and the order between them is the design: a note's clock is quieter
/// than a message's, which is quieter than the words themselves. Nudging one level is how that order gets
/// inverted by accident, and an inverted one is not obviously wrong on screen — it just reads oddly.
final class QuietTextTests: XCTestCase {
    private func opacity(of color: Color, dark: Bool) -> CGFloat {
        var alpha: CGFloat = -1
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        appearance.performAsCurrentDrawingAppearance {
            alpha = (NSColor(color).usingColorSpace(.sRGB) ?? NSColor(color)).alphaComponent
        }
        return alpha
    }

    /// Compare composited text with the surface it actually sits on. The accent
    /// and the new secondary text are opaque colours, so alpha alone is misleading.
    private func contrast(_ ink: Color, on background: Color, dark: Bool) -> CGFloat {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        var ratio: CGFloat = 0
        appearance.performAsCurrentDrawingAppearance {
            let fg = NSColor(ink).usingColorSpace(.sRGB)!
            let bg = NSColor(background).usingColorSpace(.sRGB)!
            func level(_ x: CGFloat) -> CGFloat {
                x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
            }
            func channel(_ key: KeyPath<NSColor, CGFloat>) -> CGFloat {
                level(fg[keyPath: key] * fg.alphaComponent + bg[keyPath: key] * (1 - fg.alphaComponent))
            }
            let lum = channel(\.redComponent) * 0.2126 + channel(\.greenComponent) * 0.7152 + channel(\.blueComponent) * 0.0722
            let base = level(bg.redComponent) * 0.2126 + level(bg.greenComponent) * 0.7152 + level(bg.blueComponent) * 0.0722
            ratio = (max(lum, base) + 0.05) / (min(lum, base) + 0.05)
        }
        return ratio
    }

    func testSheetDetailsAndControlsKeepTheirContrastInBothAppearances() {
        for dark in [false, true] {
            for background in [SheetStyle.background, SheetStyle.panel, SheetStyle.control] {
                for text in [Palette.ink, SheetStyle.detail, SheetStyle.warning] {
                    XCTAssertGreaterThanOrEqual(contrast(text, on: background, dark: dark), 4.5)
                }
            }
            XCTAssertGreaterThanOrEqual(contrast(.white, on: SheetStyle.inlineAction, dark: dark), 4.5)
            for track in [SheetStyle.onTrack, SheetStyle.offTrack] {
                XCTAssertGreaterThanOrEqual(contrast(track, on: SheetStyle.panel, dark: dark), 3)
                XCTAssertGreaterThanOrEqual(contrast(.white, on: track, dark: dark), 3)
            }
        }
    }

    func testQuestionsHaveDarkTextAndLinksOnGoldInBothAppearances() {
        XCTAssertEqual(Palette.user, Color(hex: 0xE5B900))
        for dark in [false, true] {
            for ink in [Palette.userText, Palette.actionInk] {
                XCTAssertGreaterThanOrEqual(contrast(ink, on: Palette.user, dark: dark), 7)
            }
        }
    }

    func testTheQuietTextLevelsKeepTheirOrderInBothAppearances() {
        for dark in [false, true] {
            for background in [Palette.bubble, Palette.canvas, Palette.surface, Palette.panelTop] {
                let quiet = contrast(Palette.faintestText, on: background, dark: dark)
                let caption = contrast(Palette.faintText, on: background, dark: dark)
                let secondary = contrast(Palette.secondaryText, on: background, dark: dark)
                XCTAssertGreaterThanOrEqual(quiet, 4.5)
                XCTAssertLessThan(quiet, caption)
                XCTAssertLessThan(caption, secondary)
                XCTAssertLessThan(secondary, contrast(Palette.prose, on: background, dark: dark))
            }
        }
    }

    /// The dark side carries a little more, because white on a near-black ground reads dimmer than black on
    /// white at the same opacity. If that ever reverses it was an accident.
    func testDarkIsNotQuieterThanLight() {
        XCTAssertGreaterThanOrEqual(opacity(of: Palette.faintText, dark: true),
                                    opacity(of: Palette.faintText, dark: false))
        XCTAssertGreaterThanOrEqual(opacity(of: Palette.faintestText, dark: true),
                                    opacity(of: Palette.faintestText, dark: false))
    }
}
