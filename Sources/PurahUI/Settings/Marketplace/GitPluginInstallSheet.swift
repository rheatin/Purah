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
    @State private var cloneTask: Task<Void, Never>? = nil
    @State private var errorMessage: String? = nil
    @FocusState private var isUrlFocused: Bool

    private var validationState: GitPluginURLValidation {
        GitPluginURLValidator.validate(urlString)
    }

    private var parsedRepoSlug: String? {
        if case .valid(_, let slug) = validationState {
            return slug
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
        .onAppear {
            isUrlFocused = true
        }
        .onDisappear {
            cloneTask?.cancel()
            cloneTask = nil
        }
        .onChange(of: urlString) { _, _ in
            if errorMessage != nil {
                errorMessage = nil
            }
        }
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
                        errorMessage = nil
                    } else {
                        errorMessage = SettingsUXCopy.text(
                            "marketplace.git.emptyClipboard",
                            "Clipboard has no text to paste."
                        )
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
                .help(SettingsUXCopy.text("marketplace.git.pasteHelp", "Paste Git repository URL from clipboard"))
                .accessibilityLabel(SettingsUXCopy.text("marketplace.git.pasteHelp", "Paste Git repository URL from clipboard"))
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
            } else if case .invalid(let reason) = validationState, errorMessage == nil {
                HStack(spacing: 5) {
                    Image(systemName: "info.circle")
                        .font(.system(size: 10))
                        .foregroundColor(tokens.warningAccent)
                    Text(reason.localizedMessage)
                        .font(.system(size: 10))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 2)
            }
        }
    }

    private var securityPipelineCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                stepCapsule(number: "1", title: "marketplace.git.step1".localized, isActive: isCloning)
                Image(systemName: "arrow.right")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundColor(tokens.hudSecondaryInk.opacity(0.5))
                stepCapsule(number: "2", title: "marketplace.git.step2".localized, isActive: false)
                Image(systemName: "arrow.right")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundColor(tokens.hudSecondaryInk.opacity(0.5))
                stepCapsule(number: "3", title: "marketplace.git.step3".localized, isActive: false)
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

    private func stepCapsule(number: String, title: String, isActive: Bool) -> some View {
        HStack(spacing: 4) {
            if isActive {
                ProgressView()
                    .controlSize(.mini)
            } else {
                Text(number)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(palette.primaryAccent)
            }
            Text(title)
                .font(.system(size: 10, weight: isActive ? .semibold : .medium))
                .foregroundColor(isActive ? palette.primaryAccent : tokens.hudPrimaryInk)
        }
    }

    private var bottomActionBar: some View {
        let canSubmit: Bool = {
            if case .valid = validationState { return !isCloning }
            return false
        }()

        return HStack {
            Button("marketplace.git.cancel".localized) {
                cloneTask?.cancel()
                cloneTask = nil
                isCloning = false
                onCancel()
            }
            .foregroundColor(tokens.hudSecondaryInk)
            .buttonStyle(.tactile)
            .keyboardShortcut(.cancelAction)

            Spacer()

            Button {
                guard case .valid(let url, _) = validationState else {
                    if case .invalid(let reason) = validationState {
                        errorMessage = reason.localizedMessage
                    } else {
                        errorMessage = "marketplace.git.invalidUrl".localized
                    }
                    return
                }
                isCloning = true
                errorMessage = nil
                cloneTask?.cancel()
                cloneTask = Task {
                    do {
                        let parentDir = PurahPluginFileStorage.baseApplicationSupportDirectory
                            .deletingLastPathComponent()
                            .appendingPathComponent("InstalledPlugins", isDirectory: true)
                        let clonedDir = try await PluginJITCompiler.shared.cloneOrPullGitRepository(from: url, into: parentDir)
                        guard !Task.isCancelled else { return }
                        isCloning = false
                        cloneTask = nil
                        onInstall(clonedDir)
                    } catch is CancellationError {
                        isCloning = false
                        cloneTask = nil
                    } catch {
                        guard !Task.isCancelled else { return }
                        isCloning = false
                        cloneTask = nil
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
            .disabled(!canSubmit)
            .opacity(canSubmit ? 1 : 0.5)
        }
    }
}

// MARK: - Git Plugin URL Validation

enum GitPluginURLInvalidReason: Equatable, Sendable {
    case unsupportedScheme
    case malformed

    @MainActor
    var localizedMessage: String {
        switch self {
        case .unsupportedScheme:
            return SettingsUXCopy.text(
                "marketplace.git.unsupportedScheme",
                "Use an HTTPS or SSH (git@...) repository URL. Local paths belong in Load Local Plugin."
            )
        case .malformed:
            return SettingsUXCopy.text(
                "marketplace.git.malformedUrl",
                "Enter a valid repository URL such as https://github.com/org/repo.git"
            )
        }
    }
}

enum GitPluginURLValidation: Equatable, Sendable {
    case empty
    case valid(url: URL, repoSlug: String?)
    case invalid(GitPluginURLInvalidReason)
}

enum GitPluginURLValidator {
    static func validate(_ raw: String) -> GitPluginURLValidation {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }

        if trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) != nil {
            return .invalid(.malformed)
        }

        // SCP-style SSH URL: git@github.com:org/repo.git
        if !trimmed.contains("://"),
           trimmed.hasPrefix("git@"),
           let colonIndex = trimmed.firstIndex(of: ":") {
            let hostPart = trimmed[trimmed.index(trimmed.startIndex, offsetBy: 4)..<colonIndex]
            let pathPart = String(trimmed[trimmed.index(after: colonIndex)...])
            let slug = extractSlug(fromPath: pathPart)
            if !hostPart.isEmpty, slug != nil, let url = URL(string: trimmed) {
                return .valid(url: url, repoSlug: slug)
            }
            return .invalid(.malformed)
        }

        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased() else {
            return .invalid(.malformed)
        }

        let allowedSchemes: Set<String> = ["https", "http", "ssh", "git"]
        guard allowedSchemes.contains(scheme) else {
            return .invalid(.unsupportedScheme)
        }

        guard let host = url.host, !host.isEmpty else {
            return .invalid(.malformed)
        }

        let slug = extractSlug(fromPath: url.path)
        guard slug != nil || trimmed.hasSuffix(".git") else {
            return .invalid(.malformed)
        }
        return .valid(url: url, repoSlug: slug)
    }

    private static func extractSlug(fromPath rawPath: String) -> String? {
        var cleaned = rawPath
        if cleaned.hasSuffix(".git") {
            cleaned = String(cleaned.dropLast(4))
        }
        let parts = cleaned.split(separator: "/").filter { !$0.isEmpty }
        guard parts.count >= 2 else { return nil }
        return "\(parts[parts.count - 2])/\(parts[parts.count - 1])"
    }
}
