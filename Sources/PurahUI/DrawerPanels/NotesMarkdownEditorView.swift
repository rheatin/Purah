// Sources/PurahUI/DrawerPanels/NotesMarkdownEditorView.swift
// AppKit side of the Quick Notes editor: the NSTextView subclass that draws
// live Markdown styling, and the NSViewRepresentable that hosts it.
//
// Split out of `QuickNoteDrawerView.swift`. The 3,000-line file held three
// unrelated layers — a Markdown engine, an AppKit text canvas, and the SwiftUI
// drawer — and only the last of them needs to know what a drawer is.
import SwiftUI
import AppKit
import PurahCore

// MARK: - Native AppKit Text View Canvas

/// Native AppKit text view subclass specialized for continuous live Markdown editing.
@MainActor
public final class PurahNotesNSTextView: NSTextView {
    public struct ActiveTableCellSession: Equatable, Sendable {
        public let tableIndex: Int
        public let rowIndex: Int
        public let colIndex: Int
        public let initialValue: String
    }

    private enum TableToolbarAction: Equatable {
        case addRow
        case addColumn
        case menu
    }

    private struct TableRowGeometry {
        let rowIndex: Int
        let y: CGFloat
        let height: CGFloat
        let isSeparator: Bool
        let isHeader: Bool
    }

    private struct TableLayoutSnapshot {
        let tableIndex: Int
        let table: TableBlock
        let rowsClipRect: NSRect
        let outerRect: NSRect
        let scrollbarTrackRect: NSRect?
        let scrollbarThumbRect: NSRect?
        let colXOrigins: [CGFloat]
        let colWidths: [CGFloat]
        let totalContentWidth: CGFloat
        let maxScrollOffset: CGFloat
        let clampedScrollOffset: CGFloat
        let rows: [TableRowGeometry]
    }

    private struct TableToolbarLayout {
        let pillRect: NSRect
        let buttons: [(action: TableToolbarAction, title: String, rect: NSRect)]
    }

    public var customTableColumnRatios: [Int: [CGFloat]] = [:]
    public var customTableColumnWidths: [Int: [CGFloat]] = [:]
    public weak var workspaceStore: PurahWorkspaceStore? = nil
    /// Optional assets directory override (used by custom note storage and isolated tests).
    public var assetsDirectoryOverride: URL? = nil
    /// ⌘F. The find bar lives in SwiftUI, so the text view can only ask for it.
    public var onFindRequested: (() -> Void)?
    public var onFindAllRequested: (() -> Void)?
    public var onFindAndReplaceRequested: (() -> Void)?
    public var onFindNextRequested: (() -> Void)?
    public var onFindPreviousRequested: (() -> Void)?
    public var onUseSelectionForFindRequested: (() -> Void)?
    public var onNewNoteRequested: (() -> Void)?
    public private(set) var activeCellSession: ActiveTableCellSession? = nil

    private var tableScrollOffsets: [Int: CGFloat] = [:]
    private var hoveredTableIndex: Int? = nil
    private var hoveredToolbarButton: (tableIndex: Int, action: TableToolbarAction)? = nil
    private var hoveredScrollbarTableIndex: Int? = nil
    private var hoveredTableDivider: (tableIndex: Int, dividerIndex: Int)? = nil
    private var activeTableResizeDrag: (tableIndex: Int, dividerIndex: Int, startMouseX: CGFloat, initialWidths: [CGFloat])? = nil
    private var activeTableScrollbarDrag: (tableIndex: Int, startMouseX: CGFloat, initialScrollOffset: CGFloat, maxScrollOffset: CGFloat, trackTravelWidth: CGFloat)? = nil
    private var dividerTrackingArea: NSTrackingArea?
    private var cellEditorField: NSTextField? = nil
    private var isTransitioningCellEditor = false
    private var lastStyledTableViewportWidth: CGFloat = 0
    private var isRestylingForLayout = false

    public override init(frame frameRect: NSRect, textContainer: NSTextContainer?) {
        super.init(frame: frameRect, textContainer: textContainer)
        setupProperties()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupProperties()
    }

    private func setupProperties() {
        drawsBackground = true
        backgroundColor = .clear
        isRichText = false
        importsGraphics = false
        allowsUndo = true
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        textContainerInset = NSSize(width: 8, height: 8)
        isVerticallyResizable = true
        isHorizontallyResizable = false
        autoresizingMask = [.width]
        font = editorTypography.bodyFont()
        textColor = resolvedPrimaryTextColor
    }

    private var resolvedColorScheme: ColorScheme {
        let systemScheme: ColorScheme = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
        return ThemeManager.shared.effectiveColorScheme(fallback: systemScheme)
    }

    private var surfaceTokens: PurahSurfaceTokens {
        PurahSurfaceTokens(colorScheme: resolvedColorScheme)
    }

    public var resolvedPrimaryTextColor: NSColor {
        NSColor(surfaceTokens.hudPrimaryInk)
    }

    public var isDarkSurface: Bool {
        surfaceTokens.isDark
    }

    /// Ink handed to the Markdown engine so syntax styling follows the active
    /// theme instead of the macOS system label colors.
    public var editorInk: NotesEditorInk {
        NotesEditorInk(
            primary: NSColor(surfaceTokens.hudPrimaryInk),
            secondary: NSColor(surfaceTokens.hudSecondaryInk)
        )
    }

