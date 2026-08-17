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
