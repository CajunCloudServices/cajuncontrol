import AppKit
import ApplicationServices
import CoreGraphics

// Injects touch events into the booted iOS Simulator window.
// Requires Accessibility permission (checked at app startup).
@MainActor
final class TouchInjector {
    
    // Returns the frame of the simulator's main window on screen.
    // This is the WINDOW frame — the usable screen area is inside it.
    func simulatorWindowFrame(for udid: String) -> CGRect? {
        // Find Simulator.app process
        let apps = NSWorkspace.shared.runningApplications
        guard let sim = apps.first(where: { $0.bundleIdentifier == "com.apple.iphonesimulator" }) else {
            return nil
        }
        let axApp = AXUIElementCreateApplication(sim.processIdentifier)
        var windowsRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &windowsRef) == .success,
              let windows = windowsRef as? [AXUIElement], !windows.isEmpty else {
            return nil
        }
        // Use the first (main) window
        let win = windows[0]
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(win, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(win, kAXSizeAttribute as CFString, &sizeRef) == .success else {
            return nil
        }
        var pos = CGPoint.zero
        var size = CGSize.zero
        AXValueGetValue(posRef as! AXValue, .cgPoint, &pos)
        AXValueGetValue(sizeRef as! AXValue, .cgSize, &size)
        return CGRect(origin: pos, size: size)
    }
    
    // Maps device logical coordinates to macOS screen coordinates within the simulator window.
    // The simulator window shows a chrome (title bar ~28pt) above the device screen area.
    // We estimate the content area as (window.x, window.y + chromeHeight, window.width, window.height - chromeHeight).
    func screenPoint(fromDeviceX dx: Int, dy: Int, deviceSize: CGSize, windowFrame: CGRect) -> CGPoint {
        let chromeHeight: CGFloat = 48 // approximate title bar + toolbar
        let contentRect = CGRect(
            x: windowFrame.minX,
            y: windowFrame.minY + chromeHeight,
            width: windowFrame.width,
            height: windowFrame.height - chromeHeight
        )
        // Scale device coords into content rect
        let scaleX = contentRect.width / deviceSize.width
        let scaleY = contentRect.height / deviceSize.height
        let scale = min(scaleX, scaleY)
        
        // Center the device screen in the content area if aspect ratios differ
        let scaledW = deviceSize.width * scale
        let scaledH = deviceSize.height * scale
        let offsetX = (contentRect.width - scaledW) / 2
        let offsetY = (contentRect.height - scaledH) / 2
        
        let screenX = contentRect.minX + offsetX + CGFloat(dx) * scale
        let screenY = contentRect.minY + offsetY + CGFloat(dy) * scale
        return CGPoint(x: screenX, y: screenY)
    }
    
    func tap(x: Int, y: Int, deviceSize: CGSize, windowFrame: CGRect) {
        let pt = screenPoint(fromDeviceX: x, dy: y, deviceSize: deviceSize, windowFrame: windowFrame)
        let src = CGEventSource(stateID: .hidSystemState)
        let down = CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: pt, mouseButton: .left)
        let up   = CGEvent(mouseEventSource: src, mouseType: .leftMouseUp,   mouseCursorPosition: pt, mouseButton: .left)
        down?.post(tap: .cghidEventTap)
        Thread.sleep(forTimeInterval: 0.05)
        up?.post(tap: .cghidEventTap)
    }
    
    func swipe(fromX: Int, fromY: Int, toX: Int, toY: Int,
               deviceSize: CGSize, windowFrame: CGRect, durationMs: Int) {
        let from = screenPoint(fromDeviceX: fromX, dy: fromY, deviceSize: deviceSize, windowFrame: windowFrame)
        let to   = screenPoint(fromDeviceX: toX,   dy: toY,   deviceSize: deviceSize, windowFrame: windowFrame)
        let steps = max(10, durationMs / 10)
        let src = CGEventSource(stateID: .hidSystemState)
        
        let down = CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: from, mouseButton: .left)
        down?.post(tap: .cghidEventTap)
        
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let pt = CGPoint(
                x: from.x + (to.x - from.x) * t,
                y: from.y + (to.y - from.y) * t
            )
            let drag = CGEvent(mouseEventSource: src, mouseType: .leftMouseDragged, mouseCursorPosition: pt, mouseButton: .left)
            drag?.post(tap: .cghidEventTap)
            Thread.sleep(forTimeInterval: Double(durationMs) / Double(steps) / 1000)
        }
        
        let up = CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: to, mouseButton: .left)
        up?.post(tap: .cghidEventTap)
    }
    
    // Type text by pasting: sets Mac clipboard, brings Simulator to front, injects Cmd+V
    func typeText(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        
        // Bring Simulator to front
        if let sim = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.apple.iphonesimulator" }) {
            sim.activate()
        }
        Thread.sleep(forTimeInterval: 0.1)
        
        let src = CGEventSource(stateID: .hidSystemState)
        // Cmd+V
        let vDown = CGEvent(keyboardEventSource: src, virtualKey: 0x09, keyDown: true) // v
        vDown?.flags = .maskCommand
        let vUp = CGEvent(keyboardEventSource: src, virtualKey: 0x09, keyDown: false)
        vUp?.flags = .maskCommand
        vDown?.post(tap: .cghidEventTap)
        vUp?.post(tap: .cghidEventTap)
    }
}
