import SwiftUI

struct ScreenView: View {
    @ObservedObject var poller: ScreenshotPoller
    var device: SimDevice?
    var wdaReady = false
    var wdaError: String?
    var deviceConnectionState: DeviceConnectionState = .idle
    var onCopyWDACommand: () -> Void = {}
    var onCopyReconnectCommand: () -> Void = {}
    var onDismissWDAError: () -> Void = {}
    @Binding var tapX: String
    @Binding var tapY: String

    var body: some View {
        ZStack {
            Color.black
            if let img = poller.currentImage {
                GeometryReader { geo in
                    ZStack {
                        img
                            .resizable()
                            .scaledToFit()
                            .frame(width: geo.size.width, height: geo.size.height)
                            .onTapGesture(count: 1, coordinateSpace: .local) { location in
                                let size = poller.deviceSize
                                let device = Self.devicePoint(from: location, in: geo.size, deviceSize: size)
                                tapX = String(Self.clampToDevice(device.x, maxValue: size.width))
                                tapY = String(Self.clampToDevice(device.y, maxValue: size.height))
                            }

                        if let tx = Int(tapX), let ty = Int(tapY) {
                            TapCrosshair(
                                tapX: tx, tapY: ty,
                                deviceSize: poller.deviceSize,
                                viewSize: geo.size
                            )
                        }
                    }
                }
            } else if let device = device {
                // A device is selected but no frame has arrived yet.
                if device.isSimulator {
                    if device.isBooted {
                        connectingView(title: "Connecting to simulator…",
                                       caption: nil)
                    } else {
                        notBootedView(device)
                    }
                } else if let wdaError = wdaError {
                    // WDA launch/connection failed — show the specific error
                    // (with the install command) instead of a forever spinner.
                    wdaErrorView(device, message: wdaError)
                } else if deviceConnectionState == .installingWDA {
                    connectingView(title: "Installing WebDriverAgent…",
                                   caption: "First time only — takes ~60s. Your phone may show a white screen.")
                } else if wdaReady {
                    connectingView(title: "Connecting to device…",
                                   caption: "First connection takes ~30s while WDA starts")
                } else {
                    wdaNotConnectedView(device)
                }
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "iphone").font(.system(size: 48)).foregroundStyle(.secondary)
                    Text("No device selected").foregroundStyle(.secondary)
                    Text("Pick a simulator or iPhone from the sidebar")
                        .font(.caption).foregroundStyle(.tertiary)
                }
            }
        }
        .frame(minWidth: 300, minHeight: 500)
    }

    private func wdaErrorView(_ device: SimDevice, message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 40))
                .foregroundStyle(.orange)
            Text("WDA connection failed")
                .font(.headline)
            Text("\(device.name) couldn't start WebDriverAgent. \(message)")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
            HStack {
                Button("Copy install command") { onCopyWDACommand() }
                Button("Dismiss") { onDismissWDAError() }
                    .buttonStyle(.borderless)
            }
        }
        .padding(24)
    }

    private func connectingView(title: String, caption: String?) -> some View {
        VStack(spacing: 12) {
            ProgressView().scaleEffect(1.5)
            Text(title).foregroundStyle(.secondary)
            if let caption {
                Text(caption).font(.caption).foregroundStyle(.tertiary)
            }
        }
    }

    private func notBootedView(_ device: SimDevice) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "iphone").font(.system(size: 48)).foregroundStyle(.secondary)
            Text("Simulator not booted").foregroundStyle(.secondary)
            Text("Click “Boot” next to \(device.name) in the sidebar to start it.")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
        .padding(24)
    }

    private func wdaNotConnectedView(_ device: SimDevice) -> some View {
        VStack(spacing: 14) {
            ProgressView().scaleEffect(1.5)
            Text("Connecting to \(device.name)…")
                .foregroundStyle(.secondary)
            Text("Setting up WebDriverAgent for the first time — this takes about 60 seconds.")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
        }
        .padding(24)
    }

    private static func devicePoint(from viewPoint: CGPoint, in viewSize: CGSize, deviceSize: CGSize) -> CGPoint {
        let imgAspect = deviceSize.width / deviceSize.height
        let viewAspect = viewSize.width / viewSize.height
        let imgW: CGFloat
        let imgH: CGFloat
        if imgAspect > viewAspect {
            imgW = viewSize.width
            imgH = viewSize.width / imgAspect
        } else {
            imgH = viewSize.height
            imgW = viewSize.height * imgAspect
        }
        let offsetX = (viewSize.width - imgW) / 2
        let offsetY = (viewSize.height - imgH) / 2
        return CGPoint(
            x: (viewPoint.x - offsetX) / imgW * deviceSize.width,
            y: (viewPoint.y - offsetY) / imgH * deviceSize.height
        )
    }

    private static func clampToDevice(_ v: CGFloat, maxValue: CGFloat) -> Int {
        min(max(Int(v.rounded()), 0), Int(maxValue))
    }
}

private struct TapCrosshair: View {
    let tapX: Int
    let tapY: Int
    let deviceSize: CGSize
    let viewSize: CGSize

    private var screenPoint: CGPoint {
        let imgAspect = deviceSize.width / deviceSize.height
        let viewAspect = viewSize.width / viewSize.height
        let imgW: CGFloat
        let imgH: CGFloat
        if imgAspect > viewAspect {
            imgW = viewSize.width
            imgH = viewSize.width / imgAspect
        } else {
            imgH = viewSize.height
            imgW = viewSize.height * imgAspect
        }
        let offsetX = (viewSize.width - imgW) / 2
        let offsetY = (viewSize.height - imgH) / 2
        return CGPoint(
            x: offsetX + imgW * CGFloat(tapX) / deviceSize.width,
            y: offsetY + imgH * CGFloat(tapY) / deviceSize.height
        )
    }

    var body: some View {
        let pt = screenPoint
        ZStack {
            Circle()
                .stroke(Color.red, lineWidth: 2)
                .frame(width: 20, height: 20)
                .position(pt)

            Path { p in
                p.move(to: CGPoint(x: pt.x - 14, y: pt.y))
                p.addLine(to: CGPoint(x: pt.x + 14, y: pt.y))
                p.move(to: CGPoint(x: pt.x, y: pt.y - 14))
                p.addLine(to: CGPoint(x: pt.x, y: pt.y + 14))
            }
            .stroke(Color.red, lineWidth: 1.5)

            Text("\(tapX), \(tapY)")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white)
                .padding(3)
                .background(Color.red.opacity(0.85))
                .cornerRadius(3)
                .position(
                    x: min(max(pt.x + 22, 30), viewSize.width - 30),
                    y: min(max(pt.y - 16, 10), viewSize.height - 10)
                )
        }
    }
}
