// Examples/PurahExamplePlugin/Sources/PurahExamplePlugin/PurahExamplePlugin.swift
import SwiftUI
import AppKit
import Observation

// MARK: - Live View Session (purahUpdateContext -> @Observable)
/// Per-view reactive context holder. Attached weakly to each retained `NSHostingView`
/// so when the user switches themes, adjusts tactility sliders, or resizes the pod,
/// `purahUpdateContext` updates `session.context` and SwiftUI re-renders on the
/// exact same frame without reconstructing the view hierarchy.
@MainActor
@Observable
final class ZenViewSession {
    var context: PurahExternalContext?

    init(context: PurahExternalContext? = nil) {
        self.context = context
    }

    private static let sessions = NSMapTable<NSView, ZenViewSession>.weakToStrongObjects()

    static func retain<V: View>(
        context: PurahExternalContext? = nil,
        @ViewBuilder makeView: (ZenViewSession) -> V
    ) -> UnsafeMutableRawPointer {
        let session = ZenViewSession(context: context)
        let pointer = PurahViewHost.retain(makeView(session))
        let view = Unmanaged<NSView>.fromOpaque(pointer).takeUnretainedValue()
        sessions.setObject(session, forKey: view)
        return pointer
    }

    static func update(viewPtr: UnsafeMutableRawPointer, context: PurahExternalContext) {
        let view = Unmanaged<NSView>.fromOpaque(viewPtr).takeUnretainedValue()
        sessions.object(forKey: view)?.context = context
    }
}

// MARK: - State Container
@MainActor
@Observable
final class ZenCounterState {
    static let shared = ZenCounterState()

    var count: Int = 0
    var targetGoal: Int = 10 {
        didSet {
            UserDefaults.standard.set(targetGoal, forKey: "purah.plugin.com.example.focus.targetGoal")
        }
    }
    var stepSize: Int = 1 {
        didSet {
            UserDefaults.standard.set(stepSize, forKey: "purah.plugin.com.example.focus.stepSize")
        }
    }
    var focusIntention: String = "" {
        didSet {
            UserDefaults.standard.set(focusIntention, forKey: "purah.plugin.com.example.focus.focusIntention")
        }
    }
    /// Evidence that the host-driven polling path is alive; shown in settings.
    var pollTickCount: Int = 0
    var activeSessionTitle: String?

    init() {
        self.count = UserDefaults.standard.integer(forKey: "purah.plugin.com.example.focus.currentCount")
        let savedGoal = UserDefaults.standard.integer(forKey: "purah.plugin.com.example.focus.targetGoal")
        self.targetGoal = savedGoal > 0 ? savedGoal : 10
        let savedStep = UserDefaults.standard.integer(forKey: "purah.plugin.com.example.focus.stepSize")
        self.stepSize = savedStep > 0 ? savedStep : 1
        self.focusIntention = UserDefaults.standard.string(forKey: "purah.plugin.com.example.focus.focusIntention") ?? ""
    }

    func increment() {
        count += stepSize
        UserDefaults.standard.set(count, forKey: "purah.plugin.com.example.focus.currentCount")
    }

    func decrement() {
        count = max(count - stepSize, 0)
        UserDefaults.standard.set(count, forKey: "purah.plugin.com.example.focus.currentCount")
    }

    func reset() {
        count = 0
        UserDefaults.standard.set(count, forKey: "purah.plugin.com.example.focus.currentCount")
    }

    func notePollTick() {
        pollTickCount += 1
    }

    func startSession(_ session: ZenSession) {
        activeSessionTitle = session.title
    }
}

// MARK: - SwiftUI Views (ABI v2 Tactile Surface Primitives)
struct ZenDrawerView: View {
    @Bindable private var state = ZenCounterState.shared
    let session: ZenViewSession
    @FocusState private var isIntentionFocused: Bool

