// Sources/PurahUI/DrawerPanels/AIComposerEditor.swift
import SwiftUI
import AppKit

// MARK: - Return-to-Send NSTextView

/// Multi-line composer that submits on Return and inserts a newline on Shift/Option+Return.
///
/// Two AppKit behaviours are neutralised here:
/// 1. `NSTextView.insertNewline(_:)` would always insert a newline, so it is overridden and gated on
///    `hasMarkedText()` to keep IME candidate confirmation working (CJK input methods).
/// 2. `NSTextView` registers itself for text/file drags, and AppKit resolves the *deepest* registered
///    view as the drop destination. The composer therefore swallowed every payload and then refused
///    it (`op=0` back to the source), so the card's `onDrop` never fired. Registration is blocked
///    outright — merely refusing in the dragging callbacks is not enough.
@MainActor
public final class PurahAIComposerTextView: NSTextView {
    public var onSubmit: (() -> Void)?
    public var isSlashMenuVisible: Bool = false
    public var onSlashKeyNavigate: ((Int) -> Bool)?
    public var onSlashKeyCommit: (() -> Bool)?
    public var onSlashDismiss: (() -> Void)?
    public var onTextAndCursorChange: ((String, Int) -> Void)?
    public var onEscape: (() -> Void)?
    public var onFocusChange: ((Bool) -> Void)?
    /// Returns true when the pasteboard held an attachment; the paste then never reaches the text.
    public var onPasteAttachments: (() -> Bool)?
    public var onWidthChanged: (() -> Void)?

    private var hasAutoFocused = false
    private var lastLayoutWidth: CGFloat = 0

    public override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if newSize.width > 16, abs(newSize.width - lastLayoutWidth) >= 1.0 {
            lastLayoutWidth = newSize.width
            onWidthChanged?()
        }
    }

    public override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            let callback = onFocusChange
            DispatchQueue.main.async {
                callback?(true)
            }
        }
        return accepted
    }

    public override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            let callback = onFocusChange
            DispatchQueue.main.async {
                callback?(false)
            }
        }
        return resigned
    }

    public override func keyDown(with event: NSEvent) {
        guard !hasMarkedText() else {
            super.keyDown(with: event)
            return
        }

        if isSlashMenuVisible {
            if event.keyCode == 126 { // Up arrow
                if onSlashKeyNavigate?(-1) == true {
                    return
                }
            } else if event.keyCode == 125 { // Down arrow
                if onSlashKeyNavigate?(1) == true {
                    return
                }
            } else if event.keyCode == 36 || event.keyCode == 48 { // Return or Tab
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                if !flags.contains(.shift) && !flags.contains(.option) {
                    if onSlashKeyCommit?() == true {
                        return
                    }
                }
            } else if event.keyCode == 53 { // Escape
                onSlashDismiss?()
                return
            }
        } else if event.keyCode == 53 { // Escape
            if let onEscape {
                onEscape()
                return
            }
        }

        super.keyDown(with: event)
    }

    public override func cancelOperation(_ sender: Any?) {
        guard !hasMarkedText() else {
            super.cancelOperation(sender)
            return
        }
        if isSlashMenuVisible {
            onSlashDismiss?()
            return
        }
        if let onEscape {
            onEscape()
            return
        }
        super.cancelOperation(sender)
    }

    public override func insertNewline(_ sender: Any?) {
        guard !hasMarkedText() else {
            super.insertNewline(sender)
            return
        }
        let flags = (NSApp.currentEvent?.modifierFlags ?? []).intersection(.deviceIndependentFlagsMask)
        if flags.contains(.shift) || flags.contains(.option) {
            super.insertNewline(sender)
            return
        }
        if isSlashMenuVisible, onSlashKeyCommit?() == true {
            return
        }
        guard let onSubmit else {
            super.insertNewline(sender)
            return
        }
        onSubmit()
    }

    public override func paste(_ sender: Any?) {
        if onPasteAttachments?() == true { return }
        super.paste(sender)
    }

    public override func didChangeText() {
        super.didChangeText()
    }

    public func focusIfNeededOnMount() {
        guard !hasAutoFocused, window != nil, window?.firstResponder !== self else { return }
        hasAutoFocused = true
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            if !window.isKeyWindow {
                window.makeKey()
            }
            window.makeFirstResponder(self)
        }
    }

    // MARK: Drag Refusal

    /// Keeps the view out of AppKit's drop-destination chain (see type docs above).
    public override func registerForDraggedTypes(_ newTypes: [NSPasteboard.PasteboardType]) {
        super.unregisterDraggedTypes()
    }

    public override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { [] }
    public override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation { [] }
    public override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool { false }
    public override func draggingExited(_ sender: (any NSDraggingInfo)?) {}
}

