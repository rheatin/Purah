// Sources/PurahUI/Settings/OnboardingWorkbenchView.swift
import SwiftUI
import AppKit
import PurahCore

/// Pure navigation & progress model for the 5-step onboarding workbench.
public struct OnboardingStepProgressModel: Equatable, Sendable {
    public let step: OnboardingGuideStep
    public let totalSteps: Int

    public init(step: OnboardingGuideStep, totalSteps: Int = OnboardingGuideStep.allCases.count) {
        self.step = step
        self.totalSteps = max(totalSteps, 1)
    }

    public var stepNumber: Int { step.rawValue + 1 }

    public var progressFraction: Double {
        min(max(Double(stepNumber) / Double(totalSteps), 0.0), 1.0)
    }

    public var canGoBack: Bool { step.rawValue > 0 }
    public var canSkipStep: Bool { step.rawValue < totalSteps - 1 }
    public var isFinalStep: Bool { step.rawValue >= totalSteps - 1 }

    public var previousStep: OnboardingGuideStep? {
        OnboardingGuideStep(rawValue: step.rawValue - 1)
    }

    public var nextStep: OnboardingGuideStep? {
        OnboardingGuideStep(rawValue: step.rawValue + 1)
    }
}

/// Action state resolved for a single permission row in Onboarding Act 5.
public enum OnboardingPermissionRowAction: Equatable, Sendable {
    case granted
    case ready
    case requestPrompt
    case openSettings(anchor: String)
    case unavailable
}

/// Pure, testable permission row representation for Onboarding Act 5.
public struct OnboardingPermissionEntry: Identifiable, Equatable, Sendable {
    public let permission: PluginPermission
    public let status: AccessStatus
    public let action: OnboardingPermissionRowAction

    public var id: String { permission.rawValue }

    public init(
        permission: PluginPermission,
        status: AccessStatus,
        action: OnboardingPermissionRowAction
    ) {
        self.permission = permission
        self.status = status
        self.action = action
    }

    public var isReady: Bool {
        action == .granted || action == .ready
    }

    public var needsSettingsFollowUp: Bool {
        if case .openSettings = action { return true }
        return false
    }
}

/// Summary metrics for the Onboarding Act 5 permission step.
public struct OnboardingPermissionSummary: Equatable, Sendable {
    public let readyCount: Int
    public let totalCount: Int
    public let pendingPromptablePermissions: [PluginPermission]
    public let hasSettingsGatedFollowUp: Bool

    public var allReady: Bool { readyCount >= totalCount }
}

/// Pure planner deciding which permissions Onboarding Act 5 shows and what
/// zero-dead-end action each row exposes.
public enum OnboardingPermissionPlanner {
    public static func activePermissions(forEnabledPodIds enabledIds: Set<String>) -> [PluginPermission] {
        var permissions: [PluginPermission] = [.accessibility]
        if enabledIds.contains("calendar") {
            permissions.append(.calendar)
        }
        if enabledIds.contains("todo") {
            permissions.append(.reminders)
        }
        if enabledIds.contains("ai") {
            permissions.append(.screenRecording)
        }
        if enabledIds.contains("terminal") || enabledIds.contains("scripts") {
            permissions.append(.shellExecution)
        }
        if enabledIds.contains("music") {
            permissions.append(.appleMusic)
        }
        return permissions
    }

    public static func resolveAction(
        for permission: PluginPermission,
        status: AccessStatus,
        optimisticallyGranted: Bool,
        wasPromptedThisSession: Bool
    ) -> OnboardingPermissionRowAction {
        if status == .authorized || optimisticallyGranted {
            return .granted
        }
        if status == .standardCapability {
            return .ready
        }
        switch status {
        case .denied, .restricted, .requiresApproval:
            if let anchor = permission.privacySettingsAnchor {
                return .openSettings(anchor: anchor)
            }
            return .unavailable
        case .notDetermined:
            if wasPromptedThisSession,
               (permission == .accessibility || permission == .screenRecording),
               let anchor = permission.privacySettingsAnchor {
                return .openSettings(anchor: anchor)
            }
            return .requestPrompt
        case .authorized:
            return .granted
        case .standardCapability:
            return .ready
        }
    }

    public static func entries(
        enabledPodIds: Set<String>,
        statusProvider: (PluginPermission) -> AccessStatus,
        optimisticallyGranted: Set<PluginPermission> = [],
        promptedThisSession: Set<PluginPermission> = []
    ) -> [OnboardingPermissionEntry] {
        activePermissions(forEnabledPodIds: enabledPodIds).map { permission in
            let status = statusProvider(permission)
            let action = resolveAction(
                for: permission,
                status: status,
                optimisticallyGranted: optimisticallyGranted.contains(permission),
                wasPromptedThisSession: promptedThisSession.contains(permission)
            )
            return OnboardingPermissionEntry(
                permission: permission,
                status: status,
                action: action
            )
        }
    }

    public static func summarize(entries: [OnboardingPermissionEntry]) -> OnboardingPermissionSummary {
        let readyCount = entries.filter(\.isReady).count
        let pendingPromptable = entries
            .filter { $0.action == .requestPrompt && ($0.permission == .calendar || $0.permission == .reminders) }
            .map(\.permission)
        let hasSettingsFollowUp = entries.contains(where: \.needsSettingsFollowUp)
        return OnboardingPermissionSummary(
            readyCount: readyCount,
            totalCount: entries.count,
            pendingPromptablePermissions: pendingPromptable,
            hasSettingsGatedFollowUp: hasSettingsFollowUp
        )
    }
}

public struct OnboardingWorkbenchView: View {
    public let store: PurahWorkspaceStore

    @Environment(\.colorScheme) private var colorScheme

    private var palette: ThemePalette {
        ThemeManager.shared.palette
    }
    private var tokens: PurahSurfaceTokens { PurahSurfaceTokens(colorScheme: colorScheme) }
    private var controlRadius: CGFloat { CGFloat(tokens.geometry.controlRadius) }
    private var cardRadius: CGFloat { CGFloat(tokens.geometry.cardRadius) }
    private var stepProgress: OnboardingStepProgressModel {
        OnboardingStepProgressModel(step: store.onboardingStep)
    }

    private func grammarTabColor(_ tab: GrammarTab) -> Color {
        switch tab {
        case .positionResize: return tokens.warningAccent
        case .decompose: return palette.secondaryAccent
        case .stack: return tokens.warningAccent
        case .pages: return palette.secondaryAccent
        case .breathing: return tokens.successAccent
        }
    }

    private func simulatedAppAccent(_ app: OnboardingSimulatedApp) -> Color {
        switch app {
        case .xcode: return palette.secondaryAccent
        case .safari: return tokens.primaryAccent
        case .figma: return tokens.warningAccent
        }
    }

    // Act 1 Live Meter States
    @State private var liveHoverCharge: CGFloat = 0.0
    @State private var livePushCharge: CGFloat = 0.0
    @State private var isMistouchBlockedAlert: Bool = false
    @State private var meterStatusText: String = ""
    @State private var chargeTimer: Timer? = nil
    @State private var showBothParameterMeters: Bool = false

    // Act 2 Preset Selection State
    @State private var selectedRigMode: OnboardingRigPreset = .starter
    @State private var isCustomWorkbenchExpanded: Bool = false
    @State private var positionActionFeedback: String? = nil

    // Act 3 Grammar Playground State
    @State private var activeGrammarTab: GrammarTab = .positionResize
    @State private var completedGrammarTabs: Set<GrammarTab> = [.positionResize]

    // Act 4 App-Aware Context Profile State
    @State private var simulatedFrontmostApp: OnboardingSimulatedApp = .xcode
    @State private var appSwitchBannerText: String? = nil

    // Act 5 Permission state
    @State private var grantedPermissions: Set<PluginPermission> = []
    @State private var promptedPermissions: Set<PluginPermission> = []
    @State private var isRequestingPendingPermissions: Bool = false

