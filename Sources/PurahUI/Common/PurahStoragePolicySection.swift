// Sources/PurahUI/Common/PurahStoragePolicySection.swift
import SwiftUI
import PurahCore

/// Standardized modern settings card container used across all Purah plugin settings views.
public struct PurahPluginSettingsCard<Trailing: View, Content: View>: View {
    public let title: String
    public let subtitle: String?
    public let icon: String
    public let iconColor: Color?
    public let trailing: Trailing
    @ViewBuilder public let content: () -> Content

    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }

    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public init(
        title: String,
        subtitle: String? = nil,
        icon: String,
        iconColor: Color? = nil,
        trailing: Trailing,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.icon = icon
        self.iconColor = iconColor
        self.trailing = trailing
        self.content = content
    }

    public var body: some View {
        let accent = iconColor ?? palette.primaryAccent
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(accent.opacity(0.12))
                        .frame(width: 24, height: 24)
                    Image(systemName: icon)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(accent)
                }

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(title)
                        .font(.system(size: 12, weight: .bold, design: tokens.fontDesign))
                        .foregroundColor(tokens.hudPrimaryInk)

                    if let subtitle = subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 10))
                            .foregroundColor(tokens.hudSecondaryInk)
                    }
                }

                Spacer()

                trailing
            }

            content()
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                .fill(tokens.cardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: CGFloat(tokens.geometry.cardRadius), style: .continuous)
                .stroke(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
        )
        .shadow(color: tokens.contactShadow, radius: 3, x: 0, y: 1)
    }
}

public extension PurahPluginSettingsCard where Trailing == EmptyView {
    init(
        title: String,
        subtitle: String? = nil,
        icon: String,
        iconColor: Color? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            icon: icon,
            iconColor: iconColor,
            trailing: EmptyView(),
            content: content
        )
    }
}

/// Reusable standardized settings section for configuring disk storage retention,
/// quota limits, auto-prune behavior, and Finder file inspection.
public struct PurahStoragePolicySection: View {
    @Binding public var retention: PurahRetentionPeriod
    @Binding public var quota: PurahDiskQuota
    @Binding public var autoPrune: Bool
    public var fileStorage: PurahPluginFileStorage
    public var onClearAll: (@MainActor () -> Void)?

    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }

    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public init(
        retention: Binding<PurahRetentionPeriod>,
        quota: Binding<PurahDiskQuota>,
        autoPrune: Binding<Bool>,
        fileStorage: PurahPluginFileStorage,
        onClearAll: (@MainActor () -> Void)? = nil
    ) {
        self._retention = retention
        self._quota = quota
        self._autoPrune = autoPrune
        self.fileStorage = fileStorage
        self.onClearAll = onClearAll
    }

    public var body: some View {
        PurahPluginSettingsCard(
            title: "clipboard.settings.storagePolicy".localized,
            subtitle: "Automatic expiration, disk quota, and star immunity",
            icon: "internaldrive.fill",
            iconColor: tokens.warningAccent
        ) {
            VStack(alignment: .leading, spacing: 12) {
                // 1. History Retention Period Pill Selector
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("clipboard.settings.retentionPeriod".localized)
                            .font(tokens.bodyFont(size: 11, weight: .semibold))
                            .foregroundColor(tokens.hudPrimaryInk)
                        Spacer()
                        Text(retention.displayName)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(palette.primaryAccent)
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(PurahRetentionPeriod.allCases) { period in
                                let isSelected = retention == period
                                Button {
                                    withAnimation(PurahMotionPolicy.tabSwitch) {
                                        retention = period
                                    }
                                } label: {
                                    Text(period.displayName)
                                        .font(tokens.bodyFont(size: 10, weight: isSelected ? .bold : .medium))
                                        .foregroundColor(isSelected ? palette.primaryAccent : .primary)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .fill(isSelected ? palette.primaryAccent.opacity(0.14) : tokens.controlFill)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .stroke(isSelected ? palette.primaryAccent : tokens.cardBorder, lineWidth: isSelected ? 1.2 : tokens.geometry.borderWidth)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }

                // 2. Disk Storage Quota Pill Selector
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("clipboard.settings.diskQuota".localized)
                            .font(tokens.bodyFont(size: 11, weight: .semibold))
                            .foregroundColor(tokens.hudPrimaryInk)
                        Spacer()
                        Text(quota.displayName)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(palette.primaryAccent)
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(PurahDiskQuota.allCases) { q in
                                let isSelected = quota == q
                                Button {
                                    withAnimation(PurahMotionPolicy.tabSwitch) {
                                        quota = q
                                    }
                                } label: {
                                    Text(q.displayName)
                                        .font(tokens.bodyFont(size: 10, weight: isSelected ? .bold : .medium))
                                        .foregroundColor(isSelected ? palette.primaryAccent : .primary)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .fill(isSelected ? palette.primaryAccent.opacity(0.14) : tokens.controlFill)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                                .stroke(isSelected ? palette.primaryAccent : tokens.cardBorder, lineWidth: isSelected ? 1.2 : tokens.geometry.borderWidth)
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }

                // 3. Auto-Prune Sub-Card Row
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("clipboard.settings.autoPrune".localized)
                            .font(tokens.bodyFont(size: 11, weight: .semibold))
                            .foregroundColor(tokens.hudPrimaryInk)
                        Text("storage.autoPurge".localized)
                            .font(.system(size: 9.5))
                            .foregroundColor(tokens.hudSecondaryInk)
                    }
                    Spacer()
                    Toggle("", isOn: $autoPrune)
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .labelsHidden()
                        .purahRowAccessibility("clipboard.settings.autoPrune".localized, detail: "storage.autoPurge".localized)
                }
                .padding(9)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(tokens.hudPrimaryInk.opacity(0.03))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(palette.borderColor.opacity(0.2), lineWidth: 0.8)
                )

                // 4. Star Protection Banner
                HStack(spacing: 8) {
                    Image(systemName: "star.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(tokens.warningAccent)
                    Text("clipboard.settings.pinProtectionNotice".localized)
                        .font(.system(size: 10))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                }
                .padding(8)
                .background(tokens.warningAccent.opacity(0.08))
                .cornerRadius(7)
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(tokens.warningAccent.opacity(0.2), lineWidth: 0.8)
                )

                // 5. Footer Action Bar
                HStack(spacing: 8) {
                    HStack(spacing: 4) {
                        Text("storage.diskUsage".localized)
                            .font(.system(size: 10))
                            .foregroundColor(tokens.hudSecondaryInk)
                        Text(fileStorage.diskUsageFormatted)
                            .font(.system(size: 10, weight: .bold, design: .monospaced))
                            .foregroundColor(tokens.warningAccent)
                    }

                    Spacer()

                    Button {
                        fileStorage.openInFinder()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "folder.fill")
                                .font(.system(size: 10))
                            Text("storage.openInFinder".localized)
                                .font(tokens.bodyFont(size: 10, weight: .semibold))
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(tokens.controlFill)
                        .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(tokens.cardBorder, lineWidth: tokens.geometry.borderWidth)
                        )
                    }
                    .buttonStyle(.plain)

                    if let onClearAll {
                        PurahClearButton(
                            title: "Clear Unstarred",
                            icon: "trash.fill",
                            isCompact: false,
                            helpText: "Remove all unstarred items"
                        ) {
                            onClearAll()
                        }
                    }
                }
            }
        }
    }
}

