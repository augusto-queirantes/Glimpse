import AppKit
import Carbon
import ScreenCaptureKit

@MainActor
final class AppController: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var picker: Picker?
    private var recorder: Recorder?
    private var editors: [AnyObject] = []

    private struct Action {
        let title: String
        let key: String
        let keyCode: Int
        let mode: Picker.Mode
        let record: Bool
    }

    private let actions = [
        Action(title: "Capture Area", key: "1", keyCode: kVK_ANSI_1, mode: .area, record: false),
        Action(title: "Capture Window", key: "2", keyCode: kVK_ANSI_2, mode: .window, record: false),
        Action(title: "Capture Screen", key: "3", keyCode: kVK_ANSI_3, mode: .screen, record: false),
        Action(title: "Record Area", key: "4", keyCode: kVK_ANSI_4, mode: .area, record: true),
        Action(title: "Record Window", key: "5", keyCode: kVK_ANSI_5, mode: .window, record: true),
        Action(title: "Record Screen", key: "6", keyCode: kVK_ANSI_6, mode: .screen, record: true),
    ]

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        updateStatus()
        for (i, a) in actions.enumerated() {
            HotKeys.register(keyCode: a.keyCode, modifiers: controlKey | shiftKey) { [weak self] in
                Task { @MainActor in self?.run(i) }
            }
        }
        if !CGPreflightScreenCaptureAccess() { CGRequestScreenCaptureAccess() }
    }

    private func updateStatus() {
        let recording = recorder != nil
        let button = statusItem.button
        button?.image = NSImage(systemSymbolName: recording ? "record.circle.fill" : "camera.viewfinder",
                                accessibilityDescription: "Glimpse")
        button?.contentTintColor = recording ? .systemRed : nil

        let menu = NSMenu()
        if recording {
            let stop = menu.addItem(withTitle: "Stop Recording", action: #selector(stopRecording), keyEquivalent: "")
            stop.target = self
            menu.addItem(.separator())
        }
        for (i, a) in actions.enumerated() {
            if i == 3 { menu.addItem(.separator()) }
            let item = menu.addItem(withTitle: a.title, action: #selector(menuAction(_:)), keyEquivalent: a.key)
            item.keyEquivalentModifierMask = [.control, .shift]
            item.tag = i
            item.target = self
            item.isEnabled = !recording
        }
        menu.autoenablesItems = false
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Glimpse", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
    }

    @objc private func menuAction(_ sender: NSMenuItem) { run(sender.tag) }

    private func run(_ index: Int) {
        // Any recording hotkey stops a recording in progress.
        if recorder != nil {
            if actions[index].record { stopRecording() }
            return
        }
        guard picker == nil else { return }
        guard CGPreflightScreenCaptureAccess() else { askForPermission(); return }
        let action = actions[index]
        NSApp.activate()
        picker = Picker(mode: action.mode) { [weak self] selection in
            guard let self else { return }
            picker = nil
            guard let selection else { return }
            Task { await self.handle(selection, record: action.record) }
        }
        picker?.start()
    }

    private func handle(_ selection: Selection, record: Bool) async {
        do {
            if record {
                let r = Recorder()
                recorder = r
                r.onFinish = { [weak self] url in
                    guard let self else { return }
                    let scale = recorder?.scale ?? 2
                    recorder = nil
                    updateStatus()
                    if let url { openVideo(url, scale: scale) }
                }
                try await r.start(selection)
                updateStatus()
            } else {
                let (image, scale) = try await Capture.screenshot(selection)
                let editor = ImageEditor(image: image, pixelsPerPoint: scale)
                keep(editor) { editor.onClose = $0 }
                editor.show()
            }
        } catch {
            recorder = nil
            updateStatus()
            showError(error, title: record ? "Could not start recording" : "Could not take the screenshot")
        }
    }

    @objc private func stopRecording() { recorder?.stop() }

    /// macOS only reports a newly granted permission to a fresh process, hence the reopen.
    private func askForPermission() {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Glimpse needs Screen Recording permission"
        alert.informativeText = "Turn on Glimpse in System Settings → Privacy & Security → "
            + "Screen & System Audio Recording, then quit and reopen Glimpse."
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn,
              let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        else { return }
        NSWorkspace.shared.open(url)
    }

    private func openVideo(_ url: URL, scale: CGFloat) {
        Task {
            do {
                let editor = try await VideoEditor.open(url, pixelsPerPoint: scale)
                keep(editor) { editor.onClose = $0 }
                editor.show()
            } catch {
                showError(error, title: "Could not open the recording")
            }
        }
    }

    /// Holds an editor until its window closes.
    private func keep(_ editor: AnyObject, onClose: (@escaping () -> Void) -> Void) {
        editors.append(editor)
        onClose { [weak self, weak editor] in self?.editors.removeAll { $0 === editor } }
    }
}
