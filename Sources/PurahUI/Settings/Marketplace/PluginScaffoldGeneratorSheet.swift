// Sources/PurahUI/Settings/Marketplace/PluginScaffoldGeneratorSheet.swift
import SwiftUI
import AppKit
import PurahCore

/// The scaffold generator: pick a template, name the plugin, get a package.
///
/// Split out of `PluginMarketplaceView`; it is the largest self-contained sheet
/// the market offers and has nothing to do with browsing the catalog.

// MARK: - Plugin Scaffold Generator Sheet
@MainActor
struct PluginScaffoldGeneratorSheet: View {
    let palette: ThemePalette
    let onCancel: () -> Void
    let onCreated: (URL) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    @State private var selectedTemplate: PurahPluginScaffoldTemplate = .track1JavaScript
    @State private var pluginId: String = "com.example.myplugin"
    @State private var displayName: String = "My Plugin"
    @State private var author: String = NSFullUserName()
    @State private var description: String = "A tactile ambient Purah plugin."
    @State private var systemIcon: String = "puzzlepiece.extension"
    @State private var defaultColorHex: String = "#00D1FF"
    @State private var isPluginIdCustomized: Bool = false
    @State private var generatedURL: URL? = nil
    @State private var errorMessage: String? = nil

    private enum Field: Hashable {
        case displayName
        case author
        case pluginId
        case customIcon
        case colorHex
    }

    @FocusState private var focusedField: Field?

    private static let quickPickSymbols: [String] = [
        "puzzlepiece.extension",
        "sparkles",
        "bolt.fill",
        "terminal.fill",
        "waveform.path.ecg",
        "flame.fill",
        "clock.fill",
        "wand.and.stars"
    ]

    private var previewColor: Color {
        let trimmed = defaultColorHex.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? palette.primaryAccent : Color(hex: trimmed)
    }

    private var validSymbolName: String {
        let trimmed = systemIcon.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, NSImage(systemSymbolName: trimmed, accessibilityDescription: nil) != nil {
            return trimmed
        }
        return "puzzlepiece.extension"
    }

    private var presets: [PurahColorPreset] {
        PurahColorPresets.standard(defaultHex: defaultColorHex)
    }

    var body: some View {
        VStack(spacing: 16) {
            headerView

            Divider()
                .background(palette.borderColor.opacity(0.35))

            if let url = generatedURL {
                successStateView(url: url)
            } else {
                formContentView
            }
        }
        .padding(22)
        .frame(width: 500)
        .fixedSize(horizontal: false, vertical: true)
        .background(palette.background)
        .animation(reduceMotion ? nil : PurahMotionPolicy.surface, value: generatedURL == nil)
    }

    private var headerView: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(palette.primaryAccent.opacity(0.18))
                .frame(width: 40, height: 40)
                .overlay(
                    Image(systemName: "sparkles.rectangle.stack")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(palette.primaryAccent)
                )

