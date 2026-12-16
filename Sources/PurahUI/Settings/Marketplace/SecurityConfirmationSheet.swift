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

    public var body: some View {
        VStack(spacing: 14) {
            // Header with Security Shield
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill((nativeCodeWarning != nil ? tokens.dangerAccent : tokens.warningAccent).opacity(0.16))
                        .frame(width: 44, height: 44)
                    Image(systemName: nativeCodeWarning != nil ? "exclamationmark.shield.fill" : "lock.shield.fill")
                        .font(.system(size: 22))
                        .foregroundColor(nativeCodeWarning != nil ? tokens.dangerAccent : tokens.warningAccent)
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
                        Text("marketplace.review.capabilities".localized)
                            .font(.system(size: 11, weight: .bold))
                            .foregroundColor(tokens.hudPrimaryInk)

                        if manifest.permissions.isEmpty && nativeCodeWarning == nil {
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
                        } else if !manifest.permissions.isEmpty {
                            VStack(spacing: 6) {
                                ForEach(manifest.permissions, id: \.rawValue) { perm in
                                    HStack(alignment: .top, spacing: 8) {
                                        Image(systemName: perm.icon)
                                            .font(.system(size: 12))
                                            .foregroundColor(tokens.warningAccent)
                                            .frame(width: 16)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(perm.rawValue)
                                                .font(.system(size: 11, weight: .semibold))
                                                .foregroundColor(tokens.hudPrimaryInk)
                                            Text(perm.securityDescription)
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
                    .foregroundColor(palette.primaryAccent.contrastingSolidInk)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(palette.primaryAccent)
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
}
