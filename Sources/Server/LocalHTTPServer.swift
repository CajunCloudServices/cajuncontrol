import Foundation
import Network

final class LocalHTTPServer: @unchecked Sendable {
    private var listener: NWListener?
    private(set) var port: UInt16 = 7070
    var isRunning = false
    
    // Injected dependencies (set before start())
    var simulatorController: SimulatorController?
    var touchInjector: TouchInjector?
    var screenshotPoller: ScreenshotPoller?
    
    func start() throws {
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { return }
        listener = try NWListener(using: params, on: nwPort)
        listener?.newConnectionHandler = { [weak self] conn in
            self?.handle(conn)
        }
        listener?.stateUpdateHandler = { [weak self] state in
            self?.isRunning = (state == .ready)
        }
        listener?.start(queue: .global(qos: .background))
        isRunning = true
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
        guard let requestLine = lines.first else { return }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return }
        let method = String(parts[0])
        let path = String(parts[1])
        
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
        let injector = touchInjector
        
        // GET /devices
        if method == "GET" && path == "/devices" {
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
        
        switch (method, action, subAction) {
        case ("POST", "boot", ""):
            try? await ctrl?.boot(udid)
            sendResponse(connection: connection, status: 200, body: "{\"success\":true}")
            
        case ("POST", "shutdown", ""):
            try? await ctrl?.shutdown(udid)
            sendResponse(connection: connection, status: 200, body: "{\"success\":true}")
            
        case ("GET", "screenshot", ""):
            do {
                let imgData = try await ctrl!.screenshot(udid)
                sendResponse(connection: connection, status: 200, contentType: "image/png", bodyData: imgData)
            } catch {
                sendResponse(connection: connection, status: 500, body: "{\"error\":\"screenshot failed\"}")
            }
            
        case ("POST", "tap", ""):
            // body: {"x": 100, "y": 200}
            guard let body = body,
                  let json = try? JSONSerialization.jsonObject(with: body) as? [String: Int],
                  let x = json["x"], let y = json["y"] else {
                sendResponse(connection: connection, status: 400, body: "{\"error\":\"missing x,y\"}")
                return
            }
            await MainActor.run {
                guard let winFrame = injector?.simulatorWindowFrame(for: udid),
                      let poller = screenshotPoller else { return }
                injector?.tap(x: x, y: y, deviceSize: poller.deviceSize, windowFrame: winFrame)
            }
            sendResponse(connection: connection, status: 200, body: "{\"success\":true}")
            
        case ("POST", "swipe", ""):
            guard let body = body,
                  let json = try? JSONSerialization.jsonObject(with: body) as? [String: Int],
                  let fx = json["from_x"], let fy = json["from_y"],
                  let tx = json["to_x"], let ty = json["to_y"] else {
                sendResponse(connection: connection, status: 400, body: "{\"error\":\"missing swipe params\"}")
                return
            }
            let dur = json["duration_ms"] ?? 300
            await MainActor.run {
                guard let winFrame = injector?.simulatorWindowFrame(for: udid),
                      let poller = screenshotPoller else { return }
                injector?.swipe(fromX: fx, fromY: fy, toX: tx, toY: ty,
                               deviceSize: poller.deviceSize, windowFrame: winFrame, durationMs: dur)
            }
            sendResponse(connection: connection, status: 200, body: "{\"success\":true}")
            
        case ("POST", "type", ""):
            guard let body = body,
                  let json = try? JSONSerialization.jsonObject(with: body) as? [String: String],
                  let text = json["text"] else {
                sendResponse(connection: connection, status: 400, body: "{\"error\":\"missing text\"}")
                return
            }
            await MainActor.run {
                injector?.typeText(text)
            }
            sendResponse(connection: connection, status: 200, body: "{\"success\":true}")
            
        case ("GET", "apps", ""):
            let apps = (try? await ctrl?.listApps(udid)) ?? []
            let json = try? JSONEncoder().encode(apps)
            sendResponse(connection: connection, status: 200, contentType: "application/json",
                        bodyData: json ?? Data())
            
        case ("POST", "app", "launch"):
            guard let body = body,
                  let json = try? JSONSerialization.jsonObject(with: body) as? [String: String],
                  let bid = json["bundle_id"] else {
                sendResponse(connection: connection, status: 400, body: "{\"error\":\"missing bundle_id\"}")
                return
            }
            try? await ctrl?.launchApp(udid, bundleId: bid)
            sendResponse(connection: connection, status: 200, body: "{\"success\":true}")
            
        case ("POST", "app", "kill"):
            guard let body = body,
                  let json = try? JSONSerialization.jsonObject(with: body) as? [String: String],
                  let bid = json["bundle_id"] else {
                sendResponse(connection: connection, status: 400, body: "{\"error\":\"missing bundle_id\"}")
                return
            }
            try? await ctrl?.terminateApp(udid, bundleId: bid)
            sendResponse(connection: connection, status: 200, body: "{\"success\":true}")
            
        default:
            sendResponse(connection: connection, status: 404, body: "{\"error\":\"route not found\"}")
        }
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
        let header = "HTTP/1.1 \(status) OK\r\nContent-Type: \(contentType)\r\nContent-Length: \(bodyData.count)\r\nAccess-Control-Allow-Origin: *\r\nConnection: close\r\n\r\n"
        var responseData = header.data(using: .utf8)!
        responseData.append(bodyData)
        connection.send(content: responseData, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
