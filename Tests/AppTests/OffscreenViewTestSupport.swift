import AppKit
import Foundation
import SwiftUI

/// Shared offscreen rendering and view-tree inspection helpers for app-layer UI and animation tests.
@MainActor
final class OffscreenWindowHost {
    let window: NSWindow
    let contentView: NSView

    init<V: View>(rootView: V, width: CGFloat, height: CGFloat) {
        let window = NSWindow(
            contentRect: NSRect(x: -4000, y: -4000, width: width, height: height),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        let host = NSHostingView(rootView: rootView.frame(width: width, height: height))
        host.wantsLayer = true
        window.contentView = host
        window.layoutIfNeeded()
        host.layoutSubtreeIfNeeded()
        self.window = window
        self.contentView = host
    }

    func layout() {
        window.layoutIfNeeded()
        contentView.layoutSubtreeIfNeeded()
    }

    func containsView<T: NSView>(_ type: T.Type) -> Bool {
        Self.containsView(type, in: contentView)
    }

    static func containsView<T: NSView>(_ type: T.Type, in view: NSView) -> Bool {
        if view is T { return true }
        return view.subviews.contains { containsView(type, in: $0) }
    }

    /// Captures the hosted view into an sRGB bitmap without requiring the window to be on screen.
    func snapshotBitmap() -> NSBitmapImageRep? {
        layout()
        let bounds = contentView.bounds
        guard bounds.width > 0, bounds.height > 0,
              let rep = contentView.bitmapImageRepForCachingDisplay(in: bounds) else {
            return nil
        }
        contentView.cacheDisplay(in: bounds, to: rep)
        return rep
    }

    /// Counts pixels that differ significantly from the top-left corner's background color.
    /// A view that drops into a completely blank intermediate frame reports near-zero foreground pixels.
    func distinctForegroundPixelCount(tolerance: Int = 12, sampleStep: Int = 4) -> Int {
        guard let rep = snapshotBitmap(),
              let cgImage = rep.cgImage else {
            return 0
        }
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return 0 }

        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return 0
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        let bgR = Int(pixels[0])
        let bgG = Int(pixels[1])
        let bgB = Int(pixels[2])
        let bgA = Int(pixels[3])

        let step = max(1, sampleStep)
        var count = 0
        var y = 0
        while y < height {
            var x = 0
            while x < width {
                let offset = (y * width + x) * 4
                let diff = abs(Int(pixels[offset]) - bgR)
                    + abs(Int(pixels[offset + 1]) - bgG)
                    + abs(Int(pixels[offset + 2]) - bgB)
                    + abs(Int(pixels[offset + 3]) - bgA)
                if diff > tolerance * 3 {
                    count += 1
                }
                x += step
            }
            y += step
        }
        return count
    }
}

@MainActor
func eventually(
    _ condition: @escaping @MainActor () -> Bool,
    timeout: Duration = .seconds(5)
) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: timeout)
    while clock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}
