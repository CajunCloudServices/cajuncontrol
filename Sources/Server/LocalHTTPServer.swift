import Foundation
import Network

final class LocalHTTPServer: @unchecked Sendable {
    private var listener: NWListener?
    private(set) var port: UInt16 = 7070
    // Written from NWListener's background state queue (stateUpdateHandler) and from
    // stop() on the main actor. This is a benign race (latest state wins, Bool is
    // atomic on all supported platforms), so silence concurrency checking.
    nonisolated(unsafe) var isRunning = false
    var onRunningChanged: ((Bool) -> Void)?
    
    // Injected dependencies (set before start())
    var simulatorController: SimulatorController?
    var tapHandler: (@Sendable (_ udid: String, _ x: Int, _ y: Int) async throws -> Void)?
    var swipeHandler: (@Sendable (_ udid: String, _ fromX: Int, _ fromY: Int, _ toX: Int, _ toY: Int, _ dur: Int) async throws -> Void)?
    var typeHandler: (@Sendable (_ udid: String, _ text: String) async throws -> Void)?
    var uiTreeHandler: (@Sendable (_ udid: String) async throws -> String)?
    var openURLHandler: (@Sendable (_ udid: String, _ url: String) async throws -> Void)?
    var setLocationHandler: (@Sendable (_ udid: String, _ lat: Double, _ lon: Double) async throws -> Void)?
    var clearLocationHandler: (@Sendable (_ udid: String) async throws -> Void)?
    var pasteboardSetHandler: (@Sendable (_ udid: String, _ text: String) async throws -> Void)?
    var pasteboardGetHandler: (@Sendable (_ udid: String) async throws -> String)?
    var pushNotificationHandler: (@Sendable (_ udid: String, _ bundleId: String, _ payload: [String: Any]) async throws -> Void)?
    var privacyHandler: (@Sendable (_ udid: String, _ action: String, _ service: String, _ bundleId: String) async throws -> Void)?
    var setStatusBarHandler: (@Sendable (_ udid: String, _ time: String?, _ batteryState: String?, _ batteryLevel: Int?, _ wifiBars: Int?) async throws -> Void)?
    var clearStatusBarHandler: (@Sendable (_ udid: String) async throws -> Void)?
    var deviceInfoHandler: (@Sendable (_ udid: String) async -> [String: String]?)?
    var screenSizeHandler: (@Sendable (_ udid: String) async throws -> (Int, Int))?
    var wdaStatusHandler: (@Sendable (_ udid: String) async -> [String: Any])?
    var longPressHandler: (@Sendable (_ udid: String, _ x: Int, _ y: Int, _ durationMs: Int) async throws -> Void)?
    var doubleTapHandler: (@Sendable (_ udid: String, _ x: Int, _ y: Int) async throws -> Void)?
    var pinchHandler: (@Sendable (_ udid: String, _ x: Int, _ y: Int, _ scale: Double) async throws -> Void)?
    var pressKeyHandler: (@Sendable (_ udid: String, _ key: String) async throws -> Void)?
    var orientationHandler: (@Sendable (_ udid: String, _ orientation: String) async throws -> Void)?
    var tapElementHandler: (@Sendable (_ udid: String, _ text: String) async throws -> Bool)?
    var scrollToElementHandler: (@Sendable (_ udid: String, _ text: String, _ direction: String) async throws -> (Int, Int)?)?
    var scrollHandler: (@Sendable (_ udid: String, _ direction: String) async throws -> Void)?
    var assertExistsHandler: (@Sendable (_ udid: String, _ text: String, _ timeoutMs: Int) async throws -> (Int, Int))?
    var assertNotExistsHandler: (@Sendable (_ udid: String, _ text: String, _ timeoutMs: Int) async throws -> Void)?
    var findElementHandler: (@Sendable (_ udid: String, _ text: String) async throws -> (Int, Int, Int, Int)?)?
    var ocrHandler: (@Sendable (_ udid: String) async throws -> [OCRElement])?
    var tapTextHandler: (@Sendable (_ udid: String, _ text: String) async throws -> Bool)?
    var findTextHandler: (@Sendable (_ udid: String, _ text: String) async throws -> (x: Int, y: Int, matched: String)?)?
    var wdaScreenshotHandler: (@Sendable (_ udid: String) async throws -> Data)?
    var homeButtonHandler: (@Sendable (_ udid: String) async throws -> Void)?
    var dismissKeyboardHandler: (@Sendable (_ udid: String) async throws -> Void)?
    var statusHandler: (@Sendable () async -> [String: Any])?
    var launchAppHandler: (@Sendable (_ udid: String, _ bundleId: String) async throws -> Void)?
    var terminateAppHandler: (@Sendable (_ udid: String, _ bundleId: String) async throws -> Void)?
    var waitStableScreenshotProvider: (@Sendable (_ udid: String) async throws -> Data)?
    var screenshotDiffProvider: (@Sendable (_ udid: String) async throws -> Data)?
    var listRealDeviceAppsHandler: (@Sendable (_ udid: String) async throws -> [InstalledApp])?
    var batteryHandler: (@Sendable (_ udid: String) async throws -> [String: Double])?
    var keyboardHandler: (@Sendable (_ udid: String, _ key: String) async throws -> Void)?
    var alertHandler: (@Sendable (_ udid: String, _ action: String) async throws -> Void)?
    var shakeHandler: (@Sendable (_ udid: String) async throws -> Void)?
    