// MARK: - SwiftUI Bridge

/// SwiftUI wrapper for `PurahAIComposerTextView`.
///
/// Focus is driven imperatively through `focusRequest`: bump the value to move first responder into
/// the editor. `@FocusState` is unusable here because `NSViewRepresentable` does not participate in
/// SwiftUI focus.
public struct PurahAIComposerEditor: NSViewRepresentable {
    @Binding private var text: String
    @Environment(\.colorScheme) private var colorScheme
    private let fontSize: CGFloat
    private let focusRequest: Int
    private let blurRequest: Int
    private let autoFocus: Bool
    private let isSlashMenuVisible: Bool
    private let onSlashKeyNavigate: ((Int) -> Bool)?
    private let onSlashKeyCommit: (() -> Bool)?
    private let onSlashDismiss: (() -> Void)?
    private let onTextAndCursorChange: ((String, Int) -> Void)?
    private let onEscape: (() -> Void)?
    private let onFocusChange: ((Bool) -> Void)?
    private let onPasteAttachments: (() -> Bool)?
    private let onMeasuredHeightChange: ((CGFloat) -> Void)?
    private let onSubmit: () -> Void

    public init(
        text: Binding<String>,
        fontSize: CGFloat = 11.5,
        focusRequest: Int = 0,
        blurRequest: Int = 0,
        autoFocus: Bool = false,
        isSlashMenuVisible: Bool = false,
        onSlashKeyNavigate: ((Int) -> Bool)? = nil,
        onSlashKeyCommit: (() -> Bool)? = nil,
        onSlashDismiss: (() -> Void)? = nil,
        onTextAndCursorChange: ((String, Int) -> Void)? = nil,
        onEscape: (() -> Void)? = nil,
        onFocusChange: ((Bool) -> Void)? = nil,
        onPasteAttachments: (() -> Bool)? = nil,
        onMeasuredHeightChange: ((CGFloat) -> Void)? = nil,
        onSubmit: @escaping () -> Void
    ) {
        self._text = text
        self.fontSize = fontSize
        self.focusRequest = focusRequest
        self.blurRequest = blurRequest
        self.autoFocus = autoFocus
        self.isSlashMenuVisible = isSlashMenuVisible
        self.onSlashKeyNavigate = onSlashKeyNavigate
        self.onSlashKeyCommit = onSlashKeyCommit
        self.onSlashDismiss = onSlashDismiss
        self.onTextAndCursorChange = onTextAndCursorChange
        self.onEscape = onEscape
        self.onFocusChange = onFocusChange
        self.onPasteAttachments = onPasteAttachments
        self.onMeasuredHeightChange = onMeasuredHeightChange
        self.onSubmit = onSubmit
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    private var ink: NSColor {
        NSColor(PurahSurfaceTokens(colorScheme: colorScheme).hudPrimaryInk)
    }

    public func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder

        let textStorage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        textStorage.addLayoutManager(layoutManager)
        let textContainer = NSTextContainer(
            containerSize: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        )
        textContainer.widthTracksTextView = true
        layoutManager.addTextContainer(textContainer)

        let textView = PurahAIComposerTextView(frame: .zero, textContainer: textContainer)
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainerInset = NSSize(width: 1, height: 2)
        let resolvedInk = ink
        let resolvedFont = NSFont.systemFont(ofSize: fontSize)
        textView.font = resolvedFont
        textView.textColor = resolvedInk
        textView.insertionPointColor = resolvedInk
        textView.typingAttributes = [
            .font: resolvedFont,
            .foregroundColor: resolvedInk
        ]
        context.coordinator.lastAppliedInk = resolvedInk
        context.coordinator.lastAppliedFontSize = fontSize
        textView.string = text
        context.coordinator.lastReportedText = text
        context.coordinator.lastReportedCursor = textView.selectedRange().location
        textView.onSubmit = onSubmit
        textView.isSlashMenuVisible = isSlashMenuVisible
        textView.onSlashKeyNavigate = onSlashKeyNavigate
        textView.onSlashKeyCommit = onSlashKeyCommit
        textView.onSlashDismiss = onSlashDismiss
        textView.onTextAndCursorChange = onTextAndCursorChange
        textView.onEscape = onEscape
        textView.onFocusChange = onFocusChange
        textView.onPasteAttachments = onPasteAttachments
        textView.onWidthChanged = { [weak coordinator = context.coordinator, weak textView] in
            guard let textView else { return }
            coordinator?.reportContentHeightIfNeeded(for: textView)
        }
        textView.unregisterDraggedTypes()

        scrollView.documentView = textView
        return scrollView
    }

