import SwiftUI

struct DeviceListView: View {
    @ObservedObject var controller: SimulatorController
    @Binding var selectedId: String?
    var onCopyWDACommand: () -> Void = {}
    var onDismissWDA: () -> Void = {}
    var wdaBannerVisible = false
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
            
            if wdaBannerVisible {
                WDAInstallBanner(onCopy: onCopyWDACommand, onDismiss: onDismissWDA)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 8)
            }
            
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

// Banner shown when a real device is selected but WDA never becomes ready
// (wda_status ready=false after 15s). Offers a one-click way to copy the
// install command to the clipboard.
struct WDAInstallBanner: View {
    var onCopy: () -> Void
    var onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text("WDA not installed — run: cajunctl install-wda")
                .font(.system(size: 11))
                .foregroundStyle(.primary)
            Spacer()
            Button("Copy", action: onCopy)
                .buttonStyle(.bordered)
                .font(.system(size: 11))
            Button {
                onDismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
            }
            .buttonStyle(.borderless)
            .help("Dismiss")
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.orange.opacity(0.12))
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(Color.orange.opacity(0.5), lineWidth: 1)
                )
        )
    }
}
