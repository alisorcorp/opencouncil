import SwiftUI

/// Two overlapping layers of traces rise from the bottom of a 1200 × 900 plot.
/// The ends extend past the crop so a sweep never exposes a seam.
struct WelcomeTraces {
    static let size = CGSize(width: 1200, height: 900)
    static let crop = CGRect(x: -72, y: -72, width: 1344, height: 640)
    let dark: Bool
    let front: Bool

    // Vary the two control polygons at different rates. The strands bunch up
    // where a sheet turns edge-on and fan out again on its other side.
    private func trace(_ t: CGFloat) -> CGPath {
        let r = t * t
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: Self.size.width - x, y: y)
        }
        let path = CGMutablePath()
        if front {
            path.move(to: p(-100, 108 + 219*t))
            path.addCurve(to: p(465 - 117*t, 252 - 130*r),
                          control1: p(115 - 110*t, 60 + 350*t), control2: p(230 + 55*t, 306 - 251*t))
            path.addCurve(to: p(1300, 95 + 235*t),
                          control1: p(719 - 289*t, 192 - 249*r + 251*t), control2: p(905 + 135*t, -52 + 126*t))
        } else {
            path.move(to: p(-100, 190 - 125*t))
            path.addCurve(to: p(385 + 126*t, 150 + 8*t),
                          control1: p(120, 30 + 380*t), control2: p(180 + 74*t, -15 + 130*t))
            path.addCurve(to: p(1300, 66 - 148*t),
                          control1: p(704 + 98*t, 414 - 185*t), control2: p(923 + 40*t, 35 + 280*t))
        }
        return path
    }

    private func ink(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
        CGColor(red: CGFloat(hex >> 16) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: alpha)
    }

    /// Rasterize once per appearance, independent of window size and display scale.
    func image() -> CGImage? {
        let crop = Self.crop
        let scale = 1.25
        let space = CGColorSpaceCreateDeviceRGB()
        guard let c = CGContext(data: nil, width: Int(crop.width * scale), height: Int(crop.height * scale),
                                bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.scaleBy(x: scale, y: -scale)
        c.translateBy(x: -crop.minX, y: -crop.maxY)
        if !front {
            func light(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ rgb: Int, _ alpha: CGFloat) {
                let center = CGPoint(x: Self.size.width - x, y: y)
                let colors = [ink(rgb, alpha), ink(rgb, 0)] as CFArray
                guard let gradient = CGGradient(colorsSpace: space, colors: colors, locations: nil) else { return }
                c.drawRadialGradient(gradient, startCenter: center, startRadius: 0,
                                     endCenter: center, endRadius: radius, options: [])
            }
            light(265, 182, 375, 0x22CCB8, dark ? 0.12 : 0.08)
            light(930, 65, 400, 0x18699B, dark ? 0.13 : 0.08)
        }
        let count = front ? 21 : 11
        let color = front ? (dark ? 0x59E4D2 : 0x00786F) : (dark ? 0x5CBCD8 : 0x08769F)
        c.setLineWidth(front ? 1.05 : 0.95)
        for i in 0...count {
            let t = CGFloat(i) / CGFloat(count)
            let strength = (front ? 0.35 : 0.18) * (0.33 + 0.67 * pow(1 - t, 1.4))
            c.setStrokeColor(ink(color, dark ? strength : strength * 0.78))
            c.addPath(trace(t))
            c.strokePath()
        }
        if front { drawScale(in: c) }
        return c.makeImage()
    }

    private func drawScale(in c: CGContext) {
        let ruler = trace(-0.175)
        let tint = dark ? 0x98D8D8 : 0x196B6D
        c.setStrokeColor(ink(0xE5B900, 0.64))
        c.addPath(trace(-0.054))
        c.strokePath()
        c.setLineCap(.round)
        c.setLineDash(phase: 0, lengths: [0.12, 8])
        c.setLineWidth(1.1)
        c.setStrokeColor(ink(tint, 0.48))
        c.addPath(ruler)
        c.strokePath()
        c.setLineWidth(0.85)
        for fraction: CGFloat in [0.22, 0.49, 0.69] {
            let point = Path(ruler).trimmedPath(from: 0, to: fraction).cgPath.currentPoint
            c.setStrokeColor(ink(tint, 0.33))
            c.setLineDash(phase: 0, lengths: [2, 4])
            c.move(to: CGPoint(x: point.x, y: Self.crop.minY))
            c.addLine(to: CGPoint(x: point.x, y: point.y + 44))
            c.strokePath()
            c.setLineDash(phase: 0, lengths: [])
            c.setStrokeColor(ink(tint, 0.85))
            c.setFillColor(ink(dark ? 0x0F181B : 0xF4FCFC))
            c.addEllipse(in: CGRect(x: point.x - 3.3, y: point.y - 3.3, width: 6.6, height: 6.6))
            c.drawPath(using: .fillStroke)
            c.setFillColor(ink(tint, 0.65))
            for i in 0..<5 {
                let width: CGFloat = i == 0 ? 7 : 2
                c.fill(CGRect(x: point.x - width / 2, y: point.y + 44 + CGFloat(i * 4), width: width, height: 1))
            }
        }
    }
}
