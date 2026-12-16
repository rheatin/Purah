// Sources/PurahUI/Common/PurahDropIngestionModifier.swift
import SwiftUI
import AppKit
import UniformTypeIdentifiers
import PurahCore

public struct PurahDropIngestionModifier: ViewModifier {
    public let types: [UTType]
    public let isTargeted: Binding<Bool>?
    public let onDrop: ([NSItemProvider]) -> Bool

    public init(
        types: [UTType],
        isTargeted: Binding<Bool>? = nil,
        onDrop: @escaping ([NSItemProvider]) -> Bool
    ) {
        self.types = types
        self.isTargeted = isTargeted
        self.onDrop = onDrop
    }

    @ViewBuilder
    public func body(content: Content) -> some View {
        if !types.isEmpty {
            content.onDrop(
                of: types,
                delegate: IngestionDropDelegate(
                    types: types,
                    isTargeted: isTargeted,
                    onDrop: onDrop
                )
            )
        } else {
            content
        }
    }
}

public extension View {
    func purahDropIngestion(
        types: [UTType],
        isTargeted: Binding<Bool>? = nil,
        onDrop: @escaping ([NSItemProvider]) -> Bool
    ) -> some View {
        modifier(
            PurahDropIngestionModifier(
                types: types,
                isTargeted: isTargeted,
                onDrop: onDrop
            )
        )
    }
}

private struct IngestionDropDelegate: DropDelegate {
    let types: [UTType]
    let isTargeted: Binding<Bool>?
    let onDrop: ([NSItemProvider]) -> Bool

    func dropEntered(info: DropInfo) {
        if validateDrop(info: info) {
            isTargeted?.wrappedValue = true
        }
    }

    func dropExited(info: DropInfo) {
        isTargeted?.wrappedValue = false
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let valid = validateDrop(info: info)
        if isTargeted?.wrappedValue != valid {
            isTargeted?.wrappedValue = valid
        }
        return DropProposal(operation: valid ? .copy : .forbidden)
    }

    func validateDrop(info: DropInfo) -> Bool {
        if info.hasItemsConforming(to: types) {
            return true
        }
        let pb = NSPasteboard(name: .drag)
        if types.contains(.fileURL),
           pb.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) {
            return true
        }
        if (types.contains(.plainText) || types.contains(.utf8PlainText)),
           let str = pb.string(forType: .string), !str.isEmpty {
            return true
        }
        return false
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted?.wrappedValue = false
        var providers = info.itemProviders(for: types)
        if providers.isEmpty {
            let pb = NSPasteboard(name: .drag)
            if types.contains(.fileURL),
               let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
               !urls.isEmpty {
                providers = urls.compactMap { NSItemProvider(contentsOf: $0) }
            } else if (types.contains(.plainText) || types.contains(.utf8PlainText)),
                      let str = pb.string(forType: .string), !str.isEmpty {
                providers = [NSItemProvider(object: str as NSString)]
            }
        }
        guard !providers.isEmpty else { return false }
        return onDrop(providers)
    }
}

/// Lightweight, theme-tokenized drag-over intent pill rendered beside a rail bar
/// ONLY while dragging valid handoff content over it (zero resting chrome).
public struct PurahRailDropIntentBadgeView: View {
    public let badge: PurahRailDragIntentBadge
    public let accentColor: Color
    public let edge: MountEdge

    @Environment(\.colorScheme) private var colorScheme

    public init(badge: PurahRailDragIntentBadge, accentColor: Color, edge: MountEdge) {
        self.badge = badge
        self.accentColor = accentColor
        self.edge = edge
    }

    private var tokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: colorScheme)
    }

    public var body: some View {
        let ink = accentColor.adaptiveInk(for: colorScheme)
        HStack(spacing: 4) {
            Image(systemName: badge.systemImage)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundColor(ink)
            Text(badge.title)
                .font(tokens.displayFont(size: 9.5, weight: .bold))
                .tracking(tokens.titleTracking)
                .foregroundColor(tokens.hudPrimaryInk)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            Capsule(style: .continuous)
                .fill(tokens.controlElevatedFill)
                .overlay(
                    Capsule(style: .continuous)
                        .fill(accentColor.opacity(0.14))
                )
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(accentColor.opacity(0.60), lineWidth: 1.0)
        )
        .shadow(color: tokens.contactShadow, radius: 6, x: 0, y: 2)
        .fixedSize()
        .allowsHitTesting(false)
        .transition(.move(edge: edge == .right ? .trailing : .leading))
    }
}
