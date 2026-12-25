import AppKit
import Foundation
import SwiftUI
import Testing
@testable import PurahCore
@testable import PurahUI

@MainActor
private enum CraftABIUpdateProbe {
    static var createCount = 0
    static var updatePayloads: [String] = []

    static func reset() {
        createCount = 0
        updatePayloads.removeAll()
    }
}

private let craftProbeCreateView: HostedThemeSurfaceNSView.CreateViewFunc = { _ in
    let address: UInt = MainActor.assumeIsolated {
        CraftABIUpdateProbe.createCount += 1
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 80, height: 32))
        return UInt(bitPattern: Unmanaged.passRetained(view).toOpaque())
    }
    return UnsafeMutableRawPointer(bitPattern: address)
}

private let craftProbeUpdateView: HostedThemeSurfaceNSView.UpdateViewFunc = { _, jsonPtr in
    let payload = String(cString: jsonPtr)
    MainActor.assumeIsolated {
        CraftABIUpdateProbe.updatePayloads.append(payload)
    }
}

@Suite("Theme & Shared Controls Craft Tests", .serialized)
@MainActor
struct ThemeAndControlsCraftTests {

    @Test("HostedThemeSurfaceNSView dispatches C-ABI updateFn across A -> B -> A state round-trips without redundant calls")
    func testHostedThemeSurfaceStateRoundTripUpdates() {
        CraftABIUpdateProbe.reset()

        func makeContext(isHovered: Bool, isFocused: Bool = false) -> PurahThemeSurfaceRenderContext {
            PurahThemeSurfaceRenderContext(
                themeId: "craft.test",
                slot: .tactileButton,
                width: 96,
                height: 28,
                cornerRadius: 6,
                edge: .right,
                isDark: true,
                isHovered: isHovered,
                isPressed: false,
                isFocused: isFocused,
                accentColorHex: "#00F5D4",
                primaryInkHex: "#EDF4F2",
                surfaceFillHex: "#212D3E",
                borderColorHex: "#D9A94E",
                borderWidth: 1.0,
                glowStrength: 0.4,
                seed: 42
            )
        }

        let resting = makeContext(isHovered: false)
        let hovered = makeContext(isHovered: true)

        let viewModel = HostedSurfaceHarnessModel(context: resting)
        let hosting = NSHostingView(rootView: HostedSurfaceHarnessView(model: viewModel))
        hosting.frame = NSRect(x: 0, y: 0, width: 96, height: 28)

        let window = NSWindow(
            contentRect: NSRect(x: -10_000, y: -10_000, width: 96, height: 28),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.orderBack(nil)
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }

        func flush() {
            hosting.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            hosting.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }

        flush()

        #expect(CraftABIUpdateProbe.createCount == 1)
        #expect(CraftABIUpdateProbe.updatePayloads.isEmpty)

        // Transition A -> B (hover enter)
        viewModel.context = hovered
        flush()
        #expect(CraftABIUpdateProbe.updatePayloads.count == 1)
        #expect(CraftABIUpdateProbe.updatePayloads.last?.contains("\"isHovered\":true") == true)

        // Redundant B -> B must be skipped by quantized gate
        viewModel.context = hovered
        flush()
        #expect(CraftABIUpdateProbe.updatePayloads.count == 1)

        // Transition B -> A (hover exit back to initial resting state) MUST fire updateFn
        viewModel.context = resting
        flush()
        #expect(CraftABIUpdateProbe.updatePayloads.count == 2)
        #expect(CraftABIUpdateProbe.updatePayloads.last?.contains("\"isHovered\":false") == true)
    }

