import AppKit
import SwiftUI

/// Offscreen rasterization for pixel assertions.
///
/// `NSHostingView.cacheDisplay` needs a window server. On a headless CI
/// runner it can return a correctly sized bitmap with every pixel flat, which
/// is indistinguishable from a design regression. `ImageRenderer` draws
/// through SwiftUI's own renderer without a window. We still probe it with a
/// solid rectangle so a host that cannot draw is reported as an environment
/// limitation, not a failed expectation.
@MainActor
enum PurahTestRasterizer {
    static let scale: CGFloat = 2.0

    private static var cachedAvailability: Bool?
    private static var loggedUnavailable = false

    static var isAvailable: Bool {
        if let cachedAvailability { return cachedAvailability }
        let available = (try? probe()) ?? false
        cachedAvailability = available
        if !available && !loggedUnavailable {
            loggedUnavailable = true
            print(
                "PURAH_RASTERIZER_UNAVAILABLE: ImageRenderer produced a blank probe image; pixel assertions are skipped on this host."
            )
        }
        return available
    }

    static func render<V: View>(
        _ view: V,
        size: CGSize,
        isDark: Bool
    ) throws -> NSBitmapImageRep {
        let rootView = view
            .environment(\.colorScheme, isDark ? .dark : .light)
            .environment(\.purahContextMenuEnabled, false)
            .frame(width: size.width, height: size.height)

        let renderer = ImageRenderer(content: rootView)
        renderer.scale = scale
        renderer.proposedSize = ProposedViewSize(width: size.width, height: size.height)
        renderer.isOpaque = false

        guard let cgImage = renderer.cgImage else {
            throw RasterizerError.noImage
        }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        rep.size = size
        return rep
    }

    private static func probe() throws -> Bool {
        let probeView = ZStack {
            Rectangle().fill(Color.red)
            Rectangle().fill(Color.blue).frame(width: 8, height: 8)
        }
        .frame(width: 16, height: 16)
        let renderer = ImageRenderer(content: probeView)
        renderer.scale = 1
        renderer.proposedSize = ProposedViewSize(width: 16, height: 16)
        renderer.isOpaque = true
        guard let cgImage = renderer.cgImage else { return false }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let red = rep.colorAt(x: 1, y: 1)?.usingColorSpace(.deviceRGB),
              let blue = rep.colorAt(x: 8, y: 8)?.usingColorSpace(.deviceRGB) else {
            return false
        }
        return red.redComponent > 0.7 && blue.blueComponent > 0.7
    }

    enum RasterizerError: Error, CustomStringConvertible {
        case noImage

        var description: String {
            switch self {
            case .noImage:
                return "ImageRenderer returned no image for the offscreen bitmap"
            }
        }
    }
}
