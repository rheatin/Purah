// Sources/PurahCore/Store/PurahOnboardingStore.swift
import Foundation
import Observation

public enum OnboardingGuideStep: Int, CaseIterable, Codable, Sendable, Identifiable {
    case feelTheEdge = 0          // Act 1: Feel the Edge (Hover Dwell vs Push Force + Dual Meter)
    case pickOrCustomRig = 1      // Act 2: Presets & Layout (Presets + 3-Column Position & Height Workbench)
    case coreGrammar = 2          // Act 3: Core Spatial Skills (Position & Height, Decompose, Stack, Pages, Breathing)
    case appContextSwitch = 3     // Act 4: App-Aware Context Profiles
    case permissions = 4          // Act 5: Connect Permissions

    public var id: Int { rawValue }

    // Compatibility aliases
    public static var mountPods: OnboardingGuideStep { .feelTheEdge }
    public static var antiTouchCalibration: OnboardingGuideStep { .feelTheEdge }
    public static var decomposeDemo: OnboardingGuideStep { .coreGrammar }
    public static var stackDemo: OnboardingGuideStep { .coreGrammar }
    public static var pageDemo: OnboardingGuideStep { .coreGrammar }
    public static var breathingDemo: OnboardingGuideStep { .coreGrammar }
    public static var firstPod: OnboardingGuideStep { .feelTheEdge }
    public static var edgeUse: OnboardingGuideStep { .feelTheEdge }
    public static var stack: OnboardingGuideStep { .coreGrammar }
    public static var handAndPermissions: OnboardingGuideStep { .permissions }

    @MainActor
    public var badge: String {
        String(format: "onboarding.stepCounter".localized, rawValue + 1, Self.allCases.count)
    }

    @MainActor
    public var shortTitle: String {
        switch self {
        case .feelTheEdge: return "onboarding.step.feelTheEdge.short".localized
        case .pickOrCustomRig: return "onboarding.step.pickOrCustomRig.short".localized
        case .coreGrammar: return "onboarding.step.coreGrammar.short".localized
        case .appContextSwitch: return "onboarding.step.appContextSwitch.short".localized
        case .permissions: return "onboarding.step.permissions.short".localized
        }
    }

    @MainActor
    public var title: String {
        switch self {
        case .feelTheEdge: return "onboarding.step.feelTheEdge.title".localized
        case .pickOrCustomRig: return "onboarding.step.pickOrCustomRig.title".localized
        case .coreGrammar: return "onboarding.step.coreGrammar.title".localized
        case .appContextSwitch: return "onboarding.step.appContextSwitch.title".localized
        case .permissions: return "onboarding.step.permissions.title".localized
        }
    }

    @MainActor
    public var subtitle: String {
        switch self {
        case .feelTheEdge: return "onboarding.step.feelTheEdge.subtitle".localized
        case .pickOrCustomRig: return "onboarding.step.pickOrCustomRig.subtitle".localized
        case .coreGrammar: return "onboarding.step.coreGrammar.subtitle".localized
        case .appContextSwitch: return "onboarding.step.appContextSwitch.subtitle".localized
        case .permissions: return "onboarding.step.permissions.subtitle".localized
        }
    }

    public var icon: String {
        switch self {
        case .feelTheEdge: return "sparkles.rectangle.stack.fill"
        case .pickOrCustomRig: return "arrow.up.and.down.and.sparkles"
        case .coreGrammar: return "square.grid.2x2.fill"
        case .appContextSwitch: return "macwindow.on.rectangle"
        case .permissions: return "lock.shield.fill"
        }
    }
}

public enum OnboardingRigPreset: String, CaseIterable, Identifiable, Sendable {
    case starter = "starter"
    case developer = "developer"
    case creator = "creator"
    case minimal = "minimal"
    case custom = "custom"

    public var id: String { rawValue }

    @MainActor
    public var title: String {
        switch self {
        case .starter: return "onboarding.preset.starter.title".localized
        case .developer: return "onboarding.preset.developer.title".localized
        case .creator: return "onboarding.preset.creator.title".localized
        case .minimal: return "onboarding.preset.minimal.title".localized
        case .custom: return "onboarding.preset.custom.title".localized
        }
    }

    @MainActor
    public var subtitle: String {
        switch self {
        case .starter: return "onboarding.preset.starter.subtitle".localized
        case .developer: return "onboarding.preset.developer.subtitle".localized
        case .creator: return "onboarding.preset.creator.subtitle".localized
        case .minimal: return "onboarding.preset.minimal.subtitle".localized
        case .custom: return "onboarding.preset.custom.subtitle".localized
        }
    }

    public var icon: String {
        switch self {
        case .starter: return "sparkles"
        case .developer: return "star.circle.fill"
        case .creator: return "paintbrush.pointed.fill"
        case .minimal: return "leaf.fill"
        case .custom: return "slider.vertical.3"
        }
    }
}

/// Focused `@Observable` collaborator owning interactive onboarding guide
/// state, live rehearsal snapshots, and edge-trigger gate telemetry.
@Observable
@MainActor
public final class PurahOnboardingStore {
    public enum GateTelemetryState: String, Sendable {
        case idle
        case dwelling
        case pushing
        case suppressedFling
        case opened
    }

    public var isGuideActive: Bool = false
    public var step: OnboardingGuideStep = .feelTheEdge
    public var activeGrammarSubstep: String = "positionResize"
    public var isRehearsingBreathingInSculptor: Bool = false

    @ObservationIgnored var rehearsalTask: Task<Void, Never>? = nil
    @ObservationIgnored var userPodsSnapshotBeforeRehearsal: [SlotPod]? = nil
    @ObservationIgnored var userDynamicFlagBeforeRehearsal: Bool? = nil

    public var isUsingTemporaryDemoSandbox: Bool = false
    public var isInteractionSettingsTelemetryActive: Bool = false

    public var didCreateStack: Bool = false
    public var didCreatePage: Bool = false
    public var didSwitchPage: Bool = false
    public var breathingHoveredPods: Set<String> = []
    public var didSwitchTriggerMode: Bool = false
    public var didTriggerEdgeDrawer: Bool = false

    public var gateState: GateTelemetryState = .idle
    public var gateProgress: Double = 0.0
    public var gateCurrentValue: Int = 0
    public var gateTargetValue: Int = 150

    public var isGateTelemetryTrackingEnabled: Bool {
        (isGuideActive && step == .feelTheEdge) || isInteractionSettingsTelemetryActive
    }

    public var isShowingAmbientRail: Bool {
        isGuideActive && step == .feelTheEdge
    }

    public init() {}
}
