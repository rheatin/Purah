// Sources/PurahUI/Theme/SheikahRuneSurfaceRenderer.swift
import SwiftUI
import PurahCore

/// Built-in pluggable surface renderer implementing Sheikah Slate's ancient
/// bronze-gold corner brackets, glowing cyan rune conduit nodes, mid-edge
/// telemetry ticks, recessed well rune focus accents, and etched rail bar notches.
public struct SheikahRuneSurfaceRenderer: PurahThemeSurfaceRenderer {
    public nonisolated static let rendererId = PurahThemeRendererBinding.sheikahRuneRendererId

    public nonisolated var id: String { Self.rendererId }

    public init() {}

    public func rendersCustomChrome(for slot: PurahThemeSurfaceSlot) -> Bool {
        switch slot {
        case .drawerContainer, .elevatedCard, .recessedWell, .railBar:
            return true
        case .tactileButton:
            return false
        }
    }

    public func rendersCustomChrome(
        for slot: PurahThemeSurfaceSlot,
        placement: PurahSurfaceChromePlacement
    ) -> Bool {
        placement == .overlay && rendersCustomChrome(for: slot)
    }

    public func makeSurfaceUnderlay(context: PurahThemeSurfaceRenderContext) -> AnyView? {
        nil
    }

    public func makeSurfaceOverlay(context: PurahThemeSurfaceRenderContext) -> AnyView? {
        switch context.slot {
        case .drawerContainer:
            return AnyView(SheikahDrawerRuneOverlay(context: context))
        case .elevatedCard:
            return AnyView(SheikahCardRuneOverlay(context: context))
        case .recessedWell:
            guard context.isFocused else { return nil }
            return AnyView(SheikahWellFocusRuneOverlay(context: context))
        case .railBar:
            return AnyView(SheikahRailBarRuneOverlay(context: context))
        case .tactileButton:
            return nil
        }
    }
}

// MARK: - Drawer Container Rune Chrome (Full & Mini-Stage Adaptive)

private struct SheikahDrawerRuneOverlay: View {
    let context: PurahThemeSurfaceRenderContext

