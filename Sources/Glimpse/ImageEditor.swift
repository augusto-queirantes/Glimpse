import AppKit
import UniformTypeIdentifiers

/// Opens right after a screenshot: annotate, then copy (⌘C) or save (⌘S).
@MainActor
final class ImageEditor: NSObject, NSWindowDelegate {
    private let image: CGImage
    private let window: EditorWindow
    private let canvas: AnnotationCanvas
    private var toolbar: AnnotationToolbar!
    var onClose: (() -> Void)?

    init(image: CGImage, pixelsPerPoint: CGFloat) {
        self.image = image
        let pixels = CGSize(width: image.width, height: image.height)
        canvas = AnnotationCanvas(pixelSize: pixels, background: image)
        let toolbarHeight: CGFloat = 44
        let size = fittedContentSize(for: CGSize(width: pixels.width / pixelsPerPoint, height: pixels.height / pixelsPerPoint),
                                     extraHeight: toolbarHeight)
        window = EditorWindow(contentRect: CGRect(origin: .zero, size: size),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable],
                              backing: .buffered, defer: false)
        super.init()

        window.title = "Screenshot — \(image.width) × \(image.height)"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.minSize = NSSize(width: 600, height: 300)

        let copyButton = button("Copy", symbol: "doc.on.doc", self, #selector(copyImage))
        copyButton.keyEquivalent = "\r"
        let saveButton = button("Save…", symbol: "square.and.arrow.down", self, #selector(save))
        toolbar = AnnotationToolbar(tools: [.select, .arrow, .rectangle, .ellipse, .line, .highlight, .spotlight],
                                    canvas: canvas, pixelsPerPoint: pixelsPerPoint, trailing: [saveButton, copyButton])

        let content = NSView()
        for v in [toolbar!, canvas] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            toolbar.topAnchor.constraint(equalTo: content.topAnchor),
            toolbar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: toolbarHeight),
            canvas.topAnchor.constraint(equalTo: toolbar.bottomAnchor),
            canvas.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            canvas.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        window.contentView = content

        window.commandKeys = { [unowned self] e in
            switch e.charactersIgnoringModifiers {
            case "c": copyImage(); return true
            case "s": save(); return true
            case "z": canvas.undo(); return true
            case "w": window.close(); return true
            default: return false
            }
        }
        window.plainKeys = { [unowned self] e in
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

    private func pngData() -> Data? {
        guard let flat = Renderer.flatten(image, shapes: canvas.shapes) else { return nil }
        return NSBitmapImageRep(cgImage: flat).representation(using: .png, properties: [:])
    }

    @objc private func copyImage() {
        guard let png = pngData() else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(png, forType: .png)
        window.close()
    }

    @objc private func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Screenshot \(Storage.timestamp()).png"
        panel.directoryURL = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .OK, let url = panel.url, let png = pngData() else { return }
            do {
                try png.write(to: url)
                window.close()
            } catch {
                showError(error, title: "Could not save the screenshot")
            }
        }
    }

    func windowWillClose(_ notification: Notification) { onClose?() }
}