    /// A recessed Markdown block routes through the active theme's `recessedWellFill`.
    private var recessedSurfaceColor: NSColor {
        NSColor(surfaceTokens.recessedWellFill)
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = dividerTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        dividerTrackingArea = area
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            PurahContextMenuController.shared.dismiss(ifOwnedBy: self)
        }
    }

    internal var currentTableViewportWidth: CGFloat {
        max(120, bounds.width - (textContainerOrigin.x * 2) - 4)
    }

    internal func restyleMarkdown(selectedRange: NSRange?) {
        guard let textStorage = self.textStorage else { return }
        let viewportWidth = currentTableViewportWidth
        lastStyledTableViewportWidth = viewportWidth
        QuickNotesMarkdownHelper.styleAttributedString(
            textStorage,
            accentColor: accentColor,
            selectedRange: selectedRange,
            typography: editorTypography,
            ink: editorInk,
            isDark: isDarkSurface,
            tableViewportWidth: viewportWidth,
            customTableColumnWidths: customTableColumnWidths,
            customTableColumnRatios: customTableColumnRatios
        )
    }

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        guard !isRestylingForLayout,
              !hasMarkedText(),
              bounds.width > 0 else {
            return
        }
        let viewportWidth = currentTableViewportWidth
        guard abs(viewportWidth - lastStyledTableViewportWidth) > 0.5 else {
            return
        }
        guard string.contains("|"),
              !QuickNotesMarkdownHelper.parseBlocks(in: string, selectedRange: effectiveMarkdownSelectedRange).tables.isEmpty else {
            lastStyledTableViewportWidth = viewportWidth
            return
        }
        isRestylingForLayout = true
        let savedRanges = selectedRanges
        restyleMarkdown(selectedRange: effectiveMarkdownSelectedRange)
        if selectedRanges != savedRanges {
            selectedRanges = savedRanges
        }
        isRestylingForLayout = false
        repositionActiveCellEditorIfNeeded()
        needsDisplay = true
    }

    internal var effectiveMarkdownSelectedRange: NSRange? {
        if activeCellSession != nil {
            return nil
        }
        let isFocused = (self.window != nil) ? (self.window?.firstResponder === self) : true
        return isFocused ? selectedRange() : nil
    }

    public func effectiveColumnRatios(for tableIndex: Int, table: TableBlock) -> [CGFloat] {
        let colCount = max(1, table.columnCount)
        if let custom = customTableColumnRatios[tableIndex], custom.count == colCount {
            return custom
        }
        return QuickNotesMarkdownHelper.defaultColumnRatios(for: table)
    }

    private func effectiveColumnWidths(for tableIndex: Int, table: TableBlock, viewportWidth: CGFloat) -> [CGFloat] {
        let colCount = max(1, table.columnCount)
        if let customWidths = customTableColumnWidths[tableIndex], customWidths.count == colCount {
            return customWidths
        }
        if let customRatios = customTableColumnRatios[tableIndex], customRatios.count == colCount {
            let sum = max(customRatios.reduce(0, +), 0.001)
            return customRatios.map { max(52.0, (viewportWidth * $0) / sum) }
        }
        return QuickNotesMarkdownHelper.naturalColumnWidths(for: table, typography: editorTypography)
    }

    private func tightRowRect(for glyphRange: NSRange, layoutManager: NSLayoutManager) -> NSRect {
        var result = NSRect.null
        layoutManager.enumerateLineFragments(forGlyphRange: glyphRange) { _, usedRect, _, _, _ in
            result = result.isNull ? usedRect : result.union(usedRect)
        }
        if result.isNull, let textContainer = self.textContainer {
            result = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
        }
        return result
    }

    private func computeTableLayouts(parsedBlocks: ParsedMarkdownBlocks? = nil) -> [TableLayoutSnapshot] {
        guard let layoutManager = self.layoutManager, let textContainer = self.textContainer else { return [] }
        let blocks = parsedBlocks ?? QuickNotesMarkdownHelper.parseBlocks(
            in: self.string,
            selectedRange: effectiveMarkdownSelectedRange
        )
        guard !blocks.tables.isEmpty else { return [] }

        let x = textContainerOrigin.x + 2
        let viewportWidth = max(120, bounds.width - (textContainerOrigin.x * 2) - 4)
        var snapshots: [TableLayoutSnapshot] = []

        for (tIdx, table) in blocks.tables.enumerated() where !table.rowRanges.isEmpty {
            let firstSep = table.separatorRowIndices.min()
            var rows: [TableRowGeometry] = []
            var minY = CGFloat.greatestFiniteMagnitude
            var maxY = -CGFloat.greatestFiniteMagnitude

            for (rIdx, rowRange) in table.rowRanges.enumerated() {
                let rowGlyph = layoutManager.glyphRange(forCharacterRange: rowRange, actualCharacterRange: nil)
                guard rowGlyph.length > 0 else { continue }
                let used = tightRowRect(for: rowGlyph, layoutManager: layoutManager)
                let rowY = used.minY + textContainerOrigin.y
                let rowH = max(2.0, used.height)
                minY = min(minY, rowY)
                maxY = max(maxY, rowY + rowH)
                let isSep = table.separatorRowIndices.contains(rIdx)
                let isHeader = (firstSep != nil && rIdx < firstSep!) || (firstSep == nil && rIdx == 0 && table.rowRanges.count > 1)
                rows.append(TableRowGeometry(
                    rowIndex: rIdx,
                    y: rowY,
                    height: rowH,
                    isSeparator: isSep,
                    isHeader: isHeader
                ))
            }

            guard !rows.isEmpty, minY < maxY else { continue }
            let rowsHeight = max(24, maxY - minY)
            let rowsClipRect = NSRect(x: x, y: minY, width: viewportWidth, height: rowsHeight)

            let colCount = max(1, table.columnCount)
            let hasCustomWidths = (customTableColumnWidths[tIdx]?.count == colCount)
            let hasCustomRatios = (customTableColumnRatios[tIdx]?.count == colCount)
            let allowWrapToFit = !hasCustomWidths && !hasCustomRatios
            let widths = effectiveColumnWidths(for: tIdx, table: table, viewportWidth: viewportWidth)
            let currentOffset = tableScrollOffsets[tIdx] ?? 0
            let geo = QuickNotesMarkdownHelper.resolveScrollableTableGeometry(
                naturalWidths: widths,
                viewportRect: rowsClipRect,
                scrollOffset: currentOffset,
                allowWrapToFit: allowWrapToFit
            )
            if geo.maxScrollOffset == 0 {
                tableScrollOffsets.removeValue(forKey: tIdx)
            } else if abs(geo.clampedScrollOffset - currentOffset) > 0.01 {
                tableScrollOffsets[tIdx] = geo.clampedScrollOffset
            }

            let isScrollable = geo.maxScrollOffset > 0.5
            let outerRect = isScrollable
                ? NSRect(x: rowsClipRect.minX, y: rowsClipRect.minY, width: rowsClipRect.width, height: rowsClipRect.height + 10.0)
                : rowsClipRect

            var scrollbarTrackRect: NSRect? = nil
            var scrollbarThumbRect: NSRect? = nil
            if isScrollable {
                let track = NSRect(
                    x: outerRect.minX + 8.0,
                    y: rowsClipRect.maxY + 1.0,
                    width: max(40.0, outerRect.width - 16.0),
                    height: 8.0
                )
                let ratio = viewportWidth / max(geo.totalContentWidth, 1.0)
                let thumbW = min(track.width, max(28.0, track.width * ratio))
                let travel = max(0.0, track.width - thumbW)
                let frac = geo.maxScrollOffset > 0 ? (geo.clampedScrollOffset / geo.maxScrollOffset) : 0
                let thumbX = track.minX + travel * frac
                let isActiveThumb = (hoveredScrollbarTableIndex == tIdx) || (activeTableScrollbarDrag?.tableIndex == tIdx)
                let pillH: CGFloat = isActiveThumb ? 6.5 : 4.5
                let pillY = track.midY - (pillH / 2.0)
                scrollbarTrackRect = track
                scrollbarThumbRect = NSRect(x: thumbX, y: pillY, width: thumbW, height: pillH)
            }

            snapshots.append(TableLayoutSnapshot(
                tableIndex: tIdx,
                table: table,
                rowsClipRect: rowsClipRect,
                outerRect: outerRect,
                scrollbarTrackRect: scrollbarTrackRect,
                scrollbarThumbRect: scrollbarThumbRect,
                colXOrigins: geo.colXOrigins,
                colWidths: geo.colWidths,
                totalContentWidth: geo.totalContentWidth,
                maxScrollOffset: geo.maxScrollOffset,
                clampedScrollOffset: geo.clampedScrollOffset,
                rows: rows
            ))
        }

        // Ensure textContainer remains referenced cleanly for layout validation
        _ = textContainer
        return snapshots
    }

    private func toolbarLayout(for snap: TableLayoutSnapshot) -> TableToolbarLayout {
        let font = NSFont.systemFont(ofSize: 9.5, weight: .semibold)
        let addRowTitle = "notes.table.shortAddRow".localized
        let addColTitle = "notes.table.shortAddCol".localized
        let menuTitle = "⋯"

        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let rowW = ceil((addRowTitle as NSString).size(withAttributes: attrs).width) + 12.0
        let colW = ceil((addColTitle as NSString).size(withAttributes: attrs).width) + 12.0
        let menuW: CGFloat = 20.0
        let totalW = rowW + colW + menuW + 2.0
        let pillH: CGFloat = 19.0
        let pillX = max(snap.outerRect.minX + 4.0, snap.outerRect.maxX - totalW - 4.0)
        let pillY = snap.outerRect.minY + 2.5
        let pillRect = NSRect(x: pillX, y: pillY, width: min(totalW, max(40.0, snap.outerRect.width - 8.0)), height: pillH)

        let rowRect = NSRect(x: pillRect.minX, y: pillRect.minY, width: rowW, height: pillH)
        let colRect = NSRect(x: rowRect.maxX + 1.0, y: pillRect.minY, width: colW, height: pillH)
        let menuRect = NSRect(x: colRect.maxX + 1.0, y: pillRect.minY, width: max(14.0, pillRect.maxX - (colRect.maxX + 1.0)), height: pillH)

        return TableToolbarLayout(
            pillRect: pillRect,
            buttons: [
                (.addRow, addRowTitle, rowRect),
                (.addColumn, addColTitle, colRect),
                (.menu, menuTitle, menuRect)
            ]
        )
    }

    private func hitTestTableToolbar(at viewPoint: NSPoint, snapshots: [TableLayoutSnapshot]) -> (snapshot: TableLayoutSnapshot, action: TableToolbarAction, buttonRect: NSRect)? {
        for snap in snapshots {
            let isVisible = (hoveredTableIndex == snap.tableIndex) || (activeCellSession?.tableIndex == snap.tableIndex)
            guard isVisible else { continue }
            let layout = toolbarLayout(for: snap)
            guard layout.pillRect.contains(viewPoint) else { continue }
            for btn in layout.buttons {
                if btn.rect.contains(viewPoint) {
                    return (snap, btn.action, btn.rect)
                }
            }
        }
        return nil
    }

    private func hitTestTableDivider(at viewPoint: NSPoint, snapshots: [TableLayoutSnapshot]? = nil) -> (snapshot: TableLayoutSnapshot, dividerIndex: Int)? {
        let allSnaps = snapshots ?? computeTableLayouts()
        for snap in allSnaps where snap.table.columnCount > 1 {
            guard viewPoint.y >= snap.rowsClipRect.minY - 2 && viewPoint.y <= snap.rowsClipRect.maxY + 2 else { continue }
            guard viewPoint.x >= snap.rowsClipRect.minX && viewPoint.x <= snap.rowsClipRect.maxX else { continue }
            for c in 1..<snap.colXOrigins.count {
                let colX = snap.colXOrigins[c]
                guard colX >= snap.rowsClipRect.minX + 4 && colX <= snap.rowsClipRect.maxX - 4 else { continue }
                if abs(viewPoint.x - colX) <= 6.0 {
                    return (snap, c)
                }
            }
        }
        return nil
    }

    private func hitTestTableCell(at viewPoint: NSPoint, snapshots: [TableLayoutSnapshot]? = nil) -> (snapshot: TableLayoutSnapshot, row: TableRowGeometry, colIndex: Int)? {
        let allSnaps = snapshots ?? computeTableLayouts()
        for snap in allSnaps {
            guard snap.rowsClipRect.contains(viewPoint) else { continue }
            guard let row = snap.rows.first(where: { !$0.isSeparator && viewPoint.y >= $0.y && viewPoint.y <= $0.y + $0.height }) else {
                continue
            }
            for c in 0..<snap.colXOrigins.count {
                let minX = snap.colXOrigins[c]
                let maxX = minX + snap.colWidths[c]
                if viewPoint.x >= minX && viewPoint.x <= maxX {
                    return (snap, row, c)
                }
            }
        }
        return nil
    }

    public func hitTestChecklistPrefix(at viewPoint: NSPoint) -> (replacementRange: NSRange, toggledString: String)? {
        guard let layoutManager = self.layoutManager, let textContainer = self.textContainer else { return nil }
        let nsString = string as NSString
        guard nsString.length > 0 else { return nil }

        layoutManager.ensureLayout(for: textContainer)
        let containerPoint = NSPoint(x: viewPoint.x - textContainerOrigin.x, y: viewPoint.y - textContainerOrigin.y)
        let usedRect = layoutManager.usedRect(for: textContainer)
        guard containerPoint.y >= -4 && containerPoint.y <= usedRect.maxY + 4 else { return nil }

        var fraction: CGFloat = 0
        let glyphIndex = layoutManager.glyphIndex(for: containerPoint, in: textContainer, fractionOfDistanceThroughGlyph: &fraction)
        guard glyphIndex < layoutManager.numberOfGlyphs else { return nil }
        let charIndex = layoutManager.characterIndexForGlyph(at: glyphIndex)
        guard charIndex < nsString.length else { return nil }

        let lineRange = nsString.lineRange(for: NSRange(location: charIndex, length: 0))
        let rawLine = nsString.substring(with: lineRange)
        let newlineLen = rawLine.hasSuffix("\r\n") ? 2 : (rawLine.hasSuffix("\n") ? 1 : 0)
        let lineContent = String(rawLine.dropLast(newlineLen))

        guard let parsed = QuickNotesMarkdownHelper.parseListLine(lineContent),
              case .checklist(let bulletChar, let isChecked) = parsed.kind else {
            return nil
        }

        let parsedBlocks = QuickNotesMarkdownHelper.parseBlocks(in: self.string, selectedRange: nil)
        let inStructuralBlock = parsedBlocks.codeBlocks.contains(where: { NSIntersectionRange($0.fullRange, lineRange).length > 0 })
            || parsedBlocks.tables.contains(where: { NSIntersectionRange($0.fullRange, lineRange).length > 0 })
        if inStructuralBlock {
            return nil
        }

        let markerRange = NSRange(
            location: lineRange.location + parsed.leadingWhitespaceCount,
            length: parsed.markerUTF16Length
        )
        guard markerRange.location + markerRange.length <= nsString.length else { return nil }
        let markerGlyphRange = layoutManager.glyphRange(forCharacterRange: markerRange, actualCharacterRange: nil)
        guard markerGlyphRange.length > 0 else { return nil }

        var hitRect = layoutManager.boundingRect(forGlyphRange: markerGlyphRange, in: textContainer)
        hitRect.origin.x += textContainerOrigin.x
        hitRect.origin.y += textContainerOrigin.y
        hitRect = hitRect.insetBy(dx: -4, dy: -3)

        guard hitRect.contains(viewPoint) else { return nil }

        let nextMark = isChecked ? " " : "x"
        let trailing = parsed.hasTrailingSpace ? " " : ""
        let toggledString = "\(bulletChar) [\(nextMark)]\(trailing)"
        let replacementRange = NSRange(
            location: lineRange.location + parsed.leadingWhitespaceCount,
            length: parsed.prefixUTF16Length
        )
        return (replacementRange, toggledString)
    }

    public override func scrollWheel(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) && abs(event.scrollingDeltaX) > 0.1 {
            let snapshots = computeTableLayouts()
            if let snap = snapshots.first(where: { $0.maxScrollOffset > 0.5 && $0.outerRect.insetBy(dx: -2, dy: -2).contains(pt) }) {
                let delta = event.hasPreciseScrollingDeltas ? -event.scrollingDeltaX : -event.scrollingDeltaX * 14.0
                let nextOffset = min(max(snap.clampedScrollOffset + delta, 0), snap.maxScrollOffset)
                if abs(nextOffset - snap.clampedScrollOffset) > 0.01 {
                    tableScrollOffsets[snap.tableIndex] = nextOffset
                    repositionActiveCellEditorIfNeeded()
                    needsDisplay = true
                }
                return
            }
        }
        super.scrollWheel(with: event)
        repositionActiveCellEditorIfNeeded()
    }

    public override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let snapshots = computeTableLayouts()

        let nextHoveredTable = snapshots.first(where: { $0.outerRect.insetBy(dx: -2, dy: -2).contains(pt) })?.tableIndex
        var needsRedraw = false
        if hoveredTableIndex != nextHoveredTable {
            hoveredTableIndex = nextHoveredTable
            needsRedraw = true
        }

        if let toolbarHit = hitTestTableToolbar(at: pt, snapshots: snapshots) {
            let nextBtn = (toolbarHit.snapshot.tableIndex, toolbarHit.action)
            if hoveredToolbarButton?.tableIndex != nextBtn.0 || hoveredToolbarButton?.action != nextBtn.1 {
                hoveredToolbarButton = nextBtn
                needsRedraw = true
            }
            if hoveredTableDivider != nil {
                hoveredTableDivider = nil
                needsRedraw = true
            }
            if hoveredScrollbarTableIndex != nil {
                hoveredScrollbarTableIndex = nil
                needsRedraw = true
            }
            NSCursor.pointingHand.set()
            if needsRedraw { needsDisplay = true }
            return
        } else if hoveredToolbarButton != nil {
            hoveredToolbarButton = nil
            needsRedraw = true
        }

        if let scrollSnap = snapshots.first(where: { snap in
            guard let track = snap.scrollbarTrackRect else { return false }
            return track.insetBy(dx: -2, dy: -2).contains(pt)
        }) {
            if hoveredScrollbarTableIndex != scrollSnap.tableIndex {
                hoveredScrollbarTableIndex = scrollSnap.tableIndex
                needsRedraw = true
            }
            if hoveredTableDivider != nil {
                hoveredTableDivider = nil
                needsRedraw = true
            }
            NSCursor.pointingHand.set()
            if needsRedraw { needsDisplay = true }
            return
        } else if hoveredScrollbarTableIndex != nil {
            hoveredScrollbarTableIndex = nil
            needsRedraw = true
        }

        if let hit = hitTestTableDivider(at: pt, snapshots: snapshots) {
            let nextDiv = (hit.snapshot.tableIndex, hit.dividerIndex)
            if hoveredTableDivider?.tableIndex != nextDiv.0 || hoveredTableDivider?.dividerIndex != nextDiv.1 {
                hoveredTableDivider = nextDiv
                needsRedraw = true
            }
            NSCursor.resizeLeftRight.set()
            if needsRedraw { needsDisplay = true }
            return
        } else if hoveredTableDivider != nil {
            hoveredTableDivider = nil
            needsRedraw = true
        }

        if needsRedraw {
            needsDisplay = true
        }

        if hitTestChecklistPrefix(at: pt) != nil {
            NSCursor.pointingHand.set()
        } else if hitTestTableCell(at: pt, snapshots: snapshots) != nil {
            NSCursor.iBeam.set()
        } else {
            NSCursor.iBeam.set()
            super.mouseMoved(with: event)
        }
    }

    public override func mouseExited(with event: NSEvent) {
        var needsRedraw = false
        if hoveredTableDivider != nil && activeTableResizeDrag == nil {
            hoveredTableDivider = nil
            needsRedraw = true
        }
        if hoveredScrollbarTableIndex != nil && activeTableScrollbarDrag == nil {
            hoveredScrollbarTableIndex = nil
            needsRedraw = true
        }
        if hoveredToolbarButton != nil {
            hoveredToolbarButton = nil
            needsRedraw = true
        }
        if hoveredTableIndex != nil && activeTableResizeDrag == nil && activeTableScrollbarDrag == nil {
            hoveredTableIndex = nil
            needsRedraw = true
        }
        if needsRedraw {
            needsDisplay = true
        }
        super.mouseExited(with: event)
    }

    public override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    public override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            rightMouseDown(with: event)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        let snapshots = computeTableLayouts()

        // 1. Floating table micro-toolbar ([+ Row] [+ Col] [⋯])
        if let toolbarHit = hitTestTableToolbar(at: point, snapshots: snapshots) {
            handleTableToolbarAction(
                toolbarHit.action,
                tableIndex: toolbarHit.snapshot.tableIndex,
                buttonRect: toolbarHit.buttonRect
            )
            return
        }

        // 2. Horizontal table scrollbar (thumb drag or track jump)
        if let scrollSnap = snapshots.first(where: { snap in
            guard let track = snap.scrollbarTrackRect else { return false }
            return track.insetBy(dx: -2, dy: -2).contains(point)
        }), let track = scrollSnap.scrollbarTrackRect, let thumb = scrollSnap.scrollbarThumbRect {
            let travelWidth = max(1.0, track.width - thumb.width)
            if thumb.insetBy(dx: -2, dy: -3).contains(point) {
                activeTableScrollbarDrag = (
                    tableIndex: scrollSnap.tableIndex,
                    startMouseX: point.x,
                    initialScrollOffset: scrollSnap.clampedScrollOffset,
                    maxScrollOffset: scrollSnap.maxScrollOffset,
                    trackTravelWidth: travelWidth
                )
            } else {
                let targetThumbX = min(max(point.x - (thumb.width / 2.0), track.minX), track.maxX - thumb.width)
                let fraction = (targetThumbX - track.minX) / travelWidth
                let newOffset = min(max(fraction * scrollSnap.maxScrollOffset, 0), scrollSnap.maxScrollOffset)
                tableScrollOffsets[scrollSnap.tableIndex] = newOffset
                repositionActiveCellEditorIfNeeded()
                activeTableScrollbarDrag = (
                    tableIndex: scrollSnap.tableIndex,
                    startMouseX: point.x,
                    initialScrollOffset: newOffset,
                    maxScrollOffset: scrollSnap.maxScrollOffset,
                    trackTravelWidth: travelWidth
                )
            }
            SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
            needsDisplay = true
            return
        }

        // 3. Column divider resize handle
        if let hit = hitTestTableDivider(at: point, snapshots: snapshots) {
            let tIdx = hit.snapshot.tableIndex
            if event.clickCount == 2 {
                customTableColumnWidths.removeValue(forKey: tIdx)
                customTableColumnRatios.removeValue(forKey: tIdx)
                let savedRanges = selectedRanges
                restyleMarkdown(selectedRange: effectiveMarkdownSelectedRange)
                if selectedRanges != savedRanges {
                    selectedRanges = savedRanges
                }
                repositionActiveCellEditorIfNeeded()
                SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                needsDisplay = true
                return
            }
            activeTableResizeDrag = (
                tableIndex: tIdx,
                dividerIndex: hit.dividerIndex,
                startMouseX: point.x,
                initialWidths: hit.snapshot.colWidths
            )
            SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
            NSCursor.resizeLeftRight.set()
            needsDisplay = true
            return
        }

        // 4. In-cell click -> mount lightweight NSTextField overlay inside that cell
        if let cellHit = hitTestTableCell(at: point, snapshots: snapshots) {
            beginEditingCell(
                tableIndex: cellHit.snapshot.tableIndex,
                rowIndex: cellHit.row.rowIndex,
                colIndex: cellHit.colIndex
            )
            return
        }

        // Clicking outside any table closes and commits any open cell editor
        if activeCellSession != nil {
            commitActiveCellIfNeeded(closeEditor: true, restoreFocus: false)
        }

        if let layoutManager = self.layoutManager, let textContainer = self.textContainer {
            let usedRect = layoutManager.usedRect(for: textContainer)
            let maxY = usedRect.maxY + textContainerOrigin.y

            // Clicking on empty area below the last line of a table or code block
            if point.y > maxY {
                let parsed = QuickNotesMarkdownHelper.parseBlocks(in: self.string, selectedRange: effectiveMarkdownSelectedRange)
                let totalLen = (string as NSString).length

                let isLastLineTableOrCode: Bool
                if totalLen > 0 {
                    let lastCharRange = NSRange(location: max(0, totalLen - 1), length: 1)
                    let inTable = parsed.tables.contains { NSIntersectionRange($0.fullRange, lastCharRange).length > 0 || ($0.fullRange.location + $0.fullRange.length >= totalLen) }
                    let inCode = parsed.codeBlocks.contains { NSIntersectionRange($0.fullRange, lastCharRange).length > 0 || ($0.fullRange.location + $0.fullRange.length >= totalLen) }
                    isLastLineTableOrCode = inTable || inCode
                } else {
                    isLastLineTableOrCode = false
                }

                if isLastLineTableOrCode {
                    if !string.hasSuffix("\n") {
                        if shouldChangeText(in: NSRange(location: totalLen, length: 0), replacementString: "\n") {
                            replaceCharacters(in: NSRange(location: totalLen, length: 0), with: "\n")
                            didChangeText()
                        }
                    }
                    let newTotal = (string as NSString).length
                    setSelectedRange(NSRange(location: newTotal, length: 0))
                    self.window?.makeFirstResponder(self)
                    restyleMarkdown(selectedRange: selectedRange())
                    needsDisplay = true
                    return
                }
            }

            if let checklistHit = hitTestChecklistPrefix(at: point) {
                if shouldChangeText(in: checklistHit.replacementRange, replacementString: checklistHit.toggledString) {
                    replaceCharacters(in: checklistHit.replacementRange, with: checklistHit.toggledString)
                    didChangeText()
                    needsDisplay = true
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                    return
                }
            }
        }

        super.mouseDown(with: event)
    }

    public override func mouseDragged(with event: NSEvent) {
        if let scrollDrag = activeTableScrollbarDrag {
            let pt = convert(event.locationInWindow, from: nil)
            let deltaX = pt.x - scrollDrag.startMouseX
            let deltaOffset = (deltaX / max(1.0, scrollDrag.trackTravelWidth)) * scrollDrag.maxScrollOffset
            let nextOffset = min(max(scrollDrag.initialScrollOffset + deltaOffset, 0), scrollDrag.maxScrollOffset)
            tableScrollOffsets[scrollDrag.tableIndex] = nextOffset
            repositionActiveCellEditorIfNeeded()
            needsDisplay = true
            return
        }
        if let drag = activeTableResizeDrag {
            let pt = convert(event.locationInWindow, from: nil)
            let deltaX = pt.x - drag.startMouseX
            var updated = drag.initialWidths
            let leftIdx = drag.dividerIndex - 1
            if updated.indices.contains(leftIdx) {
                updated[leftIdx] = max(52.0, drag.initialWidths[leftIdx] + deltaX)
                customTableColumnWidths[drag.tableIndex] = updated
                customTableColumnRatios.removeValue(forKey: drag.tableIndex)
                let savedRanges = selectedRanges
                restyleMarkdown(selectedRange: effectiveMarkdownSelectedRange)
                if selectedRanges != savedRanges {
                    selectedRanges = savedRanges
                }
                repositionActiveCellEditorIfNeeded()
            }
            NSCursor.resizeLeftRight.set()
            needsDisplay = true
            return
        }
        super.mouseDragged(with: event)
    }

    public override func mouseUp(with event: NSEvent) {
        if activeTableScrollbarDrag != nil {
            activeTableScrollbarDrag = nil
            needsDisplay = true
            return
        }
        if activeTableResizeDrag != nil {
            activeTableResizeDrag = nil
            SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
            needsDisplay = true
            return
        }
        super.mouseUp(with: event)
    }

    public override func rightMouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let snapshots = computeTableLayouts()

        if let cellHit = hitTestTableCell(at: point, snapshots: snapshots) {
            let screenPoint = window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
            showTableContextMenu(
                tableIndex: cellHit.snapshot.tableIndex,
                rowIndex: cellHit.row.rowIndex,
                colIndex: cellHit.colIndex,
                at: screenPoint
            )
            return
        }

        if let tableSnap = snapshots.first(where: { $0.outerRect.contains(point) }) {
            let screenPoint = window?.convertPoint(toScreen: event.locationInWindow) ?? NSEvent.mouseLocation
            let fallbackRow = tableSnap.rows.last(where: { !$0.isSeparator })?.rowIndex ?? 0
            showTableContextMenu(
                tableIndex: tableSnap.tableIndex,
                rowIndex: fallbackRow,
                colIndex: 0,
                at: screenPoint
            )
            return
        }

        let screenPoint = event.window?.convertPoint(toScreen: event.locationInWindow)
            ?? window?.convertPoint(toScreen: event.locationInWindow)
            ?? NSEvent.mouseLocation
        let entries = buildEditorContextMenuEntries()
        guard !entries.isEmpty else { return }
        PurahContextMenuController.shared.show(
            entries: entries,
            at: screenPoint,
            store: workspaceStore,
            colorScheme: isDarkSurface ? .dark : .light,
            ownerView: self
        )
    }

    public override func menu(for event: NSEvent) -> NSMenu? {
        nil
    }

    internal func buildEditorContextMenuEntries() -> [PurahDropdownEntry] {
        var entries: [PurahDropdownEntry] = []
        let nsText = string as NSString
        let sel = selectedRange()
        let hasSelection = sel.location != NSNotFound
            && sel.length > 0
            && sel.location + sel.length <= nsText.length

        if let store = workspaceStore {
            let rawHandoffText = hasSelection ? nsText.substring(with: sel) : string
            let trimmed = rawHandoffText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty,
               let payload = PurahHandoffPayload.text(rawHandoffText, sourcePluginId: "notes").validated(),
               let sendTo = PurahHandoffRouter.sendToSubmenuEntry(for: payload, store: store) {
                entries.append(sendTo)
                entries.append(.separator("notes-handoff-sep"))
            }
        }

        if isEditable {
            entries.append(.item(PurahDropdownItem(
                id: "notes-cut",
                title: "contextMenu.notes.cut".localized,
                systemImage: "scissors",
                isDisabled: !hasSelection,
                showsCheckmark: false,
                action: { [weak self] in self?.cut(nil) }
            )))
        }

        entries.append(.item(PurahDropdownItem(
            id: "notes-copy",
            title: "contextMenu.terminal.copy".localized,
            systemImage: "doc.on.doc",
            isDisabled: !hasSelection,
            showsCheckmark: false,
            action: { [weak self] in self?.copy(nil) }
        )))

        if isEditable {
            entries.append(.item(PurahDropdownItem(
                id: "notes-paste",
                title: "contextMenu.terminal.paste".localized,
                systemImage: "doc.on.clipboard",
                showsCheckmark: false,
                action: { [weak self] in self?.paste(nil) }
            )))
        }

        entries.append(.separator("notes-select-sep"))
        entries.append(.item(PurahDropdownItem(
            id: "notes-select-all",
            title: "contextMenu.terminal.selectAll".localized,
            systemImage: "selection.pin.in.out",
            isDisabled: string.isEmpty,
            showsCheckmark: false,
            action: { [weak self] in self?.selectAll(nil) }
        )))

        return entries
    }

    // MARK: - In-Cell Editing, Micro-Toolbar & Context Menu Mutations

    private func applyTableMarkdownMutation(range: NSRange, replacement: String) {
        if shouldChangeText(in: range, replacementString: replacement) {
            replaceCharacters(in: range, with: replacement)
            didChangeText()
        }
        restyleMarkdown(selectedRange: effectiveMarkdownSelectedRange)
        needsDisplay = true
    }

    private func preserveTrailingNewline(for range: NSRange) -> Bool {
        let nsString = string as NSString
        guard range.location != NSNotFound, range.location + range.length <= nsString.length else { return false }
        return nsString.substring(with: range).hasSuffix("\n")
    }

    private func moveSelectionOutsideTable(_ table: TableBlock) {
        let nsLen = (string as NSString).length
        let tableEnd = table.fullRange.location + table.fullRange.length
        let sel = selectedRange()
        let isInside = sel.location >= table.fullRange.location && sel.location <= tableEnd
        guard isInside else { return }

        if tableEnd < nsLen {
            let afterLoc = min(nsLen, tableEnd + 1)
            setSelectedRange(NSRange(location: afterLoc, length: 0))
        } else if table.fullRange.location > 0 {
            setSelectedRange(NSRange(location: max(0, table.fullRange.location - 1), length: 0))
        }
    }

    public func beginEditingCell(tableIndex: Int, rowIndex: Int, colIndex: Int) {
        if let existing = activeCellSession {
            if existing.tableIndex == tableIndex && existing.rowIndex == rowIndex && existing.colIndex == colIndex {
                if let field = cellEditorField {
                    window?.makeFirstResponder(field)
                }
                return
            }
            commitActiveCellIfNeeded(closeEditor: false, restoreFocus: false)
        }

        let parsed = QuickNotesMarkdownHelper.parseBlocks(in: self.string, selectedRange: nil)
        guard parsed.tables.indices.contains(tableIndex) else { return }
        let table = parsed.tables[tableIndex]
        guard table.rowRanges.indices.contains(rowIndex),
              !table.separatorRowIndices.contains(rowIndex),
              colIndex >= 0, colIndex < table.columnCount else {
            return
        }

        let cellValue: String = {
            guard rowIndex < table.rowsCells.count, colIndex < table.rowsCells[rowIndex].count else { return "" }
            return table.rowsCells[rowIndex][colIndex]
        }()

        // Keep selection outside the table and style in grid mode so raw pipe syntax stays hidden
        moveSelectionOutsideTable(table)
        activeCellSession = ActiveTableCellSession(
            tableIndex: tableIndex,
            rowIndex: rowIndex,
            colIndex: colIndex,
            initialValue: cellValue
        )

        restyleMarkdown(selectedRange: nil)
        if let layoutManager = self.layoutManager, let textContainer = self.textContainer {
            layoutManager.ensureLayout(for: textContainer)
        }

        scrollCellIntoViewHorizontally(tableIndex: tableIndex, colIndex: colIndex)

        guard let fieldRect = cellEditorFrame(tableIndex: tableIndex, rowIndex: rowIndex, colIndex: colIndex) else {
            activeCellSession = nil
            return
        }

        let firstSep = table.separatorRowIndices.min()
        let isHeader = (firstSep != nil && rowIndex < firstSep!) || (firstSep == nil && rowIndex == 0 && table.rowRanges.count > 1)
        let alignment = colIndex < table.columnAlignments.count ? table.columnAlignments[colIndex] : .left

        let field = cellEditorField ?? NSTextField(frame: fieldRect)
        field.frame = fieldRect
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        let isMultiLine = fieldRect.height > 26.0
        field.usesSingleLineMode = !isMultiLine
        field.cell?.wraps = isMultiLine
        field.cell?.isScrollable = !isMultiLine
        field.font = editorTypography.tableCellFont(isHeader: isHeader)
        field.textColor = isHeader ? accentColor : editorInk.primary
        switch alignment {
        case .left: field.alignment = .left
        case .center: field.alignment = .center
        case .right: field.alignment = .right
        }
        field.stringValue = cellValue
        field.delegate = self

        if field.superview !== self {
            addSubview(field)
        }
        field.isHidden = false
        cellEditorField = field

        isTransitioningCellEditor = true
        window?.makeFirstResponder(field)
        if let fieldEditor = field.currentEditor() as? NSTextView {
            fieldEditor.insertionPointColor = accentColor
            fieldEditor.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
        }
        isTransitioningCellEditor = false
        needsDisplay = true
    }

    private func scrollCellIntoViewHorizontally(tableIndex: Int, colIndex: Int) {
        let snapshots = computeTableLayouts()
        guard let snap = snapshots.first(where: { $0.tableIndex == tableIndex }),
              snap.maxScrollOffset > 0.5,
              snap.colXOrigins.indices.contains(colIndex),
              snap.colWidths.indices.contains(colIndex) else {
            return
        }
        let unshiftedMinX = snap.colXOrigins[colIndex] + snap.clampedScrollOffset
        let unshiftedMaxX = unshiftedMinX + snap.colWidths[colIndex]
        let visibleMinX = snap.rowsClipRect.minX + snap.clampedScrollOffset
        let visibleMaxX = snap.rowsClipRect.maxX + snap.clampedScrollOffset

        var nextOffset = snap.clampedScrollOffset
        if unshiftedMinX < visibleMinX {
            nextOffset = max(0, unshiftedMinX - snap.rowsClipRect.minX)
        } else if unshiftedMaxX > visibleMaxX {
            nextOffset = min(snap.maxScrollOffset, unshiftedMaxX - snap.rowsClipRect.maxX)
        }
        tableScrollOffsets[tableIndex] = nextOffset
    }

    private func cellEditorFrame(tableIndex: Int, rowIndex: Int, colIndex: Int) -> NSRect? {
        let snapshots = computeTableLayouts()
        guard let snap = snapshots.first(where: { $0.tableIndex == tableIndex }),
              let rowGeom = snap.rows.first(where: { $0.rowIndex == rowIndex }),
              snap.colXOrigins.indices.contains(colIndex),
              snap.colWidths.indices.contains(colIndex) else {
            return nil
        }
        let rawCellRect = NSRect(
            x: snap.colXOrigins[colIndex],
            y: rowGeom.y,
            width: snap.colWidths[colIndex],
            height: rowGeom.height
        )
        let clipped = rawCellRect.intersection(snap.rowsClipRect)
        guard !clipped.isNull, clipped.width > 8, clipped.height > 8 else { return nil }
        let fieldH = max(16.0, clipped.height - 6.0)
        return NSRect(
            x: clipped.minX + 5.0,
            y: clipped.minY + max(2.0, (clipped.height - fieldH) / 2.0),
            width: max(12.0, clipped.width - 10.0),
            height: fieldH
        )
    }

    private func repositionActiveCellEditorIfNeeded() {
        guard let session = activeCellSession, let field = cellEditorField else { return }
        if let frame = cellEditorFrame(tableIndex: session.tableIndex, rowIndex: session.rowIndex, colIndex: session.colIndex) {
            field.frame = frame
            let isMultiLine = frame.height > 26.0
            field.usesSingleLineMode = !isMultiLine
            field.cell?.wraps = isMultiLine
            field.cell?.isScrollable = !isMultiLine
            field.isHidden = false
        } else {
            field.isHidden = true
        }
    }

    public func commitActiveCellIfNeeded(closeEditor: Bool, restoreFocus: Bool) {
        guard let session = activeCellSession else { return }
        let editedValue = cellEditorField?.stringValue ?? session.initialValue

        if editedValue != session.initialValue {
            let parsed = QuickNotesMarkdownHelper.parseBlocks(in: self.string, selectedRange: nil)
            if parsed.tables.indices.contains(session.tableIndex) {
                let table = parsed.tables[session.tableIndex]
                let preserveNL = preserveTrailingNewline(for: table.fullRange)
                let updated = QuickNotesMarkdownHelper.updatingTableCell(
                    in: table,
                    rowIndex: session.rowIndex,
                    colIndex: session.colIndex,
                    newValue: editedValue,
                    preserveTrailingNewline: preserveNL
                )
                applyTableMarkdownMutation(range: table.fullRange, replacement: updated)
            }
        }

        if closeEditor {
            isTransitioningCellEditor = true
            activeCellSession = nil
            cellEditorField?.isHidden = true
            cellEditorField?.removeFromSuperview()
            if restoreFocus {
                let parsed = QuickNotesMarkdownHelper.parseBlocks(in: self.string, selectedRange: nil)
                if parsed.tables.indices.contains(session.tableIndex) {
                    moveSelectionOutsideTable(parsed.tables[session.tableIndex])
                }
                window?.makeFirstResponder(self)
                restyleMarkdown(selectedRange: effectiveMarkdownSelectedRange)
            }
            isTransitioningCellEditor = false
            needsDisplay = true
        }
    }

    internal func cancelAndCloseCellEditorIfExternalChange() {
        guard activeCellSession != nil else { return }
        isTransitioningCellEditor = true
        activeCellSession = nil
        cellEditorField?.isHidden = true
        cellEditorField?.removeFromSuperview()
        isTransitioningCellEditor = false
    }

    private func handleTableToolbarAction(_ action: TableToolbarAction, tableIndex: Int, buttonRect: NSRect) {
        let currentActiveRow = (activeCellSession?.tableIndex == tableIndex) ? activeCellSession?.rowIndex : nil
        let currentActiveCol = (activeCellSession?.tableIndex == tableIndex) ? activeCellSession?.colIndex : nil
        commitActiveCellIfNeeded(closeEditor: true, restoreFocus: false)

        let parsed = QuickNotesMarkdownHelper.parseBlocks(in: self.string, selectedRange: nil)
        guard parsed.tables.indices.contains(tableIndex) else { return }
        let table = parsed.tables[tableIndex]

        switch action {
        case .addRow:
            let anchorRow = currentActiveRow ?? max(0, table.rowRanges.count - 1)
            let result = QuickNotesMarkdownHelper.insertingTableRow(
                in: table,
                atDataRowIndexOrRawRow: anchorRow,
                placement: .below,
                preserveTrailingNewline: preserveTrailingNewline(for: table.fullRange)
            )
            applyTableMarkdownMutation(range: table.fullRange, replacement: result.markdown)
            SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
            beginEditingCell(tableIndex: tableIndex, rowIndex: result.targetRawRowIndex, colIndex: 0)

        case .addColumn:
            let anchorCol = currentActiveCol ?? max(0, table.columnCount - 1)
            let result = QuickNotesMarkdownHelper.insertingTableColumn(
                in: table,
                colIndex: anchorCol,
                placement: .right,
                defaultHeaderPrefix: "notes.table.newColumnHeader".localized,
                preserveTrailingNewline: preserveTrailingNewline(for: table.fullRange)
            )
            customTableColumnWidths.removeValue(forKey: tableIndex)
            customTableColumnRatios.removeValue(forKey: tableIndex)
            applyTableMarkdownMutation(range: table.fullRange, replacement: result.markdown)
            SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
            beginEditingCell(tableIndex: tableIndex, rowIndex: 0, colIndex: result.targetColIndex)

        case .menu:
            let anchorRow = currentActiveRow ?? (table.rowRanges.indices.last(where: { !table.separatorRowIndices.contains($0) }) ?? 0)
            let anchorCol = currentActiveCol ?? 0
            let windowPt = convert(NSPoint(x: buttonRect.minX, y: buttonRect.maxY + 2), to: nil)
            let screenPt = window?.convertPoint(toScreen: windowPt) ?? NSEvent.mouseLocation
            showTableContextMenu(tableIndex: tableIndex, rowIndex: anchorRow, colIndex: anchorCol, at: screenPt)
        }
    }

    private func showTableContextMenu(tableIndex: Int, rowIndex: Int, colIndex: Int, at screenPoint: NSPoint) {
        commitActiveCellIfNeeded(closeEditor: false, restoreFocus: false)

        let parsed = QuickNotesMarkdownHelper.parseBlocks(in: self.string, selectedRange: nil)
        guard parsed.tables.indices.contains(tableIndex) else { return }
        let table = parsed.tables[tableIndex]
        let firstSep = table.separatorRowIndices.min()
        let isHeaderRow = (firstSep != nil && rowIndex < firstSep!) || (firstSep == nil && rowIndex == 0 && table.rowRanges.count > 1)
        let dataRowCount = table.rowRanges.indices.filter { idx in
            guard !table.separatorRowIndices.contains(idx) else { return false }
            let isH = (firstSep != nil && idx < firstSep!) || (firstSep == nil && idx == 0 && table.rowRanges.count > 1)
            return !isH
        }.count
        let clampedCol = min(max(colIndex, 0), max(0, table.columnCount - 1))
        let currentAlignment = clampedCol < table.columnAlignments.count ? table.columnAlignments[clampedCol] : .left

        let entries: [PurahDropdownEntry] = [
            .item(PurahDropdownItem(
                id: "table-insert-row-above",
                title: "notes.table.insertRowAbove".localized,
                systemImage: "arrow.up.to.line",
                isDisabled: isHeaderRow,
                showsCheckmark: false,
                action: { [weak self] in
                    self?.performRowInsert(tableIndex: tableIndex, rowIndex: rowIndex, placement: .above)
                }
            )),
            .item(PurahDropdownItem(
                id: "table-insert-row-below",
                title: "notes.table.insertRowBelow".localized,
                systemImage: "arrow.down.to.line",
                showsCheckmark: false,
                action: { [weak self] in
                    self?.performRowInsert(tableIndex: tableIndex, rowIndex: rowIndex, placement: .below)
                }
            )),
            .item(PurahDropdownItem(
                id: "table-insert-col-left",
                title: "notes.table.insertColumnLeft".localized,
                systemImage: "arrow.left.to.line",
                showsCheckmark: false,
                action: { [weak self] in
                    self?.performColumnInsert(tableIndex: tableIndex, colIndex: clampedCol, placement: .left)
                }
            )),
            .item(PurahDropdownItem(
                id: "table-insert-col-right",
                title: "notes.table.insertColumnRight".localized,
                systemImage: "arrow.right.to.line",
                showsCheckmark: false,
                action: { [weak self] in
                    self?.performColumnInsert(tableIndex: tableIndex, colIndex: clampedCol, placement: .right)
                }
            )),
            .separator("table-align"),
            .item(PurahDropdownItem(
                id: "table-align-left",
                title: "notes.table.alignLeft".localized,
                systemImage: "text.alignleft",
                isSelected: currentAlignment == .left,
                showsCheckmark: true,
                action: { [weak self] in
                    self?.performColumnAlignment(tableIndex: tableIndex, colIndex: clampedCol, alignment: .left)
                }
            )),
            .item(PurahDropdownItem(
                id: "table-align-center",
                title: "notes.table.alignCenter".localized,
                systemImage: "text.aligncenter",
                isSelected: currentAlignment == .center,
                showsCheckmark: true,
                action: { [weak self] in
                    self?.performColumnAlignment(tableIndex: tableIndex, colIndex: clampedCol, alignment: .center)
                }
            )),
            .item(PurahDropdownItem(
                id: "table-align-right",
                title: "notes.table.alignRight".localized,
                systemImage: "text.alignright",
                isSelected: currentAlignment == .right,
                showsCheckmark: true,
                action: { [weak self] in
                    self?.performColumnAlignment(tableIndex: tableIndex, colIndex: clampedCol, alignment: .right)
                }
            )),
            .separator("table-delete"),
            .item(PurahDropdownItem(
                id: "table-delete-row",
                title: "notes.table.deleteRow".localized,
                systemImage: "trash",
                isDisabled: isHeaderRow || dataRowCount <= 1,
                isDestructive: true,
                showsCheckmark: false,
                action: { [weak self] in
                    self?.performRowDelete(tableIndex: tableIndex, rowIndex: rowIndex)
                }
            )),
            .item(PurahDropdownItem(
                id: "table-delete-col",
                title: "notes.table.deleteColumn".localized,
                systemImage: "trash",
                isDisabled: table.columnCount <= 1,
                isDestructive: true,
                showsCheckmark: false,
                action: { [weak self] in
                    self?.performColumnDelete(tableIndex: tableIndex, colIndex: clampedCol)
                }
            ))
        ]

        PurahContextMenuController.shared.show(
            entries: entries,
            at: screenPoint,
            store: workspaceStore,
            colorScheme: isDarkSurface ? .dark : .light,
            ownerView: self
        )
    }

    private func performRowInsert(tableIndex: Int, rowIndex: Int, placement: RowInsertPlacement) {
        commitActiveCellIfNeeded(closeEditor: true, restoreFocus: false)
        let parsed = QuickNotesMarkdownHelper.parseBlocks(in: self.string, selectedRange: nil)
        guard parsed.tables.indices.contains(tableIndex) else { return }
        let table = parsed.tables[tableIndex]
        let result = QuickNotesMarkdownHelper.insertingTableRow(
            in: table,
            atDataRowIndexOrRawRow: rowIndex,
            placement: placement,
            preserveTrailingNewline: preserveTrailingNewline(for: table.fullRange)
        )
        applyTableMarkdownMutation(range: table.fullRange, replacement: result.markdown)
        SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
        beginEditingCell(tableIndex: tableIndex, rowIndex: result.targetRawRowIndex, colIndex: 0)
    }

    private func performRowDelete(tableIndex: Int, rowIndex: Int) {
        commitActiveCellIfNeeded(closeEditor: true, restoreFocus: false)
        let parsed = QuickNotesMarkdownHelper.parseBlocks(in: self.string, selectedRange: nil)
        guard parsed.tables.indices.contains(tableIndex) else { return }
        let table = parsed.tables[tableIndex]
        guard let updated = QuickNotesMarkdownHelper.deletingTableRow(
            in: table,
            rawRowIndex: rowIndex,
            preserveTrailingNewline: preserveTrailingNewline(for: table.fullRange)
        ) else { return }
        applyTableMarkdownMutation(range: table.fullRange, replacement: updated)
        SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
    }

    private func performColumnInsert(tableIndex: Int, colIndex: Int, placement: ColumnInsertPlacement) {
        commitActiveCellIfNeeded(closeEditor: true, restoreFocus: false)
        let parsed = QuickNotesMarkdownHelper.parseBlocks(in: self.string, selectedRange: nil)
        guard parsed.tables.indices.contains(tableIndex) else { return }
        let table = parsed.tables[tableIndex]
        let result = QuickNotesMarkdownHelper.insertingTableColumn(
            in: table,
            colIndex: colIndex,
            placement: placement,
            defaultHeaderPrefix: "notes.table.newColumnHeader".localized,
            preserveTrailingNewline: preserveTrailingNewline(for: table.fullRange)
        )
        customTableColumnWidths.removeValue(forKey: tableIndex)
        customTableColumnRatios.removeValue(forKey: tableIndex)
        applyTableMarkdownMutation(range: table.fullRange, replacement: result.markdown)
        SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
        beginEditingCell(tableIndex: tableIndex, rowIndex: 0, colIndex: result.targetColIndex)
    }

    private func performColumnDelete(tableIndex: Int, colIndex: Int) {
        commitActiveCellIfNeeded(closeEditor: true, restoreFocus: false)
        let parsed = QuickNotesMarkdownHelper.parseBlocks(in: self.string, selectedRange: nil)
        guard parsed.tables.indices.contains(tableIndex) else { return }
        let table = parsed.tables[tableIndex]
        guard let updated = QuickNotesMarkdownHelper.deletingTableColumn(
            in: table,
            colIndex: colIndex,
            preserveTrailingNewline: preserveTrailingNewline(for: table.fullRange)
        ) else { return }
        customTableColumnWidths.removeValue(forKey: tableIndex)
        customTableColumnRatios.removeValue(forKey: tableIndex)
        applyTableMarkdownMutation(range: table.fullRange, replacement: updated)
        SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
    }

    private func performColumnAlignment(tableIndex: Int, colIndex: Int, alignment: TableColumnAlignment) {
        commitActiveCellIfNeeded(closeEditor: true, restoreFocus: false)
        let parsed = QuickNotesMarkdownHelper.parseBlocks(in: self.string, selectedRange: nil)
        guard parsed.tables.indices.contains(tableIndex) else { return }
        let table = parsed.tables[tableIndex]
        let updated = QuickNotesMarkdownHelper.settingTableColumnAlignment(
            in: table,
            colIndex: colIndex,
            alignment: alignment,
            preserveTrailingNewline: preserveTrailingNewline(for: table.fullRange)
        )
        applyTableMarkdownMutation(range: table.fullRange, replacement: updated)
        SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
    }

    private func previousSiblingLine(in nsString: NSString, beforeLineAt lineStart: Int, indentLevel: Int) -> String? {
        var cursor = lineStart
        while cursor > 0 {
            let prevLineRange = nsString.lineRange(for: NSRange(location: cursor - 1, length: 0))
            let rawLine = nsString.substring(with: prevLineRange)
            let nl = rawLine.hasSuffix("\r\n") ? 2 : (rawLine.hasSuffix("\n") ? 1 : 0)
            let content = String(rawLine.dropLast(nl))
            if content.trimmingCharacters(in: .whitespaces).isEmpty {
                return nil
            }
            let level = QuickNotesMarkdownHelper.leadingIndentation(of: content).indentLevel
            if level > indentLevel {
                cursor = prevLineRange.location
                continue
            } else if level < indentLevel {
                return nil
            } else {
                return content
            }
        }
        return nil
    }

    public override func insertNewline(_ sender: Any?) {
        guard selectedRange().length == 0, !hasMarkedText() else {
            super.insertNewline(sender)
            return
        }

        let cursorLocation = selectedRange().location
        let nsString = string as NSString
        let lineRange = nsString.lineRange(for: NSRange(location: cursorLocation, length: 0))
        let fullLine = nsString.substring(with: lineRange)

        let newlineLen = fullLine.hasSuffix("\r\n") ? 2 : (fullLine.hasSuffix("\n") ? 1 : 0)
        let lineContent = String(fullLine.dropLast(newlineLen))

        // 1. Check structural blocks (table exit / fenced code blocks)
        let isFocused = (self.window != nil) ? (self.window?.firstResponder === self) : true
        let parsed = QuickNotesMarkdownHelper.parseBlocks(in: string, selectedRange: isFocused ? selectedRange() : nil)
        if let table = parsed.tables.first(where: { $0.isActive && (NSIntersectionRange($0.fullRange, lineRange).length > 0 || (cursorLocation >= $0.fullRange.location && cursorLocation <= $0.fullRange.location + $0.fullRange.length)) }) {
            if let lastRowRange = table.rowRanges.last, NSIntersectionRange(lastRowRange, lineRange).length > 0 {
                if newlineLen > 0 {
                    setSelectedRange(NSRange(location: lineRange.location + lineRange.length, length: 0))
                    restyleMarkdown(selectedRange: selectedRange())
                    needsDisplay = true
                    return
                } else {
                    insertText("\n", replacementRange: selectedRange())
                    return
                }
            }
        }

        let inCodeBlock = parsed.codeBlocks.contains { block in
            cursorLocation >= block.fullRange.location && cursorLocation <= block.fullRange.location + block.fullRange.length
        }
        if inCodeBlock {
            super.insertNewline(sender)
            return
        }

        // 2. Smart list / checklist continuation, outdent on empty indented item, or exit on level-0 empty item
        let indentLevel = QuickNotesMarkdownHelper.leadingIndentation(of: lineContent).indentLevel
        let prevSibling = previousSiblingLine(in: nsString, beforeLineAt: lineRange.location, indentLevel: indentLevel)
        if let parsedList = QuickNotesMarkdownHelper.parseListLine(lineContent, previousLine: prevSibling) {
            if parsedList.isEmptyItem {
                let contentRange = NSRange(location: lineRange.location, length: lineRange.length - newlineLen)
                if parsedList.indentLevel > 0 {
                    let outdented = QuickNotesMarkdownHelper.outdentedLine(lineContent)
                    if shouldChangeText(in: contentRange, replacementString: outdented) {
                        replaceCharacters(in: contentRange, with: outdented)
                        setSelectedRange(NSRange(location: lineRange.location + (outdented as NSString).length, length: 0))
                        didChangeText()
                        return
                    }
                } else {
                    if shouldChangeText(in: contentRange, replacementString: "") {
                        replaceCharacters(in: contentRange, with: "")
                        setSelectedRange(NSRange(location: lineRange.location, length: 0))
                        didChangeText()
                        return
                    }
                }
            } else {
                let prefixEnd = lineRange.location + parsedList.leadingWhitespaceCount + parsedList.prefixUTF16Length
                if cursorLocation >= prefixEnd {
                    let continuation = "\n" + parsedList.nextContinuationPrefix()
                    insertText(continuation, replacementRange: selectedRange())
                    return
                }
            }
        }

        super.insertNewline(sender)
    }

    public override func insertTab(_ sender: Any?) {
        if !adjustListIndentation(indent: true) {
            super.insertTab(sender)
        }
    }

    public override func insertBacktab(_ sender: Any?) {
        if !adjustListIndentation(indent: false) {
            super.insertBacktab(sender)
        }
    }

    private func adjustListIndentation(indent: Bool) -> Bool {
        guard !hasMarkedText() else { return false }
        let sel = selectedRange()
        let nsString = string as NSString
        guard sel.location != NSNotFound, sel.location <= nsString.length else { return false }

        let parsedBlocks = QuickNotesMarkdownHelper.parseBlocks(in: string, selectedRange: sel)
        let inTable = parsedBlocks.tables.contains { table in
            if sel.length == 0 {
                return sel.location >= table.fullRange.location && sel.location <= table.fullRange.location + table.fullRange.length
            }
            return NSIntersectionRange(table.fullRange, sel).length > 0
        }
        let inCodeBlock = parsedBlocks.codeBlocks.contains { block in
            if sel.length == 0 {
                return sel.location >= block.fullRange.location && sel.location <= block.fullRange.location + block.fullRange.length
            }
            return NSIntersectionRange(block.fullRange, sel).length > 0
        }
        guard !inTable && !inCodeBlock else { return false }

        let effectiveSel: NSRange
        if sel.length > 0 && sel.location + sel.length <= nsString.length && nsString.character(at: sel.location + sel.length - 1) == 0x0A {
            effectiveSel = NSRange(location: sel.location, length: sel.length - 1)
        } else {
            effectiveSel = sel
        }
        let linesRange = nsString.lineRange(for: effectiveSel)

        var lineSlices: [(content: String, newline: String)] = []
        var scan = linesRange.location
        let end = linesRange.location + linesRange.length
        if linesRange.length == 0 {
            lineSlices.append(("", ""))
        } else {
            while scan < end {
                let lr = nsString.lineRange(for: NSRange(location: scan, length: 0))
                let raw = nsString.substring(with: lr)
                let nlLen = raw.hasSuffix("\r\n") ? 2 : (raw.hasSuffix("\n") ? 1 : 0)
                let content = String(raw.dropLast(nlLen))
                let newline = nlLen > 0 ? String(raw.suffix(nlLen)) : ""
                lineSlices.append((content, newline))
                scan = lr.location + lr.length
            }
        }

        let hasListLine = lineSlices.contains { QuickNotesMarkdownHelper.parseListLine($0.content) != nil }
        guard hasListLine else { return false }

        var transformedSlices: [(content: String, newline: String)] = []
        var firstLineDelta = 0
        var totalDelta = 0
        for (idx, slice) in lineSlices.enumerated() {
            let newContent = indent
                ? QuickNotesMarkdownHelper.indentedLine(slice.content)
                : QuickNotesMarkdownHelper.outdentedLine(slice.content)
            let delta = (newContent as NSString).length - (slice.content as NSString).length
            if idx == 0 {
                firstLineDelta = delta
            }
            totalDelta += delta
            transformedSlices.append((newContent, slice.newline))
        }

        let replacement = transformedSlices.map { $0.content + $0.newline }.joined()
        let original = nsString.substring(with: linesRange)
        guard replacement != original else {
            return true
        }

        let newSelection: NSRange
        if sel.length == 0 {
            let offsetInFirstLine = sel.location - linesRange.location
            let newFirstLineLen = (transformedSlices[0].content as NSString).length
            let newOffset = max(0, min(newFirstLineLen, offsetInFirstLine + firstLineDelta))
            newSelection = NSRange(location: linesRange.location + newOffset, length: 0)
        } else {
            let newLoc = max(linesRange.location, sel.location + firstLineDelta)
            let newEnd = max(newLoc, sel.location + sel.length + totalDelta)
            let maxLen = nsString.length - linesRange.length + (replacement as NSString).length
            let clampedLoc = min(newLoc, maxLen)
            let clampedEnd = min(newEnd, maxLen)
            newSelection = NSRange(location: clampedLoc, length: max(0, clampedEnd - clampedLoc))
        }

        if shouldChangeText(in: linesRange, replacementString: replacement) {
            replaceCharacters(in: linesRange, with: replacement)
            setSelectedRange(newSelection)
            didChangeText()
        }
        return true
    }

    public override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let layoutManager = self.layoutManager, let textContainer = self.textContainer else { return }
        let effectiveSelectedRange = effectiveMarkdownSelectedRange
        let parsedBlocks = QuickNotesMarkdownHelper.parseBlocks(in: self.string, selectedRange: effectiveSelectedRange)

        // Draw unified full-width rounded code card for fenced code blocks (Issue 1)
        for block in parsedBlocks.codeBlocks {
            let glyphRange = layoutManager.glyphRange(forCharacterRange: block.fullRange, actualCharacterRange: nil)
            guard glyphRange.length > 0 else { continue }
            var boundingRect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
            boundingRect.origin.x = textContainerOrigin.x + 2
            boundingRect.origin.y += textContainerOrigin.y
            boundingRect.size.width = max(100, bounds.width - (textContainerOrigin.x * 2) - 4)

            let codeBoxPath = NSBezierPath(roundedRect: boundingRect.insetBy(dx: 0, dy: -2), xRadius: 6, yRadius: 6)
            recessedSurfaceColor.setFill()
            codeBoxPath.fill()
            accentColor.withAlphaComponent(0.24).setStroke()
            codeBoxPath.lineWidth = 1.0
            codeBoxPath.stroke()
        }

        // Draw connected table frame & row highlights for all tables
        let tableSnapshots = computeTableLayouts(parsedBlocks: parsedBlocks)
        for snap in tableSnapshots {
            let outerPath = NSBezierPath(roundedRect: snap.outerRect.insetBy(dx: 0, dy: -2), xRadius: 6, yRadius: 6)
            recessedSurfaceColor.setFill()
            outerPath.fill()

            NSGraphicsContext.saveGraphicsState()
            outerPath.addClip()

            for row in snap.rows {
                let rowRect = NSRect(x: snap.outerRect.minX, y: row.y, width: snap.outerRect.width, height: row.height)
                if row.isHeader {
                    accentColor.withAlphaComponent(0.16).setFill()
                    NSBezierPath(rect: rowRect).fill()
                }
                if snap.table.activeRowIndices.contains(row.rowIndex) {
                    accentColor.withAlphaComponent(0.08).setFill()
                    NSBezierPath(rect: rowRect).fill()
                }
            }
            NSGraphicsContext.restoreGraphicsState()
        }

        // Draw neutral 4pt rounded micro-capsules for short inline code spans
        if let textStorage = self.textStorage, textStorage.length > 0 {
            let containerRect = rect.offsetBy(dx: -textContainerOrigin.x, dy: -textContainerOrigin.y)
            let visibleGlyphRange = layoutManager.glyphRange(forBoundingRect: containerRect, in: textContainer)
            let visibleCharRange = layoutManager.characterRange(forGlyphRange: visibleGlyphRange, actualGlyphRange: nil)
            let clampedCharRange = NSIntersectionRange(visibleCharRange, NSRange(location: 0, length: textStorage.length))

            if clampedCharRange.length > 0 {
                let tokens = surfaceTokens
                let fillColor = NSColor(tokens.recessedWellFill)
                let borderColor = NSColor(tokens.cardBorder)
                let nsString = textStorage.string as NSString
                let origin = textContainerOrigin
                let trimChars = CharacterSet(charactersIn: " \t\n\r")

                textStorage.enumerateAttribute(.purahInlineCodeCapsule, in: clampedCharRange, options: []) { value, attrCharRange, _ in
                    guard (value as? Bool) == true, attrCharRange.length > 0 else { return }
                    let capsuleGlyphRange = layoutManager.glyphRange(forCharacterRange: attrCharRange, actualCharacterRange: nil)
                    guard capsuleGlyphRange.length > 0 else { return }

                    layoutManager.enumerateLineFragments(forGlyphRange: capsuleGlyphRange) { _, _, tc, lineGlyphRange, _ in
                        let fragGlyphRange = NSIntersectionRange(capsuleGlyphRange, lineGlyphRange)
                        guard fragGlyphRange.length > 0 else { return }

                        let fragCharRange = layoutManager.characterRange(forGlyphRange: fragGlyphRange, actualGlyphRange: nil)
                        guard fragCharRange.length > 0 else { return }

                        var start = fragCharRange.location
                        var end = fragCharRange.location + fragCharRange.length
                        while start < end {
                            let ch = nsString.character(at: start)
                            if let scalar = UnicodeScalar(ch), trimChars.contains(scalar) {
                                start += 1
                            } else {
                                break
                            }
                        }
                        while end > start {
                            let ch = nsString.character(at: end - 1)
                            if let scalar = UnicodeScalar(ch), trimChars.contains(scalar) {
                                end -= 1
                            } else {
                                break
                            }
                        }
                        guard end > start else { return }

                        let tightCharRange = NSRange(location: start, length: end - start)
                        let tightGlyphRange = layoutManager.glyphRange(forCharacterRange: tightCharRange, actualCharacterRange: nil)
                        guard tightGlyphRange.length > 0 else { return }

                        var r = layoutManager.boundingRect(forGlyphRange: tightGlyphRange, in: tc)
                        guard r.width >= 1 else { return }
                        r.origin.x += origin.x
                        r.origin.y += origin.y
                        r = r.insetBy(dx: -2.5, dy: 0.5)

                        let path = NSBezierPath(roundedRect: r, xRadius: 4.0, yRadius: 4.0)
                        fillColor.setFill()
                        path.fill()
                        borderColor.setStroke()
                        path.lineWidth = 0.75
                        path.stroke()
                    }
                }
            }
        }
    }

    private static func contrastingCheckmarkColor(for fill: NSColor) -> NSColor {
        guard let srgb = fill.usingColorSpace(.sRGB) else { return .white }
        let luminance = 0.2126 * srgb.redComponent + 0.7152 * srgb.greenComponent + 0.0722 * srgb.blueComponent
        return luminance > 0.58 ? NSColor(srgbRed: 0.08, green: 0.08, blue: 0.10, alpha: 1.0) : .white
    }

    public override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let layoutManager = self.layoutManager, let textContainer = self.textContainer else { return }
        let effectiveSelectedRange = effectiveMarkdownSelectedRange
        let parsedBlocks = QuickNotesMarkdownHelper.parseBlocks(in: self.string, selectedRange: effectiveSelectedRange)

        // Draw crisp vector checkboxes and 3-tier unordered bullets for inactive list lines
        if let textStorage = self.textStorage, textStorage.length > 0 {
            let containerRect = dirtyRect.offsetBy(dx: -textContainerOrigin.x, dy: -textContainerOrigin.y)
            let visibleGlyphRange = layoutManager.glyphRange(forBoundingRect: containerRect, in: textContainer)
            let visibleCharRange = layoutManager.characterRange(forGlyphRange: visibleGlyphRange, actualGlyphRange: nil)
            let clampedCharRange = NSIntersectionRange(visibleCharRange, NSRange(location: 0, length: textStorage.length))

            if clampedCharRange.length > 0 {
                let origin = textContainerOrigin

                textStorage.enumerateAttribute(.purahChecklistState, in: clampedCharRange, options: []) { value, attrCharRange, _ in
                    guard let stateNumber = value as? NSNumber, attrCharRange.length > 0 else { return }
                    let isChecked = stateNumber.boolValue
                    let glyphRange = layoutManager.glyphRange(forCharacterRange: attrCharRange, actualCharacterRange: nil)
                    guard glyphRange.length > 0 else { return }

                    var prefixRect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
                    prefixRect.origin.x += origin.x
                    prefixRect.origin.y += origin.y

                    let lineFrag = layoutManager.lineFragmentUsedRect(forGlyphAt: glyphRange.location, effectiveRange: nil)
                    let centerY = lineFrag.midY + origin.y
                    let boxSize: CGFloat = 12.5
                    let boxRect = NSRect(
                        x: prefixRect.midX - (boxSize / 2.0),
                        y: centerY - (boxSize / 2.0),
                        width: boxSize,
                        height: boxSize
                    )
                    let boxPath = NSBezierPath(roundedRect: boxRect, xRadius: 3.5, yRadius: 3.5)

                    if isChecked {
                        accentColor.setFill()
                        boxPath.fill()

                        let checkPath = NSBezierPath()
                        checkPath.lineWidth = 1.6
                        checkPath.lineCapStyle = .round
                        checkPath.lineJoinStyle = .round
                        checkPath.move(to: NSPoint(x: boxRect.minX + boxSize * 0.24, y: boxRect.minY + boxSize * 0.52))
                        checkPath.line(to: NSPoint(x: boxRect.minX + boxSize * 0.44, y: boxRect.minY + boxSize * 0.72))
                        checkPath.line(to: NSPoint(x: boxRect.minX + boxSize * 0.78, y: boxRect.minY + boxSize * 0.30))
                        Self.contrastingCheckmarkColor(for: accentColor).setStroke()
                        checkPath.stroke()
                    } else {
                        editorInk.primary.withAlphaComponent(isDarkSurface ? 0.06 : 0.04).setFill()
                        boxPath.fill()
                        accentColor.withAlphaComponent(0.65).setStroke()
                        boxPath.lineWidth = 1.2
                        boxPath.stroke()
                    }
                }

                textStorage.enumerateAttribute(.purahBulletLevel, in: clampedCharRange, options: []) { value, attrCharRange, _ in
                    guard let levelNumber = value as? NSNumber, attrCharRange.length > 0 else { return }
                    let level = max(0, levelNumber.intValue)
                    let glyphRange = layoutManager.glyphRange(forCharacterRange: attrCharRange, actualCharacterRange: nil)
                    guard glyphRange.length > 0 else { return }

                    var bulletRect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
                    bulletRect.origin.x += origin.x
                    bulletRect.origin.y += origin.y

                    let lineFrag = layoutManager.lineFragmentUsedRect(forGlyphAt: glyphRange.location, effectiveRange: nil)
                    let centerX = bulletRect.midX
                    let centerY = lineFrag.midY + origin.y

                    switch level % 3 {
                    case 0:
                        let size: CGFloat = 5.0
                        let dotRect = NSRect(x: centerX - size / 2.0, y: centerY - size / 2.0, width: size, height: size)
                        accentColor.setFill()
                        NSBezierPath(ovalIn: dotRect).fill()
                    case 1:
                        let size: CGFloat = 5.0
                        let ringRect = NSRect(x: centerX - size / 2.0, y: centerY - size / 2.0, width: size, height: size)
                        let ringPath = NSBezierPath(ovalIn: ringRect)
                        ringPath.lineWidth = 1.25
                        accentColor.withAlphaComponent(0.88).setStroke()
                        ringPath.stroke()
                    default:
                        let size: CGFloat = 4.6
                        let sqRect = NSRect(x: centerX - size / 2.0, y: centerY - size / 2.0, width: size, height: size)
                        accentColor.withAlphaComponent(0.80).setFill()
                        NSBezierPath(roundedRect: sqRect, xRadius: 1.2, yRadius: 1.2).fill()
                    }
                }
            }
        }

        let isHrActive: (NSRange) -> Bool = { hrRange in
            guard let sel = effectiveSelectedRange, sel.location != NSNotFound else { return false }
            if sel.length == 0 {
                return sel.location >= hrRange.location && sel.location <= hrRange.location + hrRange.length
            } else {
                return NSIntersectionRange(hrRange, sel).length > 0
            }
        }

        // Draw horizontal rules (clean 1.0pt divider in accentColor)
        for hrRange in parsedBlocks.horizontalRules {
            if !isHrActive(hrRange) {
                let glyphRange = layoutManager.glyphRange(forCharacterRange: hrRange, actualCharacterRange: nil)
                guard glyphRange.length > 0 else { continue }
                let lineFrag = layoutManager.lineFragmentRect(forGlyphAt: glyphRange.location, effectiveRange: nil)
                let rowY = lineFrag.minY + textContainerOrigin.y
                let midY = rowY + (lineFrag.height / 2.0)
                let leftX = textContainerOrigin.x + 4
                let rightX = max(leftX + 20, bounds.width - textContainerOrigin.x - 4)

                let hrPath = NSBezierPath()
                hrPath.move(to: NSPoint(x: leftX, y: midY))
                hrPath.line(to: NSPoint(x: rightX, y: midY))
                hrPath.lineWidth = 1.0
                accentColor.withAlphaComponent(0.35).setStroke()
                hrPath.stroke()
            }
        }

        let tableSnapshots = computeTableLayouts(parsedBlocks: parsedBlocks)
        for snap in tableSnapshots {
            let tIdx = snap.tableIndex
            let table = snap.table
            let colCount = max(1, table.columnCount)
            let outerPath = NSBezierPath(roundedRect: snap.outerRect.insetBy(dx: 0, dy: -2), xRadius: 6, yRadius: 6)

            // 1. Clip & draw grid lines, cell contents, active cell highlight, and scroll edge fades inside rowsClipRect
            NSGraphicsContext.saveGraphicsState()
            outerPath.addClip()
            NSBezierPath(rect: snap.rowsClipRect).addClip()

            for row in snap.rows {
                let rIdx = row.rowIndex
                let rowY = row.y
                let rowH = row.height
                let isActiveRow = table.activeRowIndices.contains(rIdx)

                if row.isSeparator {
                    if !isActiveRow {
                        let midY = rowY + (rowH / 2.0)
                        let sepLine = NSBezierPath()
                        sepLine.move(to: NSPoint(x: snap.rowsClipRect.minX, y: midY))
                        sepLine.line(to: NSPoint(x: snap.rowsClipRect.maxX, y: midY))
                        sepLine.lineWidth = 1.5
                        accentColor.withAlphaComponent(0.65).setStroke()
                        sepLine.stroke()

                        if colCount > 1 {
                            for c in 1..<colCount where c < snap.colXOrigins.count {
                                let colX = snap.colXOrigins[c]
                                let isHighlighted = (activeTableResizeDrag?.tableIndex == tIdx && activeTableResizeDrag?.dividerIndex == c) ||
                                    (hoveredTableDivider?.tableIndex == tIdx && hoveredTableDivider?.dividerIndex == c)
                                let vLine = NSBezierPath()
                                vLine.move(to: NSPoint(x: colX, y: rowY))
                                vLine.line(to: NSPoint(x: colX, y: rowY + rowH))
                                vLine.lineWidth = isHighlighted ? 2.0 : 1.0
                                accentColor.withAlphaComponent(isHighlighted ? 0.95 : 0.28).setStroke()
                                vLine.stroke()
                            }
                        }
                    }
                } else {
                    if rIdx + 1 < table.rowRanges.count && !table.separatorRowIndices.contains(rIdx + 1) {
                        let bottomY = rowY + rowH
                        let hLine = NSBezierPath()
                        hLine.move(to: NSPoint(x: snap.rowsClipRect.minX, y: bottomY))
                        hLine.line(to: NSPoint(x: snap.rowsClipRect.maxX, y: bottomY))
                        hLine.lineWidth = 1.0
                        let lineAlpha: CGFloat = row.isHeader ? 0.50 : 0.25
                        accentColor.withAlphaComponent(lineAlpha).setStroke()
                        hLine.stroke()
                    }

                    if colCount > 1 {
                        for c in 1..<colCount where c < snap.colXOrigins.count {
                            let colX = snap.colXOrigins[c]
                            let isHighlighted = (activeTableResizeDrag?.tableIndex == tIdx && activeTableResizeDrag?.dividerIndex == c) ||
                                (hoveredTableDivider?.tableIndex == tIdx && hoveredTableDivider?.dividerIndex == c)
                            let vLine = NSBezierPath()
                            vLine.move(to: NSPoint(x: colX, y: rowY))
                            vLine.line(to: NSPoint(x: colX, y: rowY + rowH))
                            vLine.lineWidth = isHighlighted ? 2.0 : 1.0
                            accentColor.withAlphaComponent(isHighlighted ? 0.95 : 0.28).setStroke()
                            vLine.stroke()
                        }
                    }

                    if !isActiveRow && rIdx < table.rowsCells.count {
                        let cells = table.rowsCells[rIdx]
                        for cIdx in 0..<colCount where cIdx < snap.colXOrigins.count && cIdx < snap.colWidths.count {
                            let isEditingThisCell = (
                                activeCellSession?.tableIndex == tIdx &&
                                activeCellSession?.rowIndex == rIdx &&
                                activeCellSession?.colIndex == cIdx
                            )
                            let colX = snap.colXOrigins[cIdx]
                            let colW = snap.colWidths[cIdx]
                            if isEditingThisCell {
                                let activeBox = NSRect(x: colX, y: rowY, width: colW, height: rowH)
                                accentColor.withAlphaComponent(0.08).setFill()
                                NSBezierPath(rect: activeBox).fill()
                                let strokePath = NSBezierPath(rect: activeBox.insetBy(dx: 0.75, dy: 0.75))
                                strokePath.lineWidth = 1.5
                                accentColor.setStroke()
                                strokePath.stroke()
                                continue
                            }

                            // Skip cells completely outside horizontal viewport
                            if colX + colW < snap.rowsClipRect.minX || colX > snap.rowsClipRect.maxX {
                                continue
                            }

                            let cellText = cIdx < cells.count ? cells[cIdx] : ""
                            guard !cellText.isEmpty else { continue }
                            let alignment = cIdx < table.columnAlignments.count ? table.columnAlignments[cIdx] : .left
                            let attrCell = QuickNotesMarkdownHelper.attributedTableCell(
                                cellText,
                                isHeader: row.isHeader,
                                alignment: alignment,
                                accentColor: accentColor,
                                typography: editorTypography,
                                ink: editorInk
                            )

                            let availableW = max(1, colW - 12)
                            let measured = attrCell.boundingRect(
                                with: NSSize(width: availableW, height: .greatestFiniteMagnitude),
                                options: [.usesLineFragmentOrigin, .usesFontLeading]
                            )
                            let textHeight = min(max(0, rowH - 4), ceil(measured.height))
                            let textY = rowY + max(2.0, (rowH - textHeight) / 2.0)
                            let cellRect = NSRect(
                                x: colX + 6,
                                y: textY,
                                width: availableW,
                                height: max(textHeight, rowH - (textY - rowY) - 2.0)
                            )
                            attrCell.draw(with: cellRect, options: [.usesLineFragmentOrigin, .usesFontLeading])
                        }
                    }
                }
            }

            // Subtle 14pt horizontal edge fade gradients hinting offscreen columns
            if snap.maxScrollOffset > 0.5 {
                let fadeW: CGFloat = 14.0
                if snap.clampedScrollOffset > 1.0 {
                    let leftRect = NSRect(x: snap.rowsClipRect.minX, y: snap.rowsClipRect.minY, width: fadeW, height: snap.rowsClipRect.height)
                    NSGradient(
                        starting: recessedSurfaceColor.withAlphaComponent(0.92),
                        ending: recessedSurfaceColor.withAlphaComponent(0.0)
                    )?.draw(in: leftRect, angle: 0)
                }
                if snap.clampedScrollOffset < snap.maxScrollOffset - 1.0 {
                    let rightRect = NSRect(x: snap.rowsClipRect.maxX - fadeW, y: snap.rowsClipRect.minY, width: fadeW, height: snap.rowsClipRect.height)
                    NSGradient(
                        starting: recessedSurfaceColor.withAlphaComponent(0.0),
                        ending: recessedSurfaceColor.withAlphaComponent(0.92)
                    )?.draw(in: rightRect, angle: 0)
                }
            }

            NSGraphicsContext.restoreGraphicsState()

            // 2. Bottom horizontal scrollbar gutter when wide table overflows viewport
            if let track = snap.scrollbarTrackRect, let thumb = snap.scrollbarThumbRect {
                NSGraphicsContext.saveGraphicsState()
                outerPath.addClip()

                let sepPath = NSBezierPath()
                sepPath.move(to: NSPoint(x: snap.outerRect.minX, y: snap.rowsClipRect.maxY))
                sepPath.line(to: NSPoint(x: snap.outerRect.maxX, y: snap.rowsClipRect.maxY))
                sepPath.lineWidth = 0.75
                accentColor.withAlphaComponent(0.20).setStroke()
                sepPath.stroke()

                let isActiveThumb = (hoveredScrollbarTableIndex == tIdx) || (activeTableScrollbarDrag?.tableIndex == tIdx)
                let trackPillH: CGFloat = isActiveThumb ? 6.5 : 4.5
                let trackPillRect = NSRect(
                    x: track.minX,
                    y: track.midY - (trackPillH / 2.0),
                    width: track.width,
                    height: trackPillH
                )
                let trackPath = NSBezierPath(roundedRect: trackPillRect, xRadius: trackPillH / 2.0, yRadius: trackPillH / 2.0)
                editorInk.primary.withAlphaComponent(isDarkSurface ? 0.09 : 0.07).setFill()
                trackPath.fill()

                let thumbPath = NSBezierPath(roundedRect: thumb, xRadius: thumb.height / 2.0, yRadius: thumb.height / 2.0)
                accentColor.withAlphaComponent(isActiveThumb ? 0.78 : 0.45).setFill()
                thumbPath.fill()

                NSGraphicsContext.restoreGraphicsState()
            }

            // 3. Outer table rounded border
            accentColor.withAlphaComponent(0.45).setStroke()
            outerPath.lineWidth = 1.0
            outerPath.stroke()

            // 4. Floating micro-toolbar ([+ Row] [+ Col] [⋯]) on hover or active cell edit
            if hoveredTableIndex == tIdx || activeCellSession?.tableIndex == tIdx {
                drawTableMicroToolbar(for: snap)
            }
        }
    }

    private func drawTableMicroToolbar(for snap: TableLayoutSnapshot) {
        let layout = toolbarLayout(for: snap)
        let cornerRadius = min(CGFloat(surfaceTokens.geometry.controlRadius), layout.pillRect.height / 2.0)
        let pillPath = NSBezierPath(roundedRect: layout.pillRect, xRadius: cornerRadius, yRadius: cornerRadius)

        // Solid theme-backed surface so header cell text underneath never clashes with toolbar labels
        NSColor(surfaceTokens.drawerFill).withAlphaComponent(0.96).setFill()
        pillPath.fill()
        NSColor(surfaceTokens.controlElevatedFill).withAlphaComponent(0.65).setFill()
        pillPath.fill()

        NSGraphicsContext.saveGraphicsState()
        pillPath.addClip()

        let font = NSFont.systemFont(ofSize: 9.5, weight: .semibold)
        for (idx, btn) in layout.buttons.enumerated() {
            let isHovered = (hoveredToolbarButton?.tableIndex == snap.tableIndex && hoveredToolbarButton?.action == btn.action)
            if isHovered {
                accentColor.withAlphaComponent(0.22).setFill()
                NSBezierPath(rect: btn.rect).fill()
            }

            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: isHovered ? accentColor : editorInk.primary
            ]
            let titleSize = (btn.title as NSString).size(withAttributes: attrs)
            let drawPt = NSPoint(
                x: btn.rect.midX - (titleSize.width / 2.0),
                y: btn.rect.midY - (titleSize.height / 2.0)
            )
            (btn.title as NSString).draw(at: drawPt, withAttributes: attrs)

            if idx + 1 < layout.buttons.count {
                let divX = btn.rect.maxX + 0.5
                let divPath = NSBezierPath()
                divPath.move(to: NSPoint(x: divX, y: layout.pillRect.minY + 3.0))
                divPath.line(to: NSPoint(x: divX, y: layout.pillRect.maxY - 3.0))
                divPath.lineWidth = 0.75
                accentColor.withAlphaComponent(0.30).setStroke()
                divPath.stroke()
            }
        }

        NSGraphicsContext.restoreGraphicsState()

        accentColor.withAlphaComponent(0.55).setStroke()
        pillPath.lineWidth = 1.0
        pillPath.stroke()
    }

    private static func countAdjacentAsterisks(in nsString: NSString, before index: Int) -> Int {
        var count = 0
        var cursor = index - 1
        while cursor >= 0 && nsString.character(at: cursor) == 0x002A {
            count += 1
            cursor -= 1
        }
        return count
    }

    private static func countAdjacentAsterisks(in nsString: NSString, from index: Int) -> Int {
        var count = 0
        var cursor = index
        while cursor < nsString.length && nsString.character(at: cursor) == 0x002A {
            count += 1
            cursor += 1
        }
        return count
    }

    public func wrapSelectedText(prefix: String, suffix: String) {
        let range = selectedRange()
        let nsString = string as NSString
        guard range.location != NSNotFound, range.location + range.length <= nsString.length else { return }
        let pLen = (prefix as NSString).length
        let sLen = (suffix as NSString).length
        let selectedText = nsString.substring(with: range)
        let isSingleStar = (prefix == "*" && suffix == "*")

        // 1. Toggle off when `prefix` and `suffix` sit immediately outside the selection.
        if pLen > 0, sLen > 0,
           range.location >= pLen,
           range.location + range.length + sLen <= nsString.length {
            let before = nsString.substring(with: NSRange(location: range.location - pLen, length: pLen))
            let after = nsString.substring(with: NSRange(location: range.location + range.length, length: sLen))
            let parityAllowsUnwrap: Bool = {
                guard isSingleStar else { return true }
                let leading = Self.countAdjacentAsterisks(in: nsString, before: range.location)
                let trailing = Self.countAdjacentAsterisks(in: nsString, from: range.location + range.length)
                return leading % 2 == 1 && trailing % 2 == 1
            }()
            if before == prefix && after == suffix && parityAllowsUnwrap {
                let outerRange = NSRange(location: range.location - pLen, length: pLen + range.length + sLen)
                if shouldChangeText(in: outerRange, replacementString: selectedText) {
                    replaceCharacters(in: outerRange, with: selectedText)
                    didChangeText()
                    setSelectedRange(NSRange(location: range.location - pLen, length: range.length))
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                }
                return
            }
        }

        // 2. Toggle off when the selection itself encloses `prefix...suffix`.
        if pLen > 0, sLen > 0, range.length >= pLen + sLen {
            let selectedNS = selectedText as NSString
            let head = selectedNS.substring(with: NSRange(location: 0, length: pLen))
            let tail = selectedNS.substring(with: NSRange(location: selectedNS.length - sLen, length: sLen))
            let parityAllowsUnwrap: Bool = {
                guard isSingleStar else { return true }
                let leading = Self.countAdjacentAsterisks(in: selectedNS, from: 0)
                let trailing = Self.countAdjacentAsterisks(in: selectedNS, before: selectedNS.length)
                return leading % 2 == 1 && trailing % 2 == 1
            }()
            if head == prefix && tail == suffix && parityAllowsUnwrap {
                let innerLen = selectedNS.length - pLen - sLen
                let unwrapped = selectedNS.substring(with: NSRange(location: pLen, length: innerLen))
                if shouldChangeText(in: range, replacementString: unwrapped) {
                    replaceCharacters(in: range, with: unwrapped)
                    didChangeText()
                    setSelectedRange(NSRange(location: range.location, length: innerLen))
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                }
                return
            }
        }

        // 3. Otherwise wrap selection in `prefix...suffix`.
        let replacement = "\(prefix)\(selectedText)\(suffix)"
        if shouldChangeText(in: range, replacementString: replacement) {
            replaceCharacters(in: range, with: replacement)
            didChangeText()
            setSelectedRange(NSRange(location: range.location + pLen, length: range.length))
            SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
        }
    }

    /// Toggles checklist state (`- [ ]` <-> `- [x]`) on checklist lines or promotes
    /// plain/bullet lines touched by the selection into `- [ ] ` tasks in one undo step.
    public func toggleChecklistOnSelectedLines() {
        let nsString = string as NSString
        let sel = selectedRange()
        guard sel.location != NSNotFound, sel.location + sel.length <= nsString.length else { return }

        if nsString.length == 0 {
            let seed = "- [ ] "
            if shouldChangeText(in: NSRange(location: 0, length: 0), replacementString: seed) {
                replaceCharacters(in: NSRange(location: 0, length: 0), with: seed)
                didChangeText()
                setSelectedRange(NSRange(location: (seed as NSString).length, length: 0))
                SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
            }
            return
        }

        let blockRange = nsString.lineRange(for: sel)
        if blockRange.length == 0 {
            let seed = "- [ ] "
            if shouldChangeText(in: blockRange, replacementString: seed) {
                replaceCharacters(in: blockRange, with: seed)
                didChangeText()
                setSelectedRange(NSRange(location: blockRange.location + (seed as NSString).length, length: 0))
                SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
            }
            return
        }

        var cursor = blockRange.location
        let blockEnd = blockRange.location + blockRange.length
        var rebuilt = ""

        while cursor < blockEnd {
            var lineStart = 0
            var lineEnd = 0
            var contentsEnd = 0
            nsString.getLineStart(&lineStart, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: cursor, length: 0))
            let lineContent = nsString.substring(with: NSRange(location: lineStart, length: contentsEnd - lineStart))
            let lineBreak = nsString.substring(with: NSRange(location: contentsEnd, length: lineEnd - contentsEnd))

            let transformed: String
            if let parsed = QuickNotesMarkdownHelper.parseListLine(lineContent) {
                switch parsed.kind {
                case .checklist:
                    transformed = QuickNotesMarkdownHelper.togglingChecklist(in: lineContent) ?? lineContent
                case .unordered, .ordered:
                    transformed = "\(parsed.leadingIndent)- [ ] \(parsed.content)"
                }
            } else {
                let indentInfo = QuickNotesMarkdownHelper.leadingIndentation(of: lineContent)
                let body = (lineContent as NSString).substring(from: min(indentInfo.utf16Count, (lineContent as NSString).length))
                transformed = "\(indentInfo.indent)- [ ] \(body)"
            }

            rebuilt.append(transformed)
            rebuilt.append(lineBreak)
            cursor = max(lineEnd, cursor + 1)
        }

        guard rebuilt != nsString.substring(with: blockRange),
              shouldChangeText(in: blockRange, replacementString: rebuilt) else { return }
        let delta = (rebuilt as NSString).length - blockRange.length
        replaceCharacters(in: blockRange, with: rebuilt)
        didChangeText()

        let updatedLength = (string as NSString).length
        if sel.length == 0 {
            let newCaret = min(max(sel.location + delta, blockRange.location), updatedLength)
            setSelectedRange(NSRange(location: newCaret, length: 0))
        } else {
            let newBlockLen = max(0, (rebuilt as NSString).length)
            setSelectedRange(NSRange(location: blockRange.location, length: min(newBlockLen, updatedLength - blockRange.location)))
        }
        SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
    }

    /// Returns `[selectedText](url)` when pasting a valid single-line HTTP(S) URL over
    /// non-empty single-line label text that is not already a URL or Markdown link.
    public nonisolated static func markdownLinkForSmartPaste(
        pastedString: String,
        selectedText: String
    ) -> String? {
        let trimmedLabel = selectedText.trimmingCharacters(in: .whitespaces)
        guard !trimmedLabel.isEmpty,
              !selectedText.contains(where: \.isNewline),
              !trimmedLabel.hasPrefix("http://"),
              !trimmedLabel.hasPrefix("https://"),
              !(trimmedLabel.hasPrefix("[") && trimmedLabel.contains("](")) else {
            return nil
        }
        let trimmedURL = pastedString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty,
              !trimmedURL.contains(where: { $0.isWhitespace || $0.isNewline }),
              let parsed = URL(string: trimmedURL),
              let scheme = parsed.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = parsed.host, !host.isEmpty else {
            return nil
        }
        return "[\(selectedText)](\(trimmedURL))"
    }

    /// Generates a collision-free filename for pasted note images (`img_<UUID>.png`).
    public nonisolated static func makePastedImageFilename(uuid: UUID = UUID()) -> String {
        "img_\(uuid.uuidString).png"
    }

    /// Writes pasted PNG data into `assetsDirectory` under a UUID filename and
    /// returns the saved URL along with its Markdown image snippet.
    public nonisolated static func savePastedImageData(
        _ data: Data,
        to assetsDirectory: URL,
        uuid: UUID = UUID()
    ) -> (url: URL, markdown: String)? {
        try? FileManager.default.createDirectory(at: assetsDirectory, withIntermediateDirectories: true)
        let filename = makePastedImageFilename(uuid: uuid)
        let savedURL = assetsDirectory.appendingPathComponent(filename)
        guard (try? data.write(to: savedURL, options: .atomic)) != nil else { return nil }
        return (savedURL, "![Image](\(filename))\n")
    }

    public override func paste(_ sender: Any?) {
        let pb = NSPasteboard.general
        let rawString = pb.string(forType: .string)
        let hasPlainString = (rawString?.isEmpty == false)
        if hasPlainString, let pasted = rawString {
            let sel = selectedRange()
            let nsString = string as NSString
            if sel.location != NSNotFound, sel.length > 0, sel.location + sel.length <= nsString.length {
                let selectedText = nsString.substring(with: sel)
                if let smartLink = Self.markdownLinkForSmartPaste(pastedString: pasted, selectedText: selectedText),
                   shouldChangeText(in: sel, replacementString: smartLink) {
                    replaceCharacters(in: sel, with: smartLink)
                    didChangeText()
                    setSelectedRange(NSRange(location: sel.location + 1, length: (selectedText as NSString).length))
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                    return
                }
            }
        }
        if !hasPlainString {
            var pngData: Data? = pb.data(forType: .png)
            if pngData == nil, let tiffData = pb.data(forType: .tiff),
               let bitmap = NSBitmapImageRep(data: tiffData) {
                pngData = bitmap.representation(using: .png, properties: [:])
            }
            if let data = pngData {
                let assetsDir = assetsDirectoryOverride ?? PurahPluginFileStorage(pluginId: "notes").assetsDirectory
                if let saved = Self.savePastedImageData(data, to: assetsDir) {
                    insertText(saved.markdown, replacementRange: selectedRange())
                    SensoryFeedbackService.shared.performControlHapticIfEnabled(.alignment)
                    return
                }
            }
        }
        super.paste(sender)
    }

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 36 && flags == .command { // ⌘Return -> toggle checklist item
            toggleChecklistOnSelectedLines()
            return true
        }
        if flags == .command {
            if let chars = event.charactersIgnoringModifiers?.lowercased() {
                switch chars {
                case "b":
                    wrapSelectedText(prefix: "**", suffix: "**")
                    return true
                case "i":
                    wrapSelectedText(prefix: "*", suffix: "*")
                    return true
                case "k":
                    wrapSelectedText(prefix: "`", suffix: "`")
                    return true
                case "f":
                    // Hand it to the drawer's own find bar. AppKit's find bar
                    // paints over the text with no background of its own.
                    guard let onFindRequested else { return false }
                    onFindRequested()
                    return true
                case "g":
                    guard let onFindNextRequested else { return false }
                    onFindNextRequested()
                    return true
                case "e":
                    guard let onUseSelectionForFindRequested else { return false }
                    onUseSelectionForFindRequested()
                    return true
                case "n":
                    guard let onNewNoteRequested else { return false }
                    onNewNoteRequested()
                    return true
                default:
                    break
                }
            }
        } else if flags == [.command, .shift] {
            if let chars = event.charactersIgnoringModifiers?.lowercased() {
                switch chars {
                case "x":
                    wrapSelectedText(prefix: "~~", suffix: "~~")
                    return true
                case "l":
                    toggleChecklistOnSelectedLines()
                    return true
                case "f":
                    guard let onFindAllRequested else { return false }
                    onFindAllRequested()
                    return true
                case "g":
                    guard let onFindPreviousRequested else { return false }
                    onFindPreviousRequested()
                    return true
                default:
                    break
                }
            }
        } else if flags == [.command, .option] {
            if event.charactersIgnoringModifiers?.lowercased() == "f" {
                guard let onFindAndReplaceRequested else { return false }
                onFindAndReplaceRequested()
                return true
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    public var accentColor: NSColor = .controlAccentColor
    public var editorTypography: NotesEditorTypography = .default

    public override func resignFirstResponder() -> Bool {
        let result = super.resignFirstResponder()
        if result {
            restyleMarkdown(selectedRange: nil)
            needsDisplay = true
        }
        return result
    }

    public override func becomeFirstResponder() -> Bool {
        let result = super.becomeFirstResponder()
        if result {
            restyleMarkdown(selectedRange: effectiveMarkdownSelectedRange)
            needsDisplay = true
        }
        return result
    }
}

// MARK: - In-Cell NSTextFieldDelegate

extension PurahNotesNSTextView: NSTextFieldDelegate {
    public func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard !textView.hasMarkedText(), let session = activeCellSession else {
            return false
        }

        if commandSelector == #selector(NSResponder.insertTab(_:)) {
            commitActiveCellIfNeeded(closeEditor: false, restoreFocus: false)
            let parsed = QuickNotesMarkdownHelper.parseBlocks(in: self.string, selectedRange: nil)
            guard parsed.tables.indices.contains(session.tableIndex) else { return true }
            let table = parsed.tables[session.tableIndex]
            let editableRows = table.rowRanges.indices.filter { !table.separatorRowIndices.contains($0) }

            if session.colIndex + 1 < table.columnCount {
                beginEditingCell(tableIndex: session.tableIndex, rowIndex: session.rowIndex, colIndex: session.colIndex + 1)
            } else if let pos = editableRows.firstIndex(of: session.rowIndex), pos + 1 < editableRows.count {
                beginEditingCell(tableIndex: session.tableIndex, rowIndex: editableRows[pos + 1], colIndex: 0)
            } else {
                // Last column of last row -> append a new row and focus its first cell
                let result = QuickNotesMarkdownHelper.insertingTableRow(
                    in: table,
                    atDataRowIndexOrRawRow: session.rowIndex,
                    placement: .below,
                    preserveTrailingNewline: preserveTrailingNewline(for: table.fullRange)
                )
                applyTableMarkdownMutation(range: table.fullRange, replacement: result.markdown)
                beginEditingCell(tableIndex: session.tableIndex, rowIndex: result.targetRawRowIndex, colIndex: 0)
            }
            return true
        }

        if commandSelector == #selector(NSResponder.insertBacktab(_:)) {
            commitActiveCellIfNeeded(closeEditor: false, restoreFocus: false)
            let parsed = QuickNotesMarkdownHelper.parseBlocks(in: self.string, selectedRange: nil)
            guard parsed.tables.indices.contains(session.tableIndex) else { return true }
            let table = parsed.tables[session.tableIndex]
            let editableRows = table.rowRanges.indices.filter { !table.separatorRowIndices.contains($0) }

            if session.colIndex > 0 {
                beginEditingCell(tableIndex: session.tableIndex, rowIndex: session.rowIndex, colIndex: session.colIndex - 1)
            } else if let pos = editableRows.firstIndex(of: session.rowIndex), pos > 0 {
                beginEditingCell(tableIndex: session.tableIndex, rowIndex: editableRows[pos - 1], colIndex: max(0, table.columnCount - 1))
            }
            return true
        }

        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            commitActiveCellIfNeeded(closeEditor: false, restoreFocus: false)
            let parsed = QuickNotesMarkdownHelper.parseBlocks(in: self.string, selectedRange: nil)
            guard parsed.tables.indices.contains(session.tableIndex) else { return true }
            let table = parsed.tables[session.tableIndex]
            let editableRows = table.rowRanges.indices.filter { !table.separatorRowIndices.contains($0) }

            if let pos = editableRows.firstIndex(of: session.rowIndex), pos + 1 < editableRows.count {
                beginEditingCell(tableIndex: session.tableIndex, rowIndex: editableRows[pos + 1], colIndex: session.colIndex)
            } else {
                // Last row -> append a new row and focus same column
                let result = QuickNotesMarkdownHelper.insertingTableRow(
                    in: table,
                    atDataRowIndexOrRawRow: session.rowIndex,
                    placement: .below,
                    preserveTrailingNewline: preserveTrailingNewline(for: table.fullRange)
                )
                applyTableMarkdownMutation(range: table.fullRange, replacement: result.markdown)
                beginEditingCell(tableIndex: session.tableIndex, rowIndex: result.targetRawRowIndex, colIndex: session.colIndex)
            }
            return true
        }

        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            commitActiveCellIfNeeded(closeEditor: true, restoreFocus: true)
            return true
        }

        return false
    }

    public func controlTextDidEndEditing(_ obj: Notification) {
        guard !isTransitioningCellEditor, activeCellSession != nil else { return }
        commitActiveCellIfNeeded(closeEditor: true, restoreFocus: false)
    }
}

