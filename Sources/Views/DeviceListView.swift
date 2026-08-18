import SwiftUI

struct DeviceListView: View {
    @ObservedObject var controller: SimulatorController
    @Binding var selectedId: String?
    var onSelect: (SimDevice) -> Void
    
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Devices")
                    .font(.headline)
                Spacer()
                Button {
                    Task { await controller.refresh() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .disabled(controller.isRefreshing)
            }
            .padding(10)
            
            Divider()
            
            if controller.devices.isEmpty {
                Text("No devices found")
                    .foregroundStyle(.secondary)
                    .padding()
            } else {
                List(controller.devices, selection: $selectedId) { device in
                    DeviceRow(device: device, isSelected: selectedId == device.id,
                              onBoot: {
                                  Task {
                                      try? await controller.boot(device.udid)
                                      try? await Task.sleep(nanoseconds: 2_000_000_000)
                                      await controller.refresh()
                                      if let booted = controller.devices.first(where: { $0.udid == device.udid }) {
                                          onSelect(booted)
                                      }
                                  }
                              },
                              onShutdown: {
                                  Task {
                                      try? await controller.shutdown(device.udid)
                                      try? await Task.sleep(nanoseconds: 1_000_000_000)
                                      await controller.refresh()
                                  }
                              })
                    .onTapGesture { onSelect(device) }
                }
                .listStyle(.sidebar)
            }
        }
    }
}

struct DeviceRow: View {
    let device: SimDevice
    let isSelected: Bool
    var onBoot: () -> Void
    var onShutdown: () -> Void
    
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Circle()
                    .fill(device.isBooted ? Color.green : Color.secondary.opacity(0.4))
                    .frame(width: 8, height: 8)
                Text(device.name)
                    .font(.system(size: 13))
                Spacer()
                // Boot/Stop only applies to simulators — simctl can't control real USB devices
                if device.isSimulator {
                    if device.isBooted {
                        Button("Stop", action: onShutdown)
                            .buttonStyle(.borderless)
                            .font(.system(size: 11))
                            .foregroundStyle(.red)
                    } else {
                        Button("Boot", action: onBoot)
                            .buttonStyle(.borderless)
                            .font(.system(size: 11))
                            .foregroundStyle(.blue)
                    }
                }
            }
            Text(device.osVersion)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}

// Full-area dim + centered card shown in the main view area when a real device
// is selected but WDA never becomes ready (wda_status ready=false after 15s).
struct WDAInstallOverlay: View {
    var onInstall: () -> Void
    var onDismiss: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.55)
            WDAInstallCard(onInstall: onInstall, onDismiss: onDismiss)
                .padding(24)
        }
        .ignoresSafeArea()
    }
}

// Full-area dim + centered card shown while WDA is being launched/installed on
// a real device. Tells the user the first-time install takes ~60s instead of
// leaving them staring at a bare spinner.
struct WDAInstallingOverlay: View {
    var deviceName: String
    // Live phase text from the in-app installer ("Compiling…", "Signing…",
    // "Installing…"). When nil the overlay shows the generic first-time hint.
    var phaseText: String? = nil

    var body: some View {
        ZStack {
            Color.black.opacity(0.55)
            VStack(spacing: 16) {
                ProgressView()
                    .controlSize(.large)
                    .scaleEffect(1.4)
                Text("Installing WebDriverAgent on \(deviceName)…")
                    .font(.headline)
                    .multilineTextAlignment(.center)
                if let phaseText {
                    Text(phaseText)
                        .font(.system(.subheadline, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                } else {
                    Text("This takes ~60s, first time only.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(28)
            .frame(maxWidth: 360)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(.regularMaterial)
                    .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
            )
        }
        .ignoresSafeArea()
    }
}

// Styled card that installs WDA entirely in-app — builds it via xcodebuild with
// live progress and installs it on the device. No terminal involved.
struct WDAInstallCard: View {
    var onInstall: () -> Void
    var onDismiss: () -> Void

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 34))
                .foregroundStyle(.orange)

            Text("WDA not installed on this device")
                .font(.headline)

            Text("WebDriverAgent isn't running. Install it below to build and install it on this device, then select the device again.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Button {
                onInstall()
            } label: {
                Label("Install WDA", systemImage: "arrow.down.circle")
                    .frame(minWidth: 150)
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)

            Button("Dismiss", action: onDismiss)
                .buttonStyle(.borderless)
                .font(.caption)
        }
        .padding(28)
        .frame(maxWidth: 360)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(.regularMaterial)
                .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
        )
    }
}