    var body: some View {
        let isMini = min(context.width, context.height) < 80
        let accentColor = Color(hex: context.accentColorHex)
        let frameColor = Color(hex: context.borderColorHex)
            .opacity(context.isDark ? 0.34 : 0.30)
        let specularColor: Color = context.isDark
            ? Color(hex: "#F5D284").opacity(0.56)
            : Color(hex: "#8C6624").opacity(0.68)
        let showsGlow = context.glowStrength > 0.05

        let skipLeadingCorners = (context.edge == .left)
        let skipTrailingCorners = (context.edge == .right)

        Canvas { graphics, size in
            let length: CGFloat = isMini ? 6.5 : 10.0
            let inset: CGFloat = isMini ? 3.5 : 5.5
            let chamfer: CGFloat = isMini ? 2.0 : 3.0
            let left = inset
            let right = size.width - inset
            let top = inset
            let bottom = size.height - inset

            guard right > left + 6, bottom > top + 6 else { return }

            // 1. Structural bronze-gold inner frame lines connecting corner brackets (full drawers)
            if !isMini {
                let startX = skipLeadingCorners ? left : (left + length + 4)
                let endX = skipTrailingCorners ? right : (right - length - 4)
                if endX > startX + 8 {
                    var frameTrace = Path()
                    frameTrace.move(to: CGPoint(x: startX, y: top))
                    frameTrace.addLine(to: CGPoint(x: endX, y: top))
                    frameTrace.move(to: CGPoint(x: startX, y: bottom))
                    frameTrace.addLine(to: CGPoint(x: endX, y: bottom))
                    graphics.stroke(
                        frameTrace,
                        with: .color(frameColor.opacity(0.75)),
                        style: StrokeStyle(lineWidth: 0.85, lineCap: .round)
                    )
                }
            }

            // 2. Corner Sheikah chamfered L-brackets in ancient bronze-gold
            var corners: [Path] = []
            var nodeCenters: [CGPoint] = []
            let dotOffset: CGFloat = isMini ? 1.2 : 1.5

            if !skipLeadingCorners {
                // Top-left
                var tl = Path()
                tl.move(to: CGPoint(x: left, y: top + length))
                tl.addLine(to: CGPoint(x: left, y: top + chamfer))
                tl.addLine(to: CGPoint(x: left + chamfer, y: top))
                tl.addLine(to: CGPoint(x: left + length, y: top))
                corners.append(tl)
                nodeCenters.append(CGPoint(x: left + chamfer + dotOffset, y: top + chamfer + dotOffset))

                // Bottom-left
                var bl = Path()
                bl.move(to: CGPoint(x: left + length, y: bottom))
                bl.addLine(to: CGPoint(x: left + chamfer, y: bottom))
                bl.addLine(to: CGPoint(x: left, y: bottom - chamfer))
                bl.addLine(to: CGPoint(x: left, y: bottom - length))
                corners.append(bl)
                nodeCenters.append(CGPoint(x: left + chamfer + dotOffset, y: bottom - chamfer - dotOffset))
            }

            if !skipTrailingCorners {
                // Top-right
                var tr = Path()
                tr.move(to: CGPoint(x: right - length, y: top))
                tr.addLine(to: CGPoint(x: right - chamfer, y: top))
                tr.addLine(to: CGPoint(x: right, y: top + chamfer))
                tr.addLine(to: CGPoint(x: right, y: top + length))
                corners.append(tr)
                nodeCenters.append(CGPoint(x: right - chamfer - dotOffset, y: top + chamfer + dotOffset))

                // Bottom-right
                var br = Path()
                br.move(to: CGPoint(x: right, y: bottom - length))
                br.addLine(to: CGPoint(x: right, y: bottom - chamfer))
                br.addLine(to: CGPoint(x: right - chamfer, y: bottom))
                br.addLine(to: CGPoint(x: right - length, y: bottom))
                corners.append(br)
                nodeCenters.append(CGPoint(x: right - chamfer - dotOffset, y: bottom - chamfer - dotOffset))
            }

            let bracketLineWidth: CGFloat = isMini ? 1.15 : 1.45
            for path in corners {
                graphics.stroke(
                    path,
                    with: .color(specularColor.opacity(0.92)),
                    style: StrokeStyle(lineWidth: bracketLineWidth, lineCap: .round, lineJoin: .round)
                )
            }

            // 3. Glowing Sheikah cyan corner node dots inside chamfered elbows
            let dotRadius: CGFloat = isMini ? 1.0 : 1.3
            for center in nodeCenters {
                let dotRect = CGRect(
                    x: center.x - dotRadius,
                    y: center.y - dotRadius,
                    width: dotRadius * 2,
                    height: dotRadius * 2
                )
                graphics.fill(
                    Path(ellipseIn: dotRect),
                    with: .color(accentColor.opacity(isMini ? 0.95 : 0.92))
                )
            }

            // 4. Crisp mid-edge rune telemetry ticks in Sheikah Cyan (full drawers only)
            if !isMini {
                if size.width > 90 {
                    let midX = size.width * 0.5
                    var tick = Path()
                    tick.move(to: CGPoint(x: midX - 6, y: top))
                    tick.addLine(to: CGPoint(x: midX - 2, y: top + 2.5))
                    tick.addLine(to: CGPoint(x: midX + 2, y: top + 2.5))
                    tick.addLine(to: CGPoint(x: midX + 6, y: top))
                    graphics.stroke(
                        tick,
                        with: .color(accentColor.opacity(0.85)),
                        style: StrokeStyle(lineWidth: 1.15, lineCap: .round, lineJoin: .round)
                    )
                }
                if size.height > 96 {
                    let midY = size.height * 0.5
                    var vTick = Path()
                    if context.edge == .right {
                        // Floating edge is on the left
                        vTick.move(to: CGPoint(x: left, y: midY - 5))
                        vTick.addLine(to: CGPoint(x: left + 2.5, y: midY))
                        vTick.addLine(to: CGPoint(x: left, y: midY + 5))
                    } else {
                        // Floating edge is on the right (or unanchored)
                        vTick.move(to: CGPoint(x: right, y: midY - 5))
                        vTick.addLine(to: CGPoint(x: right - 2.5, y: midY))
                        vTick.addLine(to: CGPoint(x: right, y: midY + 5))
                    }
                    graphics.stroke(
                        vTick,
                        with: .color(accentColor.opacity(0.80)),
                        style: StrokeStyle(lineWidth: 1.15, lineCap: .round, lineJoin: .round)
                    )
                }
            }
        }
        .allowsHitTesting(false)
        .shadow(
            color: showsGlow && !isMini ? accentColor.opacity(min(0.36, context.glowStrength * 0.68)) : .clear,
            radius: showsGlow && !isMini ? 2.5 : 0
        )
    }
}

// MARK: - Elevated Card Subtle Corner Accent & Glow Rim

private struct SheikahCardRuneOverlay: View {
    let context: PurahThemeSurfaceRenderContext

