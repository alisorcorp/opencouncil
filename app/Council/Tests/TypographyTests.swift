import XCTest
import AppKit
@testable import Council

/// The app's typeface is bundled, not installed, so nothing warns when the resource or the
/// `ATSApplicationFontsPath` entry goes missing: the app just renders in the system font. These tests fail instead.
final class TypographyTests: XCTestCase {
    func testBundledDisplayFontIsRegistered() {
        XCTAssertNotNil(Bundle.main.url(forResource: "InstrumentSans", withExtension: "ttf",
                                       subdirectory: "Resources/Fonts"))
        XCTAssertNotNil(Bundle.main.url(forResource: "InstrumentSans-Italic", withExtension: "ttf",
                                       subdirectory: "Resources/Fonts"))
        XCTAssertEqual(NSFont(name: "InstrumentSans-Italic", size: 14)?.familyName, "Instrument Sans")
        XCTAssertTrue(Typography.isAvailable, "Check Resources/Fonts and ATSApplicationFontsPath for Instrument Sans")
    }

    func testWeightsResolveToDistinctFaces() {
        guard Typography.isAvailable else { return XCTFail("font missing") }
        let regular = Typography.nsFont(20, .regular)
        let bold = Typography.nsFont(20, .bold)
        XCTAssertNotNil(regular)
        XCTAssertNotNil(bold)
        // A variable font that ignored the axis would draw both weights identically.
        XCTAssertGreaterThan(width("Council", in: bold), width("Council", in: regular))
    }

    private func width(_ text: String, in font: NSFont?) -> CGFloat {
        guard let font else { return 0 }
        return (text as NSString).size(withAttributes: [.font: font]).width
    }

    /// Every weight has to resolve to the bundled face; a typo in the family name would silently fall back to
    /// the system font, which is exactly the regression these tests exist to catch.
    func testEveryWeightResolvesToTheBundledFace() {
        for weight in Typography.Weight.allCases {
            XCTAssertEqual(Typography.nsFont(13, weight)?.familyName, "Instrument Sans", "\(weight)")
        }
    }

    func testTabularDigitsAreAvailableForCountersAndScores() {
        guard let font = Typography.nsFont(13, .regular, tabularFigures: true) else { return XCTFail("font missing") }
        XCTAssertEqual(width("111", in: font), width("000", in: font), accuracy: 0.01)
    }

    func testLicenceShipsWithTheFont() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "OFL", withExtension: "txt", subdirectory: "Resources/Fonts"))
        let licence = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(licence.contains("Instrument Sans Project Authors"))
        XCTAssertTrue(licence.contains("SIL Open Font License"))
    }
}