            VStack(alignment: .leading, spacing: 2) {
                Text("marketplace.scaffold.title".localized)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(tokens.hudPrimaryInk)
                Text("marketplace.scaffold.subtitle".localized)
                    .font(.caption)
                    .foregroundColor(tokens.hudSecondaryInk)
                    .lineLimit(1)
            }
            Spacer()
        }
    }

    private var livePreviewCard: some View {
        HStack(spacing: 12) {
            Capsule()
                .fill(previewColor)
                .frame(width: 6, height: 38)

            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(previewColor.opacity(0.18))
                .frame(width: 38, height: 38)
                .overlay(
                    Image(systemName: validSymbolName)
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(previewColor)
                )

            VStack(alignment: .leading, spacing: 3) {
                Text(displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "My Plugin" : displayName)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundColor(tokens.hudPrimaryInk)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text(pluginId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "com.example.myplugin" : pluginId)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .lineLimit(1)

                    let trimmedAuthor = author.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmedAuthor.isEmpty {
                        Text("•")
                            .font(.system(size: 9))
                            .foregroundColor(tokens.hudSecondaryInk.opacity(0.6))
                        Text(trimmedAuthor)
                            .font(.system(size: 10))
                            .foregroundColor(tokens.hudSecondaryInk)
                            .lineLimit(1)
                    }
                }
            }

            Spacer(minLength: 8)

            Text(selectedTemplate.shortBadge)
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(previewColor.opacity(0.15))
                .foregroundColor(previewColor)
                .cornerRadius(4)
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .stroke(previewColor.opacity(0.35), lineWidth: 1)
                )
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(palette.surfaceBackground)
        .cornerRadius(10)
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(palette.borderColor.opacity(0.3), lineWidth: 1)
        )
    }

    private var formContentView: some View {
        VStack(alignment: .leading, spacing: 12) {
            livePreviewCard

            // Template Track Selector (Track 1 JS, Track 2 Swift, Track 1 Theme JSON, Track 2 Theme Swift)
            VStack(alignment: .leading, spacing: 4) {
                Text("marketplace.scaffold.template".localized)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(tokens.hudSecondaryInk)

                PurahThemedSegmentedPicker(
                    options: PurahPluginScaffoldTemplate.allCases,
                    selection: $selectedTemplate,
                    titleForOption: { templateTitle(for: $0) }
                )
            }

            // Two-column: Display Name & Author
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("marketplace.scaffold.displayName".localized)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(tokens.hudSecondaryInk)
                    styledInputField(field: .displayName) {
                        TextField("My Plugin", text: $displayName)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11))
                            .focused($focusedField, equals: .displayName)
                    }
                }
                .frame(maxWidth: .infinity)

                VStack(alignment: .leading, spacing: 4) {
                    Text("marketplace.scaffold.author".localized)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(tokens.hudSecondaryInk)
                    styledInputField(field: .author) {
                        TextField("Author", text: $author)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11))
                            .focused($focusedField, equals: .author)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .onChange(of: displayName) { _, newName in
                if !isPluginIdCustomized {
                    let slug = newName
                        .lowercased()
                        .components(separatedBy: CharacterSet.alphanumerics.inverted)
                        .filter { !$0.isEmpty }
                        .joined(separator: "-")
                    pluginId = slug.isEmpty ? "com.example.myplugin" : "com.example.\(slug)"
                }
            }

            // Plugin ID
            VStack(alignment: .leading, spacing: 4) {
                Text("marketplace.scaffold.pluginId".localized)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(tokens.hudSecondaryInk)
                styledInputField(field: .pluginId) {
                    TextField("com.example.myplugin", text: $pluginId)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11, design: .monospaced))
                        .focused($focusedField, equals: .pluginId)
                        .onChange(of: pluginId) { _, _ in
                            if focusedField == .pluginId {
                                isPluginIdCustomized = true
                            }
                        }
                }
            }

            // SF Symbol quick-pick tiles + custom name field
            VStack(alignment: .leading, spacing: 4) {
                Text("marketplace.scaffold.icon".localized)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(tokens.hudSecondaryInk)

                HStack(spacing: 6) {
                    ForEach(Self.quickPickSymbols, id: \.self) { symbol in
                        let isSelected = systemIcon == symbol
                        Button {
                            systemIcon = symbol
                        } label: {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(isSelected ? previewColor.opacity(0.18) : tokens.hudPrimaryInk.opacity(0.04))
                                .frame(width: 24, height: 24)
                                .overlay(
                                    Image(systemName: symbol)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundColor(isSelected ? previewColor : .secondary)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .stroke(isSelected ? previewColor : palette.borderColor.opacity(0.2), lineWidth: isSelected ? 1.5 : 1)
                                )
                        }
                        .buttonStyle(.plain)
                        .help(symbol)
                        .accessibilityLabel(symbol)
                    }

                    styledInputField(field: .customIcon) {
                        TextField("marketplace.scaffold.customIcon".localized, text: $systemIcon)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11, design: .monospaced))
                            .focused($focusedField, equals: .customIcon)
                    }
                    .frame(maxWidth: .infinity)
                }
            }

            // Color Presets + Hex input
            VStack(alignment: .leading, spacing: 4) {
                Text("marketplace.scaffold.color".localized)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(tokens.hudSecondaryInk)

                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        ForEach(presets) { preset in
                            let isSelected = defaultColorHex.caseInsensitiveCompare(preset.hex) == .orderedSame
                            Button {
                                defaultColorHex = preset.hex
                            } label: {
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(preset.color)
                                    .frame(width: 20, height: 20)
                                    .overlay {
                                        if isSelected {
                                            Image(systemName: "checkmark")
                                                .font(.system(size: 8, weight: .bold))
                                                .foregroundColor(preset.color.highContrastInk)
                                        }
                                    }
                                    .overlay {
                                        if isSelected {
                                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                                .strokeBorder(palette.primaryAccent, lineWidth: 2)
                                                .padding(-2)
                                        } else {
                                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                                .strokeBorder(tokens.hudPrimaryInk.opacity(0.12), lineWidth: 1)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                            .help(preset.name)
                            .accessibilityLabel(preset.name)
                        }
                    }

                    styledInputField(field: .colorHex) {
                        TextField("#00D1FF", text: $defaultColorHex)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11, design: .monospaced))
                            .focused($focusedField, equals: .colorHex)
                    }
                    .frame(width: 100)

                    Spacer()
                }
            }

            if let error = errorMessage {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundColor(tokens.dangerAccent)
                    ScrollView(.vertical, showsIndicators: true) {
                        Text(error)
                            .font(.caption)
                            .foregroundColor(tokens.dangerAccent)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxHeight: 64)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(tokens.dangerAccent.opacity(0.08))
                .cornerRadius(6)
                .overlay(
                    RoundedRectangle(cornerRadius: 6)
                        .stroke(tokens.dangerAccent.opacity(0.3), lineWidth: 1)
                )
            }

            Spacer(minLength: 4)

            // Bottom action bar
            HStack {
                Button("marketplace.scaffold.cancel".localized) {
                    onCancel()
                }
                .foregroundColor(tokens.hudSecondaryInk)
                .buttonStyle(.tactile)
                .keyboardShortcut(.cancelAction)

                Spacer()

                Button {
                    chooseDestinationAndGenerate()
                } label: {
                    Text("marketplace.scaffold.generate".localized)
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .foregroundColor(palette.primaryAccent.highContrastInk)
                        .background(palette.primaryAccent)
                        .cornerRadius(6)
                }
                .buttonStyle(.tactile)
                .keyboardShortcut(.defaultAction)
                .disabled(pluginId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    private func styledInputField<Content: View>(
        field: Field,
        @ViewBuilder content: () -> Content
    ) -> some View {
        let isFocused = focusedField == field
        return content()
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(tokens.hudPrimaryInk.opacity(0.05))
            .cornerRadius(6)
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(
                        isFocused ? palette.primaryAccent.opacity(0.75) : palette.borderColor.opacity(0.3),
                        lineWidth: isFocused ? 1.5 : 1
                    )
            )
            .animation(reduceMotion ? nil : PurahMotionPolicy.surface, value: isFocused)
    }

    private func successStateView(url: URL) -> some View {
        VStack(spacing: 14) {
            Spacer()

            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 38))
                .foregroundColor(tokens.successAccent)

            Text("marketplace.scaffold.successTitle".localized)
                .font(.system(size: 14, weight: .bold))
                .foregroundColor(tokens.hudPrimaryInk)

            HStack(spacing: 8) {
                Image(systemName: "folder.fill")
                    .foregroundColor(tokens.hudSecondaryInk)
                Text(url.path)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            .padding(10)
            .frame(maxWidth: .infinity)
            .background(palette.surfaceBackground)
            .cornerRadius(8)
            .overlay(
                RoundedRectangle(cornerRadius: 8)
                    .stroke(palette.borderColor.opacity(0.3), lineWidth: 1)
            )

            HStack(spacing: 12) {
                Button("marketplace.scaffold.revealFinder".localized) {
                    NSWorkspace.shared.selectFile(url.path, inFileViewerRootedAtPath: "")
                }
                .buttonStyle(.tactile)

                Button {
                    onCreated(url)
                } label: {
                    Text("marketplace.scaffold.compileMount".localized)
                        .font(.system(size: 12, weight: .semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .foregroundColor(palette.primaryAccent.highContrastInk)
                        .background(palette.primaryAccent)
                        .cornerRadius(6)
                }
                .buttonStyle(.tactile)
            }
            .padding(.top, 4)

            Spacer()

            HStack {
                Spacer()
                Button("marketplace.scaffold.done".localized) {
                    onCancel()
                }
                .buttonStyle(.tactile)
                .keyboardShortcut(.defaultAction)
            }
        }
        .frame(minHeight: 340)
    }

    private func templateTitle(for template: PurahPluginScaffoldTemplate) -> String {
        switch template {
        case .track1JavaScript:
            return "marketplace.scaffold.template.js".localized
        case .track2Swift:
            return "marketplace.scaffold.template.swift".localized
        case .track1ThemeJSON:
            return "marketplace.scaffold.template.themeJSON".localized
        case .track2ThemeSwift:
            return "marketplace.scaffold.template.themeSwift".localized
        }
    }

    private func chooseDestinationAndGenerate() {
        let panel = NSOpenPanel()
        panel.title = "marketplace.scaffold.chooseFolderTitle".localized
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false

        if panel.runModal() == .OK, let parentURL = panel.url {
            let options = PurahPluginScaffoldOptions(
                pluginId: pluginId.trimmingCharacters(in: .whitespacesAndNewlines),
                displayName: displayName.trimmingCharacters(in: .whitespacesAndNewlines),
                author: author.trimmingCharacters(in: .whitespacesAndNewlines),
                description: description.trimmingCharacters(in: .whitespacesAndNewlines),
                systemIcon: validSymbolName,
                defaultEdge: .left,
                defaultColorHex: defaultColorHex.trimmingCharacters(in: .whitespacesAndNewlines),
                template: selectedTemplate
            )
            do {
                let pkgURL = try PurahPluginScaffoldGenerator.generatePackage(options: options, in: parentURL)
                generatedURL = pkgURL
            } catch {
                errorMessage = String(format: "marketplace.scaffold.errorGenerate".localized, error.localizedDescription)
            }
        }
    }
}

@MainActor
struct ThemePasteImportSheet: View {
    let palette: ThemePalette
    let onImport: (String) -> Void
    let onCancel: () -> Void
    @State private var json: String = ""
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let tokens = PurahSurfaceTokens(colorScheme: colorScheme)
        let isImportDisabled = json.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: 14) {
            Text("market.theme.pasteJSON".localized)
                .font(.headline)
                .foregroundColor(tokens.hudPrimaryInk)
            TextEditor(text: $json)
                .font(.system(.footnote, design: .monospaced))
                .frame(minHeight: 240)
                .padding(8)
                .background(tokens.controlFill)
                .cornerRadius(8)
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(tokens.cardBorder, lineWidth: 1))
            HStack(spacing: 8) {
                Spacer()
                Button(action: onCancel) {
                    Text("common.cancel".localized)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(tokens.controlFill)
                        .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                        .overlay(
                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                .stroke(tokens.cardBorder, lineWidth: 1)
                        )
                }
                .buttonStyle(.tactile)

                Button {
                    onImport(json)
                } label: {
                    Text("market.theme.import".localized)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(tokens.primaryAccent.adaptiveInk(for: colorScheme))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(tokens.primaryAccent.opacity(colorScheme == .dark ? 0.20 : 0.14))
                        .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                        .overlay(
                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.controlRadius), style: .continuous)
                                .stroke(tokens.primaryAccent.opacity(0.45), lineWidth: 1)
                        )
                }
                .buttonStyle(.tactile)
                .opacity(isImportDisabled ? 0.45 : 1.0)
                .disabled(isImportDisabled)
            }
        }
        .padding(20)
        .frame(width: 520)
        .background(tokens.surface0)
    }
}