// MARK: - SwiftUI Representable Wrapper

/// SwiftUI wrapper bridging AppKit's NSTextView into SwiftUI with live Markdown styling.
@MainActor
public struct NotesMarkdownEditorView: NSViewRepresentable {
    public let text: String
    public let accentColor: Color
    public let editorTypography: NotesEditorTypography
    public let store: PurahWorkspaceStore?
    public let notesState: NotesPluginState?
    public let onTextChange: (String) -> Void
    public var onTextViewCreated: ((PurahNotesNSTextView) -> Void)? = nil

    public init(
        text: String,
        accentColor: Color,
        onTextChange: @escaping (String) -> Void,
        typography: NotesEditorTypography = .default,
        store: PurahWorkspaceStore? = nil,
        notesState: NotesPluginState? = nil,
        onTextViewCreated: ((PurahNotesNSTextView) -> Void)? = nil
    ) {
        self.text = text
        self.accentColor = accentColor
        self.editorTypography = typography
        self.store = store
        self.notesState = notesState
        self.onTextChange = onTextChange
        self.onTextViewCreated = onTextViewCreated
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    public func makeNSView(context: Context) -> NSScrollView {
        let nsAccentColor = NSColor(accentColor)

        if let cached = notesState?.cachedEditorScrollView,
           cached.superview == nil,
           let textView = cached.documentView as? PurahNotesNSTextView {
            textView.delegate = context.coordinator
            textView.workspaceStore = store
            textView.assetsDirectoryOverride = notesState?.activeAssetsDirectory
            notesState?.activeTextView = textView

            let needsRestyle = textView.string != text
                || textView.accentColor != nsAccentColor
                || textView.editorTypography != editorTypography
            if needsRestyle {
                if textView.string != text {
                    textView.string = text
                }
                textView.accentColor = nsAccentColor
                textView.editorTypography = editorTypography
                textView.insertionPointColor = nsAccentColor
                textView.restyleMarkdown(selectedRange: nil)
                textView.typingAttributes = [
                    .font: editorTypography.bodyFont(),
                    .foregroundColor: textView.resolvedPrimaryTextColor
                ]
            }
            if let onTextViewCreated {
                onTextViewCreated(textView)
            }
            return cached
        }

        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true

        let contentSize = scrollView.contentSize
        let textStorage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        textStorage.addLayoutManager(layoutManager)
        let textContainer = NSTextContainer(containerSize: NSSize(width: contentSize.width, height: CGFloat.greatestFiniteMagnitude))
        textContainer.widthTracksTextView = true
        layoutManager.addTextContainer(textContainer)

        let textView = PurahNotesNSTextView(frame: NSRect(origin: .zero, size: contentSize), textContainer: textContainer)
        textView.minSize = NSSize(width: 0.0, height: 0.0)
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.delegate = context.coordinator
        textView.workspaceStore = store
        textView.assetsDirectoryOverride = notesState?.activeAssetsDirectory
        scrollView.documentView = textView

        textView.string = text
        textView.accentColor = nsAccentColor
        textView.editorTypography = editorTypography
        textView.insertionPointColor = nsAccentColor
        textView.restyleMarkdown(selectedRange: nil)
        textView.typingAttributes = [
            .font: editorTypography.bodyFont(),
            .foregroundColor: textView.resolvedPrimaryTextColor
        ]

        notesState?.activeTextView = textView
        if notesState?.cachedEditorScrollView == nil {
            notesState?.cachedEditorScrollView = scrollView
        }

        if let onTextViewCreated {
            onTextViewCreated(textView)
        }

        return scrollView
    }

    public static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        if let textView = nsView.documentView as? PurahNotesNSTextView {
            if textView.delegate === coordinator {
                textView.delegate = nil
            }
            textView.onFindRequested = nil
            textView.onFindAllRequested = nil
            textView.onFindAndReplaceRequested = nil
            textView.onFindNextRequested = nil
            textView.onFindPreviousRequested = nil
            textView.onUseSelectionForFindRequested = nil
            textView.onNewNoteRequested = nil
        }
        nsView.removeFromSuperview()
    }

