import Foundation

// Manages a WebDriverAgent (via Appium) session for a specific iOS simulator
// or real USB-connected device.
// Appium/WDA must be running: appium --port 4723
// No Accessibility permission needed. No mouse cursor movement.
actor WDAController {
    private let appiumPort = 4723
    private var sessionId: String?
    private let udid: String
    private let isSimulator: Bool
    // Real device WDA must run on a different local port (8200) than simulator
    // WDA (8100) to avoid conflicts.
    private var wdaLocalPort: Int { isSimulator ? 8100 : 8200 }
    
    init(udid: String, isSimulator: Bool = true) {
        self.udid = udid
        self.isSimulator = isSimulator
    }
    
    // Creates or returns existing WDA session for this UDID
    func ensureSession() async throws -> String {
        if let sid = sessionId {
            // Verify session is still alive
            let url = URL(string: "http://localhost:\(appiumPort)/session/\(sid)")!
            var req = URLRequest(url: url)
            req.timeoutInterval = 3
            if let (_, resp) = try? await URLSession.shared.data(for: req),
               (resp as? HTTPURLResponse)?.statusCode == 200 {
                return sid
            }
            sessionId = nil  // mark as dead before creating new
        }
        // Create new session
        var alwaysMatch: [String: Any] = [
            "platformName": "iOS",
            "appium:automationName": "XCUITest",
            "appium:udid": udid,
            "appium:noReset": true,
            "appium:shouldWaitForQuiescence": false,
            "appium:usePrebuiltWDA": false
        ]
        // Real device: custom bundle ID under user's team to allow auto-provisioning
        if !isSimulator {
            alwaysMatch["appium:wdaLocalPort"] = wdaLocalPort
            alwaysMatch["appium:xcodeOrgId"] = "X7RD6R662C"
            alwaysMatch["appium:xcodeSigningId"] = "Apple Development"
            // Use a custom bundle ID that Xcode can auto-provision under team X7RD6R662C
            alwaysMatch["appium:updatedWDABundleId"] = "com.cajun.wda"
            alwaysMatch["appium:allowProvisioningUpdates"] = true
            alwaysMatch["appium:allowProvisioningDeviceRegistration"] = true
        }
        // Note: platformVersion is intentionally omitted — Appium detects it automatically
        let body: [String: Any] = ["capabilities": ["alwaysMatch": alwaysMatch]]
        let url = URL(string: "http://localhost:\(appiumPort)/session")!
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        req.timeoutInterval = 120  // WDA can take time to build/launch
        
        let (data, _) = try await URLSession.shared.data(for: req)
        guard let resp = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let value = resp["value"] as? [String: Any],
              let sid = value["sessionId"] as? String else {
            throw WDAError.sessionFailed
        }
        sessionId = sid
        return sid
    }
    
    func tap(x: Int, y: Int) async throws {
        let sid = try await ensureSession()
        let body: [String: Any] = [
            "actions": [[
                "type": "pointer",
                "id": "finger1",
                "parameters": ["pointerType": "touch"],
                "actions": [
                    ["type": "pointerMove", "duration": 0, "x": x, "y": y],
                    ["type": "pointerDown", "button": 0],
                    ["type": "pause", "duration": 80],
                    ["type": "pointerUp", "button": 0]
                ]
            ]]
        ]
        try await postToSession(sid, path: "actions", body: body)
    }
    
    // Long press: same as tap but with longer pause
    func longPress(x: Int, y: Int, durationMs: Int = 1000) async throws {
        let sid = try await ensureSession()
        let body: [String: Any] = [
            "actions": [[
                "type": "pointer", "id": "finger1",
                "parameters": ["pointerType": "touch"],
                "actions": [
                    ["type": "pointerMove", "duration": 0, "x": x, "y": y],
                    ["type": "pointerDown", "button": 0],
                    ["type": "pause", "duration": durationMs],
                    ["type": "pointerUp", "button": 0]
                ]
            ]]
        ]
        try await postToSession(sid, path: "actions", body: body)
    }

    // Double tap
    func doubleTap(x: Int, y: Int) async throws {
        let sid = try await ensureSession()
        let body: [String: Any] = [
            "actions": [[
                "type": "pointer", "id": "finger1",
                "parameters": ["pointerType": "touch"],
                "actions": [
                    ["type": "pointerMove", "duration": 0, "x": x, "y": y],
                    ["type": "pointerDown", "button": 0],
                    ["type": "pause", "duration": 50],
                    ["type": "pointerUp", "button": 0],
                    ["type": "pause", "duration": 80],
                    ["type": "pointerDown", "button": 0],
                    ["type": "pause", "duration": 50],
                    ["type": "pointerUp", "button": 0]
                ]
            ]]
        ]
        try await postToSession(sid, path: "actions", body: body)
    }

    // Pinch gesture (scale < 1 = pinch in/zoom out, scale > 1 = spread/zoom in)
    func pinch(x: Int, y: Int, scale: Double, durationMs: Int = 500) async throws {
        let sid = try await ensureSession()
        // Use a fixed 100pt base radius. scale>1 spreads fingers (zoom in), scale<1 closes them (zoom out).
        // Clamp end radius so fingers don't go negative or off-screen.
        let baseRadius = 100.0
        let endRadius = max(10.0, baseRadius * scale)
        let body: [String: Any] = [
            "actions": [
                [
                    "type": "pointer", "id": "finger1",
                    "parameters": ["pointerType": "touch"],
                    "actions": [
                        ["type": "pointerMove", "duration": 0, "x": Int(Double(x) - baseRadius), "y": y],
                        ["type": "pointerDown", "button": 0],
                        ["type": "pointerMove", "duration": durationMs, "x": max(0, Int(Double(x) - endRadius)), "y": y],
                        ["type": "pointerUp", "button": 0]
                    ]
                ],
                [
                    "type": "pointer", "id": "finger2",
                    "parameters": ["pointerType": "touch"],
                    "actions": [
                        ["type": "pointerMove", "duration": 0, "x": Int(Double(x) + baseRadius), "y": y],
                        ["type": "pointerDown", "button": 0],
                        ["type": "pointerMove", "duration": durationMs, "x": Int(Double(x) + endRadius), "y": y],
                        ["type": "pointerUp", "button": 0]
                    ]
                ]
            ]
        ]
        try await postToSession(sid, path: "actions", body: body)
    }

    // Press hardware key
    func pressKey(_ key: String) async throws {
        let sid = try await ensureSession()
        // WDA uses pressButton for hardware buttons
        // Supported: home, volumeUp, volumeDown, power, snapshot (screenshot)
        let wdaKey: String
        switch key.lowercased() {
        case "home":        wdaKey = "home"
        case "volumeup":    wdaKey = "volumeUp"
        case "volumedown":  wdaKey = "volumeDown"
        case "power", "lock": wdaKey = "power"
        default:            wdaKey = key
        }
        let body = ["name": wdaKey]
        try await postToSession(sid, path: "wda/pressButton", body: body)
    }

    // Set device orientation
    func setOrientation(_ orientation: String) async throws {
        let sid = try await ensureSession()
        // WDA orientation values: PORTRAIT, LANDSCAPE, UIA_DEVICE_ORIENTATION_LANDSCAPELEFT, etc.
        let wdaOrientation: String
        switch orientation.lowercased() {
        case "portrait":         wdaOrientation = "PORTRAIT"
        case "landscape", "landscape_left": wdaOrientation = "LANDSCAPE"
        case "landscape_right":  wdaOrientation = "UIA_DEVICE_ORIENTATION_LANDSCAPERIGHT"
        case "portrait_upside_down": wdaOrientation = "UIA_DEVICE_ORIENTATION_PORTRAIT_UPSIDEDOWN"
        default:                 wdaOrientation = orientation.uppercased()
        }
        let body = ["orientation": wdaOrientation]
        try await postToSession(sid, path: "orientation", body: body)
    }

    // Find element by text/label/accessibility_id, returns center coords or nil
    func findElement(text: String? = nil, label: String? = nil, accessibilityId: String? = nil, partialMatch: Bool = true) async throws -> (x: Int, y: Int, width: Int, height: Int)? {
        let sid = try await ensureSession()
        // Use WDA /element with appropriate strategy
        let (strategy, value): (String, String)
        if let aid = accessibilityId {
            (strategy, value) = ("accessibility id", aid)
        } else if let t = text ?? label {
            (strategy, value) = (partialMatch ? "-ios predicate string" : "accessibility id",
                                  partialMatch ? "label CONTAINS[c] '\(t.replacingOccurrences(of: "'", with: "''"))' OR name CONTAINS[c] '\(t.replacingOccurrences(of: "'", with: "''"))'" : t)
        } else {
            return nil
        }
        let body: [String: Any] = ["using": strategy, "value": value]
        let url = URL(string: "http://localhost:\(appiumPort)/session/\(sid)/element")!
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        req.timeoutInterval = 10
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let value = json["value"] as? [String: Any],
              let elementId = value["ELEMENT"] as? String ?? (value["element-6066-11e4-a52e-4f735466cecf"] as? String)
        else { return nil }
        
        // Get element rect
        let rectUrl = URL(string: "http://localhost:\(appiumPort)/session/\(sid)/element/\(elementId)/rect")!
        let (rectData, _) = try await URLSession.shared.data(from: rectUrl)
        guard let rectJson = try JSONSerialization.jsonObject(with: rectData) as? [String: Any],
              let rect = rectJson["value"] as? [String: Any],
              let ex = rect["x"] as? Double, let ey = rect["y"] as? Double,
              let ew = rect["width"] as? Double, let eh = rect["height"] as? Double
        else { return nil }
        return (x: Int(ex + ew/2), y: Int(ey + eh/2), width: Int(ew), height: Int(eh))
    }

    // Tap element by text (finds then taps center)
    func tapElement(text: String, partialMatch: Bool = true) async throws -> Bool {
        guard let pt = try await findElement(text: text, partialMatch: partialMatch) else { return false }
        try await tap(x: pt.x, y: pt.y)
        return true
    }

    // Scroll until element with given text is visible, then return its coords
    func scrollToElement(text: String, direction: String = "down", maxScrolls: Int = 10) async throws -> (x: Int, y: Int)? {
        for _ in 0..<maxScrolls {
            if let pt = try await findElement(text: text) { return (pt.x, pt.y) }
            // Scroll in given direction
            let (fx, fy, tx, ty): (Int, Int, Int, Int)
            switch direction.lowercased() {
            case "up":    (fx, fy, tx, ty) = (200, 300, 200, 600)
            case "left":  (fx, fy, tx, ty) = (300, 400, 100, 400)
            case "right": (fx, fy, tx, ty) = (100, 400, 300, 400)
            default:      (fx, fy, tx, ty) = (200, 600, 200, 300) // down = scroll up
            }
            try await swipe(fromX: fx, fromY: fy, toX: tx, toY: ty, durationMs: 300)
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        return try await findElement(text: text).map { ($0.x, $0.y) }
    }

    // Assert element exists (throws if not found within timeout)
    func assertExists(text: String, timeoutMs: Int = 5000) async throws -> (x: Int, y: Int) {
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000)
        while Date() < deadline {
            if let pt = try await findElement(text: text) { return (pt.x, pt.y) }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        throw WDAError.elementNotFound(text)
    }

    func assertNotExists(text: String, timeoutMs: Int = 3000) async throws {
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000)
        while Date() < deadline {
            if try await findElement(text: text) == nil { return }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        throw WDAError.elementStillPresent(text)
    }
    
    func swipe(fromX: Int, fromY: Int, toX: Int, toY: Int, durationMs: Int) async throws {
        let sid = try await ensureSession()
        let body: [String: Any] = [
            "actions": [[
                "type": "pointer",
                "id": "finger1",
                "parameters": ["pointerType": "touch"],
                "actions": [
                    ["type": "pointerMove", "duration": 0, "x": fromX, "y": fromY],
                    ["type": "pointerDown", "button": 0],
                    ["type": "pointerMove", "duration": durationMs, "x": toX, "y": toY],
                    ["type": "pointerUp", "button": 0]
                ]
            ]]
        ]
        try await postToSession(sid, path: "actions", body: body)
    }
    
    func typeText(_ text: String) async throws {
        let sid = try await ensureSession()
        // Find active element and type
        let body: [String: Any] = ["text": text, "value": Array(text).map(String.init)]
        try await postToSession(sid, path: "keys", body: body)
    }
    
    func getUITree() async throws -> String {
        let sid = try await ensureSession()
        let url = URL(string: "http://localhost:\(appiumPort)/session/\(sid)/source")!
        let (data, _) = try await URLSession.shared.data(from: url)
        guard let resp = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let src = resp["value"] as? String else { return "" }
        return src
    }
    
    func deleteSession() async {
        guard let sid = sessionId else { return }
        let url = URL(string: "http://localhost:\(appiumPort)/session/\(sid)")!
        var req = URLRequest(url: url)
        req.httpMethod = "DELETE"
        _ = try? await URLSession.shared.data(for: req)
        sessionId = nil
    }
    
    // Takes a screenshot through the active WDA session.
    // Works for both real devices and simulators.
    func screenshotViaWDA() async throws -> Data {
        let sid = try await ensureSession()
        let url = URL(string: "http://localhost:\(appiumPort)/session/\(sid)/screenshot")!
        let (data, _) = try await URLSession.shared.data(from: url)
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let b64 = json["value"] as? String,
              let pngData = Data(base64Encoded: b64) else {
            throw WDAError.requestFailed("screenshot decode failed")
        }
        return pngData
    }
    
    private func postToSession(_ sid: String, path: String, body: [String: Any]) async throws {
        let url = URL(string: "http://localhost:\(appiumPort)/session/\(sid)/\(path)")!
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        req.timeoutInterval = 30
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else {
            sessionId = nil   // forces recreation on next call
            let msg = String(data: data, encoding: .utf8) ?? "unknown error"
            throw WDAError.requestFailed(msg)
        }
    }
}

enum WDAError: Error, Sendable {
    case sessionFailed
    case requestFailed(String)
    case elementNotFound(String)
    case elementStillPresent(String)
}