    private var theme: PurahExternalThemeTokens? { session.context?.theme }
    private var primaryInk: Color { theme?.primaryInk ?? .primary }
    private var secondaryInk: Color { theme?.secondaryInk ?? .secondary }
    private var fontDesign: Font.Design { theme?.fontDesign ?? .rounded }
    private var accentColor: Color {
        if let hex = session.context?.accentColorHex {
            return Color(hex: hex)
        }
        return theme?.primaryAccent ?? Color(hex: "#FF6B6B")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // +Z Elevated Hero Counter Card — automatically adapts across all built-in & market themes
            // (Liquid Native, Sheikah Slate, Daylight Paper, Tactile Studio, Obsidian Mono, custom packs)
            PurahExternalElevatedCard(context: session.context) {
                HStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .fill(accentColor.opacity(0.16))
                            .frame(width: 40, height: 40)
                        Image(systemName: "flame.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundColor(accentColor)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            Text("\(state.count)")
                                .font(.system(size: 28, weight: .heavy, design: fontDesign))
                                .foregroundColor(primaryInk)
                            Text("/ \(state.targetGoal)")
                                .font(.system(size: 12, weight: .bold, design: .monospaced))
                                .foregroundColor(secondaryInk)
                        }
                        Text(state.activeSessionTitle.map { "Active: \($0)" } ?? "Completed Focus Cycles")
                            .font(.system(size: 10, weight: .medium, design: fontDesign))
                            .foregroundColor(secondaryInk)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 0)
                }
            }

            // -Z Recessed Intention Input Well — sunken crease, focus ring, or neumorphic deboss
            PurahExternalRecessedField(context: session.context, isFocused: isIntentionFocused) {
                HStack(spacing: 6) {
                    Image(systemName: "scope")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(isIntentionFocused ? accentColor : secondaryInk)
                    TextField("Current focus intention...", text: $state.focusIntention)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11, design: fontDesign))
                        .foregroundColor(primaryInk)
                        .focused($isIntentionFocused)
                }
            }

            // Tactile Keycap Action Row — automatic press depression & reduce-motion support
            HStack(spacing: 8) {
                PurahExternalTactileButton(context: session.context) {
                    PurahHostBridge.shared.performHaptic(pluginId: "com.example.focus", type: "alignment")
                    state.decrement()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "minus")
                            .font(.system(size: 9, weight: .bold))
                        Text("Minus")
                            .font(.system(size: 10.5, weight: .semibold, design: fontDesign))
                    }
                    .frame(maxWidth: .infinity)
                    .foregroundColor(secondaryInk)
                }

                PurahExternalTactileButton(context: session.context) {
                    PurahHostBridge.shared.performHaptic(pluginId: "com.example.focus", type: "alignment")
                    state.increment()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "plus")
                            .font(.system(size: 9, weight: .bold))
                        Text("Add +\(state.stepSize)")
                            .font(.system(size: 10.5, weight: .bold, design: fontDesign))
                    }
                    .frame(maxWidth: .infinity)
                    .foregroundColor(accentColor)
                }

                PurahExternalTactileButton(context: session.context) {
                    PurahHostBridge.shared.performHaptic(pluginId: "com.example.focus", type: "levelChange")
                    state.reset()
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(secondaryInk)
                }
                .help("Reset counter to 0")
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

struct ZenHeaderAccessoryView: View {
    private var state = ZenCounterState.shared
    private let accentColor = Color(hex: "#FF6B6B")

    var body: some View {
        Text("\(state.count) ZEN")
            .font(.system(size: 7.5, weight: .bold, design: .monospaced))
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(accentColor.opacity(0.18))
            .foregroundColor(accentColor)
            .cornerRadius(3)
    }
}

struct ZenHeaderTrailingView: View {
    private var state = ZenCounterState.shared
    private let accentColor = Color(hex: "#FF6B6B")

    var body: some View {
        Button {
            PurahHostBridge.shared.performHaptic(pluginId: "com.example.focus", type: "alignment")
            state.increment()
        } label: {
            HStack(spacing: 2) {
                Image(systemName: "plus")
                    .font(.system(size: 8, weight: .bold))
                Text("\(state.stepSize)")
                    .font(.system(size: 8, weight: .bold, design: .monospaced))
            }
            .padding(.horizontal, 4.5)
            .padding(.vertical, 1.5)
            .background(accentColor.opacity(0.16))
            .foregroundColor(accentColor)
            .cornerRadius(3.5)
        }
        .buttonStyle(.plain)
        .help("Quick increment +\(state.stepSize)")
    }
}

struct ZenSettingsView: View {
    @Bindable private var state = ZenCounterState.shared
    let session: ZenViewSession
    private let pluginId = "com.example.focus"
    private let accentColor = Color(hex: "#FF6B6B")

