// Sources/PurahUI/Theme/PurahTypographyUI.swift
import SwiftUI
import AppKit
import PurahCore

public struct OpticalTrackingModifier: ViewModifier {
    public let size: CGFloat

    public func body(content: Content) -> some View {
        content.tracking(CGFloat(PurahTypography.opticalTracking(for: Double(size))))
    }
}

public extension View {
    func opticalTracking(size: CGFloat) -> some View {
        self.modifier(OpticalTrackingModifier(size: size))
    }
}

public extension Text {
    @MainActor
    private static var activeColorScheme: ColorScheme {
        NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
    }

    @MainActor
    func purahTitle(size: CGFloat = 15, weight: Font.Weight = .bold, design: Font.Design? = nil) -> Text {
        let tokens = PurahSurfaceTokens(colorScheme: Self.activeColorScheme)
        let font = design == nil
            ? tokens.displayFont(size: size, weight: weight)
            : Font.system(size: size, weight: weight, design: design!)
        return self
            .font(font)
            .tracking(CGFloat(PurahTypography.opticalTracking(for: Double(size))) + tokens.titleTracking)
    }

    @MainActor
    func purahBody(size: CGFloat = 11, weight: Font.Weight = .medium, design: Font.Design = .default) -> Text {
        let tokens = PurahSurfaceTokens(colorScheme: Self.activeColorScheme)
        let font: Font = switch design {
        case .monospaced:
            tokens.monoFont(size: size, weight: weight)
        case .default:
            tokens.bodyFont(size: size, weight: weight)
        default:
            Font.system(size: size, weight: weight, design: design)
        }
        return self
            .font(font)
            .tracking(CGFloat(PurahTypography.opticalTracking(for: Double(size))))
    }

    @MainActor
    func purahCaption(size: CGFloat = 9, weight: Font.Weight = .regular, design: Font.Design = .default) -> Text {
        let tokens = PurahSurfaceTokens(colorScheme: Self.activeColorScheme)
        let font: Font = switch design {
        case .monospaced:
            tokens.monoFont(size: size, weight: weight)
        case .default:
            tokens.bodyFont(size: size, weight: weight)
        default:
            Font.system(size: size, weight: weight, design: design)
        }
        return self
            .font(font)
            .tracking(CGFloat(PurahTypography.opticalTracking(for: Double(size))) + tokens.labelTracking)
    }

    @MainActor
    func purahBadge(size: CGFloat = 7.5, weight: Font.Weight = .bold, design: Font.Design = .monospaced) -> Text {
        let tokens = PurahSurfaceTokens(colorScheme: Self.activeColorScheme)
        let font: Font = design == .monospaced
            ? tokens.monoFont(size: size, weight: weight)
            : tokens.bodyFont(size: size, weight: weight)
        return self
            .font(font)
            .tracking(CGFloat(PurahTypography.opticalTracking(for: Double(size))))
    }
}
