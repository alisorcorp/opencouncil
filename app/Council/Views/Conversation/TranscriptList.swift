import AppKit
import SwiftUI
import CouncilCore

struct TranscriptViewport: Equatable {
    var topTick = 0
    var readingHistory = false
}

/// Each click, including another click on the same tick, positions the viewport once.
struct TranscriptDestination: Identifiable {
    let id = UUID()
    let row: Int? // nil means the end of the discussion
}

struct TranscriptList: NSViewRepresentable {
    let vm: SessionViewModel
    let destination: TranscriptDestination?
    let highlightedRow: Int?
    @Binding var viewport: TranscriptViewport

    func makeNSView(context: Context) -> TranscriptScrollView {
        TranscriptScrollView(frame: .zero)
    }

    func updateNSView(_ view: TranscriptScrollView, context: Context) {
        view.update(self, environment: context.environment, rows: vm.conversation.rows,
                    showConnections: vm.showConnectionMessages)
    }
}

private final class TranscriptDocument: NSView {
    override var isFlipped: Bool { true }
}

/// A hosted row has its own coordinate space. Only an open selection toolbar
/// observes its position so scrolling doesn't invalidate every message body.
@Observable
final class TranscriptRowOrigin {
    static let space = "conversation-row"
    var y: CGFloat = 0
}

private struct TranscriptCell: View {
    let origin: TranscriptRowOrigin
    let vm: SessionViewModel
    let row: ConversationLayout.Row?
    let width: CGFloat
    let highlighted: Bool
    let scheme: ColorScheme
    let openLink: CouncilLinkAction?
    let resized: (CGFloat) -> Void

    var body: some View {
        VStack(spacing: 0) {
            if let row {
                ConversationRow(vm: vm, row: row)
                    .background {
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Palette.accent.opacity(highlighted ? 0.12 : 0))
                            .padding(.horizontal, -6)
                            .animation(highlighted ? nil : .easeOut(duration: 0.22), value: highlighted)
                    }
            } else {
                DiscussionFooter(vm: vm).padding(.bottom, 12)
            }
        }
        .councilReadingWidth()
        .frame(width: width)
        .fixedSize(horizontal: false, vertical: true)
        .coordinateSpace(name: TranscriptRowOrigin.space)
        .environment(origin)
        .environment(\.colorScheme, scheme)
        .environment(\.councilOpenLink, openLink)
        .environment(\.openURL, OpenURLAction { openLink?($0) ?? .systemAction })
        .onGeometryChange(for: CGFloat.self) { ceil($0.size.height) } action: { resized($0) }
    }
}

