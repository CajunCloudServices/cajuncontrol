import SwiftUI

struct ControlPanelView: View {
    var udid: String?
    @ObservedObject var poller: ScreenshotPoller
    var injector: TouchInjector
    var controller: SimulatorController
    
    @State private var tapX = "100"
    @State private var tapY = "400"
    @State private var typeText = ""
    @State private var bundleId = ""
    @State private var statusMsg = ""
    
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let udid = udid {
                Text("Device: \(udid.prefix(8))…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            
            // Tap
            GroupBox("Tap") {
                HStack {
                    TextField("X", text: $tapX).frame(width: 60)
                    TextField("Y", text: $tapY).frame(width: 60)
                    Button("Tap") { performTap() }.disabled(udid == nil)
                }
            }
            
            // Swipe shortcuts
            GroupBox("Swipe") {
                HStack {
                    Button("↑") { performSwipe(dir: .up) }
                    Button("↓") { performSwipe(dir: .down) }
                    Button("←") { performSwipe(dir: .left) }
                    Button("→") { performSwipe(dir: .right) }
                }
            }
            
            // Type
            GroupBox("Type") {
                HStack {
                    TextField("Text to type", text: $typeText)
                    Button("Send") { performType() }.disabled(udid == nil)
                }
            }
            
            // App Launch
            GroupBox("App") {
                HStack {
                    TextField("Bundle ID", text: $bundleId)
                    Button("Launch") { performLaunch() }.disabled(udid == nil)
                    Button("Kill") { performKill() }.disabled(udid == nil)
                }
            }
            
            if !statusMsg.isEmpty {
                Text(statusMsg)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            
            Spacer()
        }
        .padding()
    }
    
    enum SwipeDir { case up, down, left, right }
    
    private func performTap() {
        guard let udid = udid, let x = Int(tapX), let y = Int(tapY) else { return }
        guard let winFrame = injector.simulatorWindowFrame(for: udid) else {
            statusMsg = "Could not find Simulator window. Is it booted?"
            return
        }
        injector.tap(x: x, y: y, deviceSize: poller.deviceSize, windowFrame: winFrame)
        statusMsg = "Tapped (\(x), \(y))"
    }
    
    private func performSwipe(dir: SwipeDir) {
        guard let udid = udid else { return }
        let size = poller.deviceSize
        let cx = Int(size.width / 2)
        let cy = Int(size.height / 2)
        let (fx, fy, tx, ty): (Int, Int, Int, Int)
        switch dir {
        case .up:    (fx, fy, tx, ty) = (cx, Int(size.height * 0.7), cx, Int(size.height * 0.3))
        case .down:  (fx, fy, tx, ty) = (cx, Int(size.height * 0.3), cx, Int(size.height * 0.7))
        case .left:  (fx, fy, tx, ty) = (Int(size.width * 0.7), cy, Int(size.width * 0.3), cy)
        case .right: (fx, fy, tx, ty) = (Int(size.width * 0.3), cy, Int(size.width * 0.7), cy)
        }
        guard let winFrame = injector.simulatorWindowFrame(for: udid) else { return }
        injector.swipe(fromX: fx, fromY: fy, toX: tx, toY: ty,
                      deviceSize: size, windowFrame: winFrame, durationMs: 300)
        statusMsg = "Swiped \(dir)"
    }
    
    private func performType() {
        injector.typeText(typeText)
        statusMsg = "Typed: \(typeText)"
    }
    
    private func performLaunch() {
        guard let udid = udid else { return }
        Task {
            try? await controller.launchApp(udid, bundleId: bundleId)
            statusMsg = "Launched \(bundleId)"
        }
    }
    
    private func performKill() {
        guard let udid = udid else { return }
        Task {
            try? await controller.terminateApp(udid, bundleId: bundleId)
            statusMsg = "Killed \(bundleId)"
        }
    }
}
