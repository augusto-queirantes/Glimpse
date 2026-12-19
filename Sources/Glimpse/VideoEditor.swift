import AppKit
import AVFoundation
import CoreImage

/// Opens right after a recording: add zooms and timed annotations, preview, then copy or save as MP4.
@MainActor
final class VideoEditor: NSObject, NSWindowDelegate {
    private let asset: AVURLAsset
    private let duration: Double
    private let full: CGRect
    private let player: AVPlayer
    private let window: EditorWindow
    private let canvas: AnnotationCanvas
    private let stage: VideoStage
    private let timeline = TimelineView()
    private var toolbar: AnnotationToolbar!
    private var playButton: NSButton!
    private var previewToggle: NSButton!
    private var copyButton: NSButton!
    private var saveButton: NSButton!
    private let timeLabel = NSTextField(labelWithString: "")
    private var timeObserver: Any?
    private var zooms: [ZoomSegment] = []
    private var time: Double = 0
    private let previewSpec = EditSpec()
    private var previewComposition: AVVideoComposition?
    var onClose: (() -> Void)?

    static func open(_ url: URL, pixelsPerPoint: CGFloat) async throws -> VideoEditor {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw CaptureError.notFound }
        let size = try await track.load(.naturalSize)
        return VideoEditor(asset: asset, duration: duration, size: size, pixelsPerPoint: pixelsPerPoint)
    }

    private init(asset: AVURLAsset, duration: Double, size: CGSize, pixelsPerPoint: CGFloat) {
        self.asset = asset
        self.duration = max(duration, 0.1)
        full = CGRect(origin: .zero, size: size)
        player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
        canvas = AnnotationCanvas(pixelSize: size)
        stage = VideoStage(player: player, canvas: canvas, videoSize: size)
        let extra: CGFloat = 44 + 110
        let contentSize = fittedContentSize(for: CGSize(width: size.width / pixelsPerPoint, height: size.height / pixelsPerPoint),
                                            extraHeight: extra, minWidth: 860)
        window = EditorWindow(contentRect: CGRect(origin: .zero, size: contentSize),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable],
                              backing: .buffered, defer: false)
        super.init()

        window.title = "Recording — \(Int(size.width)) × \(Int(size.height)), \(Self.format(duration))"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.minSize = NSSize(width: 860, height: 420)
        buildUI(pixelsPerPoint: pixelsPerPoint)
        wireUp()
        changed()
        Task { previewComposition = try? await Compositor.make(asset: asset, spec: previewSpec) }
    }

    // MARK: Layout

    private func buildUI(pixelsPerPoint: CGFloat) {
        copyButton = button("Copy", symbol: "doc.on.doc", self, #selector(copyVideo))
        saveButton = button("Save…", symbol: "square.and.arrow.down", self, #selector(saveVideo))
        previewToggle = NSButton(checkboxWithTitle: "Preview result", target: self, action: #selector(togglePreview))
        previewToggle.toolTip = "Play the video with zooms and annotations applied"
        toolbar = AnnotationToolbar(tools: [.select, .zoom, .arrow, .rectangle, .ellipse, .line, .highlight, .spotlight],
                                    canvas: canvas, pixelsPerPoint: pixelsPerPoint, trailing: [previewToggle, saveButton, copyButton])
        toolbar.select(.zoom)

        playButton = NSButton(image: NSImage(systemSymbolName: "play.fill", accessibilityDescription: "Play")!,
                              target: self, action: #selector(togglePlay))
        playButton.bezelStyle = .regularSquare
        playButton.isBordered = false
        timeLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        timeLabel.textColor = .secondaryLabelColor
        let hint = NSTextField(labelWithString: "Draw a zoom region or annotation on the video: it starts at the playhead. "
            + "Drag bars to move them, drag their edges to resize, ⌫ to delete.")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .tertiaryLabelColor
        hint.lineBreakMode = .byTruncatingTail
        hint.setContentCompressionResistancePriority(.init(1), for: .horizontal)

        let controls = NSStackView(views: [playButton, timeLabel, hint])
        controls.spacing = 10
        controls.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)

        let content = NSView()
        for v in [toolbar!, stage, controls, timeline] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: content.topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: 44),
            stage.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            stage.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stage.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            controls.topAnchor.constraint(equalTo: stage.bottomAnchor, constant: 6),
            controls.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            controls.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            controls.heightAnchor.constraint(equalToConstant: 24),
            timeline.topAnchor.constraint(equalTo: controls.bottomAnchor, constant: 2),
            timeline.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            timeline.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            timeline.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -8),
            timeline.heightAnchor.constraint(equalToConstant: 72),
        ])
        window.contentView = content
    }

    private func wireUp() {
        timeline.duration = duration
        canvas.isShapeVisible = { [unowned self] s in s.isVisible(at: time) }
        canvas.configureNewShape = { [unowned self] s in (s.startTime, s.endTime) = newRange() }
        canvas.onRegion = { [unowned self] r in
            let range = newRange()
            let z = ZoomSegment(rect: ZoomMath.fitAspect(r, in: full), startTime: range.0, endTime: range.1)
            zooms.append(z)
            timeline.selectedID = z.id
            changed()
        }
        canvas.onChange = { [unowned self] in changed() }

        timeline.onSeek = { [unowned self] t in
            player.pause()
            seek(to: t)
        }
        timeline.onSelect = { [unowned self] id in canvas.selectedID = canvas.shapes.contains { $0.id == id } ? id : nil }
        timeline.onItemChanged = { [unowned self] id, start, end in
            if let i = zooms.firstIndex(where: { $0.id == id }) {
                zooms[i].startTime = start
                zooms[i].endTime = end
            } else if let i = canvas.shapes.firstIndex(where: { $0.id == id }) {
                canvas.shapes[i].startTime = start
                canvas.shapes[i].endTime = end
            }
            changed()
        }
        timeline.onDelete = { [unowned self] id in
            zooms.removeAll { $0.id == id }
            canvas.shapes.removeAll { $0.id == id }
            changed()
        }

        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t.seconds) }
        }

        window.commandKeys = { [unowned self] e in
            switch e.charactersIgnoringModifiers {
            case "c": copyVideo(); return true
            case "s": saveVideo(); return true
            case "z": canvas.undo(); return true
            case "w": window.close(); return true
            default: return false
            }
        }
        window.plainKeys = { [unowned self] e in
            if e.keyCode == 49 { togglePlay(); return true } // space
            if e.keyCode == 53 { window.close(); return true }
            return toolbar.handleKey(e)
        }
    }

    func show() {
        NSApp.activate()
        window.center()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless() // macOS may refuse to activate Glimpse while another app is in use
        window.makeFirstResponder(canvas)
    }

    // MARK: State

    /// New items start at the playhead and last 3 seconds.
    private func newRange() -> (Double, Double) {
        let len = min(3, duration)
        let start = min(time, duration - len)
        return (start, start + len)
    }

    private func tick(_ t: Double) {
        time = t
        timeline.time = t
        timeLabel.stringValue = "\(Self.format(t)) / \(Self.format(duration))"
        let playing = player.timeControlStatus == .playing
        playButton.image = NSImage(systemSymbolName: playing ? "pause.fill" : "play.fill", accessibilityDescription: nil)
        canvas.guideRects = zooms.filter { t >= $0.startTime && t <= $0.endTime }.map(\.rect)
        canvas.needsDisplay = true
    }

    private func changed() {
        timeline.items = zooms.map { .init(id: $0.id, lane: 0, start: $0.startTime, end: $0.endTime,
                                           color: .systemBlue, label: "Zoom") }
            + canvas.shapes.map { .init(id: $0.id, lane: 1, start: $0.startTime, end: $0.endTime,
                                        color: NSColor(cgColor: $0.color) ?? .systemRed, label: Self.label($0.kind)) }
        previewSpec.update(shapes: canvas.shapes, zooms: zooms)
        tick(time)
        if previewToggle.state == .on, player.timeControlStatus != .playing { seek(to: time) } // re-render the frame
    }

    private func seek(to t: Double) {
        let time = CMTime(seconds: t, preferredTimescale: 600)
        player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        tick(t)
    }

    // MARK: Actions

    @objc private func togglePlay() {
        if player.timeControlStatus == .playing {
            player.pause()
        } else {
            if time >= duration - 0.05 { seek(to: 0) }
            player.play()
        }
    }

    @objc private func togglePreview() {
        let on = previewToggle.state == .on
        player.currentItem?.videoComposition = on ? previewComposition : nil
        canvas.isHidden = on
        seek(to: time)
    }

    @objc private func copyVideo() {
        let url = Storage.newFile("Recording", ext: "mp4")
        export(to: url) { [weak self] in
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.writeObjects([url as NSURL])
            self?.window.close()
        }
    }

    @objc private func saveVideo() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.nameFieldStringValue = "Recording \(Storage.timestamp()).mp4"
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            export(to: url) { [weak self] in self?.window.close() }
        }
    }

    private func export(to url: URL, then done: @escaping () -> Void) {
        player.pause()
        let spec = EditSpec()
        spec.update(shapes: canvas.shapes, zooms: zooms)
        setBusy(true)
        Task {
            defer { setBusy(false) }
            do {
                let composition = try await Compositor.make(asset: asset, spec: spec)
                guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
                    throw CaptureError.notFound
                }
                session.videoComposition = composition
                try? FileManager.default.removeItem(at: url)
                try await session.export(to: url, as: .mp4)
                done()
            } catch {
                showError(error, title: "Could not export the recording")
            }
        }
    }

    private func setBusy(_ busy: Bool) {
        copyButton.isEnabled = !busy
        saveButton.isEnabled = !busy
        copyButton.title = busy ? "Exporting…" : "Copy"
    }

    func windowWillClose(_ notification: Notification) {
        player.pause()
        if let o = timeObserver { player.removeTimeObserver(o) }
        onClose?()
    }

    private static func format(_ t: Double) -> String {
        let s = max(0, t)
        return String(format: "%d:%04.1f", Int(s) / 60, s.truncatingRemainder(dividingBy: 60))
    }

    private static func label(_ k: Shape.Kind) -> String {
        switch k {
        case .arrow: "Arrow"
        case .rectangle: "Rectangle"
        case .ellipse: "Ellipse"
        case .line: "Line"
        case .highlight: "Highlight"
        case .spotlight: "Spotlight"
        }
    }
}