    var body: some View {
        PurahExternalSettingsCard(
            title: "Zen Counter Configuration",
            subtitle: "Configure target cycles and step increments (poll ticks: \(state.pollTickCount))",
            icon: "flame.fill",
            iconColor: session.context?.theme?.primaryAccent ?? accentColor
        ) {
            VStack(alignment: .leading, spacing: 12) {
                PurahExternalSettingStepperRow(
                    title: "Daily Target Goal",
                    subtitle: "Cycles required to achieve daily focus",
                    badgeText: "\(state.targetGoal) cycles",
                    value: Binding(
                        get: { Double(state.targetGoal) },
                        set: { state.targetGoal = Int($0) }
                    ),
                    range: 1...100,
                    step: 1
                )

                PurahExternalSettingStepperRow(
                    title: "Increment Step Size",
                    subtitle: "Amount added per focus cycle completion",
                    badgeText: "+\(state.stepSize)",
                    value: Binding(
                        get: { Double(state.stepSize) },
                        set: { state.stepSize = Int($0) }
                    ),
                    range: 1...10,
                    step: 1
                )

                Divider()

                PurahExternalSettingActionRow(
                    title: "Host Toast Notification",
                    subtitle: "Test Purah HostBridge toast action",
                    buttonTitle: "Test Toast",
                    systemIcon: "sparkles",
                    role: "accent"
                ) {
                    PurahHostBridge.shared.showToast(pluginId: pluginId, message: "Target goal: \(state.targetGoal) cycles")
                    PurahHostBridge.shared.performHaptic(pluginId: pluginId, type: "levelChange")
                }

                PurahExternalSettingActionRow(
                    title: "Toggle Drawer Pin",
                    subtitle: "Pin or unpin this drawer card on screen",
                    buttonTitle: "Toggle Pin",
                    systemIcon: "pin.fill"
                ) {
                    PurahHostBridge.shared.togglePin(pluginId: pluginId)
                }
            }
        }
    }
}

// MARK: - ABI C Entry Points
private let manifestJSON = """
{
    "id": "com.example.focus",
    "displayName": "Zen Counter",
    "systemIcon": "flame.fill",
    "author": "Purah Community",
    "version": "1.0.0",
    "description": "Dynamic SPM example plugin: ambient habit counter & focus tracking",
    "defaultEdge": "right",
    "preferredZone": "goldenAction",
    "ergonomicWeight": 30.0,
    "minLengthRatio": 0.15,
    "defaultColorHex": "#FF6B6B",
    "defaultDrawerWidth": 290.0,
    "category": "Lightweight",
    "permissions": [],
    "tags": ["Focus", "Counter", "Ambient"],
    "isCommunity": true,
    "minimumDrawerHeight": 140.0,
    "preferredDrawerHeight": 320.0,
    "defaultDecomposed": false,
    "pollingInterval": 5.0
}
"""

@_cdecl("purahPluginABIVersion")
public func purahPluginABIVersion() -> UnsafePointer<CChar> {
    return PurahCStringPool.internStatic("1")
}

@_cdecl("purahPluginManifestJSON")
public func purahPluginManifestJSON() -> UnsafePointer<CChar> {
    return PurahCStringPool.internStatic(manifestJSON)
}

/// Composite rail bar state: Purah owns the 8pt edge bar and renders a vertical
/// gauge fill from this JSON descriptor. Plugins never return an `NSView` for the rail.
@MainActor
@_cdecl("purahRailBarStateJSON")
public func purahRailBarStateJSON(contextJSON: UnsafePointer<CChar>) -> UnsafePointer<CChar>? {
    _ = PurahExternalContext.decode(from: contextJSON)
    let state = ZenCounterState.shared
    let ratio = Double(state.count) / Double(max(state.targetGoal, 1))
    return PurahExternalRailBarState(
        style: "gauge",
        ratio: min(max(ratio, 0.0), 1.0),
        minimumVisibleFill: 4.0,
        accessibilityValueLabel: "\(state.count) of \(state.targetGoal) cycles"
    ).toCString()
}

@MainActor
@_cdecl("purahCreateDrawerView")
public func purahCreateDrawerView() -> UnsafeMutableRawPointer {
    ZenViewSession.retain { session in
        ZenDrawerView(session: session)
    }
}