private extension PurahThemeMaterialPreset {
    var displayLabel: String {
        switch self {
        case .liquidGlass: return "Liquid Glass"
        case .frostedTonal: return "Frosted Tonal"
        case .mattePaper: return "Matte Paper"
        case .slateNeon: return "Slate Neon"
        case .neumorphicSoft: return "Neumorphic Soft"
        }
    }
}

private extension PurahPodAccentPolicy {
    var displayLabel: String {
        switch self {
        case .perPod: return "Per-Pod"
        case .monochrome: return "Monochrome"
        }
    }
}

@MainActor
struct ThemePackMarketCard: View {
    let pack: PurahThemePack
    let isActive: Bool
    let isImported: Bool
    let hasCustomRenderer: Bool
    let confirmingDelete: Bool
    let onOpenGeneralThemes: (() -> Void)?
    let onExport: () -> Void
    let onDelete: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(themePack: pack, colorScheme: colorScheme)
    }

    var body: some View {
        let cardRadius = CGFloat(tokens.geometry.cardRadius)
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        let accentInk = tokens.primaryAccent.adaptiveInk(for: colorScheme)

        VStack(alignment: .leading, spacing: 10) {
            PurahThemeMiniStageView(pack: pack)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(pack.name)
                        .font(.system(size: 13, weight: .bold, design: tokens.fontDesign))
                        .foregroundColor(tokens.hudPrimaryInk)
                        .lineLimit(1)
                    Text("v\(pack.version)")
                        .font(.system(size: 8.5, design: .monospaced))
                        .foregroundColor(tokens.hudSecondaryInk)
                    Spacer(minLength: 4)
                    if isActive {
                        themeTag("market.theme.active".localized, color: tokens.successAccent)
                    } else if isImported {
                        themeTag("market.theme.importedBadge".localized, color: accentInk)
                    } else {
                        themeTag("market.theme.builtIn".localized, color: tokens.hudSecondaryInk)
                    }
                }
                Text(pack.author)
                    .font(.caption2)
                    .foregroundColor(tokens.hudSecondaryInk)
                if !pack.summary.isEmpty {
                    Text(pack.summary)
                        .font(.system(size: 11))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(spacing: 6) {
                themeTag(pack.materialPreset.displayLabel, color: tokens.hudSecondaryInk)
                themeTag(pack.podAccentPolicy.displayLabel, color: tokens.hudSecondaryInk)
                if hasCustomRenderer {
                    themeTag("market.theme.customRendererBadge".localized, color: accentInk)
                }
                Spacer()
            }

            Divider()
                .background(tokens.hairlineBorder.opacity(0.45))

            HStack(spacing: 6) {
                if isActive {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundColor(tokens.successAccent)
                        Text("market.theme.active".localized)
                            .font(.system(size: 10.5, weight: .semibold, design: tokens.fontDesign))
                            .foregroundColor(tokens.hudSecondaryInk)
                    }
                } else {
                    HStack(spacing: 4) {
                        Text(isImported ? "market.theme.installedBadge".localized : "market.theme.builtIn".localized)
                            .font(.system(size: 10, weight: .medium, design: tokens.fontDesign))
                            .foregroundColor(tokens.hudSecondaryInk)

                        if let onOpenGeneralThemes {
                            Button(action: onOpenGeneralThemes) {
                                HStack(spacing: 2) {
                                    Text("market.theme.switchInGeneral".localized)
                                        .lineLimit(1)
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 8, weight: .bold))
                                }
                                .font(.system(size: 10, weight: .semibold, design: tokens.fontDesign))
                                .foregroundColor(accentInk)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Spacer()

                Button(action: onExport) {
                    HStack(spacing: 4) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 9.5, weight: .medium))
                        Text("market.theme.export".localized)
                    }
                    .font(.system(size: 10.5, weight: .medium, design: tokens.fontDesign))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(tokens.controlFill)
                    .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .stroke(tokens.cardBorder, lineWidth: 1)
                    )
                }
                .buttonStyle(.tactile)

                if isImported {
                    Button(action: onDelete) {
                        HStack(spacing: 4) {
                            Image(systemName: confirmingDelete ? "exclamationmark.triangle.fill" : "trash")
                                .font(.system(size: 9.5, weight: .medium))
                            Text(confirmingDelete ? "market.theme.confirmDelete".localized : "market.theme.delete".localized)
                        }
                        .font(.system(size: 10.5, weight: .semibold, design: tokens.fontDesign))
                        .foregroundColor(tokens.dangerAccent)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(tokens.dangerAccent.opacity(confirmingDelete ? 0.22 : 0.12))
                        .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .stroke(tokens.dangerAccent.opacity(0.38), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.tactile)
                    .help(confirmingDelete ? "destructive.confirmDeleteHelp".localized : "destructive.twoTapHelp".localized)
                    .accessibilityLabel(confirmingDelete ? "destructive.confirmDeleteHelp".localized : "destructive.twoTapHelp".localized)
                }
            }
        }
        .padding(12)
        .background(tokens.cardFill)
        .clipShape(RoundedRectangle(cornerRadius: cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                .stroke(
                    isActive ? tokens.primaryAccent.opacity(0.65) : tokens.cardBorder,
                    lineWidth: isActive ? 1.5 : 1
                )
        )
    }

    private func themeTag(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 8.5, weight: .semibold))
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(color.opacity(0.14))
            .foregroundColor(color)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
    }
}

