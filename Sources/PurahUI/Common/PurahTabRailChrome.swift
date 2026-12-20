// Sources/PurahUI/Common/PurahTabRailChrome.swift
import SwiftUI

/// The one plate behind every tab strip and header control cluster.
///
/// Both the drawer's page tabs (`PurahHeaderGroup`) and the body's segmented
/// rails (`PurahSegmentedTabs`) used to invent their own background: a solid
/// `controlFill` slab, a hard-coded black/white overlay, a bright hairline.
/// On Liquid that read as an opaque navy block dropped onto glass, and an
/// outline around it made it worse — a drawn border reads as a raised button
/// no matter how thin it is.
///
/// So this plate has no outline at all. It is a barely-there wash of the
/// theme's own ink — no stroke, no shadow, no gradient. The selected pill is
/// what carries the contrast; the rail only needs to group the segments, and
/// anything more reads as a second card stacked on the first.
public enum PurahTabRailChrome {
    /// Plate tint, as a fraction of the theme's primary ink.
    public static let inkOpacity: Double = 0.04

    public static func cornerRadius(_ tokens: PurahSurfaceTokens) -> CGFloat {
        CGFloat(tokens.geometry.controlRadius) + 2
    }

    public static func fill(_ tokens: PurahSurfaceTokens) -> Color {
        tokens.hudPrimaryInk.opacity(tokens.isDark ? inkOpacity : inkOpacity * 1.35)
    }

    public static func shape(_ tokens: PurahSurfaceTokens) -> RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius(tokens), style: .continuous)
    }
}

public extension View {
    /// Draws the shared tab-rail plate behind this view.
    func purahTabRailPlate(_ tokens: PurahSurfaceTokens) -> some View {
        background(PurahTabRailChrome.shape(tokens).fill(PurahTabRailChrome.fill(tokens)))
    }
}
