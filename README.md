# Glimpse

A native macOS menu-bar app for screenshots and screen recordings, with an editor that opens as soon as the capture is done.

- Capture an area, a window or a whole screen.
- Annotate with arrows, rectangles, ellipses, lines, highlights and spotlights.
- Record an area, a window or a screen, then add zooms into parts of the video and timed annotations.
- Copy the result to the clipboard or save it (PNG for screenshots, MP4 for recordings).
- See how long you have been recording next to the menu-bar icon, and stop from there.
- Reopen recent captures from **Recent** in the menu; they are kept in `~/Library/Caches/Glimpse`.
- Opens at login; turn it off with **Open at Login** in the menu.

If the menu bar is full, macOS hides the Glimpse icon behind the notch, and it also adds its purple recording indicator while you record. ⌘-drag the Glimpse icon next to the clock so other items are hidden first.

Built with AppKit, ScreenCaptureKit and AVFoundation. No dependencies. Requires macOS 15 or later.

## Shortcuts

| Shortcut | Action |
|---|---|
| ⌘⇧1 / ⌘⇧2 / ⌘⇧3 | Screenshot an area / a window / a screen |
| ⌘⇧4 / ⌘⇧5 / ⌘⇧6 | Record an area / a window / a screen |
| Any record shortcut again | Stop recording |

macOS uses ⌘⇧3, ⌘⇧4 and ⌘⇧5 for its own screenshot shortcuts, and it gets them first. To give them to Glimpse, turn those off in System Settings → Keyboard → Keyboard Shortcuts → Screenshots. The Glimpse menu-bar menu works either way.

In the editors: A arrow, R rectangle, O ellipse, L line, H highlight, S spotlight, Z zoom region (recordings), V select and move. Shift constrains lines to 45° and boxes to squares. ⌘Z undo, ⌫ delete, ⌘C copy, ⌘S save, Esc close. Space plays and pauses a recording.

In the recording editor, new zooms and annotations start at the playhead and last 3 seconds. Drag their bars on the timeline to move them, drag a bar's edges to resize it. Tick **Preview result** to play the video with your edits applied.

## Build and install

```sh
./tools/make-signing-cert.sh   # once: creates a local code-signing certificate in your login keychain
./build.sh install             # builds build/Glimpse.app and copies it to /Applications
```

Glimpse needs the Screen Recording permission (System Settings → Privacy & Security → Screen & System Audio Recording). Reopen the app after granting it.

The signing certificate gives every build the same identity, so macOS keeps the permission across rebuilds. Without it, `build.sh` signs ad hoc and macOS asks again after each build.

`swift tools/make-icon.swift` regenerates `Resources/AppIcon.icns`.
