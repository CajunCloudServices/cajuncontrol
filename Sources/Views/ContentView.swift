import SwiftUI

struct ContentView: View {
    @State private var model = AppModel()
    @State private var tapX = "100"
    @State private var tapY = "400"
    
    var body: some View {
        NavigationSplitView {
            DeviceListView(
                controller: model.controller,
                selectedId: Binding(
                    get: { model.selectedDevice?.id },
                    set: { newId in
                        if let newId,
                           let device = model.controller.devices.first(where: { $0.udid == newId }) {
                            model.selectDevice(device)
                        }
                    }
                )
            ) { device in
                model.selectDevice(device)
            }
            .frame(minWidth: 200)
        } detail: {
            HSplitView {
                // Resolve live state (boot, WDA) from the freshest device list so
                // the placeholder updates when the device comes/goes.
                let liveDevice = model.selectedDevice.flatMap { sel in
                    model.controller.devices.first { $0.udid == sel.udid }
                } ?? model.selectedDevice
                ScreenView(poller: model.poller,
                           device: liveDevice,
                           connectionState: model.deviceConnectionState,
                           onInstallWDA: { model.installWDA() },
                           onDismissError: { model.dismissWDAError() },
                           tapX: $tapX,
                           tapY: $tapY)
                    .frame(minWidth: 250)
                    .overlay {
                        // The WDA install overlays are driven by the same observed
                        // connection state as the placeholder beneath them.
                        switch model.deviceConnectionState {
                        case .installingWDA:
                            WDAInstallingOverlay(deviceName: model.selectedDevice?.name ?? "this device",
                                                 phaseText: model.wdaInstallProgress)
                        case .needsInstall:
                            WDAInstallOverlay(
                                onInstall: { model.installWDA() },
                                onDismiss: { model.dismissWDAInstallBanner() }
                            )
                        default:
                            EmptyView()
                        }
                    }
                
                VStack(spacing: 0) {
                    // Server status bar
                    HStack {
                        Circle()
                            .fill(model.serverRunning ? Color.green : Color.orange)
                            .frame(width: 8, height: 8)
                        Text(model.serverError ?? (model.serverRunning ? "API: localhost:7070" : "API server stopped"))
                            .font(.caption)
                            .foregroundStyle(model.serverError != nil ? Color.red : Color.secondary)
                        Spacer()
                        Button(model.serverRunning ? "Stop" : "Start") {
                            if model.serverRunning {
                                model.stopServer()
                            } else {
                                model.startServer()
                            }
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                    }
                    .padding(8)
                    .background(.bar)
                    
                    Divider()
                    
                    ControlPanelView(
                        udid: model.selectedDevice?.udid,
                        appModel: model,
                        tapX: $tapX,
                        tapY: $tapY
                    )
                }
                .frame(minWidth: 200, maxWidth: 280)
            }
        }
        .task {
            await model.start()
        }
    }
}