    // Active simctl recordVideo processes keyed by device UDID (stopped via SIGINT)
    // Protect with a serial queue — safe from async contexts unlike NSLock
    private let recordingsQueue = DispatchQueue(label: "cajuncontrol.recordings")
    private var _recordings: [String: Process] = [:]
    private func withRecordings<T>(_ body: (inout [String: Process]) -> T) -> T {
        recordingsQueue.sync { body(&self._recordings) }
    }
    
    func start() throws {
        guard listener == nil else { return }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        // Restrict to loopback only — prevents LAN access without auth
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: nwPort)
        listener = try NWListener(using: params)
        listener?.newConnectionHandler = { [weak self] conn in
            self?.handle(conn)
        }
        listener?.stateUpdateHandler = { [weak self] state in
            let running = (state == .ready)
            self?.isRunning = running
            self?.onRunningChanged?(running)
        }
        listener?.start(queue: .global(qos: .background))
        // isRunning is set to true by stateUpdateHandler when .ready fires.
        // Don't set it here — setting prematurely makes the UI show "running" before the port binds.
    }
    
    func stop() {
        listener?.cancel()
        listener = nil
        isRunning = false
    }
    
    private func handle(_ connection: NWConnection) {
        connection.start(queue: .global(qos: .background))
        receive(on: connection)
    }
    
    private func receive(on connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 131072) { [weak self] data, _, isComplete, _ in
            if let data = data, !data.isEmpty {
                self?.processRequest(data: data, connection: connection)
            }
        }
    }
    
    private func processRequest(data: Data, connection: NWConnection) {
        // Parse minimal HTTP/1.1 request
        guard let raw = String(data: data, encoding: .utf8) else {
            sendResponse(connection: connection, status: 400, body: "{\"error\":\"bad request\"}")
            return
        }
        let lines = raw.components(separatedBy: "\r\n")
        guard let requestLine = lines.first, !requestLine.isEmpty else {
            sendResponse(connection: connection, status: 400, body: "{\"error\":\"bad request\"}")
            return
        }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            sendResponse(connection: connection, status: 400, body: "{\"error\":\"bad request\"}")
            return
        }
        let method = String(parts[0])
        let path = String(parts[1]).components(separatedBy: "?")[0]
        
        // Extract body (after \r\n\r\n)
        var body: Data? = nil
        if let bodyRange = raw.range(of: "\r\n\r\n") {
            let bodyStr = String(raw[bodyRange.upperBound...])
            body = bodyStr.data(using: .utf8)
        }
        
        // Route
        Task {
            await self.route(method: method, path: path, body: body, connection: connection)
        }
    }
    
    private func route(method: String, path: String, body: Data?, connection: NWConnection) async {
        let ctrl = simulatorController
        
        // GET /status
        if method == "GET" && path == "/version" {
            sendResponse(connection: connection, status: 200, body: "{\"version\":\"1.0.0\",\"api\":\"cajuncontrol\"}")
            return
        }

        if method == "GET" && path == "/status" {
            let statusData = await statusHandler?() ?? ["appium": false, "devices": 0]
            if let json = try? JSONSerialization.data(withJSONObject: statusData),
               let str = String(data: json, encoding: .utf8) {
                sendResponse(connection: connection, status: 200, body: str)
            } else {
                sendResponse(connection: connection, status: 200, body: "{\"status\":\"ok\"}")
            }
            return
        }
        
        // GET /devices
        if method == "GET" && path == "/devices" {
            // Guard against concurrent refreshes — isRefreshing checked inside refresh()
            await ctrl?.refresh()
            let devices = await ctrl?.devices ?? []
            let json = try? JSONEncoder().encode(devices)
            sendResponse(connection: connection, status: 200, contentType: "application/json",
                        bodyData: json ?? Data())
            return
        }
        
        // Extract device id from /devices/{id}/...
        let pathParts = path.split(separator: "/").map(String.init)
        // pathParts[0]="devices", pathParts[1]=udid, pathParts[2]=action
        guard pathParts.count >= 2, pathParts[0] == "devices" else {
            sendResponse(connection: connection, status: 404, body: "{\"error\":\"not found\"}")
            return
        }
        let udid = pathParts[1]
        let action = pathParts.count >= 3 ? pathParts[2] : ""
        let subAction = pathParts.count >= 4 ? pathParts[3] : ""

        // Real-device routes backed by WDA: if the target is a real iPhone and
        // WDA reports not-ready, return 503 immediately with install guidance
        // instead of attempting (and failing) the operation. Simulators always
        // pass — they don't depend on WDA.
        let wdaBackedActions: Set<String> = [
            "screenshot", "ui_tree", "tap", "swipe", "type", "apps",
            "long_press", "double_tap", "pinch", "press_key", "orientation",
            "tap_element", "element", "scroll_to", "scroll", "assert_exists",
            "assert_not_exists", "ocr", "tap_text", "find_text", "wait_stable",
            "home", "keyboard", "alert", "shake", "screen_size", "battery"
        ]
        let appLaunchKill = (action == "app" && ["launch", "kill"].contains(subAction))
        let isWDA = wdaBackedActions.contains(action) || appLaunchKill
        if isWDA, subAction != "stream" {
            guard await wdaReadyGuard(udid: udid, connection: connection) else { return }
        }

        switch (method, action, subAction) {
        case ("POST", "boot", ""):
            // simctl boot only supports simulators — reject real devices up front.
            let isSimulator = await ctrl?.isSimulatorDevice(udid) ?? true
            guard isSimulator else {
                sendResponse(connection: connection, status: 400, body: "{\"error\":\"boot/shutdown only supported for simulators\"}")
                return
            }
            do {
                try await ctrl?.boot(udid)
                sendResponse(connection: connection, status: 200, body: "{\"success\":true}")
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"operation failed\"}")
            }

        case ("POST", "shutdown", ""):
            // simctl shutdown only supports simulators — reject real devices up front.
            let isSimulator = await ctrl?.isSimulatorDevice(udid) ?? true
            guard isSimulator else {
                sendResponse(connection: connection, status: 400, body: "{\"error\":\"boot/shutdown only supported for simulators\"}")
                return
            }
            do {
                try await ctrl?.shutdown(udid)
                sendResponse(connection: connection, status: 200, body: "{\"success\":true}")
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"operation failed\"}")
            }
            
        case ("GET", "screenshot", "stream"):
            sendResponse(connection: connection, status: 501,
                        body: "{\"error\":\"MJPEG streaming not implemented — poll GET /screenshot instead\"}")

        case ("GET", "screenshot", "diff"):
            // Animation detection: take two screenshots 500ms apart and measure
            // how much the screen changed between them.
            guard let ctrl = ctrl else {
                sendResponse(connection: connection, status: 503, body: "{\"error\":\"controller not ready\"}")
                return
            }
            do {
                func captureShot() async throws -> Data {
                    if let provider = screenshotDiffProvider {
                        return try await provider(udid)
                    }
                    return try await ctrl.screenshot(udid)
                }
                let first = try await captureShot()
                try await Task.sleep(nanoseconds: 500_000_000)
                let second = try await captureShot()
                let diff = pixelDiffPercent(first, second)
                let stable = diff < 2.0
                let json = String(format: "{\"diff_percent\": %.1f, \"stable\": %@}", diff, stable ? "true" : "false")
                sendResponse(connection: connection, status: 200, body: json)
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"screenshot diff failed\"}")
            }

        case ("GET", "screenshot", ""):
            guard let ctrl = ctrl else {
                sendResponse(connection: connection, status: 503, body: "{\"error\":\"controller not ready\"}")
                return
            }
            do {
                let imgData: Data
                if await ctrl.isSimulatorDevice(udid) {
                    imgData = try await ctrl.screenshot(udid)
                } else {
                    // Real device: try WDA first, fall back to MJPEG stream (e.g. MobAI bridge)
                    if let wdaShot = try? await wdaScreenshotHandler?(udid) {
                        imgData = wdaShot
                    } else {
                        imgData = try await ctrl.screenshotFromMJPEGStream()
                    }
                }
                // Detect content type from magic bytes: JPEG starts FF D8, PNG starts 89 50
                let mimeType = imgData.count > 2 && imgData[0] == 0xFF && imgData[1] == 0xD8 ? "image/jpeg" : "image/png"
                sendResponse(connection: connection, status: 200, contentType: mimeType, bodyData: imgData)
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"screenshot failed\"}")
            }
            
        case ("GET", "ui_tree", ""):
            guard let handler = uiTreeHandler else {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"ui tree handler not configured\"}")
                return
            }
            do {
                let src = try await handler(udid)
                let obj = ["value": src]
                let json = try JSONSerialization.data(withJSONObject: obj)
                sendResponse(connection: connection, status: 200, contentType: "application/json",
                            bodyData: json)
            } catch {
                let payload: [String: Any] = ["error": "ui tree failed", "detail": error.localizedDescription]
                if let data = try? JSONSerialization.data(withJSONObject: payload),
                   let str = String(data: data, encoding: .utf8) {
                    sendResponse(connection: connection, status: 500, body: str)
                } else {
                    sendResponse(connection: connection, status: 500, body: "{\"error\":\"ui tree failed\"}")
                }
            }
            
        case ("POST", "tap", ""):
            // body: {"x": 100, "y": 200} — accepts Int or Double (truncated)
            guard let body = body,
                  let raw = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let x = (raw["x"] as? NSNumber).map({ Int($0.doubleValue) }),
                  let y = (raw["y"] as? NSNumber).map({ Int($0.doubleValue) }) else {
                sendResponse(connection: connection, status: 400, body: "{\"error\":\"missing x,y\"}")
                return
            }
            do {
                if let handler = tapHandler {
                    try await handler(udid, x, y)
                }
                sendResponse(connection: connection, status: 200, body: "{\"success\":true}")
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"tap failed: \(error.localizedDescription)\"}")
            }
            
        case ("POST", "swipe", ""):
            guard let body = body,
                  let raw = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let fx = (raw["from_x"] as? NSNumber).map({ Int($0.doubleValue) }),
                  let fy = (raw["from_y"] as? NSNumber).map({ Int($0.doubleValue) }),
                  let tx = (raw["to_x"] as? NSNumber).map({ Int($0.doubleValue) }),
                  let ty = (raw["to_y"] as? NSNumber).map({ Int($0.doubleValue) }) else {
                sendResponse(connection: connection, status: 400, body: "{\"error\":\"missing swipe params\"}")
                return
            }
            let dur = (raw["duration_ms"] as? NSNumber).map { Int($0.doubleValue) } ?? 300
            do {
                if let handler = swipeHandler {
                    try await handler(udid, fx, fy, tx, ty, dur)
                }
                sendResponse(connection: connection, status: 200, body: "{\"success\":true}")
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"swipe failed: \(error.localizedDescription)\"}")
            }
            
        case ("POST", "type", ""):
            guard let body = body,
                  let json = try? JSONSerialization.jsonObject(with: body) as? [String: String],
                  let text = json["text"] else {
                sendResponse(connection: connection, status: 400, body: "{\"error\":\"missing text\"}")
                return
            }
            do {
                if let handler = typeHandler {
                    try await handler(udid, text)
                }
                sendResponse(connection: connection, status: 200, body: "{\"success\":true}")
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"type failed\"}")
            }
            
        case ("GET", "apps", ""):
            // For simulators use simctl listapps; for real devices use WDA app list
            let isSimulator = await ctrl?.isSimulatorDevice(udid) ?? true
            if isSimulator {
                let apps = (try? await ctrl?.listApps(udid)) ?? []
                let json = try? JSONEncoder().encode(apps)
                sendResponse(connection: connection, status: 200, contentType: "application/json",
                            bodyData: json ?? Data())
            } else if let wdaApps = try? await listRealDeviceAppsHandler?(udid) {
                let json = try? JSONEncoder().encode(wdaApps)
                sendResponse(connection: connection, status: 200, contentType: "application/json",
                            bodyData: json ?? Data())
            } else {
                sendResponse(connection: connection, status: 501, body: "{\"error\":\"Real device app listing not yet supported — use xcrun devicectl device info files\"}")
            }
            
        case ("POST", "app", "launch"):
            guard let body, let json = try? JSONSerialization.jsonObject(with: body) as? [String: String],
                  let bid = json["bundle_id"] else {
                sendResponse(connection: connection, status: 400, body: "{\"error\":\"missing bundle_id\"}")
                return
            }
            do {
                if let handler = launchAppHandler {
                    try await handler(udid, bid)
                } else {
                    try await ctrl?.launchApp(udid, bundleId: bid)
                }
                sendResponse(connection: connection, status: 200, body: "{\"success\":true}")
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"launch failed: \(error.localizedDescription)\"}")
            }

        case ("POST", "app", "kill"):
            guard let body, let json = try? JSONSerialization.jsonObject(with: body) as? [String: String],
                  let bid = json["bundle_id"] else {
                sendResponse(connection: connection, status: 400, body: "{\"error\":\"missing bundle_id\"}")
                return
            }
            do {
                if let handler = terminateAppHandler {
                    try await handler(udid, bid)
                } else {
                    try await ctrl?.terminateApp(udid, bundleId: bid)
                }
                sendResponse(connection: connection, status: 200, body: "{\"success\":true}")
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"terminate failed: \(error.localizedDescription)\"}")
            }
            
        case ("POST", "app", "install"):
            // body: {"path": "/path/to/app.app"} — simulators only
            guard let ctrl, let body, let json = try? JSONSerialization.jsonObject(with: body) as? [String: String],
                  let path = json["path"], !path.isEmpty else {
                sendResponse(connection: connection, status: 400, body: "{\"error\":\"missing path\"}")
                return
            }
            do {
                try await ctrl.installApp(udid, path: path)
                sendResponse(connection: connection, status: 200, body: "{\"success\":true}")
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"install failed: \(error.localizedDescription)\"}")
            }
            
        case ("POST", "app", "uninstall"):
            // body: {"bundleId": "com.example.app"} — simulators only
            guard let ctrl, let body, let json = try? JSONSerialization.jsonObject(with: body) as? [String: String],
                  let bundleId = json["bundleId"], !bundleId.isEmpty else {
                sendResponse(connection: connection, status: 400, body: "{\"error\":\"missing bundleId\"}")
                return
            }
            do {
                try await ctrl.uninstallApp(udid, bundleId: bundleId)
                sendResponse(connection: connection, status: 200, body: "{\"success\":true}")
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"uninstall failed: \(error.localizedDescription)\"}")
            }
            
        case ("POST", "long_press", ""):
            guard let body, let raw = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let x = (raw["x"] as? NSNumber).map({ Int($0.doubleValue) }),
                  let y = (raw["y"] as? NSNumber).map({ Int($0.doubleValue) }) else {
                sendResponse(connection: connection, status: 400, body: "{\"error\":\"missing x,y\"}")
                return
            }
            let dur = (raw["duration_ms"] as? NSNumber).map { Int($0.doubleValue) } ?? 1000
            do {
                try await longPressHandler?(udid, x, y, dur)
                sendResponse(connection: connection, status: 200, body: "{\"success\":true}")
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"long press failed: \(error.localizedDescription)\"}")
            }
            
        case ("POST", "double_tap", ""):
            guard let body, let raw = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let x = (raw["x"] as? NSNumber).map({ Int($0.doubleValue) }),
                  let y = (raw["y"] as? NSNumber).map({ Int($0.doubleValue) }) else {
                sendResponse(connection: connection, status: 400, body: "{\"error\":\"missing x,y\"}")
                return
            }
            do {
                try await doubleTapHandler?(udid, x, y)
                sendResponse(connection: connection, status: 200, body: "{\"success\":true}")
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"double tap failed: \(error.localizedDescription)\"}")
            }
            
        case ("POST", "pinch", ""):
            guard let body, let raw = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let x = (raw["x"] as? NSNumber).map({ Int($0.doubleValue) }),
                  let y = (raw["y"] as? NSNumber).map({ Int($0.doubleValue) }),
                  let scale = (raw["scale"] as? NSNumber).map({ $0.doubleValue }) else {
                sendResponse(connection: connection, status: 400, body: "{\"error\":\"missing x,y,scale\"}")
                return
            }
            do {
                try await pinchHandler?(udid, x, y, scale)
                sendResponse(connection: connection, status: 200, body: "{\"success\":true}")
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"pinch failed: \(error.localizedDescription)\"}")
            }
            
        case ("POST", "press_key", ""):
            guard let body, let json = try? JSONSerialization.jsonObject(with: body) as? [String: String],
                  let key = json["key"] else {
                sendResponse(connection: connection, status: 400, body: "{\"error\":\"missing key\"}")
                return
            }
            do {
                try await pressKeyHandler?(udid, key)
                sendResponse(connection: connection, status: 200, body: "{\"success\":true}")
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"press key failed: \(error.localizedDescription)\"}")
            }
            
        case ("POST", "orientation", ""):
            guard let body, let json = try? JSONSerialization.jsonObject(with: body) as? [String: String],
                  let orientation = json["orientation"] else {
                sendResponse(connection: connection, status: 400, body: "{\"error\":\"missing orientation\"}")
                return
            }
            do {
                try await orientationHandler?(udid, orientation)
                sendResponse(connection: connection, status: 200, body: "{\"success\":true}")
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"orientation failed: \(error.localizedDescription)\"}")
            }
            
        case ("POST", "tap_element", ""):
            guard let body, let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let text = json["text"] as? String else {
                sendResponse(connection: connection, status: 400, body: "{\"error\":\"missing text\"}")
                return
            }
            do {
                let found = (try await tapElementHandler?(udid, text)) ?? false
                if found == true {
                    sendResponse(connection: connection, status: 200, body: "{\"success\":true}")
                } else {
                    sendResponse(connection: connection, status: 404, body: "{\"error\":\"element not found\"}")
                }
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"tap element failed: \(error.localizedDescription)\"}")
            }
            
        case ("GET", "element", ""):
            // Query: ?text=General (parsed from body for simplicity)
            guard let body, !body.isEmpty,
                  let json = try? JSONSerialization.jsonObject(with: body) as? [String: String],
                  let text = json["text"], !text.isEmpty else {
                sendResponse(connection: connection, status: 400, body: "{\"error\":\"missing text\"}")
                return
            }
            do {
                if let result = try await findElementHandler?(udid, text) as? (Int, Int, Int, Int) {
                    let json = "{\"found\":true,\"x\":\(result.0),\"y\":\(result.1),\"width\":\(result.2),\"height\":\(result.3)}"
                    sendResponse(connection: connection, status: 200, body: json)
                } else {
                    sendResponse(connection: connection, status: 200, body: "{\"found\":false}")
                }
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"element search failed: \(error.localizedDescription)\"}")
            }
            
        case ("POST", "scroll_to", ""):
            guard let body, let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let text = json["text"] as? String else {
                sendResponse(connection: connection, status: 400, body: "{\"error\":\"missing text\"}")
                return
            }
            let dir = (json["direction"] as? String) ?? "down"
            do {
                if let coords = try await scrollToElementHandler?(udid, text, dir) {
                    sendResponse(connection: connection, status: 200,
                                body: "{\"success\":true,\"x\":\(coords.0),\"y\":\(coords.1)}")
                } else {
                    sendResponse(connection: connection, status: 404, body: "{\"error\":\"element not found\"}")
                }
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"scroll to failed: \(error.localizedDescription)\"}")
            }
            
        case ("POST", "scroll", ""):
            guard let body, let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let direction = json["direction"] as? String else {
                sendResponse(connection: connection, status: 400, body: "{\"error\":\"missing direction\"}")
                return
            }
            do {
                try await scrollHandler?(udid, direction)
                sendResponse(connection: connection, status: 200, body: "{\"success\":true}")
            } catch WDAError.invalidDirection(let dir) {
                sendResponse(connection: connection, status: 400, body: "{\"error\":\"invalid direction '\(dir)'. Must be one of: up, down, left, right\"}")
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"scroll failed: \(error.localizedDescription)\"}")
            }
            
        case ("POST", "assert_exists", ""):
            guard let body, let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let text = json["text"] as? String else {
                sendResponse(connection: connection, status: 400, body: "{\"error\":\"missing text\"}")
                return
            }
            let timeout = json["timeout_ms"] as? Int ?? 5000
            do {
                if let pt = try await assertExistsHandler?(udid, text, timeout) {
                    sendResponse(connection: connection, status: 200,
                                body: "{\"success\":true,\"x\":\(pt.0),\"y\":\(pt.1)}")
                } else {
                    sendResponse(connection: connection, status: 404, body: "{\"error\":\"element not found within timeout\"}")
                }
            } catch WDAError.elementNotFound {
                sendResponse(connection: connection, status: 404, body: "{\"error\":\"element not found within timeout\"}")
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"assert exists failed: \(error.localizedDescription)\"}")
            }
            
        case ("POST", "assert_not_exists", ""):
            guard let body, let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let text = json["text"] as? String else {
                sendResponse(connection: connection, status: 400, body: "{\"error\":\"missing text\"}")
                return
            }
            let timeout = json["timeout_ms"] as? Int ?? 3000
            do {
                try await assertNotExistsHandler?(udid, text, timeout)
                sendResponse(connection: connection, status: 200, body: "{\"success\":true}")
            } catch WDAError.elementStillPresent {
                sendResponse(connection: connection, status: 409, body: "{\"error\":\"element still present\"}")
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"assert not exists failed: \(error.localizedDescription)\"}")
            }
            
        case ("POST", "ocr", ""):
            do {
                guard let elements = try await ocrHandler?(udid) else {
                    sendResponse(connection: connection, status: 500, body: "{\"error\":\"ocr failed\"}")
                    return
                }
                let json = try JSONEncoder().encode(elements)
                sendResponse(connection: connection, status: 200, contentType: "application/json", bodyData: json)
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"ocr failed: \(error.localizedDescription)\"}")
            }
            
        case ("POST", "tap_text", ""):
            guard let body, let json = try? JSONSerialization.jsonObject(with: body) as? [String: String],
                  let text = json["text"] else {
                sendResponse(connection: connection, status: 400, body: "{\"error\":\"missing text\"}")
                return
            }
            do {
                let found = (try await tapTextHandler?(udid, text)) ?? false
                sendResponse(connection: connection, status: found == true ? 200 : 404,
                            body: found == true ? "{\"success\":true}" : "{\"error\":\"text not found on screen\"}")
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"tap text failed: \(error.localizedDescription)\"}")
            }
            
        case ("POST", "find_text", ""):
            guard let body, let json = try? JSONSerialization.jsonObject(with: body) as? [String: String],
                  let text = json["text"] else {
                sendResponse(connection: connection, status: 400, body: "{\"error\":\"missing text\"}")
                return
            }
            do {
                guard let (x, y, matched) = try await findTextHandler?(udid, text) else {
                    sendResponse(connection: connection, status: 200, body: "{\"found\":false}")
                    return
                }
                let payload: [String: Any] = ["found": true, "x": x, "y": y, "matched": matched]
                if let data = try? JSONSerialization.data(withJSONObject: payload),
                   let body = String(data: data, encoding: .utf8) {
                    sendResponse(connection: connection, status: 200, body: body)
                } else {
                    sendResponse(connection: connection, status: 500, body: "{\"error\":\"encoding failed\"}")
                }
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"find text failed: \(error.localizedDescription)\"}")
            }
            
        case ("POST", "wait_stable", ""):
            // Compare screenshots until pixel diff < threshold or timeout
            let waitBody = (try? JSONSerialization.jsonObject(with: body ?? Data()) as? [String: Any]) ?? [:]
            let timeout = (waitBody["timeout_ms"] as? NSNumber)?.intValue ?? 5000
            let threshold = (waitBody["threshold_percent"] as? NSNumber)?.doubleValue ?? 2.0
            // wait_stable uses simctl screenshots for simulators; for real devices it
            // uses the WDA screenshot provider when available.
            guard let stable = await waitForStable(ctrl: ctrl, udid: udid,
                                                   timeoutMs: timeout, thresholdPercent: threshold) else {
                sendResponse(connection: connection, status: 500,
                            body: "{\"error\":\"no screenshot could be captured — WDA or simctl screenshot failed\"}")
                return
            }
            sendResponse(connection: connection, status: 200,
                        body: "{\"stable\":\(stable),\"success\":true,\"note\":\"heuristic based on PNG byte comparison\"}")
            
        case ("POST", "open_url", ""):
            guard let body = body,
                  let json = try? JSONSerialization.jsonObject(with: body) as? [String: String],
                  let url = json["url"] else {
                sendResponse(connection: connection, status: 400, body: "{\"error\":\"missing url\"}")
                return
            }
            do {
                try await openURLHandler?(udid, url)
                sendResponse(connection: connection, status: 200, body: "{\"success\":true}")
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"operation failed\"}")
            }
            
        case ("POST", "location", ""):
            guard let body = body,
                  let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let lat = json["lat"] as? Double, let lon = json["lon"] as? Double else {
                sendResponse(connection: connection, status: 400, body: "{\"error\":\"missing lat,lon\"}")
                return
            }
            do {
                try await setLocationHandler?(udid, lat, lon)
                sendResponse(connection: connection, status: 200, body: "{\"success\":true}")
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"operation failed\"}")
            }
            
        case ("DELETE", "location", ""):
            do {
                try await clearLocationHandler?(udid)
                sendResponse(connection: connection, status: 200, body: "{\"success\":true}")
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"operation failed\"}")
            }
            
        case ("GET", "pasteboard", ""), ("GET", "clipboard", ""):
            let text = (try? await pasteboardGetHandler?(udid)) ?? ""
            let payload: [String: String] = ["text": text]
            if let data = try? JSONSerialization.data(withJSONObject: payload),
               let json = String(data: data, encoding: .utf8) {
                sendResponse(connection: connection, status: 200, body: json)
            } else {
                sendResponse(connection: connection, status: 200, body: "{\"text\":\"\"}")
            }
            
        case ("POST", "pasteboard", ""), ("POST", "clipboard", ""):
            guard let body = body,
                  let json = try? JSONSerialization.jsonObject(with: body) as? [String: String],
                  let text = json["text"] else {
                sendResponse(connection: connection, status: 400, body: "{\"error\":\"missing text\"}")
                return
            }
            do {
                try await pasteboardSetHandler?(udid, text)
                sendResponse(connection: connection, status: 200, body: "{\"success\":true}")
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"operation failed\"}")
            }
            
        case ("POST", "push", ""):
            guard let body = body,
                  let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                  let bundleId = json["bundle_id"] as? String,
                  let payload = json["payload"] as? [String: Any] else {
                sendResponse(connection: connection, status: 400, body: "{\"error\":\"missing bundle_id or payload\"}")
                return
            }
            do {
                try await pushNotificationHandler?(udid, bundleId, payload)
                sendResponse(connection: connection, status: 200, body: "{\"success\":true}")
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"operation failed\"}")
            }
            
        case ("POST", "privacy", ""):
            guard let body = body,
                  let json = try? JSONSerialization.jsonObject(with: body) as? [String: String],
                  let action = json["action"], let service = json["service"],
                  let bundleId = json["bundle_id"] else {
                sendResponse(connection: connection, status: 400, body: "{\"error\":\"missing action,service,bundle_id\"}")
                return
            }
            do {
                try await privacyHandler?(udid, action, service, bundleId)
                sendResponse(connection: connection, status: 200, body: "{\"success\":true}")
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"operation failed\"}")
            }
            
        case ("POST", "status_bar", ""):
            let statusBody = (try? JSONSerialization.jsonObject(with: body ?? Data()) as? [String: Any])
            let time = statusBody?["time"] as? String
            let batteryState = statusBody?["battery_state"] as? String
            let batteryLevel = statusBody?["battery_level"] as? Int
            let wifiBars = statusBody?["wifi_bars"] as? Int
            do {
                try await setStatusBarHandler?(udid, time, batteryState, batteryLevel, wifiBars)
                sendResponse(connection: connection, status: 200, body: "{\"success\":true}")
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"operation failed\"}")
            }
            
        case ("DELETE", "status_bar", ""):
            do {
                try await clearStatusBarHandler?(udid)
                sendResponse(connection: connection, status: 200, body: "{\"success\":true}")
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"operation failed\"}")
            }
            
        case ("GET", "info", ""):
            if let info = await deviceInfoHandler?(udid),
               let data = try? JSONSerialization.data(withJSONObject: info),
               let json = String(data: data, encoding: .utf8) {
                sendResponse(connection: connection, status: 200, body: json)
            } else {
                sendResponse(connection: connection, status: 404, body: "{\"error\":\"device not found\"}")
            }

        case ("GET", "wda_status", ""):
            let status = await wdaStatusHandler?(udid) ?? ["ready": false, "udid": udid]
            if let json = try? JSONSerialization.data(withJSONObject: status),
               let str = String(data: json, encoding: .utf8) {
                sendResponse(connection: connection, status: 200, body: str)
            } else {
                sendResponse(connection: connection, status: 200, body: "{\"ready\":false}")
            }

        case ("GET", "screen_size", ""):
            do {
                if let sz = try await screenSizeHandler?(udid) {
                    sendResponse(connection: connection, status: 200,
                                body: "{\"width\":\(sz.0),\"height\":\(sz.1),\"success\":true}")
                } else {
                    sendResponse(connection: connection, status: 503, body: "{\"error\":\"not available\"}")
                }
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"screen size failed\"}")
            }

        case ("GET", "battery", ""):
            do {
                if let info = try await batteryHandler?(udid),
                   let json = try? JSONSerialization.data(withJSONObject: info),
                   let str = String(data: json, encoding: .utf8) {
                    sendResponse(connection: connection, status: 200, body: str)
                } else {
                    sendResponse(connection: connection, status: 503, body: "{\"error\":\"not available\"}")
                }
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"battery info failed\"}")
            }

        case ("POST", "home", ""):
            do {
                try await homeButtonHandler?(udid)
                sendResponse(connection: connection, status: 200, body: "{\"success\":true}")
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"operation failed\"}")
            }

        case ("POST", "keyboard", ""):
            guard let body, let json = try? JSONSerialization.jsonObject(with: body) as? [String: String],
                  let key = json["key"] else {
                sendResponse(connection: connection, status: 400, body: "{\"error\":\"missing key\"}")
                return
            }
            do {
                try await keyboardHandler?(udid, key)
                sendResponse(connection: connection, status: 200, body: "{\"success\":true}")
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"keyboard key failed: \(error.localizedDescription)\"}")
            }

        case ("POST", "keyboard", "dismiss"):
            do {
                try await dismissKeyboardHandler?(udid)
                sendResponse(connection: connection, status: 200, body: "{\"success\":true}")
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"dismiss keyboard failed: \(error.localizedDescription)\"}")
            }

        case ("POST", "alert", let alertAction) where ["accept", "deny", "dismiss"].contains(alertAction):
            do {
                try await alertHandler?(udid, alertAction)
                sendResponse(connection: connection, status: 200, body: "{\"success\":true}")
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"alert \(alertAction) failed: \(error.localizedDescription)\"}")
            }

        case ("POST", "shake", ""):
            do {
                try await shakeHandler?(udid)
                sendResponse(connection: connection, status: 200, body: "{\"success\":true}")
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"shake failed: \(error.localizedDescription)\"}")
            }

        case ("POST", "record", "start"):
            // body: {"path": "/tmp/cajun_record.mov"} — output path (optional)
            guard let ctrl = ctrl else {
                sendResponse(connection: connection, status: 503, body: "{\"error\":\"controller not ready\"}")
                return
            }
            let outPath: String
            if let body,
               let json = try? JSONSerialization.jsonObject(with: body) as? [String: String],
               let path = json["path"], !path.isEmpty {
                outPath = path
            } else {
                outPath = FileManager.default.temporaryDirectory
                    .appendingPathComponent("cajun_record_\(udid).mov").path
            }
            do {
                // Stop any existing recording first
                stopRecording(udid: udid)
                let proc = try ctrl.startVideoRecording(udid: udid, outputPath: outPath)
                withRecordings { $0[udid] = proc }
                sendResponse(connection: connection, status: 200,
                            body: "{\"success\":true,\"path\":\"\(outPath)\",\"pid\":\(proc.processIdentifier)}")
            } catch {
                sendResponse(connection: connection, status: 500,
                            body: "{\"error\":\"record start failed: \(error.localizedDescription)\"}")
            }

        case ("POST", "record", "stop"):
            guard let ctrl = ctrl else {
                sendResponse(connection: connection, status: 503, body: "{\"error\":\"controller not ready\"}")
                return
            }
            let proc = withRecordings { dict -> Process? in
                let p = dict[udid]; dict[udid] = nil; return p
            }
            guard let proc else {
                sendResponse(connection: connection, status: 404, body: "{\"error\":\"no active recording\"}")
                return
            }
            ctrl.stopVideoRecording(proc)
            sendResponse(connection: connection, status: 200, body: "{\"success\":true}")

        default:
            sendResponse(connection: connection, status: 404, body: "{\"error\":\"route not found\"}")
        }
    }
    
    // Guards a real-device route that needs WDA. For simulators always passes.
    // For real devices, checks wdaStatusHandler; if not ready, responds 503 with
    // install guidance and returns false so the caller skips the operation.
    private func wdaReadyGuard(udid: String, connection: NWConnection) async -> Bool {
        let isSimulator = await simulatorController?.isSimulatorDevice(udid) ?? true
        if isSimulator { return true }
        let status = await wdaStatusHandler?(udid) ?? ["ready": false]
        guard (status["ready"] as? Bool) == true else {
            sendResponse(connection: connection, status: 503,
                        body: "{\"error\":\"WDA not running\",\"hint\":\"Open CajunControl, tap the install button on the device, then re-select the device\"}")
            return false
        }
        return true
    }

    private func sendResponse(connection: NWConnection, status: Int,
                              contentType: String = "application/json",
                              body: String) {
        let bodyData = body.data(using: .utf8) ?? Data()
        sendResponse(connection: connection, status: status, contentType: contentType, bodyData: bodyData)
    }
    
    private func sendResponse(connection: NWConnection, status: Int,
                              contentType: String = "application/json",
                              bodyData: Data) {
        let statusText = status == 200 ? "OK" : status == 404 ? "Not Found" : status == 400 ? "Bad Request" : status == 409 ? "Conflict" : status == 503 ? "Service Unavailable" : "Error"
        // CORS restricted to null origin (local file / curl) only — prevents cross-site reads from browser tabs
        let header = "HTTP/1.1 \(status) \(statusText)\r\nContent-Type: \(contentType)\r\nContent-Length: \(bodyData.count)\r\nAccess-Control-Allow-Origin: null\r\nConnection: close\r\n\r\n"
        var responseData = header.data(using: .utf8)!
        responseData.append(bodyData)
        connection.send(content: responseData, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
    
    // Returns:
    //   true  — screens settled below the threshold before the timeout
    //   false — screenshots were captured but never settled within the timeout
    //   nil   — no screenshot could be captured at all (WDA/simctl unreachable)
    private func waitForStable(ctrl: SimulatorController?, udid: String, timeoutMs: Int, thresholdPercent: Double) async -> Bool? {
        let deadline = Date().addingTimeInterval(Double(timeoutMs) / 1000)
        var prevData: Data? = nil
        var capturedAny = false
        while Date() < deadline {
            let data: Data?
            if let provider = waitStableScreenshotProvider {
                data = (try? await provider(udid))
            } else if let ctrl {
                data = (try? await ctrl.screenshot(udid))
            } else {
                data = nil
            }
            guard let data else {
                if Task.isCancelled { return capturedAny ? false : nil }
                try? await Task.sleep(nanoseconds: 300_000_000)
                continue
            }
            capturedAny = true
            if let prev = prevData {
                let diff = pixelDiffPercent(prev, data)
                if diff < thresholdPercent { return true }
            }
            prevData = data
            if Task.isCancelled { return capturedAny ? false : nil }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        return capturedAny ? false : nil
    }

    // Fast pixel diff: compare raw PNG bytes as a proxy for pixel similarity
    // Not perfect but fast without importing Core Image
    private func pixelDiffPercent(_ a: Data, _ b: Data) -> Double {
        guard a.count == b.count, a.count > 0 else { return 100 }
        var diff = 0
        let step = max(1, a.count / 10000) // sample at most 10k bytes
        var i = 0
        var total = 0
        while i < a.count {
            diff += abs(Int(a[i]) - Int(b[i]))
            total += 255
            i += step
        }
        return Double(diff) / Double(total) * 100
    }
    
    private func stopRecording(udid: String) {
        let proc = withRecordings { dict -> Process? in
            let p = dict[udid]; dict[udid] = nil; return p
        }
        if let proc {
            simulatorController?.stopVideoRecording(proc)
        }
    }
}