    public func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = nsView.documentView as? PurahAIComposerTextView else { return }

        textView.onSubmit = onSubmit
        textView.isSlashMenuVisible = isSlashMenuVisible
        textView.onSlashKeyNavigate = onSlashKeyNavigate
        textView.onSlashKeyCommit = onSlashKeyCommit
        textView.onSlashDismiss = onSlashDismiss
        textView.onTextAndCursorChange = onTextAndCursorChange
        textView.onEscape = onEscape
        textView.onFocusChange = onFocusChange
        textView.onPasteAttachments = onPasteAttachments
        textView.onWidthChanged = { [weak coordinator = context.coordinator, weak textView] in
            guard let textView else { return }
            coordinator?.reportContentHeightIfNeeded(for: textView)
        }

        let resolvedInk = ink
        let fontChanged = context.coordinator.lastAppliedFontSize != fontSize || textView.font?.pointSize != fontSize
        let inkChanged = !(context.coordinator.lastAppliedInk?.isEqual(resolvedInk) ?? false)
        if fontChanged {
            textView.font = .systemFont(ofSize: fontSize)
            context.coordinator.lastAppliedFontSize = fontSize
        }
        if inkChanged {
            textView.textColor = resolvedInk
            textView.insertionPointColor = resolvedInk
            context.coordinator.lastAppliedInk = resolvedInk
        }
        if fontChanged || inkChanged {
            textView.typingAttributes = [
                .font: NSFont.systemFont(ofSize: fontSize),
                .foregroundColor: resolvedInk
            ]
        }

        if textView.string != text, !textView.hasMarkedText() {
            let savedRanges = textView.selectedRanges
            textView.string = text
            let maxLen = (text as NSString).length
            let clamped = savedRanges.compactMap { value -> NSValue? in
                let range = value.rangeValue
                guard range.location != NSNotFound else { return nil }
                let location = min(range.location, maxLen)
                return NSValue(range: NSRange(location: location, length: min(range.length, maxLen - location)))
            }
            if !clamped.isEmpty {
                textView.selectedRanges = clamped
            }
            textView.typingAttributes = [
                .font: NSFont.systemFont(ofSize: fontSize),
                .foregroundColor: resolvedInk
            ]
            context.coordinator.lastReportedText = text
            context.coordinator.lastReportedCursor = textView.selectedRange().location
            context.coordinator.lastMeasuredText = nil
        }

        // Some AppKit code paths re-register dragged types when the view becomes editable or
        // first responder; keep it permanently unregistered.
        if !textView.registeredDraggedTypes.isEmpty {
            textView.unregisterDraggedTypes()
        }

