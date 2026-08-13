import SwiftUI

struct ScreenView: View {
    @ObservedObject var poller: ScreenshotPoller
    var isRealDevice: Bool = false

    var body: some View {
        ZStack {
            Color.black
            if let img = poller.currentImage {
                img
                    .resizable()
                    .scaledToFit()
            } else if isRealDevice && poller.screenshotProvider != nil {
                // Real device selected but WDA session not yet established
                VStack(spacing: 12) {
                    ProgressView()
                        .scaleEffect(1.5)
                    Text("Connecting to device…")
                        .foregroundStyle(.secondary)
                    Text("First connection takes ~30s while WDA starts")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "iphone")
                        .font(.system(size: 48))
                        .foregroundStyle(.secondary)
                    Text("No device selected or device not booted")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(minWidth: 300, minHeight: 500)
    }
}