/// Only the rows near the viewport need Markdown views. Distant rows have estimated
/// heights for the scrollbar. Never use an estimate to space two visible messages.
final class TranscriptScrollView: NSScrollView {
    private typealias Host = NSHostingView<TranscriptCell>
    private let document = TranscriptDocument()
    private var list: TranscriptList?
    private var scheme: ColorScheme = .light
    private var openLink: CouncilLinkAction?
    private var hosts: [Int: Host] = [:]
    private var showConnections = false
    private var followsEnd = true
    // Each element is the top of a row. The last two are the footer and document end.
    private var edges: [CGFloat] = [0, 44]
    private var lastBounds: CGRect = .zero
    private var lastDestination: UUID?
    private var lastViewport = TranscriptViewport()
    private var placing = false
    private var measured: Range<Int>?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        drawsBackground = false
        hasVerticalScroller = true
        autohidesScrollers = true
        horizontalScrollElasticity = .none
        document.autoresizesSubviews = false
        documentView = document
    }

    required init?(coder: NSCoder) { nil }

    func update(_ list: TranscriptList, environment: EnvironmentValues,
                rows: [ConversationLayout.Row], showConnections: Bool) {
        self.list = list
        scheme = environment.colorScheme
        openLink = environment.councilOpenLink
        self.showConnections = showConnections
        let previousCount = edges.count - 2
        if previousCount < rows.count {
            let footerHeight = edges.removeLast() - edges[previousCount]
            for row in rows.dropFirst(previousCount) {
                let estimate: CGFloat
                switch row.kind {
                case .message(let m, _): estimate = min(1000, 90 + CGFloat(m.text.utf8.count) / 4)
                default: estimate = 32
                }
                edges.append(edges[edges.count - 1] + estimate)
            }
            edges.append(edges[rows.count] + footerHeight)
        }
        invalidateMeasurements()
    }

    private func invalidateMeasurements() {
        measured = nil
        needsLayout = true
    }

    override func reflectScrolledClipView(_ clip: NSClipView) {
        super.reflectScrolledClipView(clip)
        if !placing && clip.bounds != lastBounds { needsLayout = true }
    }

    // Find the first row whose bottom extends past the requested document coordinate.
    private func index(at y: CGFloat) -> Int {
        var lo = 0, hi = edges.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if edges[mid + 1] <= y { lo = mid + 1 } else { hi = mid }
        }
        return min(lo, edges.count - 2)
    }

    private func measure(_ i: Int, row: ConversationLayout.Row?, width: CGFloat, in list: TranscriptList) -> CGFloat {
        // Long runs of quiet turns contribute no height and need no hosting views.
        if !showConnections, case .note(let m) = row?.kind, list.vm.isQuietNote(m) {
            hosts.removeValue(forKey: i)?.removeFromSuperview()
            return 0
        }
        let highlighted = i == list.highlightedRow
        let existing = hosts[i]
        let previous = existing?.rootView
        let host: Host
        if let existing, let previous, previous.row?.id == row?.id,
           previous.width == width, previous.highlighted == highlighted,
           previous.scheme == scheme, previous.openLink?.folder == openLink?.folder {
            host = existing
        } else {
            let cell = TranscriptCell(origin: previous?.origin ?? TranscriptRowOrigin(), vm: list.vm,
                                      row: row, width: width, highlighted: highlighted,
                                      scheme: scheme, openLink: openLink) { [weak self] height in
                guard let self, let host = self.hosts[i], host.frame.height != height else { return }
                self.invalidateMeasurements()
            }
            if let existing, previous?.row?.id == row?.id {
                existing.rootView = cell
                host = existing
            } else {
                existing?.removeFromSuperview()
                host = Host(rootView: cell)
                host.sizingOptions = [.intrinsicContentSize]
                hosts[i] = host
                document.addSubview(host)
            }
        }
        let size = CGSize(width: width, height: max(0, ceil(host.intrinsicContentSize.height)))
        if host.frame.size != size { host.setFrameSize(size) }
        return size.height
    }

    override func layout() {
        super.layout()
        let bounds = contentView.bounds
        guard !placing, let list, bounds.width > 0, bounds.height > 0 else { return }
        placing = true
        defer { placing = false }
        let rows = list.vm.conversation.rows
        let count = rows.count + 1 // include the footer
        guard count + 1 == edges.count else { return } // waiting for the next update
        // A wheel step within the preloaded area doesn't need any text measurement.
        if let measured, bounds.size == lastBounds.size {
            let margin = bounds.height * 0.2
            if (measured.lowerBound == 0 || bounds.minY - margin >= edges[measured.lowerBound]),
               (measured.upperBound == count || bounds.maxY + margin <= edges[measured.upperBound]) {
                reportViewport(rows)
                return
            }
        }
        let position = anchor(for: bounds, destination: list.destination, end: count)
        let anchor = position.row
        var offset = position.offset
        let width = min(bounds.width, ReadingColumn.fullWidth)
        func rowHeight(_ index: Int) -> CGFloat {
            measure(index, row: index < rows.count ? rows[index] : nil, width: width, in: list)
        }

        // Anchor the same line of the same row across measurements, resizes and
        // incoming posts. Preload enough above it even for a jump near the end.
        var lower = anchor
        var upper = anchor
        var above: CGFloat = 0
        var below: CGFloat = 0
        while lower > 0, above < (anchor == count ? 1.6 : 1) * bounds.height {
            lower -= 1
            above += rowHeight(lower)
        }
        while upper < count, below < offset + 1.6 * bounds.height {
            let height = rowHeight(upper)
            if upper == anchor { offset = min(offset, height) }
            below += height
            upper += 1
        }
        for (i, host) in hosts where !(lower..<upper).contains(i) {
            host.removeFromSuperview()
            hosts[i] = nil
        }

        var y = edges[lower]
        let delta = y + above + below - edges[upper]
        if delta != 0 {
            for i in upper..<edges.count { edges[i] += delta }
        }
        let x = floor((bounds.width - width) / 2)
        for i in lower..<upper {
            edges[i] = y
            guard let host = hosts[i] else { continue }
            let origin = CGPoint(x: x, y: y)
            if host.frame.origin != origin { host.setFrameOrigin(origin) }
            y += host.frame.height
        }
        let fullHeight = edges[count]
        let size = CGSize(width: bounds.width, height: fullHeight)
        if document.frame.size != size { document.setFrameSize(size) }
        let top = max(0, min(edges[anchor] + offset, fullHeight - bounds.height))
        if contentView.bounds.minY != top { contentView.scroll(to: CGPoint(x: 0, y: top)) }
        measured = lower..<upper
        reportViewport(rows)
    }

    /// Only an explicit selection overrides the wheel. An append or resize keeps the
    /// current row, unless the reader was following the very end of the document.
    private func anchor(for bounds: CGRect, destination: TranscriptDestination?,
                        end: Int) -> (row: Int, offset: CGFloat) {
        if let destination, lastDestination != destination.id {
            lastDestination = destination.id
            if let row = destination.row, row < end { return (row, 0) }
            return (end, -bounds.height)
        }
        let scrolled = bounds.minY != lastBounds.minY && bounds.size == lastBounds.size
        let atEnd = scrolled ? bounds.maxY >= edges[end] - 1 : followsEnd
        if atEnd { return (end, -bounds.height) }
        let y = max(0, scrolled ? bounds.minY : lastBounds.minY)
        let row = index(at: y)
        return (row, y - edges[row])
    }

    private func reportViewport(_ rows: [ConversationLayout.Row]) {
        lastBounds = contentView.bounds
        for host in hosts.values {
            host.rootView.origin.y = host.frame.minY - lastBounds.minY
        }

        followsEnd = edges[rows.count + 1] - lastBounds.maxY <= 1
        let i = index(at: lastBounds.minY + 15)
        let tick = !followsEnd && i < rows.count ? rows[i].momentIndex : 0
        let visible = TranscriptViewport(topTick: tick, readingHistory: !followsEnd)
        if lastViewport != visible {
            lastViewport = visible
            DispatchQueue.main.async { [weak self] in
                guard let self, self.lastViewport == visible else { return }
                self.list?.viewport = visible
            }
        }
    }
}
