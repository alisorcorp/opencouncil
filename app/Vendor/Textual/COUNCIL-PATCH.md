# Textual 0.5.0 macOS selection and layout changes

Source: https://github.com/gonzalezreal/textual at
`01b51875a5406eefc95f52a058cb059e7bc94dc4` (tag `0.5.0`).
The upstream MIT license is preserved in `LICENSE` and bundled with Council in
`Resources/ThirdParty/Textual-LICENSE.txt`.

This directory contains the upstream `Sources` tree. The package manifest omits
the upstream test target and its snapshot-testing dependency; runtime dependencies
and compiler settings are unchanged. Council's regression tests live in
`Council/Tests/TextSelectionRenderingTests.swift` and `Council/Tests/MessageSelectionTests.swift`.

Eleven source files differ from that revision.

- `TextSelectionBackground.swift`: read the selection model outside the geometry
  callback and pass it explicitly to the highlight view. Omit the geometry reader
  when no model exists (selection is disabled).
- `AppKitTextSelectionView.swift`: accept that model as a value and derive highlight
  rectangles in `body`, instead of writing `@State` from two initial `onChange`
  callbacks during layout. Selection remains enabled in Council.
- `AttachmentOverlay.swift`: omit attachment geometry when the attachment set is
  empty. Ordinary prose needs no attachment canvas or anchor conversion.
- `AppKitTextInteractionOverlay.swift`: expose optional macOS selection callbacks
  through the environment for the message toolbar and native context menu.
- `NSTextInteractionView.swift`: report completed gestures from AppKit, without
  observing layout changes or touching the clipboard. Open links on release so
  dragging from a link selects text. Keep the native Copy and Share actions.
- `TextSelectionInteraction.swift` delivers the current text layout on the main run
  loop after measurement. Replacing the subscription cancels provisional layouts
  that SwiftUI can produce within one frame while resizing.
- `WithAttachments.swift` keeps attachment state independent of the generic view.
  Changing the message clears prior results and discards cancelled loads.
- `StructuredText.swift` parses markup on first layout and keeps just the last
  result for that view. An empty first frame could cause a lazy stack to recycle
  the row before the text appeared.
- `WithInlineStyle.swift` applies the inline style during the same pass.
- `TextFragment.swift` and `TextBuilder.swift` render ordinary text and links
  without waiting for geometry. Attachments still use measured placeholders.

The first two changes address paths identified in upstream
[issue 26](https://github.com/gonzalezreal/textual/issues/26) and
[PR 67](https://github.com/gonzalezreal/textual/pull/67). Council's captured stall
has a matching SwiftUI/GeometryReader/selection stack, but a matching stack alone
does not prove that this patch eliminates the intermittent stall.

The local package makes the patch reproducible in clean builds; editing a SwiftPM
checkout in DerivedData would lose it on the next dependency resolution. Replace
the layout changes with an upstream version once the relevant fix is released and
verified against Council's rendering test and `--render-replay ... --stress`.
Retain the two selection-action hooks until upstream offers an equivalent API.