public struct PurahStackedDecomposeNoticeView: View {
    public let podId: String
    public let store: PurahWorkspaceStore
    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public init(podId: String, store: PurahWorkspaceStore) {
        self.podId = podId
        self.store = store
    }

    public var body: some View {
        if store.isInSharedMajorPod(podId: podId) {
            HStack(spacing: 10) {
                Image(systemName: "square.stack.3d.up.trianglebadge.exclamationmark.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(tokens.warningAccent)

                VStack(alignment: .leading, spacing: 2) {
                    Text("settings.stacked.decomposeDisabled.title".localized)
                        .font(tokens.bodyFont(size: 10.5, weight: .bold))
                        .foregroundColor(tokens.hudPrimaryInk)
                    Text("settings.stacked.decomposeDisabled.subtitle".localized)
                        .font(.system(size: 9.5))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 6)

                Button {
                    withAnimation(PurahMotionPolicy.surface) {
                        store.splitPodFromMajorGroup(id: podId)
                    }
                } label: {
                    Text("settings.stacked.unstackNow".localized)
                        .font(tokens.bodyFont(size: 9.5, weight: .bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(tokens.warningAccent)
                        )
                        .foregroundColor(Color.slateInk)
                }
                .buttonStyle(.tactile)
                .fixedSize()
            }
            .padding(9)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(tokens.warningAccent.opacity(0.10))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(tokens.warningAccent.opacity(0.35), lineWidth: 0.8)
            )
        }
    }
}

// MARK: - Standardized Clear Button
public struct PurahClearButton: View {
    public let title: String?
    public let icon: String
    public let isCompact: Bool
    public let helpText: String?
    public let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    @State private var isHovered: Bool = false

    public init(
        title: String? = nil,
        icon: String = "trash",
        isCompact: Bool = true,
        helpText: String? = nil,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.icon = icon
        self.isCompact = isCompact
        self.helpText = helpText
        self.action = action
    }

    public var body: some View {
        let fgColor = Color(red: 1.0, green: 0.42, blue: 0.42)
        Button(action: action) {
            HStack(spacing: isCompact ? 3 : 4) {
                Image(systemName: icon)
                    .font(.system(size: isCompact ? 8 : 9.5, weight: .semibold))
                if let title, !title.isEmpty {
                    Text(title)
                        .font(tokens.bodyFont(size: isCompact ? 8.5 : 10, weight: .semibold))
                        .lineLimit(1)
                }
            }
            .foregroundColor(fgColor)
            .padding(.horizontal, isCompact ? (title == nil ? 5 : 6) : 9)
            .padding(.vertical, isCompact ? 2.5 : 4.5)
            .background(
                RoundedRectangle(cornerRadius: isCompact ? 5 : 6, style: .continuous)
                    .fill(tokens.dangerAccent.opacity(isHovered ? 0.22 : 0.12))
            )
            .overlay(
                RoundedRectangle(cornerRadius: isCompact ? 5 : 6, style: .continuous)
                    .stroke(tokens.dangerAccent.opacity(isHovered ? 0.55 : 0.32), lineWidth: isCompact ? 0.6 : 0.8)
            )
        }
        .buttonStyle(.tactile)
        .fixedSize()
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.14)) {
                isHovered = hovering
            }
        }
        .help(helpText ?? (title ?? "Clear"))
        .accessibilityLabel(helpText ?? (title ?? "Clear"))
    }
}
