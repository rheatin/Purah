// Sources/PurahUI/DrawerPanels/CalendarSteppedBodyView.swift
import SwiftUI
import AppKit
import PurahCore

/// Row action for a calendar chip: Join the meeting, or open it in Calendar.
///
/// A chip is one row, so this is the only place the action fits — it sits to
/// the left of the host's gear/pin column. The short chip gets the icons only;
/// the labelled Join pill appears once the row is tall enough to hold it.
public struct CalendarSteppedRowAccessory: View {
    public let event: CalendarEventItem
    public let rowScale: CGFloat
    public let store: PurahWorkspaceStore

    public init(event: CalendarEventItem, rowScale: CGFloat, store: PurahWorkspaceStore) {
        self.event = event
        self.rowScale = rowScale
        self.store = store
    }

    private var palette: ThemePalette { ThemeManager.shared.palette }
    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }
    private var calColor: Color {
        event.colorHex.flatMap { Color(hex: $0) } ?? palette.podColor(for: "calendar", store: store)
    }

    public var body: some View {
        HStack(spacing: 5) {
            if let url = event.url {
                joinButton(url: url)
            }
            openButton
        }
        .fixedSize(horizontal: true, vertical: false)
        .layoutPriority(2)
    }

    private func joinButton(url: URL) -> some View {
        let size = 26 * rowScale
        return Button {
            NSWorkspace.shared.open(url)
        } label: {
            Image(systemName: "video.fill")
                .font(.system(size: 10 * rowScale, weight: .bold))
                .frame(width: size, height: size)
                .background(Circle().fill(calColor))
                .overlay(
                    Circle()
                        .strokeBorder(
                            LinearGradient(
                                colors: [tokens.innerSpecularBorder, Color.clear],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.75
                        )
                )
                .foregroundColor(calColor.contrastingSolidInk)
                .modifier(OptionalGlow(color: calColor, enabled: event.isOngoing))
        }
        .buttonStyle(.tactile)
        .fixedSize(horizontal: true, vertical: false)
        .layoutPriority(2)
        .help(String(format: "help.openLink".localized, url.absoluteString))
        .accessibilityLabel(String(format: "help.openLink".localized, url.absoluteString))
    }

    private var openButton: some View {
        Button {
            launchAppleCalendar(at: event.startTime)
        } label: {
            Image(systemName: "arrow.up.forward.app")
                .font(.system(size: 9 * rowScale, weight: .semibold))
                .frame(width: 18 * rowScale, height: 18 * rowScale)
                .background(Capsule().fill(tokens.hudPrimaryInk.opacity(0.07)))
                .foregroundColor(calColor)
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .layoutPriority(2)
        .help("help.openInAppleCalendar".localized)
        .accessibilityLabel("help.openInAppleCalendar".localized)
    }
}

/// Body of a calendar chip's drawer: progressive event details (calendar badge,
/// time range, ongoing progress bar, and notes when present).
public struct CalendarSteppedBodyView: View {
    public let event: CalendarEventItem
    public let availableHeight: CGFloat
    public let store: PurahWorkspaceStore

    public init(event: CalendarEventItem, availableHeight: CGFloat, store: PurahWorkspaceStore) {
        self.event = event
        self.availableHeight = availableHeight
        self.store = store
    }

    private var palette: ThemePalette { ThemeManager.shared.palette }
    @Environment(\.colorScheme) private var colorScheme
    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }
    private var calColor: Color {
        event.colorHex.flatMap { Color(hex: $0) } ?? palette.podInkColor(for: "calendar", store: store, colorScheme: colorScheme)
    }

    public var body: some View {
        let notes = (event.notes ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let location = event.location.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasLocation = !location.isEmpty && location != "Apple Calendar"

        PurahScrollableBody {
            VStack(alignment: .leading, spacing: 5) {
                if event.isOngoing {
                    let total = max(event.endTime.timeIntervalSince(event.startTime), 60.0)
                    let elapsed = max(Date().timeIntervalSince(event.startTime), 0.0)
                    let progress = min(max(elapsed / total, 0.0), 1.0)
                    let remainingMins = max(Int(ceil(event.endTime.timeIntervalSince(Date()) / 60.0)), 0)

                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text("calendar.inProgress".localized)
                                .purahCaption(size: 8.5, weight: .semibold)
                                .foregroundColor(calColor)
                            Spacer()
                            Text(String(format: "calendar.remainingMinutes".localized, remainingMins))
                                .font(tokens.monoFont(size: 8.5, weight: .medium))
                                .foregroundColor(tokens.hudSecondaryInk)
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(calColor.opacity(0.18))
                                Capsule().fill(calColor)
                                    .frame(width: max(geo.size.width * CGFloat(progress), 6.0))
                            }
                        }
                        .frame(height: 3.5)
                    }
                }

                HStack(spacing: 6) {
                    if !event.calendarTitle.isEmpty {
                        HStack(spacing: 3.5) {
                            Circle()
                                .fill(calColor)
                                .frame(width: 4.5, height: 4.5)
                            Text(event.calendarTitle)
                                .font(tokens.bodyFont(size: 8.5, weight: .bold))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 2)
                        .background(calColor.opacity(0.15))
                        .foregroundColor(calColor)
                        .cornerRadius(CGFloat(tokens.geometry.controlRadius))
                        .fixedSize(horizontal: true, vertical: false)
                    }

                    Text(event.timeRangeLabel)
                        .font(tokens.monoFont(size: 8.5, weight: .medium))
                        .foregroundColor(tokens.hudSecondaryInk)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)

                    if hasLocation {
                        HStack(spacing: 2.5) {
                            Image(systemName: "mappin.and.ellipse")
                                .font(.system(size: 7.5))
                            Text(location)
                                .font(tokens.bodyFont(size: 8.5))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .foregroundColor(tokens.hudSecondaryInk)
                    }

                    Spacer(minLength: 0)
                }

                if !notes.isEmpty {
                    Text(notes)
                        .font(tokens.bodyFont(size: 9))
                        .foregroundColor(tokens.hudPrimaryInk.opacity(0.80))
                        .lineSpacing(1.5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .purahContextMenu(store: store) {
            let payload = CalendarPlugin.handoffPayload(for: event)
            var entries: [PurahDropdownEntry] = [
                .item(PurahDropdownItem(
                    id: "calendar-stepped-open-\(event.id)",
                    title: "calendar.action.openInCalendar".localized,
                    systemImage: "calendar",
                    showsCheckmark: false
                ) {
                    launchAppleCalendar(at: event.startTime)
                }),
                .item(PurahDropdownItem(
                    id: "calendar-stepped-copy-\(event.id)",
                    title: "ai.action.copy".localized,
                    systemImage: "doc.on.doc",
                    showsCheckmark: false
                ) {
                    if let text = payload.text {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(text, forType: .string)
                        store.onToast?("handoff.copiedToClipboard".localized, "doc.on.doc")
                    }
                })
            ]
            if let url = event.url {
                entries.append(.item(PurahDropdownItem(
                    id: "calendar-stepped-copy-link-\(event.id)",
                    title: UtilityPodCopy.text("calendar.action.copyLink", "Copy Link"),
                    systemImage: "link",
                    showsCheckmark: false
                ) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(url.absoluteString, forType: .string)
                    store.onToast?("handoff.copiedToClipboard".localized, "link")
                }))
            }
            if let sendTo = PurahHandoffRouter.sendToSubmenuEntry(for: payload, store: store) {
                entries.append(.separator("calendar-stepped-handoff-\(event.id)"))
                entries.append(sendTo)
            }
            return entries
        }
    }
}