// MARK: - Rendering

/// Shapes and zooms read by the compositor on its own threads.
final class EditSpec: @unchecked Sendable {
    private let lock = NSLock()
    private var shapes: [Shape] = []
    private var zooms: [ZoomSegment] = []
    private var overlayKey: [UUID] = []
    private var overlay: CIImage?

    func update(shapes: [Shape], zooms: [ZoomSegment]) {
        lock.withLock {
            self.shapes = shapes
            self.zooms = zooms
            overlayKey = []
            overlay = nil
        }
    }

    func frame(_ source: CIImage, at t: Double) -> CIImage {
        let extent = source.extent
        let (active, zooms) = lock.withLock { (shapes.filter { $0.isVisible(at: t) }, self.zooms) }
        var img = source
        if !active.isEmpty, let o = overlay(for: active, size: extent.size) {
            img = o.composited(over: img)
        }
        let z = ZoomMath.rect(at: t, zooms: zooms, full: extent)
        if z != extent {
            let s = extent.width / z.width
            img = img.cropped(to: z)
                .transformed(by: CGAffineTransform(translationX: -z.minX, y: -z.minY).concatenating(.init(scaleX: s, y: s)))
                .cropped(to: extent)
        }
        return img
    }

    /// Annotations change rarely, so one rendered overlay is reused across frames.
    private func overlay(for shapes: [Shape], size: CGSize) -> CIImage? {
        let key = shapes.map(\.id)
        if let cached = lock.withLock({ overlayKey == key ? overlay : nil }) { return cached }
        guard let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        Renderer.draw(shapes, canvas: size, in: ctx)
        let image = ctx.makeImage().map { CIImage(cgImage: $0) }
        lock.withLock {
            overlayKey = key
            overlay = image
        }
        return image
    }
}

