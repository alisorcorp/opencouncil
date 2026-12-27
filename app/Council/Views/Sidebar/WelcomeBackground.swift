import SwiftUI

/// Only the empty detail pane owns the artwork. No display link, redraw timer,
/// or animated state reaches the session list or the conversation.
struct WelcomeBackground: NSViewRepresentable {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> WelcomePlot { WelcomePlot() }

    func updateNSView(_ view: WelcomePlot, context: Context) {
        view.configure(dark: scheme == .dark, reduceMotion: reduceMotion)
    }

    static func dismantleNSView(_ view: WelcomePlot, coordinator: ()) {
        view.stop()
    }
}

final class WelcomePlot: NSView {
    override var isFlipped: Bool { true }

    private let plot = CALayer()
    private var drawing: Task<Void, Never>?
    private var dark: Bool?
    private var reduceMotion = false
    var isAnimating: Bool { plot.speed != 0 }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        plot.bounds = CGRect(origin: .zero, size: WelcomeTraces.size)
        plot.speed = 0
        layer?.addSublayer(plot)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func configure(dark: Bool, reduceMotion: Bool) {
        self.reduceMotion = reduceMotion
        updateMotion()
        guard self.dark != dark else { return }
        self.dark = dark
        needsDisplay = true
        drawing?.cancel()
        drawing = Task.detached(priority: .utility) { [weak self] in
            var sheets: [(WelcomeTraces, CGImage)] = []
            for front in [false, true] {
                guard !Task.isCancelled else { return }
                let traces = WelcomeTraces(dark: dark, front: front)
                if let image = traces.image() { sheets.append((traces, image)) }
            }
            await self?.install(sheets)
        }
    }

    func stop() {
        drawing?.cancel()
        plot.speed = 0
        plot.sublayers = nil
    }

    override func layout() {
        super.layout()
        guard !bounds.isEmpty else { return }
        let size = WelcomeTraces.size
        let sx = max(bounds.width, bounds.height * 0.88) / size.width
        let sy = bounds.height / size.height
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        plot.position = CGPoint(x: bounds.midX, y: bounds.midY)
        plot.setAffineTransform(CGAffineTransform(scaleX: sx, y: sy))
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didBecomeKeyNotification,
                     NSWindow.didResignKeyNotification, .NSProcessInfoPowerStateDidChange] {
            center.removeObserver(self, name: name, object: nil)
            if let window {
                center.addObserver(self, selector: #selector(visibilityChanged), name: name,
                                   object: name == .NSProcessInfoPowerStateDidChange ? nil : window)
            }
        }
        updateMotion()
    }

    // Power notifications may arrive on a different thread.
    @objc nonisolated private func visibilityChanged(_ notification: Notification) {
        Task { @MainActor [weak self] in self?.updateMotion() }
    }

    override func viewDidHide() {
        super.viewDidHide()
        updateMotion()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        updateMotion()
    }

    /// Pause the whole local clock together so a returning window never jumps.
    private func updateMotion() {
        let run = !reduceMotion && !ProcessInfo.processInfo.isLowPowerModeEnabled
            && !isHiddenOrHasHiddenAncestor && window?.isKeyWindow == true
            && window?.occlusionState.contains(.visible) == true
        guard run != isAnimating else { return }
        let now = CACurrentMediaTime()
        if run {
            plot.beginTime = now - plot.timeOffset
            plot.timeOffset = 0
            plot.speed = 1
        } else {
            plot.timeOffset = plot.convertTime(now, from: nil)
            plot.speed = 0
        }
    }

    private func install(_ sheets: [(WelcomeTraces, CGImage)]) {
        guard !Task.isCancelled else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        plot.sublayers = nil
        let crop = WelcomeTraces.crop
        for (traces, image) in sheets {
            // The traces are measured up from the bottom of the flipped view.
            let band = CALayer()
            band.anchorPoint = .zero
            band.bounds = CGRect(origin: .zero, size: crop.size)
            band.position = CGPoint(x: crop.minX, y: WelcomeTraces.size.height - crop.minY)
            band.setAffineTransform(CGAffineTransform(scaleX: 1, y: -1))
            band.contents = image
            plot.addSublayer(band)

            // A closed orbit has no pause or change of direction at the loop boundary.
            let dx: CGFloat = traces.front ? 30 : 48
            let dy: CGFloat = traces.front ? 21 : 28
            let drift = CAKeyframeAnimation(keyPath: "position")
            drift.isAdditive = true
            drift.path = CGPath(ellipseIn: CGRect(x: -dx, y: -dy, width: dx * 2, height: dy * 2),
                                transform: nil)
            drift.calculationMode = .paced
            drift.timeOffset = traces.front ? 0 : 14
            drift.duration = traces.front ? 25 : 33
            drift.repeatCount = .infinity
            drift.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
            band.add(drift, forKey: "sweep")
        }
        CATransaction.commit()
    }

    // A fixed reference grid fades away before it reaches the wordmark.
    override func draw(_ dirtyRect: NSRect) {
        guard let dark, let c = NSGraphicsContext.current?.cgContext else { return }
        c.setFillColor(dark ? CGColor(red: 0.67, green: 0.84, blue: 0.86, alpha: 1)
                            : CGColor(red: 0.04, green: 0.32, blue: 0.34, alpha: 1))
        let columns = Int(bounds.width / 48), rows = Int(bounds.height / 48)
        for i in -columns...columns {
            for j in -rows...rows {
                let dx = CGFloat(i * 24), dy = CGFloat(j * 24)
                let distance = hypot(dx / 238, dy / 125)
                guard distance > 0.9 else { continue }
                let mark = i % 6 == 0 && j % 6 == 0
                c.setAlpha(min(1, (distance - 0.9) * 0.75) * (mark ? 0.34 : 0.18))
                let x = floor(bounds.midX + dx), y = floor(bounds.midY + dy)
                c.fill(CGRect(x: x - (mark ? 3 : 0), y: y, width: mark ? 7 : 1, height: 1))
                if mark { c.fill(CGRect(x: x, y: y - 3, width: 1, height: 7)) }
            }
        }
    }
}
