#if TEXTUAL_ENABLE_TEXT_SELECTION && canImport(AppKit) && !targetEnvironment(macCatalyst)
  import SwiftUI

  /// An opt-in snapshot of a completed selection, without using the clipboard.
  /// Context clicks have no floating-menu anchor.
  @MainActor public struct TextualSelection {
    public let text: String
    public let anchor: CGRect?
    weak var source: NSTextInteractionView?

    public func clear() { source?.resetSelection() }
  }

  @MainActor public struct TextualSelectionActions {
    let changed: (TextualSelection?) -> Void
    let menu: (NSMenu, TextualSelection?) -> Void

    public init(
      changed: @escaping (TextualSelection?) -> Void,
      menu: @escaping (NSMenu, TextualSelection?) -> Void
    ) {
      self.changed = changed
      self.menu = menu
    }
  }

  extension EnvironmentValues {
    @Entry public var textualSelectionActions: TextualSelectionActions?
  }

  // MARK: - Overview
  //
  // `AppKitTextInteractionOverlay` bridges the shared `TextSelectionModel` into an `NSView`.
  //
  // The overlay reads exclusion rectangles for hit-testing. This allows embedded scrollable regions (like
  // code blocks) to receive touch events while the parent handles text selection. The view also
  // manages selection gestures, keyboard-driven updates, and context menus while SwiftUI renders
  // the text.

  struct AppKitTextInteractionOverlay: NSViewRepresentable {
    private let model: TextSelectionModel
    private let overflowFrames: [CGRect]

    init(model: TextSelectionModel, overflowFrames: [CGRect]) {
      self.model = model
      self.overflowFrames = overflowFrames
    }

    func makeNSView(context: Context) -> NSTextInteractionView {
      NSTextInteractionView(
        model: model,
        exclusionRects: overflowFrames,
        openURL: context.environment.openURL
      )
    }

    func updateNSView(_ nsView: NSTextInteractionView, context: Context) {
      nsView.model = model
      nsView.exclusionRects = overflowFrames
      nsView.openURL = context.environment.openURL
      nsView.selectionActions = context.environment.textualSelectionActions
    }
  }
#endif