enum Compositor {
    static func make(asset: AVAsset, spec: EditSpec) async throws -> AVVideoComposition {
        try await AVVideoComposition.videoComposition(with: asset) { request in
            request.finish(with: spec.frame(request.sourceImage, at: request.compositionTime.seconds), context: nil)
        }
    }
}

// MARK: - Views

private final class PlayerView: NSView {
    init(player: AVPlayer) {
        super.init(frame: .zero)
        wantsLayer = true
        playerLayer.player = player
        playerLayer.videoGravity = .resizeAspect
    }

    required init?(coder: NSCoder) { fatalError() }
    override func makeBackingLayer() -> CALayer { AVPlayerLayer() }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

/// The video with the annotation canvas laid exactly over it.
final class VideoStage: NSView {
    private let playerView: NSView
    private let canvas: AnnotationCanvas
    private let videoSize: CGSize

    init(player: AVPlayer, canvas: AnnotationCanvas, videoSize: CGSize) {
        playerView = PlayerView(player: player)
        self.canvas = canvas
        self.videoSize = videoSize
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        addSubview(playerView)
        addSubview(canvas)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let r = AVMakeRect(aspectRatio: videoSize, insideRect: bounds.insetBy(dx: 8, dy: 8)).integral
        playerView.frame = r
        canvas.frame = r
    }
}

/// Playhead plus two lanes: zooms and annotations. Bars move and resize by dragging.
final class TimelineView: NSView {
    struct Item {
        let id: UUID
        var lane: Int
        var start: Double
        var end: Double
        var color: NSColor
        var label: String
    }

    var duration: Double = 1
    var time: Double = 0 { didSet { needsDisplay = true } }
    var items: [Item] = [] { didSet { needsDisplay = true } }
    var selectedID: UUID? { didSet { needsDisplay = true } }
    var onSeek: ((Double) -> Void)?
    var onSelect: ((UUID?) -> Void)?
    var onItemChanged: ((UUID, Double, Double) -> Void)?
    var onDelete: ((UUID) -> Void)?