    public init(store: PurahWorkspaceStore) {
        self.store = store
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            // 1. Top Step Navigation Pills
            topStepNavigationPills

            // 2. Title & Subtitle Banner
            actHeaderBanner

            // Feedback Banner (if active)
            if let feedback = positionActionFeedback, store.onboardingStep == .pickOrCustomRig {
                toastFeedbackBadge(feedback, color: tokens.warningAccent)
            } else if let appBanner = appSwitchBannerText, store.onboardingStep == .appContextSwitch {
                toastFeedbackBadge(appBanner, color: simulatedAppAccent(simulatedFrontmostApp))
            }

            Divider()
                .background(tokens.hudPrimaryInk.opacity(0.12))

            // 3. Main Act Body
            Group {
                switch store.onboardingStep {
                case .feelTheEdge:
                    act1FeelTheEdgeBody
                case .pickOrCustomRig:
                    act2PickOrCustomRigBody
                case .coreGrammar:
                    act3CoreGrammarBody
                case .appContextSwitch:
                    act4AppContextSwitchBody
                case .permissions:
                    act5PermissionsBody
                }
            }

            Divider()
                .background(tokens.hudPrimaryInk.opacity(0.12))

            // 4. Navigation Footer Row
            navigationFooter
        }
        .onDisappear {
            chargeTimer?.invalidate()
            chargeTimer = nil
        }
    }

    // MARK: - 1. Top Step Navigation Pills

    private var topStepNavigationPills: some View {
        let progress = stepProgress
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    ForEach(OnboardingGuideStep.allCases) { step in
                        stepPillButton(step)
                    }
                }

                Spacer()

                Button {
                    store.triggerControlHaptic(.levelChange)
                    store.skipAllOnboardingAndLoadDefaults()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "forward.fill")
                            .font(.system(size: 8.5, weight: .semibold))
                        Text("onboarding.wb.skipAll".localized)
                            .font(tokens.bodyFont(size: 9.5, weight: .semibold))
                    }
                    .foregroundColor(tokens.hudSecondaryInk)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .fill(tokens.controlFill)
                    )
                }
                .buttonStyle(.tactile)
                .keyboardShortcut(.cancelAction)
                .help(SettingsUXCopy.text("onboarding.wb.helpSkipAll", "Skip walkthrough and load the default rail layout (Esc)"))
                .accessibilityLabel(SettingsUXCopy.text("onboarding.wb.helpSkipAll", "Skip walkthrough and load the default rail layout (Esc)"))
            }

            // Continuous step progress track
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(tokens.hudPrimaryInk.opacity(0.08))
                        .frame(height: 3)

                    Capsule()
                        .fill(palette.primaryAccent)
                        .frame(width: max(12, geo.size.width * CGFloat(progress.progressFraction)), height: 3)
                        .animation(PurahMotionPolicy.surface, value: progress.stepNumber)
                }
            }
            .frame(height: 3)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                SettingsUXCopy.format(
                    "onboarding.wb.progressA11y",
                    "Step %d of %d",
                    progress.stepNumber,
                    progress.totalSteps
                )
            )
        }
    }

    private func stepPillButton(_ step: OnboardingGuideStep) -> some View {
        let isCurrent = (step == store.onboardingStep)
        let isPassed = (step.rawValue < store.onboardingStep.rawValue)
        let fg: Color = isCurrent ? palette.primaryAccent.highContrastInk : (isPassed ? tokens.successAccent : tokens.hudSecondaryInk)
        let bg: Color = isCurrent ? palette.primaryAccent : (isPassed ? tokens.successAccent.opacity(0.18) : tokens.controlFill)

        return Button {
            withAnimation(PurahMotionPolicy.surface) {
                store.selectOnboardingStep(step)
                store.triggerControlHaptic(.alignment)
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: isPassed ? "checkmark.circle.fill" : step.icon)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(isCurrent ? palette.primaryAccent.highContrastInk : (isPassed ? tokens.successAccent : tokens.hudSecondaryInk))
                Text(step.shortTitle)
                    .font(tokens.bodyFont(size: 10, weight: .bold))
                    .foregroundColor(fg)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(Capsule().fill(bg))
            .overlay(
                Capsule()
                    .stroke(
                        isCurrent ? tokens.innerSpecularBorder : (isPassed ? tokens.successAccent.opacity(0.35) : .clear),
                        lineWidth: isCurrent ? 1.0 : 0.8
                    )
            )
        }
        .buttonStyle(.tactile)
        .help(step.title)
        .accessibilityLabel(step.title)
        .accessibilityAddTraits(isCurrent ? [.isSelected] : [])
    }

    // MARK: - 2. Act Header Banner

    private var actHeaderBanner: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(store.onboardingStep.badge)
                    .font(tokens.monoFont(size: 9, weight: .bold))
                    .foregroundColor(palette.primaryAccent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(palette.primaryAccent.opacity(0.15))
                    .clipShape(Capsule())

                Text(store.onboardingStep.title)
                    .font(tokens.displayFont(size: 14.5, weight: .bold))
                    .foregroundColor(tokens.hudPrimaryInk)
            }

            Text(store.onboardingStep.subtitle)
                .font(tokens.bodyFont(size: 10.5))
                .foregroundColor(tokens.hudPrimaryInk.opacity(0.76))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func toastFeedbackBadge(_ text: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundColor(color)
                .font(.system(size: 9.5))
            Text(text)
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundColor(tokens.hudPrimaryInk)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(
            Capsule()
                .fill(color.opacity(0.18))
                .overlay(Capsule().stroke(color.opacity(0.6), lineWidth: 1))
        )
    }

    // MARK: - Act 1: Feel the Edge

    private var act1FeelTheEdgeBody: some View {
        let isDone = store.onboardingDidTriggerEdgeDrawer
        return VStack(alignment: .leading, spacing: 9) {
            // Top Status Banner
            HStack(spacing: 10) {
                Image(systemName: isDone ? "checkmark.circle.fill" : "cursorarrow.motionlines")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundColor(isDone ? tokens.successAccent : palette.primaryAccent)
                    .frame(width: 32, height: 32)
                    .background((isDone ? tokens.successAccent : palette.primaryAccent).opacity(0.15))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(isDone ? "onboarding.wb.act1.bannerDone".localized : "onboarding.wb.act1.bannerPrompt".localized)
                        .font(.system(size: 11.5, weight: .bold, design: .rounded))
                        .foregroundColor(isDone ? tokens.successAccent : tokens.hudPrimaryInk)
                    Text("onboarding.wb.act1.bannerDesc".localized)
                        .font(.system(size: 9.5, design: .rounded))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .lineLimit(1)
                }

                Spacer()

                Button {
                    startLiveDemonstrationCharge()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 8.5))
                        Text("onboarding.wb.act1.demoCharge".localized)
                            .font(tokens.bodyFont(size: 9.5, weight: .bold))
                    }
                    .foregroundColor(palette.primaryAccent)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .fill(palette.primaryAccent.opacity(0.16))
                    )
                }
                .buttonStyle(.tactile)
                .help("onboarding.wb.act1.demoCharge".localized)
            }
            .padding(8)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(tokens.controlFill)
                    .overlay(
                        RoundedRectangle(cornerRadius: 9)
                            .stroke(isDone ? tokens.successAccent.opacity(0.45) : palette.primaryAccent.opacity(0.28), lineWidth: 1)
                    )
            )

            // Trigger Mode Selector Cards
            HStack(spacing: 8) {
                modeCard(
                    title: String(format: "onboarding.wb.act1.hoverTitle".localized, Int(store.customInitialDwellMs)),
                    desc: String(format: "onboarding.wb.act1.hoverDesc".localized, Int(store.customInitialDwellMs)),
                    icon: "timer",
                    isSelected: store.edgeTriggerMode == .hoverDwell
                ) {
                    withAnimation(PurahMotionPolicy.surface) {
                        isMistouchBlockedAlert = false
                        store.edgeTriggerMode = .hoverDwell
                        store.onboardingGateTargetValue = max(Int(store.activeInitialDwellSeconds * 1000), 1)
                        if store.activeDrawerPodId == nil {
                            store.onboardingGateState = .idle
                            store.onboardingGateProgress = 0.0
                            store.onboardingGateCurrentValue = 0
                        }
                        store.savePersistentState()
                        store.triggerControlHaptic(.alignment)
                    }
                }

                modeCard(
                    title: String(format: "onboarding.wb.act1.pushTitle".localized, Int(store.customPushResistanceBarrier)),
                    desc: "onboarding.wb.act1.pushDesc".localized,
                    icon: "shield.lefthalf.filled",
                    isSelected: store.edgeTriggerMode == .pushForce
                ) {
                    withAnimation(PurahMotionPolicy.surface) {
                        isMistouchBlockedAlert = false
                        store.edgeTriggerMode = .pushForce
                        store.onboardingGateTargetValue = max(Int(store.activePushResistanceBarrier), 1)
                        if store.activeDrawerPodId == nil {
                            store.onboardingGateState = .idle
                            store.onboardingGateProgress = 0.0
                            store.onboardingGateCurrentValue = 0
                        }
                        store.savePersistentState()
                        store.triggerControlHaptic(.alignment)
                    }
                }
            }

            // Dual-Meter Console: Live Charge Meter + Focused/Dual Param Meters
            act1DualMeterConsole
        }
        .onChange(of: store.onboardingGateState) { _, newState in
            if newState != .idle {
                chargeTimer?.invalidate()
                chargeTimer = nil
                liveHoverCharge = 0.0
                livePushCharge = 0.0
                if newState != .suppressedFling {
                    isMistouchBlockedAlert = false
                }
            }
        }
        .onChange(of: store.activeDrawerPodId) { _, newPodId in
            if newPodId != nil {
                isMistouchBlockedAlert = false
            }
        }
    }

    private func modeCard(title: String, desc: String, icon: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(isSelected ? palette.primaryAccent : tokens.hudSecondaryInk)

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 10.5, weight: .bold, design: .rounded))
                        .foregroundColor(isSelected ? tokens.hudPrimaryInk : tokens.hudSecondaryInk)
                    Text(desc)
                        .font(.system(size: 9, design: .rounded))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundColor(palette.primaryAccent)
                        .font(.system(size: 11))
                }
            }
            .padding(8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? palette.primaryAccent.opacity(0.14) : tokens.controlFill)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(isSelected ? palette.primaryAccent : tokens.cardBorder, lineWidth: 1)
                    )
            )
        }
        .buttonStyle(.plain)
    }

    private var effectiveLiveCharge: CGFloat {
        if chargeTimer != nil {
            return (store.edgeTriggerMode == .hoverDwell) ? liveHoverCharge : livePushCharge
        }
        if isMistouchBlockedAlert && store.onboardingGateState == .idle && store.activeDrawerPodId == nil {
            return (store.edgeTriggerMode == .hoverDwell) ? liveHoverCharge : livePushCharge
        }
        if store.activeDrawerPodId != nil || store.activeDrawerItemId != nil || store.onboardingGateState == .opened {
            return 1.0
        }
        if store.onboardingGateState == .suppressedFling {
            return 0.22
        }
        return CGFloat(min(max(store.onboardingGateProgress, 0.0), 1.0))
    }

    private var effectiveIsMistouchBlocked: Bool {
        store.onboardingGateState == .suppressedFling || (isMistouchBlockedAlert && store.activeDrawerPodId == nil && store.onboardingGateState != .opened && store.onboardingGateState != .dwelling && store.onboardingGateState != .pushing)
    }

    private var effectiveMeterStatusText: String {
        if chargeTimer != nil {
            return meterStatusText
        }
        if store.onboardingGateState == .suppressedFling {
            return String(format: "onboarding.wb.act1.statusFlingBlocked".localized, store.onboardingGateCurrentValue)
        }
        if isMistouchBlockedAlert && store.activeDrawerPodId == nil && store.onboardingGateState == .idle {
            return meterStatusText
        }
        if let openPodId = store.activeDrawerPodId ?? store.activePod?.id,
           let pod = store.pods.first(where: { $0.id == openPodId }) {
            let modeDesc = (store.edgeTriggerMode == .hoverDwell)
                ? String(format: "onboarding.wb.act1.modeHoverReached".localized, Int(store.customInitialDwellMs))
                : String(format: "onboarding.wb.act1.modePushBroken".localized, Int(store.customPushResistanceBarrier))
            return String(format: "onboarding.wb.act1.statusOpenedPod".localized, pod.name, modeDesc)
        }
        switch store.onboardingGateState {
        case .dwelling:
            let pct = Int(min(max(store.onboardingGateProgress, 0.0), 1.0) * 100)
            let target = max(store.onboardingGateTargetValue, Int(store.customInitialDwellMs))
            return String(format: "onboarding.wb.act1.statusDwelling".localized, store.onboardingGateCurrentValue, target, pct)
        case .pushing:
            let pct = Int(min(max(store.onboardingGateProgress, 0.0), 1.0) * 100)
            let target = max(store.onboardingGateTargetValue, Int(store.customPushResistanceBarrier))
            return String(format: "onboarding.wb.act1.statusPushing".localized, store.onboardingGateCurrentValue, target, pct)
        case .opened:
            return "onboarding.wb.act1.statusThresholdReached".localized
        case .suppressedFling:
            return String(format: "onboarding.wb.act1.statusFlingBlocked".localized, store.onboardingGateCurrentValue)
        case .idle:
            if store.edgeTriggerMode == .hoverDwell {
                return String(
                    format: "onboarding.wb.act1.statusReadyHover".localized,
                    Int(store.customInitialDwellMs),
                    Int(store.customExitGraceMs)
                )
            } else {
                return String(
                    format: "onboarding.wb.act1.statusReadyPush".localized,
                    Int(store.customPushResistanceBarrier),
                    Int(store.customExitGraceMs)
                )
            }
        }
    }

    private var act1DualMeterConsole: some View {
        let activeCharge = effectiveLiveCharge
        let isBlocked = effectiveIsMistouchBlocked
        let chargeColor: Color = isBlocked
            ? tokens.warningAccent
            : (activeCharge >= 1.0 ? tokens.successAccent : palette.primaryAccent)

        return VStack(alignment: .leading, spacing: 7) {
            // 1. Live Charge / Telemetry Strip
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(chargeColor)
                        .frame(width: 6, height: 6)

                    Text("onboarding.wb.act1.meterTitle".localized)
                        .font(.system(size: 9.5, weight: .bold, design: .rounded))
                        .foregroundColor(tokens.hudPrimaryInk)

                    Text(effectiveMeterStatusText)
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundColor(isBlocked ? tokens.warningAccent : (activeCharge >= 1.0 ? tokens.successAccent : palette.primaryAccent))
                        .lineLimit(1)

                    Spacer()

                    Text("\(Int(activeCharge * 100))%")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundColor(chargeColor)
                        .frame(width: 34, alignment: .trailing)

                    Button {
                        simulateFastFlickMistouch()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "hand.raised.slash.fill")
                                .font(.system(size: 8))
                            Text("onboarding.wb.act1.simulateFlick".localized)
                                .font(tokens.bodyFont(size: 8.5, weight: .bold))
                        }
                        .foregroundColor(tokens.warningAccent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: min(controlRadius, 5), style: .continuous)
                                .fill(tokens.warningAccent.opacity(0.16))
                        )
                    }
                    .buttonStyle(.tactile)
                    .help("onboarding.wb.act1.simulateFlick".localized)

                    Button {
                        withAnimation(PurahMotionPolicy.surface) {
                            showBothParameterMeters.toggle()
                            store.triggerControlHaptic(.alignment)
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 8))
                            Text(showBothParameterMeters ? "onboarding.wb.act1.singleMeter".localized : "onboarding.wb.act1.dualMeters".localized)
                                .font(tokens.bodyFont(size: 8.5, weight: .bold))
                        }
                        .foregroundColor(tokens.hudPrimaryInk.opacity(0.85))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: min(controlRadius, 5), style: .continuous)
                                .fill(tokens.controlFill)
                        )
                    }
                    .buttonStyle(.tactile)
                    .help(showBothParameterMeters ? "onboarding.wb.act1.singleMeter".localized : "onboarding.wb.act1.dualMeters".localized)
                }

                // 24-Segment LED Live Charge Bar
                GeometryReader { geo in
                    let totalSegments = 24
                    let spacing: CGFloat = 2.5
                    let segWidth = (geo.size.width - CGFloat(totalSegments - 1) * spacing) / CGFloat(totalSegments)

                    ZStack(alignment: .leading) {
                        HStack(spacing: spacing) {
                            ForEach(0..<totalSegments, id: \.self) { i in
                                let threshold = CGFloat(i + 1) / CGFloat(totalSegments)
                                let isLit = activeCharge >= threshold || (activeCharge > 0 && i == 0)
                                let segColor: Color = {
                                    if isBlocked { return tokens.warningAccent }
                                    if i < 8 { return palette.primaryAccent }
                                    if i < 18 { return palette.secondaryAccent }
                                    return tokens.successAccent
                                }()
                                RoundedRectangle(cornerRadius: 2)
                                    .fill(isLit ? segColor : tokens.hudPrimaryInk.opacity(0.08))
                                    .frame(width: max(segWidth, 4), height: 8)
                            }
                        }
                        .animation(.linear(duration: 0.04), value: activeCharge)

                        HStack {
                            Spacer()
                            HStack(spacing: 3) {
                                Image(systemName: activeCharge >= 1.0 ? "lock.open.fill" : "lock.fill")
                                    .font(.system(size: 7))
                                Text(activeCharge >= 1.0 ? "onboarding.wb.act1.ledOpened".localized : "onboarding.wb.act1.ledThreshold".localized)
                                    .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                            }
                            .foregroundColor(activeCharge >= 1.0 ? tokens.successAccent : tokens.hudPrimaryInk.opacity(0.55))
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(tokens.recessedWellFill)
                            .cornerRadius(3)
                        }
                    }
                }
                .frame(height: 10)
            }
            .padding(7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(tokens.recessedWellFill)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(chargeColor.opacity(0.32), lineWidth: 0.9)
                    )
            )

            // 2. Parameter Meter(s): Focused Active Mode Meter by default, or Side-by-Side Dual Meters on demand
            if showBothParameterMeters {
                HStack(spacing: 8) {
                    hoverTimeMeterCard
                    antiMistouchMeterCard
                }
            } else {
                if store.edgeTriggerMode == .hoverDwell {
                    hoverTimeMeterCard
                } else {
                    antiMistouchMeterCard
                }
            }
        }
    }

    private var hoverTimeMeterCard: some View {
        let norm = CGFloat((store.customInitialDwellMs - 50.0) / 350.0)
        let speedLabel: String = {
            if store.customInitialDwellMs <= 90 { return "onboarding.wb.act1.hoverSpeedInstant".localized }
            if store.customInitialDwellMs <= 180 { return "onboarding.wb.act1.hoverSpeedBalanced".localized }
            if store.customInitialDwellMs <= 280 { return "onboarding.wb.act1.hoverSpeedSteady".localized }
            return "onboarding.wb.act1.hoverSpeedGuarded".localized
        }()

        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                HStack(spacing: 4) {
                    Image(systemName: "timer")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(palette.primaryAccent)
                    Text("onboarding.wb.act1.hoverMeterTitle".localized)
                        .font(.system(size: 9.5, weight: .bold, design: .rounded))
                        .foregroundColor(tokens.hudPrimaryInk)
                }
                Spacer()
                HStack(spacing: 3) {
                    Image(systemName: store.customInitialDwellMs <= 90 ? "bolt.fill" : (store.customInitialDwellMs <= 180 ? "target" : "shield.fill"))
                        .font(.system(size: 7.5))
                    Text("\(Int(store.customInitialDwellMs)) ms · \(speedLabel)")
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                }
                .foregroundColor(palette.primaryAccent)
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(palette.primaryAccent.opacity(0.15))
                .cornerRadius(4)
            }

            VStack(spacing: 2) {
                GeometryReader { geo in
                    let w = geo.size.width
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 3)
                            .fill(tokens.hudPrimaryInk.opacity(0.08))
                            .frame(height: 7)

                        // Golden zone highlight (120ms ~ 200ms)
                        RoundedRectangle(cornerRadius: 2)
                            .fill(tokens.successAccent.opacity(0.22))
                            .frame(width: w * 0.25, height: 7)
                            .offset(x: w * 0.20)

                        RoundedRectangle(cornerRadius: 3)
                            .fill(
                                LinearGradient(
                                    colors: [palette.primaryAccent, tokens.successAccent],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: max(6, w * norm), height: 7)

                        Circle()
                            .fill(tokens.hudPrimaryInk)
                            .frame(width: 10, height: 10)
                            .shadow(color: palette.primaryAccent, radius: 2)
                            .offset(x: min(max(0, w * norm - 5), w - 10))
                    }
                }
                .frame(height: 10)

                Slider(value: Binding(
                    get: { store.customInitialDwellMs },
                    set: { val in
                        isMistouchBlockedAlert = false
                        store.customInitialDwellMs = val
                        store.edgeTriggerSensitivity = .custom
                        store.edgeTriggerMode = .hoverDwell
                        store.onboardingGateTargetValue = Int(val)
                        store.savePersistentState()
                    }
                ), in: 50...400, step: 10)
                .controlSize(.mini)
                .tint(palette.primaryAccent)
                .accessibilityLabel("onboarding.wb.act1.hoverA11y".localized)
            }

            HStack(spacing: 3) {
                ForEach([
                    (80.0, "onboarding.wb.act1.hoverPreset80".localized),
                    (150.0, "onboarding.wb.act1.hoverPreset150".localized),
                    (240.0, "onboarding.wb.act1.hoverPreset240".localized),
                    (360.0, "onboarding.wb.act1.hoverPreset360".localized)
                ], id: \.0) { val, label in
                    let isCurrent = abs(store.customInitialDwellMs - val) < 15
                    Button {
                        withAnimation(PurahMotionPolicy.surface) {
                            isMistouchBlockedAlert = false
                            store.customInitialDwellMs = val
                            store.edgeTriggerSensitivity = .custom
                            store.edgeTriggerMode = .hoverDwell
                            store.onboardingGateTargetValue = Int(val)
                            store.savePersistentState()
                            store.triggerControlHaptic(.alignment)
                        }
                    } label: {
                        Text(label)
                            .font(.system(size: 8, weight: isCurrent ? .bold : .medium, design: .monospaced))
                            .foregroundColor(isCurrent ? palette.primaryAccent.highContrastInk : tokens.hudPrimaryInk.opacity(0.75))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 2.5)
                            .background(isCurrent ? palette.primaryAccent : tokens.controlFill)
                            .cornerRadius(4)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(tokens.controlFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(store.edgeTriggerMode == .hoverDwell ? palette.primaryAccent.opacity(0.55) : tokens.cardBorder, lineWidth: 1)
                )
        )
    }

    private var antiMistouchMeterCard: some View {
        let norm = CGFloat((store.customPushResistanceBarrier - 16.0) / 56.0)
        let armorLabel: String = {
            if store.customPushResistanceBarrier <= 22 { return "onboarding.wb.act1.pushArmorLight".localized }
            if store.customPushResistanceBarrier <= 40 { return "onboarding.wb.act1.pushArmorStandard".localized }
            if store.customPushResistanceBarrier <= 56 { return "onboarding.wb.act1.pushArmorStrong".localized }
            return "onboarding.wb.act1.pushArmorHeavy".localized
        }()

        return VStack(alignment: .leading, spacing: 5) {
            antiMistouchMeterHeader(armorLabel: armorLabel)
            antiMistouchMeterTrack(norm: norm)
            antiMistouchPresetRow
        }
        .padding(8)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(tokens.controlFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(store.edgeTriggerMode == .pushForce ? tokens.warningAccent.opacity(0.65) : tokens.cardBorder, lineWidth: 1)
                )
        )
    }

    private func antiMistouchMeterHeader(armorLabel: String) -> some View {
        let iconName = store.customPushResistanceBarrier <= 22
            ? "wind"
            : (store.customPushResistanceBarrier <= 40 ? "scalemass.fill" : "shield.fill")
        return HStack {
            HStack(spacing: 4) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundColor(tokens.warningAccent)
                Text("onboarding.wb.act1.pushMeterTitle".localized)
                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                    .foregroundColor(tokens.hudPrimaryInk)
            }
            Spacer()
            HStack(spacing: 3) {
                Image(systemName: iconName)
                    .font(.system(size: 7.5))
                Text("\(Int(store.customPushResistanceBarrier)) px · \(armorLabel)")
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
            }
            .foregroundColor(tokens.warningAccent)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(tokens.warningAccent.opacity(0.16))
            .cornerRadius(4)
        }
    }

    private func antiMistouchMeterTrack(norm: CGFloat) -> some View {
        VStack(spacing: 2) {
            GeometryReader { geo in
                let w = geo.size.width
                let clampedFill = max(CGFloat(6), w * norm)
                let knobOffset = min(max(CGFloat(0), w * norm - 5), w - 10)
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3)
                        .fill(tokens.hudPrimaryInk.opacity(0.08))
                        .frame(height: 7)

                    RoundedRectangle(cornerRadius: 3)
                        .fill(
                            LinearGradient(
                                colors: [tokens.warningAccent, tokens.warningAccent, tokens.dangerAccent],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: clampedFill, height: 7)

                    Circle()
                        .fill(tokens.hudPrimaryInk)
                        .frame(width: 10, height: 10)
                        .shadow(color: tokens.warningAccent, radius: 2)
                        .offset(x: knobOffset)
                }
            }
            .frame(height: 10)

            Slider(value: Binding(
                get: { store.customPushResistanceBarrier },
                set: { val in
                    isMistouchBlockedAlert = false
                    store.customPushResistanceBarrier = val
                    store.edgeTriggerSensitivity = .custom
                    store.edgeTriggerMode = .pushForce
                    store.onboardingGateTargetValue = Int(val)
                    store.savePersistentState()
                }
            ), in: 16...72, step: 4)
            .controlSize(.mini)
            .tint(tokens.warningAccent)
            .accessibilityLabel("onboarding.wb.act1.pushA11y".localized)
        }
    }

    private var antiMistouchPresetRow: some View {
        let presets: [(Double, String)] = [
            (20.0, "onboarding.wb.act1.pushPreset20".localized),
            (24.0, "onboarding.wb.act1.pushPreset24".localized),
            (36.0, "onboarding.wb.act1.pushPreset36".localized),
            (52.0, "onboarding.wb.act1.pushPreset52".localized)
        ]
        return HStack(spacing: 3) {
            ForEach(presets, id: \.0) { val, label in
                let isCurrent = abs(store.customPushResistanceBarrier - val) < 3
                Button {
                    withAnimation(PurahMotionPolicy.surface) {
                        isMistouchBlockedAlert = false
                        store.customPushResistanceBarrier = val
                        store.edgeTriggerSensitivity = .custom
                        store.edgeTriggerMode = .pushForce
                        store.onboardingGateTargetValue = Int(val)
                        store.savePersistentState()
                        store.triggerControlHaptic(.alignment)
                    }
                } label: {
                    Text(label)
                        .font(.system(size: 8, weight: isCurrent ? .bold : .medium, design: .monospaced))
                        .foregroundColor(isCurrent ? tokens.warningAccent.highContrastInk : tokens.hudPrimaryInk.opacity(0.75))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 2.5)
                        .background(isCurrent ? tokens.warningAccent : tokens.controlFill)
                        .cornerRadius(4)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func startLiveDemonstrationCharge() {
        chargeTimer?.invalidate()
        isMistouchBlockedAlert = false
        liveHoverCharge = 0.0
        livePushCharge = 0.0

        let totalMs = max(store.customInitialDwellMs, 50.0)
        let stepMs: Double = 16.0
        let increment = CGFloat(stepMs / totalMs)

        meterStatusText = (store.edgeTriggerMode == .hoverDwell)
            ? String(format: "onboarding.wb.act1.demoHoverStart".localized, Int(totalMs))
            : String(format: "onboarding.wb.act1.demoPushStart".localized, Int(store.customPushResistanceBarrier))

        chargeTimer = Timer.scheduledTimer(withTimeInterval: stepMs / 1000.0, repeats: true) { timer in
            Task { @MainActor in
                let next = min(self.liveHoverCharge + increment, 1.0)
                self.liveHoverCharge = next
                self.livePushCharge = next
                if next < 1.0 {
                    let elapsed = Int(Double(next) * totalMs)
                    self.meterStatusText = String(format: "onboarding.wb.act1.demoCharging".localized, elapsed, Int(totalMs), Int(next * 100))
                } else {
                    self.chargeTimer?.invalidate()
                    self.chargeTimer = nil
                    self.meterStatusText = "onboarding.wb.act1.demoUnlocked".localized
                    withAnimation(PurahMotionPolicy.drawerEntrance) {
                        self.store.onboardingDidTriggerEdgeDrawer = true
                        if let firstRight = self.store.pods.first(where: { $0.edge == .right && $0.isEnabled }) {
                            self.store.activateDrawer(podId: firstRight.id)
                        }
                    }
                }
            }
        }
    }

    private func simulateFastFlickMistouch() {
        chargeTimer?.invalidate()
        chargeTimer = nil
        store.dismissActiveDrawer()
        isMistouchBlockedAlert = true
        liveHoverCharge = 0.20
        livePushCharge = 0.25
        meterStatusText = String(format: "onboarding.wb.act1.demoFlickBlocked".localized, Int(store.customInitialDwellMs))
    }

    // MARK: - Act 2: Presets & Progressive 3-Column Position/Height Workbench

    private var act2PickOrCustomRigBody: some View {
        let showFullWorkbench = (selectedRigMode == .custom) || isCustomWorkbenchExpanded

        return VStack(alignment: .leading, spacing: 8) {
            // Top Row: 4 Rig Mode Preset Cards
            HStack(spacing: 6) {
                ForEach(OnboardingRigPreset.allCases) { preset in
                    rigPresetCard(preset)
                }
            }

            if showFullWorkbench {
                // Header bar for expanded 3-column workbench
                HStack(spacing: 6) {
                    Image(systemName: "slider.vertical.3")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(palette.primaryAccent)
                    Text("onboarding.wb.act2.workbenchHeader".localized)
                        .font(.system(size: 9, weight: .medium, design: .rounded))
                        .foregroundColor(tokens.hudPrimaryInk.opacity(0.82))
                    Spacer()
                    if selectedRigMode != .custom {
                        Button {
                            withAnimation(PurahMotionPolicy.surface) {
                                isCustomWorkbenchExpanded = false
                                store.triggerControlHaptic(.alignment)
                            }
                        } label: {
                            Text("onboarding.wb.act2.collapseWorkbench".localized)
                                .font(.system(size: 8.5, weight: .bold, design: .rounded))
                                .foregroundColor(tokens.hudSecondaryInk)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(tokens.controlFill)
                                .cornerRadius(4)
                        }
                        .buttonStyle(.plain)
                    }
                }

                // 3-Column Position & Height Workbench
                HStack(alignment: .top, spacing: 7) {
                    // Column 1: Left Rail
                    railColumnView(title: "onboarding.wb.act2.leftRailOrder".localized, accent: palette.primaryAccent, edge: .left)

                    // Column 2: Unmounted Library
                    unmountedLibraryColumn

                    // Column 3: Right Rail
                    railColumnView(title: "onboarding.wb.act2.rightRailOrder".localized, accent: palette.secondaryAccent, edge: .right)
                }
            } else {
                // Clean, Scannable Left/Right Summary Preview + One-Click Expand Workbench Button
                compactRigSummaryCard
            }
        }
    }

    private var compactRigSummaryCard: some View {
        let leftPods = store.pods.filter { $0.edge == .left && $0.isEnabled }
            .sorted { $0.range.start < $1.range.start }
        let rightPods = store.pods.filter { $0.edge == .right && $0.isEnabled }
            .sorted { $0.range.start < $1.range.start }

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                compactRailPreviewBox(title: String(format: "onboarding.wb.act2.leftSummaryTitle".localized, leftPods.count), pods: leftPods, accent: palette.primaryAccent)
                compactRailPreviewBox(title: String(format: "onboarding.wb.act2.rightSummaryTitle".localized, rightPods.count), pods: rightPods, accent: palette.secondaryAccent)
            }

            HStack {
                HStack(spacing: 5) {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 9.5))
                        .foregroundColor(palette.primaryAccent)
                    Text("onboarding.wb.act2.customizePrompt".localized)
                        .font(.system(size: 9.5, design: .rounded))
                        .foregroundColor(tokens.hudSecondaryInk)
                }

                Spacer()

                Button {
                    withAnimation(PurahMotionPolicy.surface) {
                        isCustomWorkbenchExpanded = true
                        store.triggerControlHaptic(.alignment)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 9.5, weight: .bold))
                        Text("onboarding.wb.act2.expandWorkbench".localized)
                            .font(.system(size: 9.5, weight: .bold, design: .rounded))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .bold))
                    }
                    .foregroundColor(palette.primaryAccent.highContrastInk)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 5)
                    .background(palette.primaryAccent)
                    .cornerRadius(6)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(9)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(tokens.controlFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 9)
                        .stroke(tokens.cardBorder, lineWidth: 1)
                )
        )
    }

    private func compactRailPreviewBox(title: String, pods: [SlotPod], accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 9, weight: .bold, design: .rounded))
                .foregroundColor(accent)

            FlowLayoutPodsPreview(pods: pods, store: store, palette: palette)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(tokens.recessedWellFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(accent.opacity(0.25), lineWidth: 1)
                )
        )
    }

    private func rigPresetCard(_ preset: OnboardingRigPreset) -> some View {
        let isSel = (selectedRigMode == preset)
        let accentColor: Color = {
            switch preset {
            case .starter: return palette.primaryAccent
            case .developer: return tokens.primaryAccent
            case .creator: return tokens.warningAccent
            case .minimal: return tokens.successAccent
            case .custom: return palette.secondaryAccent
            }
        }()

        return Button {
            withAnimation(PurahMotionPolicy.surface) {
                selectedRigMode = preset
                if preset == .custom {
                    isCustomWorkbenchExpanded = true
                    positionActionFeedback = "onboarding.wb.act2.feedbackCustom".localized
                } else {
                    store.applyOnboardingRigPreset(preset)
                    positionActionFeedback = String(format: "onboarding.wb.act2.feedbackPreset".localized, preset.title)
                }
                store.triggerControlHaptic(.alignment)
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: preset.icon)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(accentColor)
                    .frame(width: 22, height: 22)
                    .background(accentColor.opacity(0.18))
                    .clipShape(RoundedRectangle(cornerRadius: 5))

                VStack(alignment: .leading, spacing: 1) {
                    Text(preset.title)
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundColor(tokens.hudPrimaryInk)
                    Text(preset.subtitle)
                        .font(.system(size: 8.5, design: .rounded))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(6)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSel ? accentColor.opacity(0.16) : tokens.controlFill)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(isSel ? accentColor : tokens.cardBorder, lineWidth: isSel ? 1.4 : 1)
                    )
            )
        }
        .buttonStyle(.plain)
    }

    private func railColumnView(title: String, accent: Color, edge: MountEdge) -> some View {
        let railPods = store.pods.filter { $0.edge == edge && $0.isEnabled }
            .sorted { $0.range.start < $1.range.start }

        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .foregroundColor(accent)
                Spacer()
                Text("onboarding.wb.act2.columnHint".localized)
                    .font(.system(size: 8, design: .rounded))
                    .foregroundColor(tokens.hudSecondaryInk)
            }

            if railPods.isEmpty {
                Text("onboarding.wb.act2.emptyRail".localized)
                    .font(.system(size: 9, design: .rounded))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                ForEach(Array(railPods.enumerated()), id: \.element.id) { idx, pod in
                    mountedRow(pod: pod, index: idx, totalCount: railPods.count, accent: accent)
                }
            }
        }
        .padding(7)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(tokens.controlFill)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(accent.opacity(0.25), lineWidth: 1))
        )
    }

    private func mountedRow(pod: SlotPod, index: Int, totalCount: Int, accent: Color) -> some View {
        let podColor = palette.podInkColor(for: pod.id, store: store, colorScheme: colorScheme)
        let isTop = (index == 0)
        let isBottom = (index == totalCount - 1 && totalCount > 2)
        let isReachableZone = !isTop && !isBottom
        let zoneLabel: String = isTop
            ? "onboarding.wb.act2.zoneTop".localized
            : (isBottom ? "onboarding.wb.act2.zoneBottom".localized : "onboarding.wb.act2.zoneReach".localized)

        return HStack(spacing: 3) {
            Text(zoneLabel)
                .font(.system(size: 7.5, weight: .bold, design: .rounded))
                .foregroundColor(isReachableZone ? tokens.warningAccent : tokens.hudSecondaryInk)
                .frame(width: 28, alignment: .leading)

            Image(systemName: pod.systemIcon)
                .font(.system(size: 9, weight: .bold))
                .foregroundColor(podColor)

            Text(pod.name)
                .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                .foregroundColor(tokens.hudPrimaryInk)
                .lineLimit(1)

            Spacer(minLength: 2)

            // Reorder Up
            Button {
                withAnimation(PurahMotionPolicy.surface) {
                    selectedRigMode = .custom
                    store.movePodInOrder(id: pod.id, direction: -1)
                    positionActionFeedback = String(format: "onboarding.wb.act2.feedbackMoveUp".localized, pod.name)
                    store.triggerControlHaptic(.alignment)
                }
            } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundColor(index > 0 ? tokens.hudPrimaryInk : tokens.hudSecondaryInk.opacity(0.35))
                    .frame(width: 15, height: 15)
                    .background(index > 0 ? tokens.controlElevatedFill : tokens.controlFill)
                    .clipShape(RoundedRectangle(cornerRadius: min(controlRadius, 4), style: .continuous))
            }
            .buttonStyle(.tactile)
            .disabled(index == 0)
            .help("onboarding.wb.act2.helpMoveUp".localized)
            .accessibilityLabel("onboarding.wb.act2.helpMoveUp".localized)

            // Reorder Down
            Button {
                withAnimation(PurahMotionPolicy.surface) {
                    selectedRigMode = .custom
                    store.movePodInOrder(id: pod.id, direction: 1)
                    positionActionFeedback = String(format: "onboarding.wb.act2.feedbackMoveDown".localized, pod.name)
                    store.triggerControlHaptic(.alignment)
                }
            } label: {
                Image(systemName: "arrow.down")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundColor(index < totalCount - 1 ? tokens.hudPrimaryInk : tokens.hudSecondaryInk.opacity(0.35))
                    .frame(width: 15, height: 15)
                    .background(index < totalCount - 1 ? tokens.controlElevatedFill : tokens.controlFill)
                    .clipShape(RoundedRectangle(cornerRadius: min(controlRadius, 4), style: .continuous))
            }
            .buttonStyle(.tactile)
            .disabled(index >= totalCount - 1)
            .help("onboarding.wb.act2.helpMoveDown".localized)
            .accessibilityLabel("onboarding.wb.act2.helpMoveDown".localized)

            // Height Stretch Badge (- / +)
            Button {
                withAnimation(PurahMotionPolicy.surface) {
                    selectedRigMode = .custom
                    let delta = (pod.range.length >= 0.32) ? -0.08 : 0.06
                    store.adjustPodLength(id: pod.id, delta: delta)
                    let updatedLength = store.pods.first(where: { $0.id == pod.id })?.range.length ?? pod.range.length
                    positionActionFeedback = String(format: "onboarding.wb.act2.feedbackHeight".localized, pod.name, Int(updatedLength * 100))
                    store.triggerControlHaptic(.alignment)
                }
            } label: {
                Text("\(Int(pod.range.length * 100))%")
                    .font(tokens.monoFont(size: 8, weight: .bold))
                    .foregroundColor(tokens.warningAccent)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1.5)
                    .background(tokens.warningAccent.opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: min(controlRadius, 4), style: .continuous))
            }
            .buttonStyle(.tactile)
            .help("onboarding.wb.act2.helpHeight".localized)
            .accessibilityLabel("onboarding.wb.act2.helpHeight".localized)

            // Flip Left <-> Right Edge
            Button {
                withAnimation(PurahMotionPolicy.surface) {
                    selectedRigMode = .custom
                    store.flipPodEdge(id: pod.id)
                    positionActionFeedback = String(format: "onboarding.wb.act2.feedbackFlip".localized, pod.name)
                    store.triggerControlHaptic(.alignment)
                }
            } label: {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.system(size: 7.5, weight: .bold))
                    .foregroundColor(palette.primaryAccent)
                    .frame(width: 15, height: 15)
                    .background(palette.primaryAccent.opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: min(controlRadius, 4), style: .continuous))
            }
            .buttonStyle(.tactile)
            .help("onboarding.wb.act2.helpFlip".localized)
            .accessibilityLabel("onboarding.wb.act2.helpFlip".localized)

            // Unmount
            Button {
                withAnimation(PurahMotionPolicy.surface) {
                    selectedRigMode = .custom
                    store.unmountPod(id: pod.id)
                    positionActionFeedback = String(format: "onboarding.wb.act2.feedbackUnmount".localized, pod.name)
                    store.triggerControlHaptic(.alignment)
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 7.5, weight: .bold))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .frame(width: 14, height: 15)
                    .background(tokens.controlFill)
                    .clipShape(RoundedRectangle(cornerRadius: min(controlRadius, 4), style: .continuous))
            }
            .buttonStyle(.tactile)
            .help("onboarding.wb.act2.helpUnmount".localized)
            .accessibilityLabel("onboarding.wb.act2.helpUnmount".localized)
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 3.5)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(tokens.controlFill)
        )
    }

    private var unmountedLibraryColumn: some View {
        let unmounted = store.pods.filter { !$0.isEnabled }

        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                HStack(spacing: 4) {
                    Image(systemName: "tray.full.fill")
                        .font(.system(size: 9, weight: .bold))
                    Text("onboarding.wb.act2.libraryTitle".localized)
                        .font(.system(size: 9, weight: .bold, design: .rounded))
                }
                .foregroundColor(tokens.hudSecondaryInk)
                Spacer()
                Button {
                    withAnimation(PurahMotionPolicy.surface) {
                        store.autoLayoutAll()
                        positionActionFeedback = "onboarding.wb.act2.feedbackAutoLayout".localized
                        store.triggerControlHaptic(.alignment)
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "wand.and.stars")
                            .font(.system(size: 8, weight: .bold))
                        Text("onboarding.wb.act2.autoLayout".localized)
                            .font(.system(size: 8, weight: .bold, design: .rounded))
                    }
                    .foregroundColor(tokens.warningAccent)
                }
                .buttonStyle(.plain)
            }

            if unmounted.isEmpty {
                Text("onboarding.wb.act2.allMounted".localized)
                    .font(.system(size: 9, design: .rounded))
                    .foregroundColor(tokens.successAccent)
                    .frame(maxWidth: .infinity, minHeight: 70)
            } else {
                ForEach(unmounted) { pod in
                    let podColor = palette.podInkColor(for: pod.id, store: store, colorScheme: colorScheme)
                    HStack(spacing: 4) {
                        Image(systemName: pod.systemIcon)
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundColor(podColor)
                        Text(pod.name)
                            .font(.system(size: 9, weight: .medium, design: .rounded))
                            .foregroundColor(tokens.hudPrimaryInk.opacity(0.85))
                            .lineLimit(1)
                        Spacer()
                        Button {
                            withAnimation(PurahMotionPolicy.surface) {
                                selectedRigMode = .custom
                                store.mountPod(id: pod.id, to: .left)
                                positionActionFeedback = String(format: "onboarding.wb.act2.feedbackMountLeft".localized, pod.name)
                                store.triggerControlHaptic(.alignment)
                            }
                        } label: {
                            Text("onboarding.wb.act2.addLeft".localized)
                                .font(tokens.bodyFont(size: 8, weight: .bold))
                                .foregroundColor(palette.primaryAccent)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1.5)
                                .background(palette.primaryAccent.opacity(0.15))
                                .clipShape(RoundedRectangle(cornerRadius: min(controlRadius, 4), style: .continuous))
                        }
                        .buttonStyle(.tactile)
                        .help(String(format: "help.mountLeftRail".localized, pod.name))
                        .accessibilityLabel(String(format: "help.mountLeftRail".localized, pod.name))

                        Button {
                            withAnimation(PurahMotionPolicy.surface) {
                                selectedRigMode = .custom
                                store.mountPod(id: pod.id, to: .right)
                                positionActionFeedback = String(format: "onboarding.wb.act2.feedbackMountRight".localized, pod.name)
                                store.triggerControlHaptic(.alignment)
                            }
                        } label: {
                            Text("onboarding.wb.act2.addRight".localized)
                                .font(tokens.bodyFont(size: 8, weight: .bold))
                                .foregroundColor(tokens.warningAccent)
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1.5)
                                .background(tokens.warningAccent.opacity(0.15))
                                .clipShape(RoundedRectangle(cornerRadius: min(controlRadius, 4), style: .continuous))
                        }
                        .buttonStyle(.tactile)
                        .help(String(format: "help.mountRightRail".localized, pod.name))
                        .accessibilityLabel(String(format: "help.mountRightRail".localized, pod.name))
                    }
                    .padding(.horizontal, 5)
                    .padding(.vertical, 3.5)
                    .background(RoundedRectangle(cornerRadius: 4).fill(tokens.controlFill))
                }
            }
        }
        .padding(7)
        .frame(width: 185, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(tokens.controlFill)
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(tokens.cardBorder, lineWidth: 1))
        )
    }

    // MARK: - Act 3: 5 Core Spatial Mechanics

    private enum GrammarTab: String, CaseIterable, Identifiable {
        case positionResize = "positionResize"
        case decompose = "decompose"
        case stack = "stack"
        case pages = "pages"
        case breathing = "breathing"

        var id: String { rawValue }

        @MainActor
        var title: String {
            switch self {
            case .positionResize: return "onboarding.wb.act3.pos.title".localized
            case .decompose: return "onboarding.wb.act3.decomp.title".localized
            case .stack: return "onboarding.wb.act3.stack.title".localized
            case .pages: return "onboarding.wb.act3.pages.title".localized
            case .breathing: return "onboarding.wb.act3.breath.title".localized
            }
        }

        @MainActor
        var badge: String {
            switch self {
            case .positionResize: return "onboarding.wb.act3.pos.badge".localized
            case .decompose: return "onboarding.wb.act3.decomp.badge".localized
            case .stack: return "onboarding.wb.act3.stack.badge".localized
            case .pages: return "onboarding.wb.act3.pages.badge".localized
            case .breathing: return "onboarding.wb.act3.breath.badge".localized
            }
        }

        var icon: String {
            switch self {
            case .positionResize: return "arrow.up.and.down.text.horizontal"
            case .decompose: return "rectangle.split.1x2.fill"
            case .stack: return "square.stack.3d.up.fill"
            case .pages: return "book.pages.fill"
            case .breathing: return "lungs.fill"
            }
        }

        @MainActor
        var guideText: String {
            switch self {
            case .positionResize: return "onboarding.wb.act3.pos.guide".localized
            case .decompose: return "onboarding.wb.act3.decomp.guide".localized
            case .stack: return "onboarding.wb.act3.stack.guide".localized
            case .pages: return "onboarding.wb.act3.pages.guide".localized
            case .breathing: return "onboarding.wb.act3.breath.guide".localized
            }
        }
    }

    private var act3CoreGrammarBody: some View {
        VStack(alignment: .leading, spacing: 9) {
            // 5 Skill Tab Cards
            HStack(spacing: 6) {
                ForEach(GrammarTab.allCases) { tab in
                    let isSel = (activeGrammarTab == tab)
                    let isDone = completedGrammarTabs.contains(tab)
                    Button {
                        withAnimation(PurahMotionPolicy.surface) {
                            activeGrammarTab = tab
                            store.onboardingActiveGrammarSubstep = tab.rawValue
                            completedGrammarTabs.insert(tab)
                            applyGrammarLiveEffect(tab)
                            store.triggerControlHaptic(.alignment)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Image(systemName: tab.icon)
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(grammarTabColor(tab))
                                Spacer()
                                if isDone {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 9))
                                        .foregroundColor(tokens.successAccent)
                                }
                            }
                            Text(tab.title)
                                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                                .foregroundColor(tokens.hudPrimaryInk)
                            Text(tab.badge)
                                .font(.system(size: 8, weight: .semibold, design: .rounded))
                                .foregroundColor(grammarTabColor(tab))
                                .lineLimit(1)
                        }
                        .padding(6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isSel ? grammarTabColor(tab).opacity(0.16) : tokens.controlFill)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8)
                                        .stroke(isSel ? grammarTabColor(tab) : tokens.cardBorder, lineWidth: isSel ? 1.4 : 1)
                                )
                        )
                    }
                    .buttonStyle(.tactile)
                    .help(tab.badge)
                    .accessibilityAddTraits(isSel ? [.isSelected] : [])
                }
            }

            // Interactive Live Control Row for Selected Grammar Skill
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(activeGrammarTab.title)
                            .font(tokens.displayFont(size: 10, weight: .bold))
                            .foregroundColor(grammarTabColor(activeGrammarTab))

                        Text(
                            SettingsUXCopy.format(
                                "onboarding.wb.act3.exploredCount",
                                "%d/%d explored",
                                completedGrammarTabs.count,
                                GrammarTab.allCases.count
                            )
                        )
                        .font(tokens.monoFont(size: 8, weight: .semibold))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(tokens.controlFill))
                    }

                    Text(activeGrammarTab.guideText)
                        .font(tokens.bodyFont(size: 9.5))
                        .foregroundColor(tokens.hudPrimaryInk.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer()

                grammarActionControls(activeGrammarTab)
            }
            .padding(9)
            .background(
                RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                    .fill(grammarTabColor(activeGrammarTab).opacity(0.10))
                    .overlay(
                        RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                            .stroke(grammarTabColor(activeGrammarTab).opacity(0.4), lineWidth: 1)
                    )
            )
        }
        .onAppear {
            store.onboardingActiveGrammarSubstep = activeGrammarTab.rawValue
        }
    }

    @ViewBuilder
    private func grammarActionControls(_ tab: GrammarTab) -> some View {
        switch tab {
        case .positionResize:
            HStack(spacing: 5) {
                Button {
                    withAnimation(PurahMotionPolicy.surface) {
                        if let first = store.pods.first(where: { $0.edge == .left && $0.isEnabled }) {
                            store.movePodInOrder(id: first.id, direction: 1)
                        }
                        store.triggerControlHaptic(.alignment)
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.up.and.down")
                            .font(.system(size: 8, weight: .bold))
                        Text("onboarding.wb.act3.demoReorder".localized)
                            .font(.system(size: 9, weight: .bold, design: .rounded))
                    }
                    .foregroundColor(tokens.warningAccent.highContrastInk)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(tokens.warningAccent)
                    .cornerRadius(5)
                }
                .buttonStyle(.plain)

                Button {
                    withAnimation(PurahMotionPolicy.surface) {
                        let targetId = store.activeDrawerPodId ?? "terminal"
                        let curLen = store.pods.first(where: { $0.id == targetId })?.range.length ?? 0.20
                        store.adjustPodLength(id: targetId, delta: curLen >= 0.30 ? -0.10 : 0.08)
                        store.triggerControlHaptic(.alignment)
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.up.and.down.and.sparkles")
                            .font(.system(size: 8, weight: .bold))
                        Text("onboarding.wb.act3.demoResize".localized)
                            .font(.system(size: 9, weight: .bold, design: .rounded))
                    }
                    .foregroundColor(tokens.warningAccent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(tokens.warningAccent.opacity(0.18))
                    .cornerRadius(5)
                }
                .buttonStyle(.plain)
            }

        case .decompose:
            let isVitalsDecomp = store.isPodDecomposed("vitals")
            Button {
                withAnimation(PurahMotionPolicy.surface) {
                    store.togglePodDecomposedInSculptor(podId: "vitals")
                    store.triggerControlHaptic(.alignment)
                }
            } label: {
                Text(isVitalsDecomp ? "onboarding.wb.act3.toBar".localized : "onboarding.wb.act3.toChips".localized)
                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                    .foregroundColor(palette.secondaryAccent.highContrastInk)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(palette.secondaryAccent)
                    .cornerRadius(6)
            }
            .buttonStyle(.plain)

        case .stack:
            Button {
                withAnimation(PurahMotionPolicy.surface) {
                    store.rehearseStackMerge()
                    store.triggerControlHaptic(.alignment)
                }
            } label: {
                Text("onboarding.wb.act3.demoStack".localized)
                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                    .foregroundColor(tokens.warningAccent.highContrastInk)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(tokens.warningAccent)
                    .cornerRadius(6)
            }
            .buttonStyle(.plain)

        case .pages:
            Button {
                withAnimation(PurahMotionPolicy.surface) {
                    store.cycleRailPage(for: .right)
                    store.triggerControlHaptic(.alignment)
                }
            } label: {
                Text(String(format: "onboarding.wb.act3.demoFlipPage".localized, store.rightRailPage + 1))
                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                    .foregroundColor(palette.secondaryAccent.highContrastInk)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(palette.secondaryAccent)
                    .cornerRadius(6)
            }
            .buttonStyle(.plain)

        case .breathing:
            Button {
                withAnimation(PurahMotionPolicy.surface) {
                    store.setDynamicBreathingEnabled(!store.isDynamicBreathingEnabled)
                    store.triggerControlHaptic(.alignment)
                }
            } label: {
                Text(store.isDynamicBreathingEnabled ? "onboarding.wb.act3.breathingOn".localized : "onboarding.wb.act3.breathingOff".localized)
                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                    .foregroundColor(tokens.successAccent.highContrastInk)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(tokens.successAccent)
                    .cornerRadius(6)
            }
            .buttonStyle(.plain)
        }
    }

    private func applyGrammarLiveEffect(_ tab: GrammarTab) {
        store.onboardingActiveGrammarSubstep = tab.rawValue
        switch tab {
        case .positionResize:
            break
        case .decompose:
            if !store.pods.contains(where: { $0.id == "vitals" && $0.isEnabled }) {
                store.mountPod(id: "vitals", to: .left)
            }
        case .stack:
            break
        case .pages:
            store.rehearsePaginationFlip()
        case .breathing:
            store.setDynamicBreathingEnabled(true)
        }
    }

    // MARK: - Act 4: App-Aware Context Profiles (Non-Destructive Sandbox)

    public enum OnboardingSimulatedApp: String, CaseIterable, Identifiable {
        case xcode = "xcode"
        case safari = "safari"
        case figma = "figma"

        public var id: String { rawValue }

        @MainActor
        public var appName: String {
            switch self {
            case .xcode: return "onboarding.wb.act4.appXcode".localized
            case .safari: return "onboarding.wb.act4.appSafari".localized
            case .figma: return "onboarding.wb.act4.appFigma".localized
            }
        }

        public var bundleIcon: String {
            switch self {
            case .xcode: return "hammer.fill"
            case .safari: return "safari.fill"
            case .figma: return "paintpalette.fill"
            }
        }

        @MainActor
        public var profileName: String {
            switch self {
            case .xcode: return "onboarding.wb.act4.profileXcode".localized
            case .safari: return "onboarding.wb.act4.profileSafari".localized
            case .figma: return "onboarding.wb.act4.profileFigma".localized
            }
        }

        @MainActor
        public var description: String {
            switch self {
            case .xcode: return "onboarding.wb.act4.descXcode".localized
            case .safari: return "onboarding.wb.act4.descSafari".localized
            case .figma: return "onboarding.wb.act4.descFigma".localized
            }
        }
    }

    private var act4AppContextSwitchBody: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles.tv.fill")
                        .foregroundColor(palette.primaryAccent)
                        .font(.system(size: 11))
                    Text("onboarding.wb.act4.prompt".localized)
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundColor(tokens.hudPrimaryInk)
                }
                Spacer()
                Toggle("onboarding.wb.act4.toggleAutoSwitch".localized, isOn: Binding(
                    get: { store.isAppProfileSwitchingEnabled },
                    set: { val in
                        store.isAppProfileSwitchingEnabled = val
                        store.savePersistentState()
                    }
                ))
                .toggleStyle(.switch)
                .controlSize(.mini)
                .font(.system(size: 9.5, weight: .semibold, design: .rounded))
            }

            HStack(spacing: 8) {
                ForEach(OnboardingSimulatedApp.allCases) { app in
                    let isSel = (simulatedFrontmostApp == app && store.isUsingTemporaryDemoSandbox)
                    let appAccent = simulatedAppAccent(app)
                    Button {
                        withAnimation(PurahMotionPolicy.surface) {
                            simulatedFrontmostApp = app
                            applySimulatedAppProfile(app)
                            appSwitchBannerText = String(format: "onboarding.wb.act4.previewBanner".localized, app.profileName)
                            store.triggerControlHaptic(.alignment)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Image(systemName: app.bundleIcon)
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundColor(appAccent)
                                    .frame(width: 24, height: 24)
                                    .background(appAccent.opacity(0.18))
                                    .clipShape(RoundedRectangle(cornerRadius: 6))
                                Spacer()
                                Text(app.profileName)
                                    .font(.system(size: 8.5, weight: .bold, design: .rounded))
                                    .foregroundColor(isSel ? appAccent.highContrastInk : appAccent)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1.5)
                                    .background(isSel ? appAccent : appAccent.opacity(0.15))
                                    .clipShape(Capsule())
                            }

                            Text(String(format: "onboarding.wb.act4.previewSwitchTo".localized, app.appName))
                                .font(.system(size: 10.5, weight: .bold, design: .rounded))
                                .foregroundColor(tokens.hudPrimaryInk)

                            Text(app.description)
                                .font(.system(size: 8.5, design: .rounded))
                                .foregroundColor(tokens.hudSecondaryInk)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(isSel ? appAccent.opacity(0.15) : tokens.controlFill)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9)
                                        .stroke(isSel ? appAccent : tokens.cardBorder, lineWidth: isSel ? 1.4 : 1)
                                )
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 6) {
                Image(systemName: "shield.checkered")
                    .font(.system(size: 9.5))
                    .foregroundColor(palette.primaryAccent)
                Text("onboarding.wb.act4.sandboxNotice".localized)
                    .font(.system(size: 9, design: .rounded))
                    .foregroundColor(tokens.hudSecondaryInk)

                Spacer()

                if store.isUsingTemporaryDemoSandbox {
                    Button {
                        withAnimation(PurahMotionPolicy.surface) {
                            store.restoreUserLayoutSnapshotIfNeeded()
                            appSwitchBannerText = "onboarding.wb.act4.restoredBanner".localized
                            store.triggerControlHaptic(.alignment)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.uturn.backward.circle.fill")
                                .font(.system(size: 9))
                            Text("onboarding.wb.act4.restoreButton".localized)
                                .font(.system(size: 9, weight: .bold, design: .rounded))
                        }
                        .foregroundColor(tokens.successAccent.highContrastInk)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(tokens.successAccent)
                        .cornerRadius(5)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func applySimulatedAppProfile(_ app: OnboardingSimulatedApp) {
        // Save the user's Act 2 layout before applying temporary scene preview!
        store.saveUserLayoutSnapshotIfNeeded()
        store.isUsingTemporaryDemoSandbox = true

        let leftIds: [String]
        let rightIds: [String]
        switch app {
        case .xcode:
            leftIds = ["vitals", "terminal", "scripts"]
            rightIds = ["ai", "clipboard"]
        case .safari:
            leftIds = ["shelf", "notes"]
            rightIds = ["ai", "clipboard"]
        case .figma:
            leftIds = ["music", "shelf"]
            rightIds = ["calendar", "todo"]
        }

        for idx in store.pods.indices {
            let id = store.pods[idx].id
            if let lPos = leftIds.firstIndex(of: id) {
                store.pods[idx].isEnabled = true
                store.pods[idx].edge = .left
                store.pods[idx].majorGroupId = nil
                store.pods[idx].pageIndex = 0
                store.pods[idx].range.start = Double(lPos) * 0.30 + 0.04
                store.pods[idx].range.length = 0.26
            } else if let rPos = rightIds.firstIndex(of: id) {
                store.pods[idx].isEnabled = true
                store.pods[idx].edge = .right
                store.pods[idx].majorGroupId = nil
                store.pods[idx].pageIndex = 0
                store.pods[idx].range.start = Double(rPos) * 0.30 + 0.04
                store.pods[idx].range.length = 0.26
            } else {
                store.pods[idx].isEnabled = false
            }
        }
        store.autoLayoutAll()
    }

    // MARK: - Act 5: Connect Permissions

    private struct PermissionDisplayCopy {
        let name: String
        let icon: String
        let usedBy: String
    }

    private func permissionDisplayCopy(for permission: PluginPermission) -> PermissionDisplayCopy {
        switch permission {
        case .accessibility:
            return PermissionDisplayCopy(
                name: "onboarding.wb.act5.permAccessibility.name".localized,
                icon: "hand.point.up.braille.fill",
                usedBy: "onboarding.wb.act5.permAccessibility.usedBy".localized
            )
        case .calendar:
            return PermissionDisplayCopy(
                name: "onboarding.wb.act5.permCalendar.name".localized,
                icon: "calendar.badge.clock",
                usedBy: "onboarding.wb.act5.permCalendar.usedBy".localized
            )
        case .reminders:
            return PermissionDisplayCopy(
                name: "onboarding.wb.act5.permReminders.name".localized,
                icon: "checklist.checked",
                usedBy: "onboarding.wb.act5.permReminders.usedBy".localized
            )
        case .screenRecording:
            return PermissionDisplayCopy(
                name: SettingsUXCopy.text("onboarding.wb.act5.permScreenRecording.name", "Screen Recording (Optional)"),
                icon: "camera.viewfinder",
                usedBy: SettingsUXCopy.text("onboarding.wb.act5.permScreenRecording.usedBy", "One-shot window capture in the AI drawer")
            )
        case .shellExecution:
            return PermissionDisplayCopy(
                name: "onboarding.wb.act5.permAutomation.name".localized,
                icon: "terminal.fill",
                usedBy: "onboarding.wb.act5.permAutomation.usedBy".localized
            )
        case .appleMusic:
            return PermissionDisplayCopy(
                name: "onboarding.wb.act5.permMedia.name".localized,
                icon: "music.note.list",
                usedBy: "onboarding.wb.act5.permMedia.usedBy".localized
            )
        default:
            return PermissionDisplayCopy(
                name: permission.rawValue,
                icon: permission.icon,
                usedBy: permission.securityDescription
            )
        }
    }

    private var activePermissionEntries: [OnboardingPermissionEntry] {
        let enabledIds = Set(store.pods.compactMap { $0.isEnabled ? $0.id : nil })
        let manager = PermissionManager.shared
        return OnboardingPermissionPlanner.entries(
            enabledPodIds: enabledIds,
            statusProvider: { manager.status(for: $0) },
            optimisticallyGranted: grantedPermissions,
            promptedThisSession: promptedPermissions
        )
    }

    private var act5PermissionsBody: some View {
        let entries = activePermissionEntries
        let summary = OnboardingPermissionPlanner.summarize(entries: entries)

        return VStack(alignment: .leading, spacing: 6) {
            // Permission Readiness Summary Strip
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: summary.allReady ? "checkmark.shield.fill" : "lock.shield.fill")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(summary.allReady ? tokens.successAccent : palette.primaryAccent)
                    Text(
                        SettingsUXCopy.format(
                            "onboarding.wb.act5.progressSummary",
                            "%d of %d ready",
                            summary.readyCount,
                            summary.totalCount
                        )
                    )
                    .font(tokens.monoFont(size: 9.5, weight: .bold))
                    .foregroundColor(summary.allReady ? tokens.successAccent : tokens.hudPrimaryInk)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    Capsule()
                        .fill((summary.allReady ? tokens.successAccent : palette.primaryAccent).opacity(0.14))
                )

                Text(
                    summary.hasSettingsGatedFollowUp
                        ? SettingsUXCopy.text("onboarding.wb.act5.openSettingsHint", "Enable Purah in System Settings, then click Refresh.")
                        : SettingsUXCopy.text("onboarding.wb.act5.optionalHint", "All permissions are optional — you can finish now and manage them anytime in Settings.")
                )
                .font(tokens.bodyFont(size: 9))
                .foregroundColor(tokens.hudSecondaryInk)
                .lineLimit(1)

                Spacer(minLength: 4)

                if !summary.pendingPromptablePermissions.isEmpty {
                    Button {
                        guard !isRequestingPendingPermissions else { return }
                        isRequestingPendingPermissions = true
                        Task { @MainActor in
                            defer { isRequestingPendingPermissions = false }
                            store.triggerControlHaptic(.levelChange)
                            for perm in summary.pendingPromptablePermissions {
                                promptedPermissions.insert(perm)
                                let ok = await PermissionManager.shared.requestAccess(for: perm)
                                if ok {
                                    grantedPermissions.insert(perm)
                                    await syncPermissionDataIfNeeded(for: perm)
                                }
                            }
                            PermissionManager.shared.refreshStatuses()
                        }
                    } label: {
                        HStack(spacing: 3.5) {
                            Image(systemName: "checkmark.seal.fill")
                                .font(.system(size: 8.5, weight: .bold))
                            Text(SettingsUXCopy.text("onboarding.wb.act5.grantPending", "Grant Pending"))
                                .font(tokens.bodyFont(size: 9, weight: .bold))
                        }
                        .foregroundColor(palette.primaryAccent.highContrastInk)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .fill(palette.primaryAccent)
                        )
                    }
                    .buttonStyle(.tactile)
                    .disabled(isRequestingPendingPermissions)
                    .help(SettingsUXCopy.text("onboarding.wb.act5.helpGrantPending", "Request remaining macOS Calendar and Reminders permissions"))
                }

                Button {
                    PermissionManager.shared.refreshStatuses()
                    store.triggerControlHaptic(.alignment)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .frame(width: 22, height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .fill(tokens.controlFill)
                        )
                }
                .buttonStyle(.tactile)
                .help(SettingsUXCopy.text("onboarding.wb.act5.helpRefresh", "Re-check macOS permission statuses"))
                .accessibilityLabel(SettingsUXCopy.text("onboarding.wb.act5.helpRefresh", "Re-check macOS permission statuses"))
            }

            ForEach(entries) { entry in
                permissionRow(entry)
            }
        }
        .onAppear {
            PermissionManager.shared.refreshStatuses()
        }
    }

    private func permissionRow(_ entry: OnboardingPermissionEntry) -> some View {
        let copy = permissionDisplayCopy(for: entry.permission)
        let rowAccent: Color = {
            switch entry.action {
            case .granted, .ready:
                return tokens.successAccent
            case .openSettings:
                return tokens.warningAccent
            case .requestPrompt:
                return palette.primaryAccent
            case .unavailable:
                return tokens.dangerAccent
            }
        }()

        return HStack(spacing: 9) {
            Image(systemName: copy.icon)
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(rowAccent)
                .frame(width: 24, height: 24)
                .background(rowAccent.opacity(0.15))
                .clipShape(RoundedRectangle(cornerRadius: controlRadius, style: .continuous))

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(copy.name)
                        .font(tokens.bodyFont(size: 10, weight: .bold))
                        .foregroundColor(tokens.hudPrimaryInk)

                    if entry.action == .openSettings(anchor: entry.permission.privacySettingsAnchor ?? "") && entry.status != .notDetermined {
                        Text(entry.status.title)
                            .font(tokens.monoFont(size: 8, weight: .semibold))
                            .foregroundColor(tokens.warningAccent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .fill(tokens.warningAccent.opacity(0.15))
                            )
                    }
                }
                Text(copy.usedBy)
                    .font(tokens.bodyFont(size: 8.5))
                    .foregroundColor(tokens.hudSecondaryInk)
                    .lineLimit(1)
            }

            Spacer()

            permissionActionControl(for: entry)
        }
        .padding(6)
        .background(
            RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                .fill(tokens.controlFill)
                .overlay(
                    RoundedRectangle(cornerRadius: cardRadius, style: .continuous)
                        .stroke(entry.isReady ? tokens.successAccent.opacity(0.25) : tokens.cardBorder, lineWidth: 0.8)
                )
        )
    }

    @ViewBuilder
    private func permissionActionControl(for entry: OnboardingPermissionEntry) -> some View {
        switch entry.action {
        case .granted:
            HStack(spacing: 3) {
                Image(systemName: "checkmark")
                    .font(.system(size: 9, weight: .bold))
                Text("onboarding.wb.act5.granted".localized)
                    .font(tokens.bodyFont(size: 9.5, weight: .bold))
            }
            .foregroundColor(tokens.successAccent)
            .padding(.horizontal, 9)
            .padding(.vertical, 3.5)
            .background(
                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                    .fill(tokens.successAccent.opacity(0.16))
            )

        case .ready:
            HStack(spacing: 3) {
                Image(systemName: "checkmark.shield")
                    .font(.system(size: 9, weight: .semibold))
                Text("permissions.status.ready".localized)
                    .font(tokens.bodyFont(size: 9, weight: .semibold))
            }
            .foregroundColor(tokens.hudSecondaryInk)
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(
                RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                    .fill(tokens.hudSecondaryInk.opacity(0.12))
            )

        case .openSettings(let anchor):
            Button {
                store.triggerControlHaptic(.alignment)
                PermissionManager.shared.openSystemSettings(for: anchor)
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: "arrow.up.forward.app")
                        .font(.system(size: 8.5, weight: .bold))
                    Text("permissions.row.openSettings".localized)
                        .font(tokens.bodyFont(size: 9.5, weight: .bold))
                }
                .foregroundColor(tokens.warningAccent.highContrastInk)
                .padding(.horizontal, 9)
                .padding(.vertical, 3.5)
                .background(
                    RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                        .fill(tokens.warningAccent)
                )
            }
            .buttonStyle(.tactile)
            .help("permissions.action.openPrivacySettings".localized)

        case .requestPrompt:
            Button {
                Task { @MainActor in
                    store.triggerControlHaptic(.levelChange)
                    promptedPermissions.insert(entry.permission)
                    let ok = await PermissionManager.shared.requestAccess(for: entry.permission)
                    if ok {
                        grantedPermissions.insert(entry.permission)
                        await syncPermissionDataIfNeeded(for: entry.permission)
                    }
                    PermissionManager.shared.refreshStatuses()
                }
            } label: {
                Text("onboarding.wb.act5.grant".localized)
                    .font(tokens.bodyFont(size: 9.5, weight: .bold))
                    .foregroundColor(palette.primaryAccent.highContrastInk)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3.5)
                    .background(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .fill(palette.primaryAccent)
                    )
            }
            .buttonStyle(.tactile)
            .help("permissions.action.grantAccess".localized)

        case .unavailable:
            Text("permissions.status.denied".localized)
                .font(tokens.bodyFont(size: 9, weight: .semibold))
                .foregroundColor(tokens.dangerAccent)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
        }
    }

    private func syncPermissionDataIfNeeded(for permission: PluginPermission) async {
        if permission == .calendar {
            SystemCalendarSyncService.shared.syncEvents(into: store)
        } else if permission == .reminders {
            await SystemRemindersSyncService.shared.syncReminders(into: store)
        }
    }

    // MARK: - 4. Navigation Footer Row

    private var navigationFooter: some View {
        let progress = stepProgress
        return HStack(spacing: 10) {
            if progress.canGoBack {
                Button {
                    withAnimation(PurahMotionPolicy.surface) {
                        store.previousOnboardingStep()
                        store.triggerControlHaptic(.alignment)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 8.5, weight: .bold))
                        Text("onboarding.back".localized)
                            .font(tokens.bodyFont(size: 10.5, weight: .medium))
                    }
                    .foregroundColor(tokens.hudPrimaryInk)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .fill(tokens.controlFill)
                    )
                }
                .buttonStyle(.tactile)
                .keyboardShortcut("[", modifiers: .command)
                .help(SettingsUXCopy.text("onboarding.wb.helpBack", "Return to the previous step (⌘[)"))
            }

            Spacer()

            if progress.canSkipStep {
                Button {
                    withAnimation(PurahMotionPolicy.surface) {
                        store.skipCurrentOnboardingStep()
                        store.triggerControlHaptic(.alignment)
                    }
                } label: {
                    Text("onboarding.wb.skipStep".localized)
                        .font(tokens.bodyFont(size: 10, weight: .medium))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                                .fill(tokens.controlFill)
                        )
                }
                .buttonStyle(.tactile)
                .help(SettingsUXCopy.text("onboarding.wb.helpSkipStep", "Skip this step without changing your layout"))

                Button {
                    withAnimation(PurahMotionPolicy.surface) {
                        store.nextOnboardingStep()
                        store.triggerControlHaptic(.levelChange)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("onboarding.nextStep".localized)
                            .font(tokens.displayFont(size: 10.5, weight: .bold))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 8.5, weight: .bold))
                    }
                    .foregroundColor(palette.primaryAccent.highContrastInk)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .fill(palette.primaryAccent)
                    )
                }
                .buttonStyle(.tactile)
                .keyboardShortcut(.defaultAction)
                .help(SettingsUXCopy.text("onboarding.wb.helpNextStep", "Continue to the next step (Return)"))
            } else {
                Button {
                    store.triggerControlHaptic(.levelChange)
                    store.completeOnboardingCoach()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 10, weight: .bold))
                        Text("onboarding.finish".localized)
                            .font(tokens.displayFont(size: 11, weight: .bold))
                    }
                    .foregroundColor(tokens.successAccent.highContrastInk)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 5.5)
                    .background(
                        RoundedRectangle(cornerRadius: controlRadius, style: .continuous)
                            .fill(tokens.successAccent)
                    )
                }
                .buttonStyle(.tactile)
                .keyboardShortcut(.defaultAction)
                .help(SettingsUXCopy.text("onboarding.wb.helpFinish", "Finish onboarding and keep your current layout (Return)"))
            }
        }
    }
}