@MainActor
@_cdecl("purahCreateDrawerViewWithContext")
public func purahCreateDrawerViewWithContext(contextJSON: UnsafePointer<CChar>) -> UnsafeMutableRawPointer {
    let context = PurahExternalContext.decode(from: contextJSON)
    return ZenViewSession.retain(context: context) { session in
        ZenDrawerView(session: session)
    }
}

@MainActor
@_cdecl("purahCreateSettingsView")
public func purahCreateSettingsView() -> UnsafeMutableRawPointer {
    ZenViewSession.retain { session in
        ZenSettingsView(session: session)
    }
}

@MainActor
@_cdecl("purahCreateSettingsViewWithContext")
public func purahCreateSettingsViewWithContext(contextJSON: UnsafePointer<CChar>) -> UnsafeMutableRawPointer {
    let context = PurahExternalContext.decode(from: contextJSON)
    return ZenViewSession.retain(context: context) { session in
        ZenSettingsView(session: session)
    }
}

@MainActor
@_cdecl("purahCreateHeaderAccessoryView")
public func purahCreateHeaderAccessoryView() -> UnsafeMutableRawPointer {
    PurahViewHost.retain(ZenHeaderAccessoryView())
}

@MainActor
@_cdecl("purahCreateHeaderTrailingView")
public func purahCreateHeaderTrailingView() -> UnsafeMutableRawPointer {
    PurahViewHost.retain(ZenHeaderTrailingView())
}

@MainActor
@_cdecl("purahHeaderAccessoryJSON")
public func purahHeaderAccessoryJSON(contextJSON: UnsafePointer<CChar>) -> UnsafePointer<CChar>? {
    _ = PurahExternalContext.decode(from: contextJSON)
    let state = ZenCounterState.shared
    return PurahExternalHeaderAccessory.badge("\(state.count) ZEN", colorHex: "#FF6B6B").toCString()
}

@MainActor
@_cdecl("purahHeaderTrailingItemsJSON")
public func purahHeaderTrailingItemsJSON(contextJSON: UnsafePointer<CChar>) -> UnsafePointer<CChar>? {
    _ = PurahExternalContext.decode(from: contextJSON)
    let state = ZenCounterState.shared
    let items = [
        PurahExternalHeaderTrailingItem.button(
            id: "increment",
            systemIcon: "plus",
            help: "Quick increment +\(state.stepSize)",
            colorHex: "#FF6B6B"
        )
    ]
    return PurahExternalHeaderTrailingItem.encodeListToCString(items)
}

@MainActor
@_cdecl("purahOnHeaderAction")
public func purahOnHeaderAction(
    contextJSON: UnsafePointer<CChar>,
    actionIdPtr: UnsafePointer<CChar>
) {
    let actionId = String(cString: actionIdPtr)
    if actionId == "increment" {
        PurahHostBridge.shared.performHaptic(pluginId: "com.example.focus", type: "alignment")
        ZenCounterState.shared.increment()
    }
}

@MainActor
@_cdecl("purahOnRailBarTap")
public func purahOnRailBarTap() {
    ZenCounterState.shared.increment()
}

@MainActor
@_cdecl("purahOnMount")
public func purahOnMount() {
    // Optional mount lifecycle hook
}

@MainActor
@_cdecl("purahOnUnmount")
public func purahOnUnmount() {
    // Optional unmount lifecycle hook
}

// MARK: - Host-driven polling & context updates
//
// The host owns the timer. It stops ticking when the pod is disabled,
// unmounted, or the rails are frozen — a plugin must never start its own
// recurring timer, or those guarantees are lost.

/// Called on the host's schedule (manifest `pollingInterval`). Must return
/// quickly; heavy work belongs on a background queue.
@MainActor
@_cdecl("purahOnPollingTick")
public func purahOnPollingTick(contextJSON: UnsafePointer<CChar>) {
    _ = PurahExternalContext.decode(from: contextJSON)
    ZenCounterState.shared.notePollTick()
}

/// Push a fresh context into a view the plugin already created. Without this
/// the factory runs once and the view never learns that the theme changed,
/// the drawer opened, or the pod got pinned.
@MainActor
@_cdecl("purahUpdateContext")
public func purahUpdateContext(viewPtr: UnsafeMutableRawPointer, contextJSON: UnsafePointer<CChar>) {
    guard let context = PurahExternalContext.decode(from: contextJSON) else { return }
    ZenViewSession.update(viewPtr: viewPtr, context: context)
}

