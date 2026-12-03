// Sources/PurahUI/Updater/AppUpdateDialogView.swift
import SwiftUI
import AppKit
import PurahCore

public struct AppUpdateDialogView: View {
    public let updater: AppUpdaterManager
    public let onClose: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public init(updater: AppUpdaterManager = .shared, onClose: @escaping () -> Void) {
        self.updater = updater
        self.onClose = onClose
    }

    public var body: some View {
        let dialogShape = UnevenRoundedRectangle(
            topLeadingRadius: CGFloat(tokens.geometry.drawerOuterRadius),
            bottomLeadingRadius: CGFloat(tokens.geometry.drawerOuterRadius),
            bottomTrailingRadius: CGFloat(tokens.geometry.drawerOuterRadius),
            topTrailingRadius: CGFloat(tokens.geometry.drawerOuterRadius),
            style: .continuous
        )

        VStack(spacing: 16) {
            // Header
            HStack(spacing: 12) {
                Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                    .font(.system(size: 32))
                    .foregroundColor(tokens.primaryAccent.adaptiveInk(for: tokens.colorScheme))

                VStack(alignment: .leading, spacing: 2) {
                    Text("updater.title".localized)
                        .font(tokens.displayFont(size: 15, weight: .bold))
                        .foregroundColor(tokens.hudPrimaryInk)
                    Text(String(format: "updater.currentVersion".localized, updater.currentVersion))
                        .font(tokens.monoFont(size: 11, weight: .regular))
                        .foregroundColor(.secondary)
                }
                Spacer()
            }

            Divider()

            // Content based on state.
            //
            // No `.transition` and no `.animation` here, on purpose. The
            // branches shared one spring, and switching to `.updateAvailable`
            // (a ScrollView of release notes) while the `.checking` branch was
            // still being removed left the dialog frozen on its spinner: the
            // state had the answer, the window still drew the check, and only
            // closing and reopening — a fresh view graph — showed it. A state
            // that is being reported as "still checking" must never depend on
            // an animation finishing.
            ZStack {
                switch updater.state {
                case .idle:
                    // Not the same thing as checking. This used to share the
                    // checking branch, so the dialog opened on a spinner that
                    // was not spinning on anything — it looked like a check in
                    // progress and waited for a button nobody knew to press.
                    VStack(spacing: 10) {
                        Image(systemName: "arrow.down.circle")
                            .font(.system(size: 34))
                            .foregroundColor(.secondary)
                        Text("updater.idle".localized)
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 140)

                case .checking:
                    VStack(spacing: 12) {
                        ProgressView()
                        Text("updater.checking".localized)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 140)

                case .upToDate:
                    VStack(spacing: 10) {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.system(size: 36))
                            .foregroundColor(.green)
                        Text("updater.upToDate".localized)
                            .font(.subheadline)
                            .foregroundColor(.primary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 140)

                case .updateAvailable(let release), .manualUpdateRequired(let release):
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("updater.newVersion".localized)
                                .font(.headline)
                                .foregroundColor(.accentColor)
                            Spacer()
                            Text("updater.released".localized)
                                .font(.system(.caption, design: .monospaced).weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.orange.opacity(0.18))
                                .foregroundColor(.orange)
                                .cornerRadius(4)
                        }

                        if case .manualUpdateRequired = updater.state {
                            Text(release.normalizedSHA256 == nil
                                 ? "updater.manualOnly".localized
                                 : "updater.manualOnlyUnsigned".localized)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        } else if !updater.hasVerifiedPublisher {
                            // Installing, but honestly: the download is
                            // matched against its published checksum, and the
                            // signature is verified for integrity rather than
                            // for a publisher that does not exist.
                            Text("updater.unsignedBuildNote".localized)
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        ScrollView {
                            UpdateNotesView(markdown: release.releaseNotes)
                                .padding(10)
                        }
                        .frame(height: 150)
                        .background(
                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                                .fill(tokens.recessedWellFill)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                                .strokeBorder(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous))
                    }

                case .downloading(let progress):
                    VStack(spacing: 12) {
                        // Determinate as soon as the server reports a length.
                        // A bar that only ever bounces says "something is
                        // happening" without saying how much is left.
                        ProgressView(value: progress > 0 ? progress : nil)
                            .progressViewStyle(.linear)
                            .frame(width: 260)
                        Text(progress > 0
                             ? String(format: "updater.downloadingPercent".localized, Int((progress * 100).rounded()))
                             : "updater.downloading".localized)
                            .font(.system(.subheadline, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 140)

                case .installing:
                    VStack(spacing: 12) {
                        ProgressView()
                            .progressViewStyle(.circular)
                        Text("updater.replacing".localized)
                            .font(.subheadline.weight(.medium))
                            .foregroundColor(.primary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 140)

                case .failed(let error):
                    VStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.red)
                            .font(.largeTitle)
                        Text(String(format: "updater.checkFailed".localized, error))
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 140)
                }
            }

            Divider()

            // Bottom Buttons
            HStack {
                Toggle(
                    "general.startup.autoUpdate.title".localized,
                    isOn: Binding(
                        get: { updater.isAutoCheckEnabled },
                        set: { updater.isAutoCheckEnabled = $0 }
                    )
                )
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .font(.caption)
                .foregroundColor(.secondary)

                Spacer()

                Button("Close") {
                    onClose()
                }
                .buttonStyle(.tactile)
                .foregroundColor(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)

                switch updater.state {
                case .updateAvailable(let release):
                    Button("Update & Restart") {
                        Task {
                            await updater.downloadAndInstall(release: release)
                        }
                    }
                    .buttonStyle(.borderedProminent)

                case .manualUpdateRequired(let release):
                    Button("updater.button.download".localized) {
                        NSWorkspace.shared.open(release.downloadURL)
                    }
                    .buttonStyle(.borderedProminent)

                case .downloading, .installing, .checking:
                    // Nothing to press: the dialog is working. Offering a
                    // "Check for Updates" button mid-check is what made the
                    // dialog look like it was waiting for a click.
                    EmptyView()

                default:
                    // The body keeps the last answer while a re-check runs, so
                    // the footer is the only place that can say one is running.
                    if updater.isChecking {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.small)
                            Text("updater.checking".localized)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    } else {
                        Button("updater.button.check".localized) {
                            Task {
                                // The person pressed the button: never rate-limit
                                // them to the quarter-hour floor.
                                await updater.checkForUpdates(force: true)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 460)
        .liquidDrawerBackground(shape: dialogShape, accentColor: tokens.primaryAccent)
        .task {
            // Opening the dialog *is* the request to check. The menu item
            // starts one too; `checkForUpdates` ignores a second call while
            // one is really in flight, so whichever arrives first wins — and
            // the old test for whether one was in flight (`state == .checking`)
            // is exactly what left the spinner running when a check leaked.
            await updater.checkForUpdates(force: true)
        }
    }
}

/// Release notes rendered with block-level Markdown structure (`#`, `##`, `###`,
/// bullets, dividers, quotes) plus inline Markdown styling (`**bold**`, `*italic*`,
/// `` `code` ``, `[links](url)`, `~~strikethrough~~`).
///
/// Whole-document `AttributedString(markdown:)` with `.full` collapses blocks
/// into a single paragraph in SwiftUI `Text`, so blocks are parsed line-by-line
/// while each line's content is parsed with `.inlineOnlyPreservingWhitespace`.
internal struct UpdateNotesView: View {
    let markdown: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(markdown.components(separatedBy: .newlines).enumerated()), id: \.offset) { _, raw in
                row(for: raw)
            }
        }
        .foregroundColor(.primary.opacity(0.9))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    internal static func inlineMarkdown(_ text: String) -> AttributedString {
        guard var parsed = try? AttributedString(
            markdown: text,
            options: .init(
                allowsExtendedAttributes: false,
                interpretedSyntax: .inlineOnlyPreservingWhitespace,
                failurePolicy: .returnPartiallyParsedIfPossible
            )
        ) else {
            return AttributedString(text)
        }

        for run in parsed.runs {
            if let intent = run.inlinePresentationIntent, intent.contains(.code) {
                parsed[run.range].font = .system(size: 10.5, design: .monospaced)
                parsed[run.range].backgroundColor = Color.primary.opacity(0.08)
            }
        }
        return parsed
    }

    @ViewBuilder
    private func row(for raw: String) -> some View {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if line.isEmpty {
            Color.clear.frame(height: 3)
        } else if line == "---" || line == "***" || line == "___" {
            Divider()
                .padding(.vertical, 2)
        } else if let title = line.droppingPrefix("# ") {
            Text(Self.inlineMarkdown(title))
                .font(.system(size: 12.5, weight: .bold, design: .rounded))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 2)
        } else if let heading = line.droppingPrefix("## ") {
            Text(Self.inlineMarkdown(heading))
                .font(.system(size: 11.5, weight: .bold))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
        } else if let subheading = line.droppingPrefix("### ") ?? line.droppingPrefix("#### ") {
            Text(Self.inlineMarkdown(subheading))
                .font(.system(size: 11, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 3)
        } else if let quote = line.droppingPrefix("> ") {
            HStack(alignment: .top, spacing: 6) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.secondary.opacity(0.45))
                    .frame(width: 2)
                Text(Self.inlineMarkdown(quote))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, 2)
        } else if let bullet = line.droppingPrefix("* ") ?? line.droppingPrefix("- ") {
            HStack(alignment: .top, spacing: 6) {
                Text("•")
                    .foregroundColor(.secondary)
                Text(Self.inlineMarkdown(bullet))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.system(size: 11))
            .lineSpacing(1.5)
            .padding(.leading, 4)
        } else {
            Text(Self.inlineMarkdown(line))
                .font(.system(size: 11))
                .lineSpacing(1.5)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private extension String {
    func droppingPrefix(_ prefix: String) -> String? {
        hasPrefix(prefix) ? String(dropFirst(prefix.count)) : nil
    }
}
