import AppKit
import SwiftUI
import XCTest
@testable import Council

final class ComposerInputTests: XCTestCase {
    private final class Draft {
        var text = ""
        var mention: ComposerTextView.MentionQuery?
        var completion: String?
        var correction: ComposerTextView.Correction?
        var composing = false
        var submissions = 0
        var navigation = 0
    }

    @MainActor
    private func editor(_ draft: Draft) -> (ComposerNSTextView, ComposerTextView.Coordinator) {
        let view = ComposerNSTextView(frame: NSRect(x: 0, y: 0, width: 360, height: 60))
        view.isRichText = false
        view.allowsUndo = true
        let coordinator = ComposerTextView(
            text: Binding(get: { draft.text }, set: { draft.text = $0 }),
            mention: Binding(get: { draft.mention }, set: { draft.mention = $0 }),
            completion: Binding(get: { draft.completion }, set: { draft.completion = $0 }),
            correction: Binding(get: { draft.correction }, set: { draft.correction = $0 }),
            isComposing: Binding(get: { draft.composing }, set: { draft.composing = $0 }),
            onSubmit: { draft.submissions += 1 },
            onNavigationKey: { _ in draft.navigation += 1; return true }).makeCoordinator()
        coordinator.textView = view
        view.delegate = coordinator
        view.onCommandReturn = { draft.submissions += 1 }
        return (view, coordinator)
    }

