// Sources/PurahUI/Settings/Marketplace/GitPluginInstallSheet.swift
import SwiftUI
import AppKit
import PurahCore

/// Installing a plugin from a Git URL: the sheet, its validation and its progress.
///
/// Split out of `PluginMarketplaceView` so a network install flow does not sit in
/// the catalog's own file.

// MARK: - Git Plugin Install Sheet
@MainActor
struct GitPluginInstallSheet: View {
    let palette: ThemePalette
    let onCancel: () -> Void
    let onInstall: (URL) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    @State private var urlString: String = ""
    @State private var isCloning: Bool = false
    @State private var errorMessage: String? = nil
    @FocusState private var isUrlFocused: Bool

    private var parsedRepoSlug: String? {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var cleaned = trimmed
        if cleaned.hasSuffix(".git") {
            cleaned = String(cleaned.dropLast(4))
        }
        if !cleaned.contains("://"), let colonIndex = cleaned.lastIndex(of: ":"), cleaned.contains("@") {
            let path = cleaned[cleaned.index(after: colonIndex)...]
            let parts = path.split(separator: "/").filter { !$0.isEmpty }
            if parts.count >= 2 {
                return "\(parts[parts.count - 2])/\(parts[parts.count - 1])"
            }
        }
        if let url = URL(string: cleaned) {
            let parts = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
            if parts.count >= 2 {
                return "\(parts[parts.count - 2])/\(parts[parts.count - 1])"
            }
        }
        return nil
    }

    var body: some View {
        VStack(spacing: 16) {
            headerView

            Divider()
                .background(palette.borderColor.opacity(0.35))

            urlInputSection

            securityPipelineCard

            if let error = errorMessage {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundColor(tokens.dangerAccent)
                    ScrollView(.vertical, showsIndicators: true) {
                        Text(error)
                            .font(.system(size: 10))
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

            bottomActionBar
        }
        .padding(22)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .background(palette.background)
    }

    private var headerView: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(palette.primaryAccent.opacity(0.18))
                .frame(width: 40, height: 40)
                .overlay(
                    Image(systemName: "arrow.down.doc.fill")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundColor(palette.primaryAccent)
                )

            VStack(alignment: .leading, spacing: 2) {
                Text("marketplace.git.title".localized)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(tokens.hudPrimaryInk)
                Text("marketplace.git.subtitle".localized)
                    .font(.caption)
                    .foregroundColor(tokens.hudSecondaryInk)
                    .lineLimit(1)
            }
            Spacer()
        }
    }

    private var urlInputSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("marketplace.git.urlLabel".localized)
                .font(.system(size: 11, weight: .medium))
                .foregroundColor(tokens.hudSecondaryInk)

            HStack(spacing: 6) {
                Image(systemName: "link")
                    .font(.caption)
                    .foregroundColor(tokens.hudSecondaryInk)

                TextField("https://github.com/username/my-purah-plugin.git", text: $urlString)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11, design: .monospaced))
                    .focused($isUrlFocused)

                if !urlString.isEmpty {
                    Button {
                        urlString = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundColor(tokens.hudSecondaryInk)
                    }
                    .buttonStyle(.plain)
                    .help("help.clearSearch".localized)
                    .accessibilityLabel("help.clearSearch".localized)
                }

                Button {
                    if let clip = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !clip.isEmpty {
                        urlString = clip
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "doc.on.clipboard")
                            .font(.system(size: 9))
                        Text("marketplace.git.paste".localized)
                            .font(.system(size: 10, weight: .medium))
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(tokens.hudPrimaryInk.opacity(0.06))
                    .cornerRadius(5)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(tokens.hudPrimaryInk.opacity(0.05))
            .cornerRadius(7)
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(
                        isUrlFocused ? palette.primaryAccent.opacity(0.75) : palette.borderColor.opacity(0.3),
                        lineWidth: isUrlFocused ? 1.5 : 1
                    )
            )
            .animation(reduceMotion ? nil : PurahMotionPolicy.surface, value: isUrlFocused)

            if let slug = parsedRepoSlug {
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 10))
                        .foregroundColor(palette.primaryAccent)
                    Text(slug)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundColor(palette.primaryAccent)
                    Text("marketplace.git.repoBadge".localized)
                        .font(.system(size: 9))
                        .foregroundColor(tokens.hudSecondaryInk)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(palette.primaryAccent.opacity(0.12))
                .cornerRadius(5)
            }
        }
    }

    private var securityPipelineCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                stepCapsule(number: "1", title: "marketplace.git.step1".localized)
                Image(systemName: "arrow.right")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundColor(tokens.hudSecondaryInk.opacity(0.5))
                stepCapsule(number: "2", title: "marketplace.git.step2".localized)
                Image(systemName: "arrow.right")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundColor(tokens.hudSecondaryInk.opacity(0.5))
                stepCapsule(number: "3", title: "marketplace.git.step3".localized)
            }

            Text("marketplace.git.pipelineDesc".localized)
                .font(.system(size: 10))
                .foregroundColor(tokens.hudSecondaryInk)
                .lineLimit(2)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surfaceBackground)
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(palette.borderColor.opacity(0.35), lineWidth: 1)
        )
    }

    private func stepCapsule(number: String, title: String) -> some View {
        HStack(spacing: 4) {
            Text(number)
                .font(.system(size: 9, weight: .bold))
                .foregroundColor(palette.primaryAccent)
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(tokens.hudPrimaryInk)
        }
    }

    private var bottomActionBar: some View {
        HStack {
            Button("marketplace.git.cancel".localized) {
                onCancel()
            }
            .foregroundColor(tokens.hudSecondaryInk)
            .buttonStyle(.tactile)
            .keyboardShortcut(.cancelAction)

            Spacer()

            Button {
                let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let url = URL(string: trimmed),
                      url.scheme != nil || trimmed.hasPrefix("git@") || trimmed.hasSuffix(".git") else {
                    errorMessage = "marketplace.git.invalidUrl".localized
                    return
                }
                isCloning = true
                errorMessage = nil
                Task {
                    do {
                        let parentDir = PurahPluginFileStorage.baseApplicationSupportDirectory
                            .deletingLastPathComponent()
                            .appendingPathComponent("InstalledPlugins", isDirectory: true)
                        let clonedDir = try await PluginJITCompiler.shared.cloneOrPullGitRepository(from: url, into: parentDir)
                        isCloning = false
                        onInstall(clonedDir)
                    } catch {
                        isCloning = false
                        errorMessage = error.localizedDescription
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    if isCloning {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    Text(isCloning ? "marketplace.git.cloning".localized : "marketplace.git.cloneAndReview".localized)
                        .font(.system(size: 12, weight: .semibold))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .foregroundColor(palette.primaryAccent.highContrastInk)
                .background(palette.primaryAccent)
                .cornerRadius(6)
            }
            .buttonStyle(.tactile)
            .keyboardShortcut(.defaultAction)
            .disabled(isCloning || urlString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }
}
