import AppKit
import ScreenCaptureKit

enum CaptureError: LocalizedError {
    case notFound
    var errorDescription: String? { "The window or display is no longer available." }
}

/// Where captures and recordings wait until they are saved or copied; also the Recent history.
enum Storage {
    static let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Glimpse", isDirectory: true)

    static func newFile(_ prefix: String, ext: String) -> URL {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appendingPathComponent("\(prefix) \(timestamp()).\(ext)")
    }

    /// Screenshots are kept too, so they show up in Recent.
    static func keep(_ image: CGImage) {
        let url = newFile("Screenshot", ext: "png")
        Task.detached(priority: .utility) {
            try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: url)
        }
    }

    /// Captures, newest first.
    static func recent(limit: Int) -> [URL] {
        let key = URLResourceKey.contentModificationDateKey
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [key],
                                                                  options: .skipsHiddenFiles)) ?? []
        let dated = files.map { ($0, (try? $0.resourceValues(forKeys: [key]).contentModificationDate) ?? .distantPast) }
        return dated.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }

    static func timestamp() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        return f.string(from: Date())
    }
}

enum Capture {
    struct Target {
        let filter: SCContentFilter
        let sourceRect: CGRect?
        let pointSize: CGSize
        let scale: CGFloat
    }

    static func target(for selection: Selection) async throws -> Target {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let ownApp = content.applications.filter { $0.processID == getpid() }

        func displayFilter(_ id: CGDirectDisplayID) throws -> SCContentFilter {
            guard let d = content.displays.first(where: { $0.displayID == id }) else { throw CaptureError.notFound }
            // Leaves out Glimpse's own windows: the overlay, the recording frame, editors.
            return SCContentFilter(display: d, excludingApplications: ownApp, exceptingWindows: [])
        }

        switch selection {
        case .window(let id):
            guard let w = content.windows.first(where: { $0.windowID == id }) else { throw CaptureError.notFound }
            let f = SCContentFilter(desktopIndependentWindow: w)
            return Target(filter: f, sourceRect: nil, pointSize: f.contentRect.size, scale: CGFloat(f.pointPixelScale))
        case .display(let id):
            let f = try displayFilter(id)
            return Target(filter: f, sourceRect: nil, pointSize: f.contentRect.size, scale: CGFloat(f.pointPixelScale))
        case .area(let id, let rect, _):
            let f = try displayFilter(id)
            return Target(filter: f, sourceRect: rect, pointSize: rect.size, scale: CGFloat(f.pointPixelScale))
        }
    }

    static func configuration(for t: Target, video: Bool) -> SCStreamConfiguration {
        let c = SCStreamConfiguration()
        var w = Int((t.pointSize.width * t.scale).rounded())
        var h = Int((t.pointSize.height * t.scale).rounded())
        if video { w -= w % 2; h -= h % 2 } // H.264 wants even dimensions
        c.width = max(w, 2)
        c.height = max(h, 2)
        if let r = t.sourceRect { c.sourceRect = r }
        c.captureResolution = .best
        c.showsCursor = video
        if video {
            c.minimumFrameInterval = CMTime(value: 1, timescale: 60)
            c.queueDepth = 6
        }
        return c
    }

    /// Returns the image and its pixels-per-point.
    static func screenshot(_ selection: Selection) async throws -> (CGImage, CGFloat) {
        let t = try await target(for: selection)
        let image = try await SCScreenshotManager.captureImage(contentFilter: t.filter,
                                                               configuration: configuration(for: t, video: false))
        return (image, t.scale)
    }
}

@MainActor
final class Recorder: NSObject, SCStreamDelegate, SCRecordingOutputDelegate {
    let url = Storage.newFile("Recording", ext: "mov")
    private(set) var scale: CGFloat = 2
    var onFinish: ((URL?) -> Void)?
    private var stream: SCStream?
    private var output: SCRecordingOutput?
    private var frame: NSWindow?
    private let frameSink = FrameSink()
    private let frameQueue = DispatchQueue(label: "glimpse.frames")

    func start(_ selection: Selection) async throws {
        let t = try await Capture.target(for: selection)
        scale = t.scale
        let stream = SCStream(filter: t.filter, configuration: Capture.configuration(for: t, video: true), delegate: self)
        let config = SCRecordingOutputConfiguration()
        config.outputURL = url
        config.outputFileType = .mov
        config.videoCodecType = .h264
        let output = SCRecordingOutput(configuration: config, delegate: self)
        try stream.addStreamOutput(frameSink, type: .screen, sampleHandlerQueue: frameQueue)
        try stream.addRecordingOutput(output)
        try await stream.startCapture()
        self.stream = stream
        self.output = output
        if case .area(_, _, let global) = selection { frame = Self.makeFrame(around: global) }
    }

    func stop() {
        frame?.orderOut(nil)
        Task {
            try? await stream?.stopCapture()
            // Normally the recording output reports first; this covers the case where it never does.
            try? await Task.sleep(for: .seconds(3))
            finish(FileManager.default.fileExists(atPath: url.path) ? url : nil)
        }
    }

    nonisolated func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        Task { @MainActor in self.finish(self.url) }
    }

    nonisolated func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        Task { @MainActor in self.finish(nil) }
    }

    /// Also called when the user stops sharing from the system menu bar: the file is still being written then,
    /// so wait for the recording output like a normal stop does.
    nonisolated func stream(_ stream: SCStream, didStopWithError error: Error) {
        Task { @MainActor in self.stop() }
    }

    private func finish(_ url: URL?) {
        frame?.orderOut(nil)
        guard let cb = onFinish else { return }
        onFinish = nil
        cb(url)
    }

    /// Red outline around the recorded area. Glimpse's windows are excluded from capture, so it never shows in the video.
    private static func makeFrame(around rect: CGRect) -> NSWindow {
        let w = NSWindow(contentRect: rect.insetBy(dx: -3, dy: -3), styleMask: .borderless, backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.ignoresMouseEvents = true
        w.hasShadow = false
        w.isReleasedWhenClosed = false
        w.level = .statusBar
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let v = NSView()
        v.wantsLayer = true
        v.layer?.borderColor = NSColor.systemRed.cgColor
        v.layer?.borderWidth = 2
        v.layer?.cornerRadius = 3
        w.contentView = v
        w.orderFrontRegardless()
        return w
    }
}

/// The recording output writes the file; the stream still wants a frame consumer.
private final class FrameSink: NSObject, SCStreamOutput {
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {}
}
