#!/bin/bash
# Run in a logged-in macOS desktop session. No settings or power changes.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d "${TMPDIR:-/tmp}/StayOnPopover.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/main.swift" <<'SWIFT'
import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.finishLaunching()
guard let screen = NSScreen.main else { fatalError("Requires a macOS desktop") }

let anchor = PopoverAnchor()
let popover = NSPopover()
popover.animates = false
popover.behavior = .transient
let host = NSViewController()
host.view = NSView(frame: NSRect(x: 0, y: 0, width: 380, height: 460))
popover.contentViewController = host

// A new presentation uses the icon's current location. During a presentation
// the only copy of its location is the screen rect captured at open time.
for offset: CGFloat in [-96, 96] {
    let x = screen.frame.midX.rounded() + offset
    let button = NSRect(x: x - 16, y: screen.frame.maxY - 28, width: 32, height: 22)
    popover.contentSize = NSSize(width: 380, height: 460)
    anchor.present(popover, at: button)
    precondition(anchor.isVisible && anchor.ignoresMouseEvents && !anchor.isKeyWindow)
    precondition(popover.isShown)
    let window = host.view.window!
    let top = window.frame.maxY
    precondition(abs(window.frame.midX - x) <= 1 && abs(top - button.minY) <= 2)

    // Settings, Advanced, collapse, Back. Check both real resizing and position.
    var previous = window.frame.height
    for height: CGFloat in [327, 511, 327, 460] {
        popover.contentSize = NSSize(width: 380, height: height)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
        let frame = window.frame
        precondition(frame.height != previous)
        precondition(abs(frame.midX - x) <= 1 && abs(frame.maxY - top) <= 1)
        previous = frame.height
    }
    popover.close()
    anchor.orderOut(nil)
    precondition(!popover.isShown && !anchor.isVisible)
}
print("Popover stayed anchored through two openings and eight resizes")
SWIFT
xcrun swiftc -swift-version 6 Source/PopoverAnchor.swift "$tmp/main.swift" -o "$tmp/test"
"$tmp/test"
