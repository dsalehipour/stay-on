import AppKit
import SwiftUI

// Monochrome at menu-bar size. The sparkle, empty screen and pause bars distinguish states without color.
func menuIcon(_ state: LidState, updateAvailable: Bool) -> NSImage {
    let image = NSImage(size: NSSize(width:23,height:18),flipped:false) { _ in
        NSColor.black.set()
        let border = NSBezierPath(roundedRect:NSRect(x:3,y:3.75,width:17,height:12.2),xRadius:2.2,yRadius:2.2)
        border.lineWidth = 1.55
        border.stroke()
        NSBezierPath(roundedRect:NSRect(x:0.5,y:1.5,width:22,height:2.1),xRadius:1.05,yRadius:1.05).fill()
        switch state {
        case .awake:
            let star = NSBezierPath()
            star.move(to:CGPoint(x:11.5,y:14.5))
            star.curve(to:CGPoint(x:16,y:9.8),controlPoint1:CGPoint(x:12.5,y:11),controlPoint2:CGPoint(x:12.8,y:10.7))
            star.curve(to:CGPoint(x:11.5,y:5.2),controlPoint1:CGPoint(x:12.8,y:9.0),controlPoint2:CGPoint(x:12.5,y:8.5))
            star.curve(to:CGPoint(x:7,y:9.8),controlPoint1:CGPoint(x:10.6,y:8.5),controlPoint2:CGPoint(x:10.2,y:9.0))
            star.curve(to:CGPoint(x:11.5,y:14.5),controlPoint1:CGPoint(x:10.2,y:10.7),controlPoint2:CGPoint(x:10.6,y:11))
            star.fill()
        case .paused:
            for left in [8.4,12.5] {
                NSBezierPath(roundedRect:NSRect(x:left,y:6.6,width:2.1,height:6.5),xRadius:0.65,yRadius:0.65).fill()
            }
        case .warning:
            NSBezierPath(roundedRect:NSRect(x:10.45,y:9,width:2.1,height:4.8),xRadius:1,yRadius:1).fill()
            NSBezierPath(ovalIn:NSRect(x:10.45,y:5.9,width:2.1,height:2.1)).fill()
        default: break
        }
        if updateAvailable, let context = NSGraphicsContext.current?.cgContext {
            context.saveGState()
            context.setBlendMode(.clear)
            context.fillEllipse(in: CGRect(x:15,y:10,width:9,height:9))
            context.restoreGState()
            NSBezierPath(ovalIn: CGRect(x:17,y:12,width:5,height:5)).fill()
        }
        return true
    }
    image.isTemplate = true
    return image
}

