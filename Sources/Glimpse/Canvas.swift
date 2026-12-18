import AppKit

/// Draws an image (or nothing, over a video) with its annotations, and lets you draw, select and move shapes.
final class AnnotationCanvas: NSView {
    let pixelSize: CGSize
    var background: CGImage?
    var shapes: [Shape] = [] { didSet { needsDisplay = true } }
    var tool: Tool = .arrow {
        didSet {
            if tool != .select { selectedID = nil }
            window?.invalidateCursorRects(for: self)
        }
    }
    var color: CGColor = NSColor.systemRed.cgColor
    var lineWidth: CGFloat = 8
    var selectedID: UUID? { didSet { needsDisplay = true } }
    /// Dashed guides, such as zoom regions.
    var guideRects: [CGRect] = [] { didSet { needsDisplay = true } }

    var isShapeVisible: (Shape) -> Bool = { _ in true }
    var configureNewShape: ((inout Shape) -> Void)?
    var onRegion: ((CGRect) -> Void)?
    var onChange: (() -> Void)?

    private var history: [[Shape]] = []
    private var draft: Shape?
    private var regionStart: CGPoint?
    private var regionDraft: CGRect?
    private var lastPoint: CGPoint = .zero
    private var moved = false

    init(pixelSize: CGSize, background: CGImage? = nil) {
        self.pixelSize = pixelSize
        self.background = background
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var imageRect: CGRect {
        let s = min(bounds.width / pixelSize.width, bounds.height / pixelSize.height)
        let w = pixelSize.width * s, h = pixelSize.height * s
        return CGRect(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2, width: w, height: h)
    }

    private var scale: CGFloat { max(imageRect.width / pixelSize.width, 0.0001) }

    private func toPixel(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        let r = imageRect
        return CGPoint(x: min(max((p.x - r.minX) / scale, 0), pixelSize.width),
                       y: min(max((p.y - r.minY) / scale, 0), pixelSize.height))
    }

    override func resetCursorRects() {
        addCursorRect(imageRect, cursor: tool == .select ? .openHand : .crosshair)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let r = imageRect
        let full = CGRect(origin: .zero, size: pixelSize)
        ctx.saveGState()
        ctx.translateBy(x: r.minX, y: r.minY)
        ctx.scaleBy(x: scale, y: scale)
        ctx.clip(to: full)
        if let bg = background {
            ctx.interpolationQuality = .high
            ctx.draw(bg, in: full)
        }

        var visible = shapes.filter(isShapeVisible)
        if let d = draft { visible.append(d) }
        Renderer.draw(visible, canvas: pixelSize, in: ctx)

        let px = 1 / scale
        var guides = guideRects
        if let d = regionDraft { guides.append(d) }
        for g in guides { dashed(g, in: ctx, px: px, color: .white) }

        if let id = selectedID, let s = shapes.first(where: { $0.id == id }), isShapeVisible(s) {
            let pad = s.width + 4 * px
            dashed(s.rect.insetBy(dx: -pad, dy: -pad), in: ctx, px: px, color: NSColor.controlAccentColor.cgColor)
        }
        ctx.restoreGState()
    }

    private func dashed(_ r: CGRect, in ctx: CGContext, px: CGFloat, color: CGColor) {
        ctx.saveGState()
        ctx.setLineWidth(2 * px)
        ctx.setStrokeColor(CGColor(gray: 0, alpha: 0.6))
        ctx.stroke(r)
        ctx.setStrokeColor(color)
        ctx.setLineDash(phase: 0, lengths: [6 * px, 4 * px])
        ctx.stroke(r)
        ctx.restoreGState()
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = toPixel(event)
        lastPoint = p
        switch tool {
        case .select:
            selectedID = shapes.last { isShapeVisible($0) && $0.hitTest(p, tolerance: 6 / scale) }?.id
            if selectedID != nil { history.append(shapes); moved = false }
        case .zoom:
            regionStart = p
        default:
            guard let kind = tool.shapeKind else { return }
            var s = Shape(kind: kind, start: p, end: p, color: color, width: lineWidth)
            configureNewShape?(&s)
            draft = s
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = toPixel(event)
        defer { lastPoint = p }
        if tool == .select, let id = selectedID, let i = shapes.firstIndex(where: { $0.id == id }) {
            shapes[i].offset(by: CGPoint(x: p.x - lastPoint.x, y: p.y - lastPoint.y))
            moved = true
        } else if let s = regionStart {
            regionDraft = CGRect(x: min(s.x, p.x), y: min(s.y, p.y), width: abs(p.x - s.x), height: abs(p.y - s.y))
            needsDisplay = true
        } else if var d = draft {
            d.end = event.modifierFlags.contains(.shift) ? constrained(d.kind, from: d.start, to: p) : p
            draft = d
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        if tool == .select, selectedID != nil {
            if moved { onChange?() } else { history.removeLast() }
        }
        if let r = regionDraft, r.width > 8, r.height > 8 { onRegion?(r) }
        regionStart = nil
        regionDraft = nil
        if let d = draft {
            draft = nil
            if hypot(d.end.x - d.start.x, d.end.y - d.start.y) > 4 / scale {
                history.append(shapes)
                shapes.append(d)
                onChange?()
            }
        }
        needsDisplay = true
    }

    /// Shift: 45° steps for lines, squares and circles for boxes.
    private func constrained(_ kind: Shape.Kind, from a: CGPoint, to b: CGPoint) -> CGPoint {
        let dx = b.x - a.x, dy = b.y - a.y
        switch kind {
        case .arrow, .line:
            let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4)
            let len = hypot(dx, dy)
            return CGPoint(x: a.x + cos(angle) * len, y: a.y + sin(angle) * len)
        default:
            let side = max(abs(dx), abs(dy))
            return CGPoint(x: a.x + (dx < 0 ? -side : side), y: a.y + (dy < 0 ? -side : side))
        }
    }

    // MARK: Editing

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 51 || event.keyCode == 117, selectedID != nil {
            deleteSelected()
        } else {
            super.keyDown(with: event)
        }
    }

    func deleteSelected() {
        guard let id = selectedID else { return }
        history.append(shapes)
        shapes.removeAll { $0.id == id }
        selectedID = nil
        onChange?()
    }

    func undo() {
        guard let last = history.popLast() else { NSSound.beep(); return }
        shapes = last
        selectedID = nil
        onChange?()
    }
}
