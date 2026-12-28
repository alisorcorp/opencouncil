import AppKit
import SwiftUI
import XCTest
@testable import Council

final class SheetLayoutTests: XCTestCase {
    @MainActor
    func testShortFormsFitTheirRowsAndLongFormsRespectTheWindowLimit() {
        func height(rows: Int, limit: CGFloat) -> CGFloat {
            let form = SheetForm(title: "Choose members") {
                SheetGroup {
                    ForEach(0..<rows, id: \.self) { index in
                        Text("Member \(index)").sheetRow()
                    }
                }
            } actions: {
                SheetActions(title: "Continue", action: {})
            }
            return NSHostingView(rootView: form.environment(\.councilSheetHeight, limit))
                .intrinsicContentSize.height
        }

        let short = height(rows: 1, limit: 510)
        XCTAssertGreaterThan(short, 180)
        XCTAssertLessThan(short, 340)
        XCTAssertEqual(height(rows: 1, limit: 900), short, accuracy: 1)
        XCTAssertEqual(height(rows: 12, limit: 510), 510, accuracy: 1)
        XCTAssertGreaterThan(height(rows: 12, limit: 900), 800)
    }
}
