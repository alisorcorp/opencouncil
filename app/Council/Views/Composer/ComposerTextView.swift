import SwiftUI
import AppKit

/// The composer's text field. `TextEditor` cannot tell Return from Shift-Return or report the caret, both of
/// which the composer needs, so this wraps an `NSTextView` directly: Return sends, Shift-Return starts a new
/// line, ⌘Return sends from anywhere, and the caret's `@word` is published for the mention popover.
struct ComposerTextView: NSViewRepresentable {
    @Binding var text: String
    /// The `@word` being typed at the caret, if any, for the mention list.
    @Binding var mention: MentionQuery?
    /// Set to a member name to replace the `@word` at the caret with it; cleared once applied.
    @Binding var completion: String?
    var isComposing: Binding<Bool> = .constant(false)
    var focusRequest = 0
    var minHeight: CGFloat = 21
    var maxHeight: CGFloat = 170
    /// Reports the height the text currently needs, so the composer can grow with it.
    var onHeight: (CGFloat) -> Void = { _ in }
    var onSubmit: () -> Void
    /// Keys the mention list wants first. Return `true` to swallow the key.
    var onNavigationKey: (NavigationKey) -> Bool = { _ in false }

    enum NavigationKey { case up, down, tab, escape, accept }

    struct MentionQuery: Equatable {
        /// What has been typed after the `@`, lowercased.
        let prefix: String
        /// Range of the whole `@word` in the text, for replacement.
        let range: NSRange

        // Match CouncilCore.Mentions. A slash or punctuation before @ would offer a
        // recipient the router ignores, and '-' and '_' can be part of the name.
        private static let boundary = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-").inverted

        @MainActor
        static func atCaret(in view: NSTextView) -> Self? {
            let selection = view.selectedRange()
            let caret = selection.location
            guard !view.hasMarkedText(), selection.length == 0, view.selectedRanges.count == 1,
                  let text = view.textStorage?.mutableString, caret > 0, caret <= text.length else { return nil }
            let at = text.rangeOfCharacter(from: boundary, options: .backwards,
                                           range: NSRange(location: 0, length: caret)).location
            guard at != NSNotFound, text.character(at: at) == 0x40 else { return nil }
            if at > 0 {
                guard let previous = UnicodeScalar(text.character(at: at - 1)),
                      CharacterSet.whitespacesAndNewlines.contains(previous) else { return nil }
            }
            // Filter on the prefix, but replace the full token when editing in its middle.
            let prefix = text.substring(with: NSRange(location: at + 1, length: caret - at - 1))
            let end = text.rangeOfCharacter(from: boundary, options: [],
                                            range: NSRange(location: caret, length: text.length - caret)).location
            return Self(prefix: prefix.lowercased(),
                        range: NSRange(location: at, length: (end == NSNotFound ? text.length : end) - at))
        }
    }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = ComposerNSTextView()
        textView.delegate = context.coordinator
        textView.onCommandReturn = { [weak coordinator = context.coordinator] in coordinator?.parent.onSubmit() }
        textView.setAccessibilityLabel("Message the council")
        textView.setAccessibilityHelp("Return to send, Shift-Return for a new line. Type @ to choose a member.")
        textView.drawsBackground = false
        textView.insertionPointColor = NSColor(Palette.accent)
        textView.textColor = NSColor(Palette.ink)
        textView.isRichText = false
        textView.allowsUndo = true
        textView.font = Typography.nsFont(14, .regular) ?? .systemFont(ofSize: NSFont.systemFontSize + 1)
        textView.textContainerInset = NSSize(width: 0, height: 2)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.string = text

        let scroll = NSScrollView()
        scroll.documentView = textView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.autohidesScrollers = true
        context.coordinator.textView = textView
        DispatchQueue.main.async { textView.window?.makeFirstResponder(textView) }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let focus = context.coordinator.parent.focusRequest != focusRequest
        context.coordinator.parent = self
        context.coordinator.applyDraft()
        if focus {
            DispatchQueue.main.async { [weak coordinator = context.coordinator] in
                guard let view = coordinator?.textView, !view.hasMarkedText() else { return }
                let end = NSRange(location: view.string.utf16.count, length: 0)
                view.setSelectedRange(end)
                view.scrollRangeToVisible(end)
                coordinator?.focus()
            }
        }
        // Inserting a picked name and measuring the text both report back to SwiftUI — the draft, the mention,
        // the height, the cleared request — and this runs *inside* a view update, where writing state is
        // undefined behaviour. AppKit knows the answers now; SwiftUI hears them once this update has finished.
        if let name = completion { context.coordinator.completeAfterUpdate(with: name) }
        context.coordinator.measureAfterUpdate()
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ComposerTextView
        weak var textView: NSTextView?

        init(_ parent: ComposerTextView) { self.parent = parent }

        // AppKit's typing undo actions reference ranges in this specific draft. They
        // must disappear on send without clearing other editors' window-wide undo.
        private let draftUndoManager = UndoManager()
        func undoManager(for view: NSTextView) -> UndoManager? { draftUndoManager }