/// Stepped-mode rail tap with the clicked chip's identity.
///
/// Returning non-zero means "handled": the host will not add its default
/// haptic + drawer expansion. Returning zero falls back to that default.
@MainActor
@_cdecl("purahOnRailBarTapWithContext")
public func purahOnRailBarTapWithContext(
    contextJSON: UnsafePointer<CChar>,
    subItemId: UnsafePointer<CChar>
) -> Int32 {
    _ = PurahExternalContext.decode(from: contextJSON)
    let id = String(cString: subItemId)

    if let session = ZenSessions.session(for: id) {
        ZenCounterState.shared.startSession(session)
        PurahHostBridge.shared.showToast(
            pluginId: "com.example.focus",
            message: "Started \(session.title) (\(session.minutes) min)"
        )
        // Handled: a chip tap starts a session instead of opening a drawer.
        return 1
    }
    return 0
}

// MARK: - Stepped Mode (per-session chips)
//
// Demonstrates the optional stepped ABI: three focus sessions rendered as
// individual rail chips. Purah owns the 8pt chip bars AND the expanded
// single-row card chrome (icon block, title, badge, subtitle, gear/pin).
// The plugin contributes an inline row accessory button and optional
// progressive-disclosure body content when the chip is stretched tall.

struct ZenSession: Identifiable {
    let id: String
    let title: String
    let minutes: Int
}

@MainActor
enum ZenSessions {
    static let all: [ZenSession] = [
        ZenSession(id: "deep", title: "Deep Work", minutes: 50),
        ZenSession(id: "short", title: "Short Break", minutes: 5),
        ZenSession(id: "review", title: "Review", minutes: 15)
    ]

    static func session(for subItemId: String) -> ZenSession? {
        all.first { "com.example.focus-\($0.id)" == subItemId }
    }
}

@MainActor
@_cdecl("purahSteppedItemsJSON")
public func purahSteppedItemsJSON(contextJSON: UnsafePointer<CChar>) -> UnsafePointer<CChar>? {
    _ = PurahExternalContext.decode(from: contextJSON)

    let items = ZenSessions.all.map { session in
        PurahExternalSubItem(
            id: "com.example.focus-\(session.id)",
            title: session.title,
            subtitle: "\(session.minutes) min session",
            systemIcon: "timer",
            badge: "\(session.minutes)m",
            state: "normal",
            gaugeRatio: Double(session.minutes) / 50.0,
            gaugeStyle: "solid"
        )
    }
    return PurahExternalSubItem.encodeListToCString(items)
}

@MainActor
@_cdecl("purahDecomposedPolicyJSON")
public func purahDecomposedPolicyJSON(contextJSON: UnsafePointer<CChar>) -> UnsafePointer<CChar>? {
    _ = PurahExternalContext.decode(from: contextJSON)

    return PurahExternalDecomposedPolicy(
        maxRailItems: 3,
        minChipHeight: 56.0,
        maxChipHeight: 185.0,
        spacing: 2.5,
        overflowStrategy: "smartFold"
    ).toCString()
}

/// Inline row accessory placed inside the host's single-row stepped card,
/// immediately to the left of the host's gear/pin tools.
@MainActor
@_cdecl("purahCreateSteppedRowAccessoryWithContext")
public func purahCreateSteppedRowAccessoryWithContext(
    contextJSON: UnsafePointer<CChar>,
    subItemId: UnsafePointer<CChar>
) -> UnsafeMutableRawPointer? {
    let context = PurahExternalContext.decode(from: contextJSON)
    let id = String(cString: subItemId)
    guard let session = ZenSessions.session(for: id) else { return nil }
    return ZenViewSession.retain(context: context) { viewSession in
        ZenSessionRowAccessoryView(viewSession: viewSession, session: session)
    }
}

