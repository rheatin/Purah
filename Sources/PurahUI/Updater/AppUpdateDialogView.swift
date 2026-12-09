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
                        .foregroundColor(tokens.hudSecondaryInk)
                }
                Spacer()
            }

            hairline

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
                            .foregroundColor(tokens.hudSecondaryInk)
                        Text("updater.idle".localized)
                            .font(tokens.bodyFont(size: 11.5, weight: .regular))
                            .foregroundColor(tokens.hudSecondaryInk)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 140)

                case .checking:
                    VStack(spacing: 12) {
                        ProgressView()
                            .tint(tokens.primaryAccent)
                        Text("updater.checking".localized)
                            .font(tokens.bodyFont(size: 10.5, weight: .regular))
                            .foregroundColor(tokens.hudSecondaryInk)
                    }
                    .frame(maxWidth: .infinity, minHeight: 140)

                case .upToDate:
                    VStack(spacing: 10) {
                        Image(systemName: "checkmark.shield.fill")
                            .font(.system(size: 36))
                            .foregroundColor(tokens.successAccent)
                        Text("updater.upToDate".localized)
                            .font(tokens.bodyFont(size: 11.5, weight: .medium))
                            .foregroundColor(tokens.hudPrimaryInk)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 140)

                case .updateAvailable(let release), .manualUpdateRequired(let release, _):
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("updater.newVersion".localized)
                                .font(tokens.displayFont(size: 13, weight: .bold))
                                .foregroundColor(tokens.primaryAccent.adaptiveInk(for: colorScheme))
                            Spacer()
                            Text("updater.released".localized)
                                .font(tokens.monoFont(size: 9.5, weight: .semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(tokens.warningAccent.opacity(0.18))
                                .foregroundColor(tokens.warningAccent)
                                .cornerRadius(4)
                        }

                        if case .manualUpdateRequired(_, let reason) = updater.state {
                            Text(Self.manualOnlyNote(for: reason))
                                .font(tokens.bodyFont(size: 10, weight: .regular))
                                .foregroundColor(tokens.hudSecondaryInk)
                                .fixedSize(horizontal: false, vertical: true)
                        } else if !updater.hasVerifiedPublisher {
                            // Installing, but honestly: the download is
                            // matched against its published checksum, and the
                            // signature is verified for integrity rather than
                            // for a publisher that does not exist.
                            Text("updater.unsignedBuildNote".localized)
                                .font(tokens.bodyFont(size: 10, weight: .regular))
                                .foregroundColor(tokens.hudSecondaryInk)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        InteractiveMarkdownPreviewView(
                            // Resolved (not `currentLanguage`) so `.system` shows
                            // the OS language, and reading the observable
                            // language here is what re-renders the notes when
                            // the person switches language with the dialog open.
                            markdown: release.releaseNotes(for: LocalizationManager.shared.resolvedLanguage),
                            fontSize: 11,
                            accentColor: tokens.primaryAccent.adaptiveInk(for: tokens.colorScheme),
                            showsScrollToBottomButton: false,
                            autoFollowTail: false,
                            onToggleChecklist: { _ in }
                        )
                        .frame(height: 155)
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
                            .tint(tokens.primaryAccent)
                            .frame(width: 260)
                        Text(progress > 0
                             ? String(format: "updater.downloadingPercent".localized, Int((progress * 100).rounded()))
                             : "updater.downloading".localized)
                            .font(tokens.monoFont(size: 11, weight: .regular))
                            .foregroundColor(tokens.hudSecondaryInk)
                    }
                    .frame(maxWidth: .infinity, minHeight: 140)

                case .installing:
                    VStack(spacing: 12) {
                        ProgressView()
                            .progressViewStyle(.circular)
                            .tint(tokens.primaryAccent)
                        Text("updater.replacing".localized)
                            .font(tokens.bodyFont(size: 11.5, weight: .medium))
                            .foregroundColor(tokens.hudPrimaryInk)
                    }
                    .frame(maxWidth: .infinity, minHeight: 140)

                case .failed(let error):
                    VStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(tokens.dangerAccent)
                            .font(.largeTitle)
                        Text(String(format: "updater.checkFailed".localized, error))
                            .font(tokens.bodyFont(size: 10.5, weight: .regular))
                            .foregroundColor(tokens.hudSecondaryInk)
                    }
                    .frame(maxWidth: .infinity, minHeight: 140)
                }
            }
            // The dialog has a fixed window height so it does not jump while
            // the updater moves between states. Let the status area absorb
            // that height: the answer stays centered and the footer stays on
            // the bottom edge instead of floating above a dead band.
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            hairline

            // Bottom Buttons
            HStack {
                Toggle(
                    "general.startup.autoUpdate.title".localized,
                    isOn: Binding(
                        get: { updater.isAutoCheckEnabled },
                        set: { updater.isAutoCheckEnabled = $0 }
                    )
                )
                .toggleStyle(
                    PurahCheckboxToggleStyle(
                        helpText: "general.startup.autoUpdate.title".localized
                    )
                )

                Spacer()

                secondaryActionButton("updater.button.close".localized, action: onClose)

                switch updater.state {
                case .updateAvailable(let release):
                    primaryActionButton("updater.button.updateRestart".localized) {
                        Task {
                            await updater.downloadAndInstall(release: release)
                        }
                    }

                case .manualUpdateRequired(let release, _):
                    primaryActionButton("updater.button.download".localized) {
                        NSWorkspace.shared.open(release.downloadURL)
                    }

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
                                .tint(tokens.primaryAccent)
                            Text("updater.checking".localized)
                                .font(tokens.bodyFont(size: 10.5, weight: .regular))
                                .foregroundColor(tokens.hudSecondaryInk)
                        }
                    } else {
                        primaryActionButton("updater.button.check".localized) {
                            Task {
                                // The person pressed the button: never rate-limit
                                // them to the quarter-hour floor.
                                await updater.checkForUpdates(force: true)
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 32)
        .padding(.bottom, 20)
        .frame(
            minWidth: 480,
            maxWidth: 480,
            minHeight: 440,
            maxHeight: 440,
            alignment: .top
        )
        .liquidDrawerBackground(
            shape: dialogShape,
            accentColor: tokens.primaryAccent,
            includesOuterShadow: false
        )
        .ignoresSafeArea(.container, edges: .top)
        .task {
            // Opening the dialog *is* the request to check. The menu item
            // starts one too; `checkForUpdates` ignores a second call while
            // one is really in flight, so whichever arrives first wins — and
            // the old test for whether one was in flight (`state == .checking`)
            // is exactly what left the spinner running when a check leaked.
            await updater.checkForUpdates(force: true)
        }
    }

    private var hairline: some View {
        Rectangle()
            .fill(tokens.hairlineBorder)
            .frame(height: max(0.5, CGFloat(tokens.geometry.borderWidth)))
    }

    /// Why this release has to be installed by hand. Each reason is a different
    /// fact the person can act on, so they get different sentences rather than
    /// one vague "cannot install" line.
    static func manualOnlyNote(for reason: ManualUpdateReason) -> String {
        switch reason {
        case .missingChecksum:
            return "updater.manualOnly".localized
        case .signingCertificateChanged:
            return "updater.manualOnlyCertificate".localized
        case .unsupportedBuild:
            return "updater.manualOnlyUnsigned".localized
        }
    }

    private func primaryActionButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(tokens.bodyFont(size: 10.5, weight: .semibold))
                .foregroundColor(tokens.hudPrimaryInk)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
        }
        .buttonStyle(
            TactileKeycapButtonStyle(
                cornerRadius: CGFloat(tokens.geometry.controlRadius),
                fillColor: tokens.primaryAccent.opacity(tokens.isDark ? 0.28 : 0.16),
                borderColor: tokens.primaryAccent.opacity(0.78)
            )
        )
    }

    private func secondaryActionButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(tokens.bodyFont(size: 10.5, weight: .semibold))
                .foregroundColor(tokens.hudSecondaryInk)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
        }
        .buttonStyle(
            TactileKeycapButtonStyle(
                cornerRadius: CGFloat(tokens.geometry.controlRadius),
                fillColor: tokens.controlFill,
                borderColor: tokens.cardBorder
            )
        )
    }
}