    @MainActor
    func testClearingASentDraftRetiresOnlyItsUndoHistory() throws {
        let draft = Draft()
        let (view, coordinator) = editor(draft)
        let undo = try XCTUnwrap(view.undoManager)
        view.insertText("first draft", replacementRange: NSRange(location: 0, length: 0))
        coordinator.applyDraft()
        XCTAssertTrue(undo.canUndo, "A routine refresh must preserve undo for the current draft")
        draft.text = ""
        coordinator.applyDraft()
        XCTAssertEqual(view.string, "")
        // Asking AppKit to undo the old insertion in an empty buffer raises NSRangeException.
        XCTAssertFalse(undo.canUndo)
        view.insertText("next draft", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertTrue(undo.canUndo)
        undo.undo()
        XCTAssertEqual(view.string, "")
        XCTAssertFalse(undo.canUndo)
    }

    @MainActor
    func testOnlyOffersMentionsAtRouterBoundaries() {
        let view = NSTextView()
        for text in ["email@codex", "https://example.com/@codex", "(@codex", "🙃@codex", "@codex.",
                     "> @codex", "```js\n @codex", "~~~sh\n@dsh"] {
            view.string = text
            view.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
            XCTAssertNil(ComposerTextView.MentionQuery.atCaret(in: view), text)
        }
        view.string = "text `say @codex`"
        view.setSelectedRange(NSRange(location: view.string.utf16.count - 1, length: 0))
        XCTAssertNil(ComposerTextView.MentionQuery.atCaret(in: view))
        for text in ["@Test_1-a", "🙃 @Test_1-a", "hello\n@Test_1-a", "one ` before @Test_1-a"] {
            view.string = text
            view.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
            let query = ComposerTextView.MentionQuery.atCaret(in: view)
            XCTAssertEqual(query?.prefix, "test_1-a")
            XCTAssertEqual(query?.range, (text as NSString).range(of: "@Test_1-a"))
        }
    }

    @MainActor
    func testCorrectionEditsOnlyTheAddressAndKeepsUndoAndCaret() throws {
        let draft = Draft()
        let (view, coordinator) = editor(draft)
        let original = "🙃 @codx, see `ping @codx`"
        draft.text = original
        view.string = original
        view.setSelectedRange(NSRange(location: original.utf16.count, length: 0))
        let edit = ComposerTextView.Correction(original: original,
                                               range: (original as NSString).range(of: "@codx"),
                                               replacement: "@codex")
        let undo = try XCTUnwrap(view.undoManager)
        draft.correction = edit
        coordinator.correctAfterUpdate(edit)
        let done = expectation(description: "correction applied")
        DispatchQueue.main.async { done.fulfill() }
        wait(for: [done], timeout: 2)
        XCTAssertEqual(draft.text, "🙃 @codex, see `ping @codx`")
        XCTAssertEqual(view.selectedRange().location, draft.text.utf16.count)
        XCTAssertNil(draft.correction)
        undo.undo()
        XCTAssertEqual(view.string, original)
    }

    @MainActor
    func testCompletionReplacesTheWholeNameAndKeepsDelimiters() {
        let draft = Draft()
        let (view, coordinator) = editor(draft)
        for suffix in [", please", " please", "\nplease", ""] {
            view.string = "🙃 @co_old" + suffix
            let caret = "🙃 @co".utf16.count
            view.setSelectedRange(NSRange(location: caret, length: 1))
            XCTAssertNil(draft.mention)
            view.setSelectedRange(NSRange(location: caret, length: 0))
            XCTAssertEqual(draft.mention?.prefix, "co")
            coordinator.complete(with: "codex")
            XCTAssertEqual(draft.text, "🙃 @codex" + (suffix.isEmpty ? " " : suffix))
            let space = suffix.isEmpty || suffix.hasPrefix(" ") ? 1 : 0
            XCTAssertEqual(view.selectedRange().location, "🙃 @codex".utf16.count + space)
            XCTAssertNil(draft.mention)
        }
    }

    @MainActor
    func testMovingToAnotherMentionCancelsADeferredPick() {
        let draft = Draft()
        let (view, coordinator) = editor(draft)
        view.string = "@co @cl"
        view.setSelectedRange(NSRange(location: 3, length: 0))
        draft.completion = "codex"
        coordinator.completeAfterUpdate(with: "codex")
        view.setSelectedRange(NSRange(location: 7, length: 0))
        let done = expectation(description: "deferred edit ran")
        DispatchQueue.main.async { done.fulfill() }
        wait(for: [done], timeout: 2)
        XCTAssertEqual(view.string, "@co @cl")
        XCTAssertEqual(draft.mention?.prefix, "cl")
        XCTAssertNil(draft.completion)
    }

    @MainActor
    func testMarkedInputSurvivesRefreshAndKeepsItsKeys() {
        let draft = Draft()
        let (view, coordinator) = editor(draft)
        view.setMarkedText("@co", selectedRange: NSRange(location: 3, length: 0),
                           replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(draft.composing)
        XCTAssertNil(draft.mention)
        XCTAssertEqual(draft.text, "")
        coordinator.applyDraft()
        XCTAssertEqual(view.string, "@co")
        XCTAssertTrue(view.hasMarkedText())
        for command in [#selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertTab(_:)),
                        #selector(NSResponder.moveDown(_:)), #selector(NSResponder.cancelOperation(_:))] {
            XCTAssertFalse(coordinator.textView(view, doCommandBy: command))
        }
        XCTAssertEqual(draft.submissions, 0)
        XCTAssertEqual(draft.navigation, 0)
        view.unmarkText()
        XCTAssertFalse(draft.composing)
        XCTAssertEqual(draft.text, "@co")
        XCTAssertEqual(draft.mention?.prefix, "co")
    }

    @MainActor
    func testModifiedReturnInsertsANewlineBeforePickerCanClaimIt() {
        let draft = Draft()
        let (view, coordinator) = editor(draft)
        view.string = "@co"
        view.setSelectedRange(NSRange(location: 3, length: 0))
        coordinator.handleReturn(in: view, modifiers: .shift)
        XCTAssertEqual(view.string, "@co\n")
        XCTAssertEqual(draft.navigation, 0)
        XCTAssertEqual(draft.submissions, 0)
        coordinator.handleReturn(in: view, modifiers: [])
        XCTAssertEqual(draft.navigation, 1)
    }

    @MainActor
    func testCommandReturnCannotSubmitAnUnfocusedDraft() throws {
        let draft = Draft()
        let (view, _) = editor(draft)
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
            windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
            isARepeat: false, keyCode: 36))
        _ = view.performKeyEquivalent(with: event)
        XCTAssertEqual(draft.submissions, 0)
    }
}