        /// AppKit shows uncommitted IME input before it reports a draft change.
        /// A status refresh must leave that text and its candidate list alone.
        func applyDraft() {
            guard let textView, !textView.hasMarkedText(), textView.string != parent.text else { return }
            textView.breakUndoCoalescing()
            draftUndoManager.removeAllActions()
            // Assigning the string can synchronously notify the selection delegate.
            textView.delegate = nil
            textView.string = parent.text
            textView.delegate = self
            DispatchQueue.main.async { [weak self] in self?.publishMention() }
        }

        /// Puts the caret back in the composer (after a mention was picked with the mouse, say).
        func focus() {
            guard let textView else { return }
            textView.window?.makeFirstResponder(textView)
        }

        func textDidChange(_ notification: Notification) {
            guard let textView else { return }
            if !textView.hasMarkedText() { setText(textView.string) }
            publishMention()
            reportHeight()
        }

        func textViewDidChangeSelection(_ notification: Notification) { publishMention() }

        /// Height of the laid-out text, clamped to the composer's limits.
        /// The last height SwiftUI was told about. Re-reporting the same number is still a state write, and one
        /// per update is what "tried to update multiple times per frame" was counting.
        private var reportedHeight: CGFloat?
        private var measurementPending = false

        func measureAfterUpdate() {
            guard !measurementPending else { return }
            measurementPending = true
            DispatchQueue.main.async { [weak self] in
                self?.measurementPending = false
                self?.reportHeight()
            }
        }

        func reportHeight() {
            guard let textView, let layout = textView.layoutManager, let container = textView.textContainer else { return }
            layout.ensureLayout(for: container)
            let used = layout.usedRect(for: container).height + textView.textContainerInset.height * 2
            let height = min(max(used, parent.minHeight), parent.maxHeight)
            guard height != reportedHeight else { return }
            reportedHeight = height
            parent.onHeight(height)
        }

        /// Same rule for the draft. `complete` reports the text the delegate has already reported for the very
        /// same edit, which is one write of a string SwiftUI is already holding.
        private func setText(_ value: String) {
            guard parent.text != value else { return }
            parent.text = value
        }

        /// Same rule for the mention: the caret moves constantly and is usually not in an `@word`, so most of
        /// these are `nil` over `nil`.
        private func setMention(_ query: ComposerTextView.MentionQuery?) {
            guard parent.mention != query else { return }
            parent.mention = query
        }

        /// The `@word` the caret sits in, if the caret is inside one.
        func publishMention() {
            guard let textView else { return }
            let marked = textView.hasMarkedText()
            if parent.isComposing.wrappedValue != marked { parent.isComposing.wrappedValue = marked }
            setMention(MentionQuery.atCaret(in: textView))
        }

        /// Applies a name picked from the mention list, once the view update that asked for it has ended.
        /// Everything the edit touches is SwiftUI state — the draft, the closed mention, the new height, the
        /// cleared request — and it is asked for from inside a view update, where none of that may be written.
        /// SwiftUI may run the update more than once before this gets its turn, and the request is still set on
        /// every one of them: the first edit clears it, and the rest find nothing to do.
        func completeAfterUpdate(with name: String) {
            let query = parent.mention
            DispatchQueue.main.async { [weak self] in
                guard let self, parent.completion == name else { return }
                if parent.mention == query { complete(with: name) }
                parent.completion = nil
            }
        }

        /// Keep existing punctuation or spacing after a mention, even when editing mid-draft.
        func complete(with name: String) {
            guard let textView, let mention = parent.mention,
                  mention == MentionQuery.atCaret(in: textView) else { return }
            guard let text = textView.textStorage?.mutableString else { return }
            var range = mention.range
            let end = NSMaxRange(range)
            let followedBySpace = end < text.length && text.character(at: end) == 0x20
            if followedBySpace { range.length += 1 }
            let replacement = "@\(name)" + (end == text.length || followedBySpace ? " " : "")
            if textView.shouldChangeText(in: range, replacementString: replacement) {
                textView.replaceCharacters(in: range, with: replacement)
                textView.didChangeText()
            }
            setText(textView.string)
            setMention(nil)
            focus()
        }

        func handleReturn(in view: NSTextView, modifiers: NSEvent.ModifierFlags) {
            if modifiers.contains(.shift) || modifiers.contains(.option) {
                view.insertNewlineIgnoringFieldEditor(nil)
            } else if !parent.onNavigationKey(.accept) {
                parent.onSubmit()
            }
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch selector {
            case #selector(NSResponder.insertNewline(_:)):
                handleReturn(in: textView, modifiers: NSApp.currentEvent?.modifierFlags ?? [])
                return true
            case #selector(NSResponder.insertLineBreak(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
                textView.insertNewlineIgnoringFieldEditor(nil)
                return true
            case #selector(NSResponder.moveUp(_:)): return parent.onNavigationKey(.up)
            case #selector(NSResponder.moveDown(_:)): return parent.onNavigationKey(.down)
            case #selector(NSResponder.insertTab(_:)): return parent.onNavigationKey(.tab)
            case #selector(NSResponder.cancelOperation(_:)): return parent.onNavigationKey(.escape)
            default: return false
            }
        }
    }
}

/// ⌘Return is not bound to any action by default, so it never reaches the delegate; catching it here makes the
/// documented shortcut work from anywhere in the field.
final class ComposerNSTextView: NSTextView {
    var onCommandReturn: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, !hasMarkedText(),
           event.modifierFlags.contains(.command), event.keyCode == 36 || event.keyCode == 76 {
            onCommandReturn?()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}