    var body: some View {
        let accentColor = Color(hex: context.accentColorHex)
        let bronzeColor = Color(hex: context.borderColorHex)
        let isHighlighted = context.isHovered || context.isFocused
        let showsGlow = context.glowStrength > 0.05 && isHighlighted

        Canvas { graphics, size in
            guard size.width >= 32, size.height >= 24 else { return }
            let inset: CGFloat = 3.5
            let arm: CGFloat = 4.5
            let left = inset
            let right = size.width - inset
            let top = inset
            let bottom = size.height - inset

            var marks = Path()
            // Top-left & bottom-right subtle ancient caliper pins
            marks.move(to: CGPoint(x: left, y: top + arm))
            marks.addLine(to: CGPoint(x: left, y: top))
            marks.addLine(to: CGPoint(x: left + arm, y: top))

            marks.move(to: CGPoint(x: right - arm, y: bottom))
            marks.addLine(to: CGPoint(x: right, y: bottom))
            marks.addLine(to: CGPoint(x: right, y: bottom - arm))

            let tint = isHighlighted ? accentColor.opacity(context.isDark ? 0.58 : 0.45) : bronzeColor.opacity(context.isDark ? 0.30 : 0.24)
            graphics.stroke(
                marks,
                with: .color(tint),
                style: StrokeStyle(lineWidth: 0.9, lineCap: .round, lineJoin: .round)
            )
        }
        .allowsHitTesting(false)
        .shadow(
            color: showsGlow ? accentColor.opacity(min(0.28, context.glowStrength * 0.55)) : .clear,
            radius: showsGlow ? 2.0 : 0
        )
    }
}

// MARK: - Recessed Well Focused Etched Rune Accent

private struct SheikahWellFocusRuneOverlay: View {
    let context: PurahThemeSurfaceRenderContext

    var body: some View {
        let accentColor = Color(hex: context.accentColorHex)
        let showsGlow = context.glowStrength > 0.05

        Canvas { graphics, size in
            guard size.width >= 28, size.height >= 18 else { return }
            let inset: CGFloat = 2.5
            let arm: CGFloat = min(6.0, size.height * 0.28)
            let left = inset
            let right = size.width - inset
            let top = inset
            let bottom = size.height - inset

            var corners = Path()
            // Four crisp etched cyan focus brackets
            corners.move(to: CGPoint(x: left, y: top + arm))
            corners.addLine(to: CGPoint(x: left, y: top))
            corners.addLine(to: CGPoint(x: left + arm, y: top))

            corners.move(to: CGPoint(x: right - arm, y: top))
            corners.addLine(to: CGPoint(x: right, y: top))
            corners.addLine(to: CGPoint(x: right, y: top + arm))

            corners.move(to: CGPoint(x: right, y: bottom - arm))
            corners.addLine(to: CGPoint(x: right, y: bottom))
            corners.addLine(to: CGPoint(x: right - arm, y: bottom))

            corners.move(to: CGPoint(x: left + arm, y: bottom))
            corners.addLine(to: CGPoint(x: left, y: bottom))
            corners.addLine(to: CGPoint(x: left, y: bottom - arm))

            graphics.stroke(
                corners,
                with: .color(accentColor.opacity(context.isDark ? 0.82 : 0.72)),
                style: StrokeStyle(lineWidth: 1.05, lineCap: .round, lineJoin: .round)
            )
        }
        .allowsHitTesting(false)
        .shadow(
            color: showsGlow ? accentColor.opacity(min(0.32, context.glowStrength * 0.65)) : .clear,
            radius: showsGlow ? 2.0 : 0
        )
    }
}

// MARK: - Rail Bar Etched Rune Conduit & Horizontal Caliper Ticks

private struct SheikahRailBarRuneOverlay: View {
    let context: PurahThemeSurfaceRenderContext

    var body: some View {
        let isDark = context.isDark
        let accentColor = Color(hex: context.accentColorHex)
        let shape = RoundedRectangle(cornerRadius: context.cornerRadius, style: .continuous)

        ZStack {
            Canvas { graphics, size in
                let midX = size.width * 0.5
                if size.height > 8 {
                    var core = Path()
                    core.move(to: CGPoint(x: midX, y: 4))
                    core.addLine(to: CGPoint(x: midX, y: max(4, size.height - 4)))
                    graphics.stroke(
                        core,
                        with: .color(Color.white.opacity(isDark ? 0.38 : 0.50)),
                        style: StrokeStyle(lineWidth: 0.85, lineCap: .round)
                    )
                }

                if size.height >= 24 {
                    let midY = size.height * 0.5
                    var tickYs: [CGFloat] = [midY]
                    var offset: CGFloat = 14
                    while (midY - offset) >= 6 && (midY + offset) <= (size.height - 6) {
                        tickYs.append(midY - offset)
                        tickYs.append(midY + offset)
                        offset += 14
                    }
                    for y in tickYs.sorted() {
                        var tick = Path()
                        tick.move(to: CGPoint(x: 1.5, y: y))
                        tick.addLine(to: CGPoint(x: max(2.5, size.width - 1.5), y: y))
                        graphics.stroke(
                            tick,
                            with: .color(Color.black.opacity(isDark ? 0.36 : 0.22)),
                            style: StrokeStyle(lineWidth: 0.7)
                        )
                    }
                }
            }

            shape.strokeBorder(accentColor.opacity(0.45), lineWidth: 0.75)
        }
        .clipShape(shape)
        .allowsHitTesting(false)
    }
}