    public func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = nsView.documentView as? PurahNotesNSTextView else { return }
        textView.workspaceStore = store

        let nsAccentColor = NSColor(accentColor)
        if textView.accentColor != nsAccentColor || textView.editorTypography != editorTypography {
            textView.accentColor = nsAccentColor
            textView.insertionPointColor = nsAccentColor
            textView.editorTypography = editorTypography
            textView.font = editorTypography.bodyFont()
            textView.textColor = textView.resolvedPrimaryTextColor
            textView.typingAttributes = [
                .font: editorTypography.bodyFont(),
                .foregroundColor: textView.resolvedPrimaryTextColor
            ]

            if !textView.hasMarkedText() {
                let savedRanges = textView.selectedRanges
                context.coordinator.setIsStyling(true)
                textView.restyleMarkdown(selectedRange: textView.effectiveMarkdownSelectedRange)
                textView.selectedRanges = savedRanges
                context.coordinator.setIsStyling(false)
            }
            textView.needsDisplay = true
        }

        if textView.string != text && !textView.hasMarkedText() {
            textView.cancelAndCloseCellEditorIfExternalChange()
            let savedRanges = textView.selectedRanges
            textView.string = text
            textView.restyleMarkdown(selectedRange: textView.effectiveMarkdownSelectedRange)
            let maxLen = (text as NSString).length
            let clampedRanges = savedRanges.compactMap { val -> NSValue? in
                let r = val.rangeValue
                guard r.location != NSNotFound else { return nil }
                let loc = min(r.location, maxLen)
                let len = min(r.length, maxLen - loc)
                return NSValue(range: NSRange(location: loc, length: len))
            }
            if !clampedRanges.isEmpty {
                textView.selectedRanges = clampedRanges
            }
            textView.typingAttributes = [
                .font: editorTypography.bodyFont(),
                .foregroundColor: textView.resolvedPrimaryTextColor
            ]
            textView.needsDisplay = true
        }
    }

    @MainActor
    public final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: NotesMarkdownEditorView
        private var isStyling = false

        init(parent: NotesMarkdownEditorView) {
            self.parent = parent
        }

        func setIsStyling(_ styling: Bool) {
            isStyling = styling
        }

        public func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView = notification.object as? PurahNotesNSTextView ?? notification.object as? NSTextView,
                  !textView.hasMarkedText(),
                  let textStorage = textView.textStorage else { return }

            guard !isStyling else { return }
            isStyling = true
            defer { isStyling = false }

            let savedRanges = textView.selectedRanges
            let nsAccentColor = NSColor(parent.accentColor)
            if let purahTV = textView as? PurahNotesNSTextView {
                purahTV.restyleMarkdown(selectedRange: purahTV.effectiveMarkdownSelectedRange)
            } else {
                let isFocused = (textView.window != nil) ? (textView.window?.firstResponder === textView) : true
                let activeRange = isFocused ? textView.selectedRange() : nil
                QuickNotesMarkdownHelper.styleAttributedString(
                    textStorage,
                    accentColor: nsAccentColor,
                    selectedRange: activeRange,
                    typography: parent.editorTypography,
                    ink: .system,
                    isDark: true
                )
            }
            let primaryInk = (textView as? PurahNotesNSTextView)?.resolvedPrimaryTextColor ?? NSColor.labelColor
            textView.selectedRanges = savedRanges
            textView.typingAttributes = [
                .font: parent.editorTypography.bodyFont(),
                .foregroundColor: primaryInk
            ]
            textView.needsDisplay = true
        }

        public func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? PurahNotesNSTextView ?? notification.object as? NSTextView else { return }
            let currentString = textView.string
            parent.onTextChange(currentString)

            guard !textView.hasMarkedText() else { return }

            guard !isStyling else { return }
            isStyling = true
            defer { isStyling = false }

            if let textStorage = textView.textStorage {
                let savedRanges = textView.selectedRanges
                let nsAccentColor = NSColor(parent.accentColor)
                if let purahTV = textView as? PurahNotesNSTextView {
                    purahTV.restyleMarkdown(selectedRange: purahTV.effectiveMarkdownSelectedRange)
                } else {
                    let isFocused = (textView.window != nil) ? (textView.window?.firstResponder === textView) : true
                    let activeRange = isFocused ? textView.selectedRange() : nil
                    QuickNotesMarkdownHelper.styleAttributedString(
                        textStorage,
                        accentColor: nsAccentColor,
                        selectedRange: activeRange,
                        typography: parent.editorTypography,
                        ink: .system,
                        isDark: true
                    )
                }
                let primaryInk = (textView as? PurahNotesNSTextView)?.resolvedPrimaryTextColor ?? NSColor.labelColor
                textView.selectedRanges = savedRanges
                textView.typingAttributes = [
                    .font: parent.editorTypography.bodyFont(),
                    .foregroundColor: primaryInk
                ]
                textView.needsDisplay = true
            }
        }
    }
}