/// Progressive-disclosure body content rendered below the host's stepped row
/// ONLY when the chip is stretched tall (`bodyHeight >= 48pt`). Never repeat
/// the chip's icon, title, or badge here — the host row already draws them.
@MainActor
@_cdecl("purahCreateSteppedDrawerContentWithContext")
public func purahCreateSteppedDrawerContentWithContext(
    contextJSON: UnsafePointer<CChar>,
    subItemId: UnsafePointer<CChar>
) -> UnsafeMutableRawPointer? {
    let context = PurahExternalContext.decode(from: contextJSON)
    let id = String(cString: subItemId)
    guard let session = ZenSessions.session(for: id) else { return nil }
    return ZenViewSession.retain(context: context) { viewSession in
        ZenSessionBodyView(viewSession: viewSession, session: session)
    }
}

/// Content-only list for the `+N more` merged overview drawer.
/// Never draw a second header here — the host supplies the overview header.
@MainActor
@_cdecl("purahCreateOverviewDrawerContentWithContext")
public func purahCreateOverviewDrawerContentWithContext(
    contextJSON: UnsafePointer<CChar>
) -> UnsafeMutableRawPointer? {
    let context = PurahExternalContext.decode(from: contextJSON)
    return ZenViewSession.retain(context: context) { viewSession in
        ZenOverviewListView(viewSession: viewSession)
    }
}

/// Dynamic telemetry: the bar turns amber once the session goal is reached.
@MainActor
@_cdecl("purahDynamicBarColorHex")
public func purahDynamicBarColorHex(contextJSON: UnsafePointer<CChar>) -> UnsafePointer<CChar>? {
    _ = PurahExternalContext.decode(from: contextJSON)
    let reachedGoal = ZenCounterState.shared.count >= ZenCounterState.shared.targetGoal
    return PurahCStringPool.internStatic(reachedGoal ? "#FFD166" : "#FF6B6B")
}

/// Accent colour follows the same signal, so the drawer tint agrees with the
/// rail bar instead of the two disagreeing at the goal boundary.
@MainActor
@_cdecl("purahDynamicAccentColorHex")
public func purahDynamicAccentColorHex(contextJSON: UnsafePointer<CChar>) -> UnsafePointer<CChar>? {
    _ = PurahExternalContext.decode(from: contextJSON)
    let reachedGoal = ZenCounterState.shared.count >= ZenCounterState.shared.targetGoal
    return PurahCStringPool.internStatic(reachedGoal ? "#FFD166" : "#FF6B6B")
}

struct ZenSessionRowAccessoryView: View {
    let viewSession: ZenViewSession
    let session: ZenSession

    private var accentColor: Color {
        viewSession.context?.theme?.primaryAccent ?? Color(hex: "#FF6B6B")
    }

    var body: some View {
        PurahExternalTactileButton(context: viewSession.context) {
            ZenCounterState.shared.startSession(session)
            ZenCounterState.shared.increment()
            PurahHostBridge.shared.performHaptic(pluginId: "com.example.focus", type: "alignment")
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "play.fill")
                    .font(.system(size: 8, weight: .bold))
                Text("Start")
                    .font(.system(size: 9.5, weight: .semibold))
            }
            .foregroundColor(accentColor)
        }
    }
}

struct ZenSessionBodyView: View {
    let viewSession: ZenViewSession
    let session: ZenSession

    private var secondaryInk: Color {
        viewSession.context?.theme?.secondaryInk ?? .secondary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PurahExternalElevatedCard(context: viewSession.context) {
                Text("Focus for \(session.minutes) minutes without context switching.")
                    .font(.system(size: 10.5, design: viewSession.context?.theme?.fontDesign ?? .default))
                    .foregroundColor(secondaryInk)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Spacer(minLength: 0)
        }
        .padding(.top, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct ZenOverviewListView: View {
    let viewSession: ZenViewSession

    private var remainingSessions: [ZenSession] {
        let visible = Set(viewSession.context?.visibleSubItemIds ?? [])
        return ZenSessions.all.filter { !visible.contains("com.example.focus-\($0.id)") }
    }

    var body: some View {
        let items = remainingSessions.isEmpty ? ZenSessions.all : remainingSessions
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(items) { session in
                    PurahExternalElevatedCard(context: viewSession.context) {
                        HStack {
                            Text(session.title)
                                .font(.system(size: 11, weight: .medium, design: viewSession.context?.theme?.fontDesign ?? .default))
                                .foregroundColor(viewSession.context?.theme?.primaryInk ?? .primary)
                            Spacer()
                            Text("\(session.minutes)m")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundColor(viewSession.context?.theme?.secondaryInk ?? .secondary)
                        }
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }
}