        if autoFocus {
            textView.focusIfNeededOnMount()
        }
        if focusRequest > 0, focusRequest != context.coordinator.lastHandledFocusRequest {
            context.coordinator.lastHandledFocusRequest = focusRequest
            DispatchQueue.main.async { [weak textView] in
                guard let textView, let window = textView.window else { return }
                if !window.isKeyWindow {
                    window.makeKey()
                }
                window.makeFirstResponder(textView)
            }
        }
        if blurRequest > 0, blurRequest != context.coordinator.lastHandledBlurRequest {
            context.coordinator.lastHandledBlurRequest = blurRequest
            if let window = textView.window, window.firstResponder === textView {
                window.makeFirstResponder(nil)
            }
        }
        context.coordinator.reportContentHeightIfNeeded(for: textView)
    }

    public static func dismantleNSView(_ nsView: NSScrollView, coordinator: Coordinator) {
        guard let textView = nsView.documentView as? PurahAIComposerTextView else { return }
        let onFocusChange = textView.onFocusChange
        textView.onFocusChange = nil
        textView.onWidthChanged = nil
        if let window = textView.window ?? nsView.window, window.firstResponder === textView {
            window.makeFirstResponder(nil)
        }
        if let onFocusChange {
            DispatchQueue.main.async {
                onFocusChange(false)
            }
        }
    }

    @MainActor
    public final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: PurahAIComposerEditor
        var lastHandledFocusRequest: Int = 0
        var lastHandledBlurRequest: Int = 0
        var lastReportedHeight: CGFloat = 0
        var lastAppliedInk: NSColor? = nil
        var lastAppliedFontSize: CGFloat = 0
        var lastMeasuredText: String? = nil
        var lastMeasuredWidth: CGFloat = -1
        var lastReportedText: String = ""
        var lastReportedCursor: Int = -1

        init(parent: PurahAIComposerEditor) {
            self.parent = parent
            // Start at zero: a composer created after a focus request (the refine bar appearing
            // inside a drop) must still take focus on its very first update.
            self.lastHandledFocusRequest = 0
            // Seed blur from the initial value so a freshly mounted editor never replays a
            // blur request left over from a prior collapsed instance.
            self.lastHandledBlurRequest = parent.blurRequest
        }

        func reportContentHeightIfNeeded(for textView: NSTextView) {
            guard let callback = parent.onMeasuredHeightChange else {
                return
            }
            let currentText = textView.string
            let currentWidth = textView.bounds.width
            if currentText.isEmpty {
                if lastMeasuredText == "" && abs(22 - lastReportedHeight) < 1.0 {
                    return
                }
                lastMeasuredText = ""
                lastMeasuredWidth = currentWidth
                if abs(22 - lastReportedHeight) >= 1.0 {
                    lastReportedHeight = 22
                    DispatchQueue.main.async {
                        callback(22)
                    }
                }
                return
            }
            guard currentWidth > 16,
                  let layoutManager = textView.layoutManager,
                  let textContainer = textView.textContainer else {
                return
            }
            if currentText == lastMeasuredText && abs(currentWidth - lastMeasuredWidth) < 1.0 {
                return
            }
            lastMeasuredText = currentText
            lastMeasuredWidth = currentWidth

            layoutManager.ensureLayout(for: textContainer)
            let usedHeight = layoutManager.usedRect(for: textContainer).height
                + textView.textContainerInset.height * 2
            let rounded = ceil(max(usedHeight, 22))
            if abs(rounded - lastReportedHeight) >= 2.0 {
                lastReportedHeight = rounded
                DispatchQueue.main.async {
                    callback(rounded)
                }
            }
        }

        public func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            reportContentHeightIfNeeded(for: textView)
            guard !textView.hasMarkedText() else { return }
            let currentText = textView.string
            let cursor = textView.selectedRange().location
            if parent.text != currentText {
                parent.text = currentText
            }
            if currentText != lastReportedText || cursor != lastReportedCursor {
                lastReportedText = currentText
                lastReportedCursor = cursor
                parent.onTextAndCursorChange?(currentText, cursor)
            }
        }

        public func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            guard !textView.hasMarkedText() else { return }
            let currentText = textView.string
            let cursor = textView.selectedRange().location
            guard currentText != lastReportedText || cursor != lastReportedCursor else { return }
            lastReportedText = currentText
            lastReportedCursor = cursor
            parent.onTextAndCursorChange?(currentText, cursor)
        }
    }
}
