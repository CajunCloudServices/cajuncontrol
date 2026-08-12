import SwiftUI

struct ScreenView: View {
    @ObservedObject var poller: ScreenshotPoller
    
    var body: some View {
        ZStack {
            Color.black
            if let img = poller.currentImage {
                img
                    .resizable()
                    .scaledToFit()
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