@MainActor
struct RemoteThemeMarketCard: View {
    let entry: PurahThemeCatalogEntry
    let isInstalled: Bool
    let onOpenGeneralThemes: (() -> Void)?
    let onInstall: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let tokens = PurahSurfaceTokens(colorScheme: colorScheme)
        let cardRadius = CGFloat(tokens.geometry.cardRadius)
        let controlRadius = CGFloat(tokens.geometry.controlRadius)
        let accentInk = tokens.primaryAccent.adaptiveInk(for: colorScheme)

        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                ForEach(entry.previewSwatches.prefix(5), id: \.self) { hex in
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(Color(hex: hex))
                        .frame(width: 20, height: 12)
                        .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous).stroke(tokens.hudPrimaryInk.opacity(0.16), lineWidth: 1))
                }
                Spacer()
                Text(entry.podAccentPolicy.displayLabel)
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .background(tokens.hudSecondaryInk.opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name)
                    .font(.system(size: 13, weight: .bold, design: tokens.fontDesign))
                    .foregroundColor(tokens.hudPrimaryInk)
                    .lineLimit(1)
                Text("\(entry.author) · v\(entry.version)")
                    .font(.caption2)
                    .foregroundColor(tokens.hudSecondaryInk)
                Text(entry.summary)
                    .font(.system(size: 11))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
                .background(tokens.hairlineBorder.opacity(0.45))
            HStack(spacing: 8) {
                if isInstalled {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 10.5))
                            .foregroundColor(tokens.successAccent)
                        Text("market.theme.installedBadge".localized)
                            .font(.system(size: 10.5, weight: .semibold, design: tokens.fontDesign))
                            .foregroundColor(tokens.hudSecondaryInk)
                    }

                    Spacer()

                    if let onOpenGeneralThemes {
                        Button(action: onOpenGeneralThemes) {
                            HStack(spacing: 3) {
                                Text("market.theme.switchInGeneral".localized)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 8.5, weight: .bold))
                            }
                            .font(.system(size: 10.5, weight: .semibold, design: tokens.fontDesign))
                            .foregroundColor(accentInk)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4.5)
                            .background(tokens.controlFill)
                            .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                    .stroke(tokens.cardBorder, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.tactile)
                    }
                } else {
                    Spacer()
                    Button(action: onInstall) {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.down.circle")
                                .font(.system(size: 10, weight: .semibold))
                            Text("market.theme.install".localized)
                        }
                        .font(.system(size: 10.5, weight: .semibold, design: tokens.fontDesign))
                        .foregroundColor(accentInk)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4.5)
                        .background(tokens.primaryAccent.opacity(colorScheme == .dark ? 0.18 : 0.12))
                        .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .stroke(tokens.primaryAccent.opacity(0.42), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.tactile)
                }
            }
        }
        .padding(12)
        .background(tokens.cardFill)
        .clipShape(RoundedRectangle(cornerRadius: cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                .stroke(tokens.cardBorder, lineWidth: 1)
        )
    }
}
