// Sources/PurahUI/Settings/Marketplace/SecurityConfirmationSheet.swift
import SwiftUI
import AppKit
import PurahCore

/// The sheet that asks before a community plugin gets shell or telemetry access.
///
/// Split out of `PluginMarketplaceView` so the confirmation lives on its own file,
/// next to the rules it explains.

// MARK: - Security Confirmation Sheet
@MainActor
public struct SecurityConfirmationSheet: View {
    public let manifest: PurahPluginManifest
    public let palette: ThemePalette
    public let nativeCodeWarning: String?
    public let confirmButtonTitle: String?
    public let onConfirm: () -> Void
    public let onCancel: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    public init(
        manifest: PurahPluginManifest,
        palette: ThemePalette,
        nativeCodeWarning: String? = nil,
        confirmButtonTitle: String? = nil,
        onConfirm: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.manifest = manifest
        self.palette = palette
        self.nativeCodeWarning = nativeCodeWarning
        self.confirmButtonTitle = confirmButtonTitle
        self.onConfirm = onConfirm
        self.onCancel = onCancel
    }

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    private var riskSummary: SecurityReviewRiskSummary {
        SecurityReviewRiskSummary(manifest: manifest, hasNativeCodeWarning: nativeCodeWarning != nil)
    }

    private var riskAccent: Color {
        switch riskSummary.tier {
        case .sandboxed: return tokens.successAccent
        case .elevated: return tokens.warningAccent
        case .nativeCode: return tokens.dangerAccent
        }
    }

    public var body: some View {
        let summary = riskSummary
        let confirmBackground = summary.tier == .nativeCode ? tokens.dangerAccent : palette.primaryAccent
        VStack(spacing: 14) {
            // Header with Security Shield
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(riskAccent.opacity(0.16))
                        .frame(width: 44, height: 44)
                    Image(systemName: summary.shieldIcon)
                        .font(.system(size: 22))
                        .foregroundColor(riskAccent)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text("marketplace.review.title".localized)
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .foregroundColor(tokens.hudPrimaryInk)
                    Text("marketplace.review.gate".localized)
                        .font(.caption)
                        .foregroundColor(tokens.hudSecondaryInk)
                }

                Spacer()

                Text(summary.tier.localizedTitle)
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundColor(riskAccent.adaptiveInk(for: colorScheme))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(riskAccent.opacity(0.14))
                    .clipShape(Capsule())
                    .overlay(
                        Capsule()
                            .stroke(riskAccent.opacity(0.35), lineWidth: 1)
                    )
            }