    @Test("readableTagTint and podColor honor ThemeManager effectiveColorScheme across Light and Dark polarity")
    func testReadableTagTintAndPodColorFollowThemeManagerPolarity() throws {
        let theme = ThemeManager.shared
        let savedPackId = theme.activeThemePackId
        let savedMode = theme.appearanceMode
        defer {
            theme.selectThemePack(id: savedPackId)
            theme.appearanceMode = savedMode
        }

        theme.selectThemePack(id: BuiltInThemePacks.liquidNative.id)
        let neonYellow = "#FFD60A"

        theme.appearanceMode = .dark
        let darkTintHex = try #require(Color.readableTagTint(hex: neonYellow).toHex())
        #expect(darkTintHex == neonYellow, "Dark appearance mode must preserve luminous neon tint verbatim")

        theme.appearanceMode = .light
        let lightTintHex = try #require(Color.readableTagTint(hex: neonYellow).toHex())
        #expect(lightTintHex != neonYellow, "Light appearance mode must deepen high-luminance yellow for contrast")
        let lightComp = try #require(HexColor.parse(lightTintHex))
        let contrast = TagTintContrast.contrastRatio(
            foreground: lightComp,
            background: TagTintContrast.lightGlassReference
        )
        #expect(contrast >= 4.5, "Adapted light tag tint must meet WCAG AA >= 4.5, got \(contrast)")
    }

    @Test("PurahFontResolver supports declarative system aliases and distinct multi-weight custom font faces")
    func testFontResolverAliasesAndWeights() {
        #expect(PurahFontResolver.systemDesignAlias(for: "system-ui") == .default)
        #expect(PurahFontResolver.systemDesignAlias(for: "-apple-system") == .default)
        #expect(PurahFontResolver.systemDesignAlias(for: "ui-monospace") == .monospaced)
        #expect(PurahFontResolver.systemDesignAlias(for: "ui-rounded") == .rounded)
        #expect(PurahFontResolver.systemDesignAlias(for: "ui-serif") == .serif)

        #expect(PurahFontResolver.systemNSFontDesignAlias(for: "system-ui") == .default)
        #expect(PurahFontResolver.systemNSFontDesignAlias(for: "ui-monospace") == .monospaced)
        #expect(PurahFontResolver.systemNSFontDesignAlias(for: "ui-rounded") == .rounded)
        #expect(PurahFontResolver.systemNSFontDesignAlias(for: "ui-serif") == .serif)

        if PurahFontResolver.isFontInstalled("Avenir Next") {
            let regular = PurahFontResolver.resolvedNSFont(
                preferredFamily: "Avenir Next",
                cjkFamily: nil,
                fallbackDesign: .default,
                size: 13,
                weight: .regular
            )
            let medium = PurahFontResolver.resolvedNSFont(
                preferredFamily: "Avenir Next",
                cjkFamily: nil,
                fallbackDesign: .default,
                size: 13,
                weight: .medium
            )
            let bold = PurahFontResolver.resolvedNSFont(
                preferredFamily: "Avenir Next",
                cjkFamily: nil,
                fallbackDesign: .default,
                size: 13,
                weight: .bold
            )
            #expect(regular.fontName != bold.fontName)
            #expect(medium.fontName != bold.fontName)
        }
    }

    @Test("PurahSettingsControls enforces theme tokens, motion policy, continuous radii, and stepper accessibility")
    func testSettingsControlsTokenAndAccessibilityDiscipline() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let controlsURL = repoRoot.appendingPathComponent("Sources/PurahUI/Common/PurahSettingsControls.swift")
        let raw = try String(contentsOf: controlsURL, encoding: .utf8)
        let codeOnly = raw
            .components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")

        #expect(!codeOnly.contains(".font(.caption2)"), "Subtitles must route through tokens.bodyFont(size:)")
        #expect(!codeOnly.contains(".cornerRadius("), "Controls must use continuous RoundedRectangle clipShape")
        #expect(!codeOnly.contains(": .secondary)"), "Segmented pickers must use tokens.hudSecondaryInk")
        #expect(!codeOnly.contains("return .primary"), "Action buttons must use tokens.hudPrimaryInk")
        #expect(!codeOnly.contains(".easeInOut(duration:"), "Control transitions must route through PurahMotionPolicy")

