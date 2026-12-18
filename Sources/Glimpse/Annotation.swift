import CoreGraphics
import Foundation

enum Tool: CaseIterable {
    case select, arrow, rectangle, ellipse, line, highlight, spotlight, zoom

    var shapeKind: Shape.Kind? {
        switch self {
        case .arrow: .arrow
        case .rectangle: .rectangle
        case .ellipse: .ellipse
        case .line: .line
        case .highlight: .highlight
        case .spotlight: .spotlight
        case .select, .zoom: nil
        }
    }

    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .arrow: "arrow.up.right"
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .line: "line.diagonal"
        case .highlight: "highlighter"
        case .spotlight: "light.max"
        case .zoom: "plus.magnifyingglass"
        }
    }

    var key: String {
        switch self {
        case .select: "v"
        case .arrow: "a"
        case .rectangle: "r"
        case .ellipse: "o"
        case .line: "l"
        case .highlight: "h"
        case .spotlight: "s"
        case .zoom: "z"
        }
    }

    var name: String {
        switch self {
        case .select: "Select / move"
        case .arrow: "Arrow"
        case .rectangle: "Rectangle"
        case .ellipse: "Ellipse"
        case .line: "Line"
        case .highlight: "Highlight"
        case .spotlight: "Spotlight"
        case .zoom: "Zoom region"
        }
    }
}

/// A drawn annotation. Points are in image pixels, origin bottom-left.
struct Shape: Identifiable {
    enum Kind { case arrow, rectangle, ellipse, line, highlight, spotlight }

    let id = UUID()
    var kind: Kind
    var start: CGPoint
    var end: CGPoint
    var color: CGColor
    var width: CGFloat
    /// Visibility window, used by recordings.
    var startTime: Double = 0
    var endTime: Double = .infinity

    var rect: CGRect {
        CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
               width: abs(end.x - start.x), height: abs(end.y - start.y))
    }

    func isVisible(at t: Double) -> Bool { t >= startTime && t <= endTime }

    func hitTest(_ p: CGPoint, tolerance: CGFloat) -> Bool {
        switch kind {
        case .arrow, .line:
            return distance(from: p, toSegment: start, end) <= tolerance + width / 2
        default:
            return rect.insetBy(dx: -tolerance - width, dy: -tolerance - width).contains(p)
        }
    }

    mutating func offset(by d: CGPoint) {
        start = CGPoint(x: start.x + d.x, y: start.y + d.y)
        end = CGPoint(x: end.x + d.x, y: end.y + d.y)
    }
}

private func distance(from p: CGPoint, toSegment a: CGPoint, _ b: CGPoint) -> CGFloat {
    let dx = b.x - a.x, dy = b.y - a.y
    let len2 = dx * dx + dy * dy
    guard len2 > 0 else { return hypot(p.x - a.x, p.y - a.y) }
    let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
    return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
}

/// Draws shapes into a context whose user space is image pixels.
enum Renderer {
    static func draw(_ shapes: [Shape], canvas: CGSize, in ctx: CGContext) {
        let spots = shapes.filter { $0.kind == .spotlight }
        if !spots.isEmpty {
            ctx.saveGState()
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            ctx.setFillColor(CGColor(gray: 0, alpha: 0.55))
            ctx.fill(CGRect(origin: .zero, size: canvas))
            ctx.setBlendMode(.clear)
            for s in spots { ctx.addPath(roundedRect(s.rect, radius: 12)) }
            ctx.fillPath()
            ctx.endTransparencyLayer()
            ctx.restoreGState()
        }
        for s in shapes where s.kind != .spotlight { draw(s, in: ctx) }
    }

