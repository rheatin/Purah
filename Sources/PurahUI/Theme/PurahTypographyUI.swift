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
        let systemScheme: ColorScheme =
            NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
        return ThemeManager.shared.effectiveColorScheme(fallback: systemScheme)
    }

    @MainActor
    func purahCaption(size: CGFloat = 9, weight: Font.Weight = .regular, design: Font.Design = .default) -> Text {
        let tokens = PurahSurfaceTokens(colorScheme: Self.activeColorScheme)
        let isCJK = LocalizationManager.shared.resolvedLanguage == .chinese
            || LocalizationManager.shared.resolvedLanguage == .traditionalChinese
        let font: Font = switch design {
        case .monospaced:
            tokens.monoFont(size: size, weight: weight)
        case .default:
            tokens.bodyFont(size: size, weight: weight)
        default:
            PurahFontResolver.resolvedFont(
                preferredFamily: tokens.typography.bodyFontFamily,
                cjkFamily: tokens.typography.cjkFontFamily,
                fallbackDesign: design,
                size: size,
                weight: weight,
                isCJKLocale: isCJK
            )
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
            .monospacedDigit()
            .tracking(CGFloat(PurahTypography.opticalTracking(for: Double(size))))
    }
}