private struct FlowLayoutPodsPreview: View {
    let pods: [SlotPod]
    let store: PurahWorkspaceStore
    let palette: ThemePalette
    @Environment(\.colorScheme) private var colorScheme

    private var tokens: PurahSurfaceTokens { PurahSurfaceTokens(colorScheme: colorScheme) }

    var body: some View {
        if pods.isEmpty {
            Text("onboarding.wb.emptyRailPreview".localized)
                .font(.system(size: 8.5, design: .rounded))
                .foregroundColor(tokens.hudSecondaryInk)
        } else {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(Array(pods.enumerated()), id: \.element.id) { idx, pod in
                        let podColor = palette.podInkColor(for: pod.id, store: store, colorScheme: colorScheme)
                        HStack(spacing: 4) {
                            Text("\(idx + 1)")
                                .font(.system(size: 7.5, weight: .bold, design: .monospaced))
                                .foregroundColor(podColor.highContrastInk)
                                .padding(.horizontal, 3.5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(podColor))

                            Image(systemName: pod.systemIcon)
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundColor(podColor)

                            Text(pod.name)
                                .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                                .foregroundColor(tokens.hudPrimaryInk)
                                .lineLimit(1)

                            if pod.majorGroupId != nil {
                                HStack(spacing: 2) {
                                    Image(systemName: "square.stack.3d.up.fill")
                                        .font(.system(size: 6.5, weight: .bold))
                                    Text("onboarding.wb.stackBadge".localized)
                                        .font(.system(size: 7, weight: .bold, design: .rounded))
                                }
                                .foregroundColor(podColor)
                                .padding(.horizontal, 3.5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(podColor.opacity(0.18)))
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3.5)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(podColor.opacity(0.14))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .stroke(podColor.opacity(0.40), lineWidth: 0.8)
                                )
                        )
                    }
                }
            }
        }
    }
}