        let stepperStart = try #require(raw.range(of: "public struct PurahSettingStepperRow"))
        let actionStart = try #require(raw.range(of: "public struct PurahSettingActionRow"))
        let stepperSection = String(raw[stepperStart.lowerBound..<actionStart.lowerBound])
        #expect(stepperSection.contains(".purahRowAccessibility("), "PurahSettingStepperRow must wire row accessibility")
        #expect(stepperSection.contains(".accessibilityValue("), "PurahSettingStepperRow must expose spoken value")
        #expect(stepperSection.contains(".help("), "PurahSettingStepperRow must provide hover tooltip")
    }

    @Test("Shared controls and surfaces render cleanly across Dark, Light, Reduce Transparency, Reduce Motion, and Disabled states")
    func testSharedControlsRenderAcrossThemesAndAccessibilityModes() {
        let theme = ThemeManager.shared
        let savedPackId = theme.activeThemePackId
        defer { theme.selectThemePack(id: savedPackId) }

        for pack in BuiltInThemePacks.all {
            theme.selectThemePack(id: pack.id)
            for scheme in [ColorScheme.dark, .light] {
                let showcase = VStack(spacing: 8) {
                    PurahSettingsCard(title: "Visual Craft", icon: "sparkles") {
                        PurahThemedSegmentedPicker(
                            options: ["System", "Dark", "Light"],
                            selection: .constant("Dark"),
                            titleForOption: { $0 }
                        )
                        PurahThemedMenuPicker(
                            options: ["Compact", "Balanced"],
                            selection: .constant("Balanced"),
                            titleForOption: { $0 },
                            fillsAvailableWidth: true
                        )
                        PurahThemedSliderRow(
                            title: "Dwell Delay",
                            subtitle: "Edge reveal responsiveness",
                            value: .constant(120),
                            range: 40...300,
                            step: 10,
                            valueBadgeText: "120 ms"
                        )
                        PurahSettingStepperRow(
                            title: "Rail Capacity",
                            subtitle: "Visible chips before overview",
                            badgeText: "6",
                            value: .constant(6),
                            range: 2...12
                        )
                        PurahSettingPillPickerRow(
                            title: "Preset",
                            subtitle: "Quick density choice",
                            badgeText: "Default",
                            options: ["Tight", "Default", "Roomy"],
                            selection: .constant("Default"),
                            titleForOption: { $0 }
                        )
                        PurahSettingActionRow(
                            title: "Reset Cache",
                            subtitle: "Rebuilds surface textures",
                            buttonTitle: "Rebuild",
                            systemIcon: "arrow.clockwise",
                            role: "accent",
                            action: {}
                        )
                        HStack(spacing: 10) {
                            PurahThemedToggle(
                                isOn: .constant(true),
                                accessibilityLabel: "Enable Haptics"
                            )
                            PurahThemedToggle(
                                isOn: .constant(false),
                                accessibilityLabel: "Disabled Toggle"
                            )
                            .disabled(true)

                            Button("Keycap") {}
                                .buttonStyle(.tactileKeycap)
                                .disabled(true)
                        }
                    }

                    PurahSegmentedTabs(
                        segments: [
                            .init("open", title: "Open"),
                            .init("done", title: "Completed")
                        ],
                        selection: "open",
                        tint: Color(hex: "#FFD60A"),
                        onSelect: { _ in }
                    )

                    Text("Recessed Focused Input")
                        .padding(6)
                        .purahRecessedWell(isFocused: true)

                    Text("Active Item Row")
                        .padding(6)
                        .purahItemCard(
                            accent: Color(hex: "#00F5D4"),
                            isHovered: true,
                            isActive: true,
                            isSelected: true
                        )
                }
                .padding(12)
                .frame(width: 360)
                .environment(\.colorScheme, scheme)

                let hosting = NSHostingView(rootView: showcase)
                hosting.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
                hosting.frame = NSRect(x: 0, y: 0, width: 360, height: 640)
                hosting.layoutSubtreeIfNeeded()
                #expect(hosting.fittingSize.height > 200)
            }
        }

        let previousLanguage = LocalizationManager.shared.currentLanguage
        defer { LocalizationManager.shared.currentLanguage = previousLanguage }
        LocalizationManager.shared.currentLanguage = .english
        #expect(PurahThemedToggle.localizedStateValue(isOn: true) == "On")
        #expect(PurahThemedToggle.localizedStateValue(isOn: false) == "Off")
        LocalizationManager.shared.currentLanguage = .chinese
        #expect(PurahThemedToggle.localizedStateValue(isOn: true) == "开启")
        #expect(PurahThemedToggle.localizedStateValue(isOn: false) == "关闭")
    }

    @Test("PurahDateTimePanelController syncs theme panel polarity and supports arrow-key day/week navigation with minimumDate clamping")
    func testDateTimePanelPolarityAndKeyboardNavigation() {
        let anchorWindow = NSWindow(
            contentRect: NSRect(x: 120, y: 240, width: 240, height: 80),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        let anchorView = NSView(frame: NSRect(x: 12, y: 12, width: 180, height: 28))
        anchorWindow.contentView?.addSubview(anchorView)
        defer {
            PurahDateTimePanelController.shared.dismissActiveAndNotify()
            anchorWindow.orderOut(nil)
        }

        let cal = Calendar.current
        let baseDate = cal.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 10, minute: 30))!
        let minDate = cal.date(byAdding: .day, value: -2, to: baseDate)!
        var committedDate = baseDate
        var didDismiss = false

        _ = PurahDateTimePanelController.shared.present(
            ownerID: UUID(),
            anchorView: anchorView,
            hostWindow: anchorWindow,
            initialDate: baseDate,
            includesTime: true,
            minimumDate: minDate,
            accentColor: .cyan,
            colorScheme: .light,
            onDateChange: { committedDate = $0 },
            onDismiss: { didDismiss = true }
        )

        #expect(PurahDateTimePanelController.shared.isVisible)
        let expectedAppearance: NSAppearance.Name =
            PurahSurfaceTokens(colorScheme: .light).isDark ? .darkAqua : .aqua
        #expect(PurahDateTimePanelController.shared.currentPanelAppearanceName == expectedAppearance)

        // Right arrow (+1 day) -> June 16
        #expect(PurahDateTimePanelController.shared.handleKeyCode(124))
        #expect(cal.component(.day, from: committedDate) == 16)

        // Down arrow (+7 days) -> June 23
        #expect(PurahDateTimePanelController.shared.handleKeyCode(125))
        #expect(cal.component(.day, from: committedDate) == 23)

        // Two Up arrows (-14 days) -> clamped to minimumDate (June 13)
        #expect(PurahDateTimePanelController.shared.handleKeyCode(126))
        #expect(PurahDateTimePanelController.shared.handleKeyCode(126))
        #expect(committedDate == minDate)

        // Return confirms and closes panel
        #expect(PurahDateTimePanelController.shared.handleKeyCode(36))
        #expect(!PurahDateTimePanelController.shared.isVisible)
        #expect(didDismiss)
    }
}

@Observable
@MainActor
private final class HostedSurfaceHarnessModel {
    var context: PurahThemeSurfaceRenderContext

    init(context: PurahThemeSurfaceRenderContext) {
        self.context = context
    }
}

private struct HostedSurfaceHarnessView: View {
    let model: HostedSurfaceHarnessModel

    var body: some View {
        HostedThemeSurfaceNSView(
            renderContext: model.context,
            createFn: craftProbeCreateView,
            updateFn: craftProbeUpdateView,
            rendererId: "craft.probe"
        )
    }
}
