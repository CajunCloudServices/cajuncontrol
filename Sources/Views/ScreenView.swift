import SwiftUI

struct ScreenView: View {
    @ObservedObject var poller: ScreenshotPoller
    var isRealDevice: Bool = false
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
            } else if isRealDevice && poller.screenshotProvider != nil {
                VStack(spacing: 12) {
                    ProgressView().scaleEffect(1.5)
                    Text("Connecting to device…").foregroundStyle(.secondary)
                    Text("First connection takes ~30s while WDA starts")
                        .font(.caption).foregroundStyle(.tertiary)
                }
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "iphone").font(.system(size: 48)).foregroundStyle(.secondary)
                    Text("No device selected or device not booted").foregroundStyle(.secondary)
                }
            }
        }
        .frame(minWidth: 300, minHeight: 500)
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
