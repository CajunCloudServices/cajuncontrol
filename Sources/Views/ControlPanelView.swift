import SwiftUI

struct ControlPanelView: View {
    var udid: String?
    var appModel: AppModel

    // Lifted to ContentView so ScreenView can show crosshair
    @Binding var tapX: String
    @Binding var tapY: String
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
        let wda = appModel.wdaController(for: udid)
        Task {
            do {
                try await wda.tap(x: x, y: y)
                statusMsg = "Tapped (\(x), \(y))"
            } catch {
                statusMsg = "Tap failed: \(error.localizedDescription)"
            }
        }
    }
    
    private func performSwipe(dir: SwipeDir) {
        guard let udid = udid else { return }
        let size = appModel.poller.deviceSize
        let cx = Int(size.width / 2)
        let cy = Int(size.height / 2)
        let (fx, fy, tx, ty): (Int, Int, Int, Int)
        switch dir {
        case .up:    (fx, fy, tx, ty) = (cx, Int(size.height * 0.7), cx, Int(size.height * 0.3))
        case .down:  (fx, fy, tx, ty) = (cx, Int(size.height * 0.3), cx, Int(size.height * 0.7))
        case .left:  (fx, fy, tx, ty) = (Int(size.width * 0.7), cy, Int(size.width * 0.3), cy)
        case .right: (fx, fy, tx, ty) = (Int(size.width * 0.3), cy, Int(size.width * 0.7), cy)
        }
        let wda = appModel.wdaController(for: udid)
        Task {
            do {
                try await wda.swipe(fromX: fx, fromY: fy, toX: tx, toY: ty, durationMs: 300)
                statusMsg = "Swiped \(dir)"
            } catch {
                statusMsg = "Swipe failed: \(error.localizedDescription)"
            }
        }
    }
    
    private func performType() {
        guard let udid = udid else { return }
        let wda = appModel.wdaController(for: udid)
        Task {
            do {
                try await wda.typeText(typeText)
                statusMsg = "Typed: \(typeText)"
            } catch {
                statusMsg = "Type failed: \(error.localizedDescription)"
            }
        }
    }
    
    private func performLaunch() {
        guard let udid = udid else { return }
        Task {
            do {
                // Route through HTTP API so real devices use WDA (launchAppHandler)
                let url = URL(string: "http://localhost:7070/devices/\(udid)/app/launch")!
                var req = URLRequest(url: url)
                req.httpMethod = "POST"
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                let body = try JSONSerialization.data(withJSONObject: ["bundle_id": bundleId])
                req.httpBody = body
                req.timeoutInterval = 10
                let (data, _) = try await URLSession.shared.data(for: req)
                if let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any], j["success"] != nil {
                    statusMsg = "Launched \(bundleId)"
                } else {
                    statusMsg = "Launch failed"
                }
            } catch {
                statusMsg = "Launch failed: \(error.localizedDescription)"
            }
        }
    }

    private func performKill() {
        guard let udid = udid else { return }
        Task {
            do {
                // Route through HTTP API so real devices use WDA (terminateAppHandler)
                let url = URL(string: "http://localhost:7070/devices/\(udid)/app/kill")!
                var req = URLRequest(url: url)
                req.httpMethod = "POST"
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                let body = try JSONSerialization.data(withJSONObject: ["bundle_id": bundleId])
                req.httpBody = body
                req.timeoutInterval = 10
                _ = try await URLSession.shared.data(for: req)
                statusMsg = "Killed \(bundleId)"
            } catch {
                statusMsg = "Kill failed: \(error.localizedDescription)"
            }
        }
    }
}