            Divider()
                .background(palette.borderColor.opacity(0.4))

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 12) {
                    // Plugin Summary Card
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color(hex: manifest.defaultColorHex).opacity(0.18))
                                .frame(width: 36, height: 36)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .stroke(Color(hex: manifest.defaultColorHex).opacity(0.6), lineWidth: 1)
                                )
                            Image(systemName: manifest.systemIcon)
                                .font(.system(size: 16))
                                .foregroundColor(Color(hex: manifest.defaultColorHex))
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(manifest.displayName)
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundColor(tokens.hudPrimaryInk)
                                Text("v\(manifest.version)")
                                    .font(.system(size: 9, design: .monospaced))
                                    .foregroundColor(tokens.hudSecondaryInk)
                            }
                            Text(String(format: "marketplace.review.author".localized, manifest.author))
                                .font(.caption2)
                                .foregroundColor(tokens.hudSecondaryInk)
                        }

                        Spacer()

                        Text(manifest.category.rawValue)
                            .font(.system(size: 9, weight: .semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Color(hex: manifest.category.defaultColorHex).opacity(0.15))
                            .foregroundColor(Color(hex: manifest.category.defaultColorHex))
                            .cornerRadius(4)
                    }
                    .padding(10)
                    .background(palette.surfaceBackground)
                    .cornerRadius(8)

                    Text(manifest.description)
                        .font(.system(size: 11))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)

                    if let nativeCodeWarning {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.octagon.fill")
                                .font(.system(size: 13))
                                .foregroundColor(tokens.dangerAccent)
                                .padding(.top, 1)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("marketplace.review.nativeCodeWarningTitle".localized)
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(tokens.dangerAccent)
                                Text(nativeCodeWarning)
                                    .font(.system(size: 10))
                                    .foregroundColor(tokens.hudPrimaryInk)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(tokens.dangerAccent.opacity(0.10))
                        .cornerRadius(7)
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .stroke(tokens.dangerAccent.opacity(0.4), lineWidth: 1)
                        )
                    }

                    // Permissions section
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Text("marketplace.review.capabilities".localized)
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(tokens.hudPrimaryInk)
                            if summary.capabilityCount > 0 {
                                Text("\(summary.capabilityCount)")
                                    .font(tokens.monoFont(size: 9, weight: .semibold))
                                    .foregroundColor(tokens.hudSecondaryInk)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(tokens.controlFill))
                            }
                        }

                        if summary.isStrictlySandboxed {
                            HStack(spacing: 6) {
                                Image(systemName: "checkmark.seal.fill")
                                    .foregroundColor(tokens.successAccent)
                                    .font(.system(size: 12))
                                Text("marketplace.review.noElevated".localized)
                                    .font(.system(size: 11))
                                    .foregroundColor(tokens.hudSecondaryInk)
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(tokens.successAccent.opacity(0.08))
                            .cornerRadius(6)
                        } else {
                            VStack(spacing: 6) {
                                ForEach(manifest.permissions, id: \.rawValue) { perm in
                                    capabilityRow(
                                        icon: perm.icon,
                                        tint: tokens.warningAccent,
                                        title: perm.rawValue,
                                        detail: perm.securityDescription
                                    )
                                }

                                if !summary.allowedDomains.isEmpty {
                                    capabilityRow(
                                        icon: "network",
                                        tint: tokens.primaryAccent,
                                        title: SettingsUXCopy.text("marketplace.review.networkDomains", "Network Access"),
                                        detail: summary.allowedDomains.joined(separator: ", ")
                                    )
                                }

                                if summary.usesAI {
                                    capabilityRow(
                                        icon: "sparkles",
                                        tint: tokens.primaryAccent,
                                        title: SettingsUXCopy.text("marketplace.review.usesAI", "AI Assistant"),
                                        detail: SettingsUXCopy.text(
                                            "marketplace.review.usesAIDesc",
                                            "May send prompts to your configured AI provider when invoked."
                                        )
                                    )
                                }

                                if !summary.allowedURLSchemes.isEmpty {
                                    capabilityRow(
                                        icon: "arrow.up.forward.app",
                                        tint: tokens.warningAccent,
                                        title: SettingsUXCopy.text("marketplace.review.urlSchemes", "Custom URL Schemes"),
                                        detail: summary.allowedURLSchemes.joined(separator: ", ")
                                    )
                                }

                                if !summary.unsupportedPermissions.isEmpty {
                                    capabilityRow(
                                        icon: "questionmark.diamond.fill",
                                        tint: tokens.dangerAccent,
                                        title: SettingsUXCopy.text("marketplace.review.unsupportedCapabilities", "Unsupported Capabilities"),
                                        detail: summary.unsupportedPermissions.joined(separator: ", ")
                                    )
                                }
                            }
                        }
                    }

                    // Security Disclaimer Notice
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(tokens.warningAccent)
                            .font(.system(size: 10))
                        Text("marketplace.review.warning".localized)
                            .font(.system(size: 9.5))
                            .foregroundColor(tokens.hudSecondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            Divider()
                .background(palette.borderColor.opacity(0.4))

            // Action Buttons
            HStack {
                Button("common.cancel".localized) {
                    onCancel()
                }
                .buttonStyle(.tactile)
                .keyboardShortcut(.cancelAction)

                Spacer()

                Button {
                    onConfirm()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "shield.checkered")
                        Text(confirmButtonTitle ?? "marketplace.review.trustAndInstall".localized)
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(confirmBackground.contrastingSolidInk)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(confirmBackground)
                    .cornerRadius(6)
                }
                .buttonStyle(.tactile)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480, height: 460)
        .background(palette.background)
    }

    private func capabilityRow(
        icon: String,
        tint: Color,
        title: String,
        detail: String
    ) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12))
                .foregroundColor(tint)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(tokens.hudPrimaryInk)
                Text(detail)
                    .font(.system(size: 9.5))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .padding(6)
        .background(tokens.hudPrimaryInk.opacity(0.04))
        .cornerRadius(6)
    }
}

// MARK: - Security Review Risk Summary

enum SecurityReviewRiskTier: Equatable, Sendable {
    case sandboxed
    case elevated
    case nativeCode

    @MainActor
    var localizedTitle: String {
        switch self {
        case .sandboxed:
            return SettingsUXCopy.text("marketplace.review.risk.sandboxed", "Sandboxed")
        case .elevated:
            return SettingsUXCopy.text("marketplace.review.risk.elevated", "Elevated Access")
        case .nativeCode:
            return SettingsUXCopy.text("marketplace.review.risk.native", "Native Code")
        }
    }
}

struct SecurityReviewRiskSummary: Equatable, Sendable {
    let tier: SecurityReviewRiskTier
    let allowedDomains: [String]
    let allowedURLSchemes: [String]
    let unsupportedPermissions: [String]
    let usesAI: Bool
    let capabilityCount: Int
    let isStrictlySandboxed: Bool

    var shieldIcon: String {
        switch tier {
        case .sandboxed: return "checkmark.shield.fill"
        case .elevated: return "lock.shield.fill"
        case .nativeCode: return "exclamationmark.shield.fill"
        }
    }

    init(manifest: PurahPluginManifest, hasNativeCodeWarning: Bool) {
        let domains = (manifest.allowedDomains ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let schemes = (manifest.allowedURLSchemes ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let unsupported = manifest.unsupportedPermissions
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        self.allowedDomains = domains
        self.allowedURLSchemes = schemes
        self.unsupportedPermissions = unsupported
        self.usesAI = manifest.usesAI

        var count = manifest.permissions.count
        if !domains.isEmpty { count += 1 }
        if manifest.usesAI { count += 1 }
        if !schemes.isEmpty { count += 1 }
        if !unsupported.isEmpty { count += 1 }
        self.capabilityCount = count

        self.isStrictlySandboxed = !hasNativeCodeWarning && count == 0
        if hasNativeCodeWarning {
            self.tier = .nativeCode
        } else if count > 0 {
            self.tier = .elevated
        } else {
            self.tier = .sandboxed
        }
    }
}