    private static func draw(_ s: Shape, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.setLineWidth(s.width)
        ctx.setStrokeColor(s.color)
        ctx.setFillColor(s.color)
        if s.kind != .highlight {
            ctx.setShadow(offset: CGSize(width: 0, height: -s.width * 0.25), blur: s.width * 0.8,
                          color: CGColor(gray: 0, alpha: 0.35))
        }
        switch s.kind {
        case .rectangle:
            ctx.addPath(roundedRect(s.rect, radius: s.width * 1.5))
            ctx.strokePath()
        case .ellipse:
            ctx.strokeEllipse(in: s.rect)
        case .line:
            ctx.move(to: s.start)
            ctx.addLine(to: s.end)
            ctx.strokePath()
        case .highlight:
            ctx.setFillColor(s.color.copy(alpha: 0.35) ?? s.color)
            ctx.fill(s.rect)
        case .arrow:
            ctx.addPath(arrowPath(from: s.start, to: s.end, width: s.width))
            ctx.fillPath()
        case .spotlight:
            break
        }
    }

    private static func roundedRect(_ r: CGRect, radius: CGFloat) -> CGPath {
        let rad = max(0, min(radius, min(r.width, r.height) / 2))
        return CGPath(roundedRect: r, cornerWidth: rad, cornerHeight: rad, transform: nil)
    }

    /// Tapered shaft plus head, as one filled polygon.
    private static func arrowPath(from a: CGPoint, to b: CGPoint, width w: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let dx = b.x - a.x, dy = b.y - a.y
        let len = hypot(dx, dy)
        guard len > 1 else { return path }
        let ux = dx / len, uy = dy / len
        let nx = -uy, ny = ux
        let headLen = min(len * 0.6, w * 4.5 + 6)
        let headHalf = headLen * 0.6
        let base = CGPoint(x: b.x - ux * headLen, y: b.y - uy * headLen)
        func side(_ o: CGPoint, _ n: CGFloat) -> CGPoint { CGPoint(x: o.x + nx * n, y: o.y + ny * n) }
        path.move(to: side(a, w * 0.2))
        path.addLine(to: side(base, w * 0.6))
        path.addLine(to: side(base, headHalf))
        path.addLine(to: b)
        path.addLine(to: side(base, -headHalf))
        path.addLine(to: side(base, -w * 0.6))
        path.addLine(to: side(a, -w * 0.2))
        path.closeSubpath()
        return path
    }

    /// Renders an image with its annotations at full pixel size.
    static func flatten(_ image: CGImage, shapes: [Shape]) -> CGImage? {
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let size = CGSize(width: image.width, height: image.height)
        ctx.draw(image, in: CGRect(origin: .zero, size: size))
        draw(shapes, canvas: size, in: ctx)
        return ctx.makeImage()
    }
}

/// A zoom into part of a recording. Rect in video pixels, origin bottom-left.
struct ZoomSegment: Identifiable {
    let id = UUID()
    var rect: CGRect
    var startTime: Double
    var endTime: Double
}

enum ZoomMath {
    static let ramp = 0.4

    /// The visible source rect at time t, easing in and out of each zoom.
    static func rect(at t: Double, zooms: [ZoomSegment], full: CGRect) -> CGRect {
        guard let z = zooms.first(where: { t >= $0.startTime && t <= $0.endTime }) else { return full }
        let r = min(ramp, (z.endTime - z.startTime) / 2)
        var p = r > 0 ? min(1, (t - z.startTime) / r, (z.endTime - t) / r) : 1
        p = p * p * (3 - 2 * p)
        func lerp(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * p }
        return CGRect(x: lerp(full.minX, z.rect.minX), y: lerp(full.minY, z.rect.minY),
                      width: lerp(full.width, z.rect.width), height: lerp(full.height, z.rect.height))
    }

    /// Grows r to the video's aspect ratio so zooming never distorts, kept inside full.
    static func fitAspect(_ r: CGRect, in full: CGRect) -> CGRect {
        let aspect = full.width / full.height
        var w = max(r.width, 40), h = max(r.height, 40)
        if w / h > aspect { h = w / aspect } else { w = h * aspect }
        w = min(w, full.width)
        h = min(h, full.height)
        let x = min(max(r.midX - w / 2, full.minX), full.maxX - w)
        let y = min(max(r.midY - h / 2, full.minY), full.maxY - h)
        return CGRect(x: x, y: y, width: w, height: h)
    }
}
