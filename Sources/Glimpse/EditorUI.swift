import AppKit

/// Routes shortcuts that no view handled to the editor.
final class EditorWindow: NSWindow {
    var commandKeys: ((NSEvent) -> Bool)?
    var plainKeys: ((NSEvent) -> Bool)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.contains(.command), commandKeys?(event) == true { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if plainKeys?(event) != true { super.keyDown(with: event) }
    }
}

/// Tool picker, colors and line widths, bound to a canvas.
final class AnnotationToolbar: NSStackView {
    private let canvas: AnnotationCanvas
    private let tools: [Tool]
    private let toolControl: NSSegmentedControl
    private let pixelsPerPoint: CGFloat
    private static let colors: [NSColor] = [.systemRed, .systemOrange, .systemYellow, .systemGreen,
                                            .systemBlue, .systemPurple, .black, .white]
    private static let widths: [(String, CGFloat)] = [("S", 2), ("M", 4), ("L", 7)]

    init(tools: [Tool], canvas: AnnotationCanvas, pixelsPerPoint: CGFloat, trailing: [NSView]) {
        self.canvas = canvas
        self.tools = tools
        self.pixelsPerPoint = pixelsPerPoint
        toolControl = NSSegmentedControl()
        super.init(frame: .zero)
        orientation = .horizontal
        spacing = 12
        edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)

        toolControl.segmentCount = tools.count
        toolControl.trackingMode = .selectOne
        for (i, tool) in tools.enumerated() {
            if let img = NSImage(systemSymbolName: tool.symbol, accessibilityDescription: tool.name) {
                toolControl.setImage(img, forSegment: i)
            } else {
                toolControl.setLabel(tool.name, forSegment: i)
            }
            toolControl.setToolTip("\(tool.name) (\(tool.key.uppercased()))", forSegment: i)
        }
        toolControl.target = self
        toolControl.action = #selector(toolChanged)

        let colorControl = NSSegmentedControl()
        colorControl.segmentCount = Self.colors.count
        colorControl.trackingMode = .selectOne
        for (i, c) in Self.colors.enumerated() { colorControl.setImage(Self.swatch(c), forSegment: i) }
        colorControl.selectedSegment = 0
        colorControl.target = self
        colorControl.action = #selector(colorChanged(_:))

        let widthControl = NSSegmentedControl(labels: Self.widths.map(\.0), trackingMode: .selectOne,
                                              target: self, action: #selector(widthChanged(_:)))
        widthControl.selectedSegment = 1
        widthControl.setToolTip("Line width", forSegment: 0)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        for v in [toolControl, colorControl, widthControl, spacer] + trailing { addArrangedSubview(v) }

        canvas.color = Self.colors[0].cgColor
        canvas.lineWidth = Self.widths[1].1 * pixelsPerPoint
        select(tools.contains(.arrow) ? .arrow : tools[0])
    }

    required init?(coder: NSCoder) { fatalError() }

    func select(_ tool: Tool) {
        guard let i = tools.firstIndex(of: tool) else { return }
        toolControl.selectedSegment = i
        canvas.tool = tool
    }

    /// Single-letter tool shortcuts.
    func handleKey(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
              let ch = event.charactersIgnoringModifiers?.lowercased(),
              let tool = tools.first(where: { $0.key == ch }) else { return false }
        select(tool)
        return true
    }

    @objc private func toolChanged() { canvas.tool = tools[toolControl.selectedSegment] }

    @objc private func colorChanged(_ sender: NSSegmentedControl) {
        canvas.color = Self.colors[sender.selectedSegment].usingColorSpace(.sRGB)?.cgColor
            ?? Self.colors[sender.selectedSegment].cgColor
    }

    @objc private func widthChanged(_ sender: NSSegmentedControl) {
        canvas.lineWidth = Self.widths[sender.selectedSegment].1 * pixelsPerPoint
    }

    private static func swatch(_ c: NSColor) -> NSImage {
        NSImage(size: NSSize(width: 14, height: 14), flipped: false) { r in
            let path = NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1))
            c.setFill()
            path.fill()
            NSColor.gray.withAlphaComponent(0.5).setStroke()
            path.lineWidth = 1
            path.stroke()
            return true
        }
    }
}

func button(_ title: String, symbol: String, _ target: AnyObject, _ action: Selector) -> NSButton {
    let b = NSButton(title: title, target: target, action: action)
    b.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
    b.imagePosition = .imageLeading
    b.bezelStyle = .rounded
    return b
}

@MainActor
func showError(_ error: Error, title: String = "Something went wrong") {
    let alert = NSAlert()
    alert.messageText = title
    alert.informativeText = error.localizedDescription
    alert.runModal()
}

/// Window size that shows content at its point size, but fits the screen.
@MainActor
func fittedContentSize(for points: CGSize, extraHeight: CGFloat, minWidth: CGFloat = 720) -> CGSize {
    let visible = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame.size
    let maxW = visible.width * 0.85, maxH = visible.height * 0.85 - extraHeight
    let s = min(1, maxW / points.width, maxH / points.height)
    return CGSize(width: max(points.width * s, minWidth), height: max(points.height * s, 200) + extraHeight)
}
