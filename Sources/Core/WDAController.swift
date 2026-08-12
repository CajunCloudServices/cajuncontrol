import Foundation

// Manages a WebDriverAgent (via Appium) session for a specific iOS simulator.
// Appium/WDA must be running: appium --port 4723
// No Accessibility permission needed. No mouse cursor movement.
actor WDAController {
    private let appiumPort = 4723
    private var sessionId: String?
    private let udid: String
    
    init(udid: String) {
        self.udid = udid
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
        let body: [String: Any] = [
            "capabilities": [
                "alwaysMatch": [
                    "platformName": "iOS",
                    "appium:automationName": "XCUITest",
                    "appium:udid": udid,
                    "appium:noReset": true,
                    "appium:shouldWaitForQuiescence": false,
                    "appium:usePrebuiltWDA": false
                ]
            ]
        ]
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
}
