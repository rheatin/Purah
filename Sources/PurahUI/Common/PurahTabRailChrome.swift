// Sources/PurahUI/Common/PurahTabRailChrome.swift
import SwiftUI

/// The one plate behind every tab strip and header control cluster.
///
/// Both the drawer's page tabs (`PurahHeaderGroup`) and the body's segmented
/// rails (`PurahSegmentedTabs`) used to invent their own background: a solid
/// `controlFill` slab, a hard-coded black/white overlay, a bright hairline.
/// On Liquid that read as an opaque navy block dropped onto glass. This is a
/// single, token-only recipe — a low-opacity plate of the theme's own ink with
/// a quiet border — so any theme gets a plate that belongs to its material.
public enum PurahTabRailChrome {
    /// Plate tint, as a fraction of the theme's primary ink.
    public static let inkOpacity: Double = 0.06
    /// Border tint, as a fraction of the theme's card border.
    public static let borderOpacity: Double = 0.55
    public static let borderWidth: CGFloat = 0.6

    public static func cornerRadius(_ tokens: PurahSurfaceTokens) -> CGFloat {
        CGFloat(tokens.geometry.controlRadius) + 2
    }

    public static func fill(_ tokens: PurahSurfaceTokens) -> Color {
        tokens.hudPrimaryInk.opacity(inkOpacity)
    }

    public static func border(_ tokens: PurahSurfaceTokens) -> Color {
        tokens.cardBorder.opacity(borderOpacity)
    }

    public static func shape(_ tokens: PurahSurfaceTokens) -> RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius(tokens), style: .continuous)
    }
}