@main
@MainActor
final class Application: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    static func main() {
        if CommandLine.arguments.contains("--after-update") {
            _ = try? FileHandle.standardInput.read(upToCount: 1)
        }
        let app = NSApplication.shared
        let delegate = Application()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
    private let engine = Engine()
    private var item: NSStatusItem!
    private let popover = NSPopover()
    private let anchor = PopoverAnchor()
    private var host: NSHostingController<Panel>!
    private var monitor: Any?
    private var fallback: NSPanel?
    private var lastState: LidState?
    private var lastUpdateAvailable = false
    private var oldApp: NSRunningApplication?
    private var isShowing: Bool { popover.isShown || fallback?.isVisible == true }

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength:32)
        item.autosaveName = "StayOn"
        item.button?.target = self
        item.button?.action = #selector(click)
        item.button?.sendAction(on:[.leftMouseUp,.rightMouseUp])
        host = NSHostingController(rootView: Panel(engine:engine))
        host.sizingOptions = [.preferredContentSize]
        popover.behavior = .transient
        popover.animates = false
        popover.delegate = self
        popover.contentViewController = host
        engine.changed = { [weak self] in self?.update() }
        engine.resize = { [weak self] in self?.resize() }
        engine.dismiss = { [weak self] in self?.hide() }
        update()
        engine.start()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isShowing else { return event }
            return self.key(event) ? nil : event
        }
        if CommandLine.arguments.contains("--show") {
            DispatchQueue.main.async { [weak self] in self?.show() }
        }
    }
    func applicationShouldHandleReopen(_ sender:NSApplication, hasVisibleWindows flag:Bool) -> Bool {
        if !popover.isShown { fallback?.orderOut(nil); show() }
        return true
    }
    func applicationWillTerminate(_ notification: Notification) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        engine.stop()
    }
    private func update() {
        let reading = engine.reading
        if lastState != reading.state || lastUpdateAvailable != engine.updates.available {
            item.button?.image = menuIcon(reading.state, updateAvailable: engine.updates.available)
            lastState = reading.state
            lastUpdateAvailable = engine.updates.available
        }
        let notice = engine.updates.available ? " · " + engine.updates.action : ""
        item.button?.toolTip = Engine.appName + " — " + reading.title + notice
        item.button?.setAccessibilityLabel(Engine.appName + ", " + reading.title + notice)
        if isShowing { resize() }
    }
    private func resize() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let size = self.host.sizeThatFits(in: NSSize(width:380,height:900))
            self.popover.contentSize = size
            self.fallback?.setContentSize(size)
        }
    }
    @objc private func click() {
        if popover.isShown { hide() }
        else { fallback?.orderOut(nil); show() }
    }
    private func show() {
        guard let button = item.button else { return }
        engine.showSettings(false)
        try? engine.refresh()
        oldApp = NSWorkspace.shared.frontmostApplication
        NSApp.activate(ignoringOtherApps:true)
        let size = host.sizeThatFits(in:NSSize(width:380,height:900))
        if let w = button.window, let screen = w.screen, screen.frame.contains(CGPoint(x:w.frame.midX,y:w.frame.midY)), w.isVisible {
            let buttonFrame = w.convertToScreen(button.convert(button.bounds, to: nil))
            fallback?.contentViewController = nil
            fallback = nil
            popover.contentViewController = host
            popover.contentSize = size
            anchor.present(popover, at: buttonFrame)
            host.view.window?.makeKey()
        } else {
            // A crowded menu bar can hide status items behind a camera housing.
            // Reopening from Finder still makes the controls accessible.
            popover.contentViewController = nil
            let panel = NSPanel(contentRect:NSRect(origin:.zero,size:size),styleMask:[.titled,.closable,.fullSizeContentView],backing:.buffered,defer:false)
            panel.titlebarAppearsTransparent = true
            panel.titleVisibility = .hidden
            for kind in [NSWindow.ButtonType.closeButton,.miniaturizeButton,.zoomButton] {
                panel.standardWindowButton(kind)?.isHidden = true
            }
            panel.isMovableByWindowBackground = true
            panel.contentViewController = host
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = true
            panel.isFloatingPanel = true
            panel.center()
            panel.makeKeyAndOrderFront(nil)
            fallback = panel
        }
    }
    private func hide() {
        popover.performClose(nil)
        fallback?.orderOut(nil)
        if NSApp.isActive, let last = oldApp, last.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            last.activate(options:[])
        }
    }
    func popoverDidClose(_ notification: Notification) {
        anchor.orderOut(nil)
        engine.confirmUpdate = false
        engine.focus = nil
    }
    private func key(_ e:NSEvent) -> Bool {
        if e.modifierFlags.contains(.command) {
            switch e.charactersIgnoringModifiers {
            case ",": engine.showSettings(true)
            case "u":
                engine.showSettings(false)
                engine.perform("update")
            case "q": engine.perform("quit")
            case "w": hide()
            default: return false
            }
            return true
        }
        switch e.keyCode {
        case 53:
            if engine.confirmUpdate || engine.page { engine.showSettings(false) } else { hide() }
        case 48: engine.move(e.modifierFlags.contains(.shift) ? -1 : 1)
        case 123,126: engine.move(-1)
        case 124,125: engine.move(1)
        case 36,49,76: if let action = engine.focus { engine.perform(action) } else { engine.move(1) }
        default: return false
        }
        return true
    }
}
