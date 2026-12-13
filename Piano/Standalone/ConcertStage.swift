import SwiftUI

#if os(macOS)
import AppKit

/// NSWindow also restores a saved size from earlier versions. Normalize that
/// once on attachment, then let AppKit constrain live resizes.
struct InstrumentWindow: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Anchor() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class Anchor: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            DispatchQueue.main.async { [weak window] in
                guard let window, !window.styleMask.contains(.fullScreen) else { return }
                let visible = window.screen?.visibleFrame ?? window.frame
                let width = min(window.frame.width, visible.width, floor(visible.height * 4 / 3))
                var frame = window.frame
                frame.origin.y = frame.maxY - width * 0.75
                frame.size = NSSize(width: width, height: width * 0.75)
                window.aspectRatio = NSSize(width: 4, height: 3)
                window.setFrame(window.constrainFrameRect(frame, to: window.screen), display: true)
            }
        }
    }
}
#endif

struct ConcertStage: View {
    let title: String?

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let portrait = size.width < size.height * 1.18
            // Anchor the crop near the keyboard so the lid and feet stay
            // visible as the available height changes with the transport.
            let aspect: CGFloat = portrait ? 2 / 3 : 2.4
            let zoom: CGFloat = portrait ? 1 : 1.28
            let height = max(size.height, size.width / aspect) * zoom
            Image(portrait ? "ConcertPortrait" : "ConcertHall")
                .resizable()
                .scaledToFill()
                .frame(width: size.width, height: height)
                .offset(y: (height - size.height) * (portrait ? -0.23 : -0.20))
                .frame(width: size.width, height: size.height)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(.white.opacity(0.16))
                }
                .accessibilityHidden(true)
                .overlay {
                    if let title {
                        Text(verbatim: title)
                            .font(.system(size: min(36, max(20, size.width * 0.055)), weight: .semibold))
                            .foregroundStyle(.white)
                            .multilineTextAlignment(.center)
                            .lineLimit(3)
                            .minimumScaleFactor(0.7)
                            .shadow(color: .black.opacity(0.90), radius: 2, y: 1)
                            .shadow(color: .black.opacity(0.75), radius: 6, y: 3)
                            .padding(.horizontal, 32)
                            .accessibilityIdentifier("player.title")
                    }
                }
        }
        // The image extends beyond its visual crop and can overlap the tab bar.
        .allowsHitTesting(false)
    }
}
