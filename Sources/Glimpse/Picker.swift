import AppKit

enum Selection {
    /// rect: display-local points, top-left origin (what ScreenCaptureKit wants). global: Cocoa screen coordinates.
    case area(display: CGDirectDisplayID, rect: CGRect, global: CGRect)
    case window(CGWindowID)
    case display(CGDirectDisplayID)
}

extension NSScreen {
    var displayID: CGDirectDisplayID {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
    }
}

/// Full-screen overlays on every display to pick an area, a window or a screen.
@MainActor
final class Picker {
    enum Mode { case area, window, screen }

    let mode: Mode
    private let completion: (Selection?) -> Void
    private var overlays: [NSWindow] = []
    private var candidates: [(id: CGWindowID, frame: CGRect)] = []
    private var hoverWindowID: CGWindowID?
    private var hoverScreen: NSScreen?
    private var done = false
    /// Hovered window or screen, in Cocoa global coordinates.
    private(set) var hoverRect: CGRect?

    init(mode: Mode, completion: @escaping (Selection?) -> Void) {
        self.mode = mode
        self.completion = completion
    }

    func start() {
        if mode == .window { loadWindows() }
        for screen in NSScreen.screens {
            let w = OverlayWindow(screen: screen)
            w.contentView = OverlayView(picker: self, screen: screen)
            overlays.append(w)
            w.orderFrontRegardless()
        }
        let mouse = NSEvent.mouseLocation
        let key = overlays.first { $0.frame.contains(mouse) } ?? overlays.first
        key?.makeKey()
        key?.makeFirstResponder(key?.contentView)
        updateHover(at: mouse)
        NSCursor.crosshair.set()
    }

    /// Front-to-back list of normal app windows that are on screen.
    private func loadWindows() {
        let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        candidates = info.compactMap { d in
            guard (d[kCGWindowLayer as String] as? Int) == 0,
                  (d[kCGWindowOwnerPID as String] as? pid_t) != getpid(),
                  (d[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let id = d[kCGWindowNumber as String] as? CGWindowID,
                  let bounds = d[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: bounds),
                  r.width > 40, r.height > 40 else { return nil }
            return (id, CGRect(x: r.minX, y: primaryHeight - r.maxY, width: r.width, height: r.height))
        }
    }

    func updateHover(at p: CGPoint) {
        switch mode {
        case .area:
            return
        case .window:
            let c = candidates.first { $0.frame.contains(p) }
            hoverWindowID = c?.id
            hoverRect = c?.frame
        case .screen:
            hoverScreen = NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) }
            hoverRect = hoverScreen?.frame
        }
        overlays.forEach { $0.contentView?.needsDisplay = true }
    }

    func click(at p: CGPoint) {
        updateHover(at: p)
        switch mode {
        case .window: if let id = hoverWindowID { finish(.window(id)) }
        case .screen: if let s = hoverScreen { finish(.display(s.displayID)) }
        case .area: break
        }
    }

    func selectArea(_ global: CGRect, on screen: NSScreen) {
        let local = CGRect(x: global.minX - screen.frame.minX, y: screen.frame.maxY - global.maxY,
                           width: global.width, height: global.height)
        finish(.area(display: screen.displayID, rect: local, global: global))
    }

    func cancel() { finish(nil) }

    private func finish(_ selection: Selection?) {
        guard !done else { return }
        done = true
        overlays.forEach { $0.orderOut(nil) }
        overlays = []
        NSCursor.arrow.set()
        completion(selection)
    }
}

private final class OverlayWindow: NSWindow {
    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
        level = .screenSaver
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    }

    override var canBecomeKey: Bool { true }
}

private final class OverlayView: NSView {
    unowned let picker: Picker
    let screen: NSScreen
    private var dragStart: CGPoint?
    private var dragRect: CGRect?
    private var mouse: CGPoint?

    init(picker: Picker, screen: NSScreen) {
        self.picker = picker
        self.screen = screen
        super.init(frame: CGRect(origin: .zero, size: screen.frame.size))
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect, .cursorUpdate],
                                       owner: self))
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }

    override func mouseMoved(with event: NSEvent) {
        NSCursor.crosshair.set()
        mouse = convert(event.locationInWindow, from: nil)
        picker.updateHover(at: NSEvent.mouseLocation)
        if picker.mode == .area { needsDisplay = true }
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if picker.mode == .area { dragStart = p } else { picker.click(at: NSEvent.mouseLocation) }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let s = dragStart else { return }
        let p = convert(event.locationInWindow, from: nil)
        let r = CGRect(x: min(s.x, p.x), y: min(s.y, p.y), width: abs(p.x - s.x), height: abs(p.y - s.y))
        dragRect = r.intersection(bounds)
        mouse = p
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        defer { dragStart = nil }
        guard let r = dragRect, r.width >= 4, r.height >= 4 else { dragRect = nil; needsDisplay = true; return }
        picker.selectArea(r.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY).integral, on: screen)
    }

    override func rightMouseDown(with event: NSEvent) { picker.cancel() }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { picker.cancel() } else { super.keyDown(with: event) }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.3).setFill()
        bounds.fill()

        if picker.mode == .area {
            if let r = dragRect {
                cutOut(r, border: .white, width: 1)
                drawSizeLabel(for: r)
            } else if let m = mouse {
                NSColor.white.withAlphaComponent(0.6).setFill()
                CGRect(x: m.x, y: 0, width: 1, height: bounds.height).fill()
                CGRect(x: 0, y: m.y, width: bounds.width, height: 1).fill()
            }
        } else if let g = picker.hoverRect {
            let r = g.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY).intersection(bounds)
            guard !r.isNull, !r.isEmpty else { return }
            cutOut(r, border: .controlAccentColor, width: 3)
            NSColor.controlAccentColor.withAlphaComponent(0.15).setFill()
            r.fill(using: .sourceOver)
        }
    }

    private func cutOut(_ r: CGRect, border: NSColor, width: CGFloat) {
        NSColor.clear.setFill()
        r.fill(using: .copy)
        border.setStroke()
        let path = NSBezierPath(rect: r.insetBy(dx: width / 2, dy: width / 2))
        path.lineWidth = width
        path.stroke()
    }

    private func drawSizeLabel(for r: CGRect) {
        let scale = screen.backingScaleFactor
        let text = "\(Int(r.width * scale)) × \(Int(r.height * scale))" as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let size = text.size(withAttributes: attrs)
        var box = CGRect(x: r.maxX - size.width - 12, y: r.minY - size.height - 10,
                         width: size.width + 12, height: size.height + 6)
        if box.minY < 0 { box.origin.y = r.minY + 4 }
        if box.minX < 0 { box.origin.x = r.minX }
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
        text.draw(at: CGPoint(x: box.minX + 6, y: box.minY + 3), withAttributes: attrs)
    }
}