    private enum Drag { case seek, move(UUID, grab: Double), start(UUID), end(UUID) }
    private var drag: Drag?
    private let inset: CGFloat = 12, rulerHeight: CGFloat = 14, laneHeight: CGFloat = 22
    private let minLength = 0.2

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private var trackWidth: CGFloat { max(bounds.width - inset * 2, 1) }
    private func x(_ t: Double) -> CGFloat { inset + CGFloat(t / duration) * trackWidth }
    private func t(_ x: CGFloat) -> Double { min(max(Double((x - inset) / trackWidth) * duration, 0), duration) }

    private func laneRect(_ lane: Int) -> CGRect {
        CGRect(x: inset, y: rulerHeight + 4 + CGFloat(lane) * (laneHeight + 4), width: trackWidth, height: laneHeight)
    }

    private func rect(_ item: Item) -> CGRect {
        let lane = laneRect(item.lane)
        return CGRect(x: x(item.start), y: lane.minY, width: max(x(item.end) - x(item.start), 6), height: laneHeight)
    }

    override func draw(_ dirtyRect: NSRect) {
        let tickAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 9),
                                                        .foregroundColor: NSColor.tertiaryLabelColor]
        let step = [1.0, 2, 5, 10, 30, 60].first { trackWidth / CGFloat(duration / $0) >= 40 } ?? 60
        NSColor.tertiaryLabelColor.setFill()
        for s in stride(from: 0, through: duration, by: step) {
            CGRect(x: x(s), y: rulerHeight - 4, width: 1, height: 4).fill()
            ("\(Int(s))s" as NSString).draw(at: CGPoint(x: x(s) + 2, y: 0), withAttributes: tickAttrs)
        }

        for (lane, name) in ["Zoom", "Annotations"].enumerated() {
            let r = laneRect(lane)
            NSColor.quaternaryLabelColor.setFill()
            NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5).fill()
            if !items.contains(where: { $0.lane == lane }) {
                (name as NSString).draw(at: CGPoint(x: r.minX + 8, y: r.minY + 4), withAttributes: tickAttrs)
            }
        }

        let labelAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10, weight: .medium),
                                                         .foregroundColor: NSColor.white]
        for item in items {
            let r = rect(item)
            let path = NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5)
            item.color.withAlphaComponent(0.75).setFill()
            path.fill()
            if item.id == selectedID {
                NSColor.labelColor.setStroke()
                path.lineWidth = 2
                path.stroke()
            }
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            (item.label as NSString).draw(at: CGPoint(x: r.minX + 6, y: r.minY + 4), withAttributes: labelAttrs)
            NSGraphicsContext.restoreGraphicsState()
        }

        let px = x(time)
        NSColor.systemRed.setFill()
        CGRect(x: px - 0.75, y: 0, width: 1.5, height: bounds.height).fill()
        NSBezierPath(ovalIn: CGRect(x: px - 5, y: 0, width: 10, height: 10)).fill()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        guard let item = items.last(where: { rect($0).insetBy(dx: -3, dy: 0).contains(p) }) else {
            selectedID = nil
            onSelect?(nil)
            drag = .seek
            onSeek?(t(p.x))
            return
        }
        selectedID = item.id
        onSelect?(item.id)
        let r = rect(item)
        if p.x - r.minX < 6 {
            drag = .start(item.id)
        } else if r.maxX - p.x < 6 {
            drag = .end(item.id)
        } else {
            drag = .move(item.id, grab: t(p.x) - item.start)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let at = t(convert(event.locationInWindow, from: nil).x)
        switch drag {
        case .seek:
            onSeek?(at)
        case .move(let id, let grab):
            guard let i = items.firstIndex(where: { $0.id == id }) else { return }
            let len = items[i].end - items[i].start
            let start = min(max(at - grab, 0), duration - len)
            update(i, start, start + len)
        case .start(let id):
            guard let i = items.firstIndex(where: { $0.id == id }) else { return }
            update(i, min(at, items[i].end - minLength), items[i].end)
        case .end(let id):
            guard let i = items.firstIndex(where: { $0.id == id }) else { return }
            update(i, items[i].start, max(at, items[i].start + minLength))
        case nil:
            break
        }
    }

    override func mouseUp(with event: NSEvent) { drag = nil }

    private func update(_ i: Int, _ start: Double, _ end: Double) {
        items[i].start = start
        items[i].end = end
        onItemChanged?(items[i].id, start, end)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 51 || event.keyCode == 117, let id = selectedID {
            selectedID = nil
            onDelete?(id)
        } else {
            super.keyDown(with: event)
        }
    }
}
