import Foundation
import AppKit
import ApplicationServices
import CoreGraphics
import ImageIO
import Observation
import UniformTypeIdentifiers
@preconcurrency import ScreenCaptureKit
@preconcurrency import Vision

public enum AmbientPerceptionLevel: String, Codable, Equatable, Sendable {
    case none
    case lightL1
    case visualL2
}

public enum AmbientPerceptionError: LocalizedError, Equatable, Sendable {
    case screenRecordingDenied
    case noActiveExternalWindow
    case captureFailed(String)

    public var errorDescription: String? {
        switch self {
        case .screenRecordingDenied:
            return "Screen Recording permission is required to capture the active window. Grant access in System Settings → Privacy & Security → Screen & System Audio Recording."
        case .noActiveExternalWindow:
            return "No active external window is available to capture."
        case .captureFailed(let detail):
            return "Window capture failed: \(detail)"
        }
    }

    @MainActor
    public var localizedMessage: String {
        switch self {
        case .screenRecordingDenied:
            return "ai.perception.error.screenRecordingDenied".localized
        case .noActiveExternalWindow:
            return "ai.perception.error.noActiveWindow".localized
        case .captureFailed(let detail):
            return String(format: "ai.perception.error.captureFailed".localized, detail)
        }
    }
}

/// Read-only snapshot of the active external app/window captured either via
/// lightweight L1 metadata (`NSWorkspace` + optional AX) or on-demand L2 visual
/// capture (`ScreenCaptureKit` + `Vision` OCR).
public struct AmbientScreenContext: Codable, Equatable, Sendable {
    public var appName: String
    public var bundleIdentifier: String?
    public var windowTitle: String?
    public var browserURL: String?
    public var selectedText: String?
    public var ocrText: String?
    public var capturedImagePath: String?
    public var capturedAt: Date
    public var level: AmbientPerceptionLevel

    public init(
        appName: String,
        bundleIdentifier: String? = nil,
        windowTitle: String? = nil,
        browserURL: String? = nil,
        selectedText: String? = nil,
        ocrText: String? = nil,
        capturedImagePath: String? = nil,
        capturedAt: Date = Date(),
        level: AmbientPerceptionLevel = .lightL1
    ) {
        self.appName = appName
        self.bundleIdentifier = bundleIdentifier
        self.windowTitle = windowTitle
        self.browserURL = browserURL
        self.selectedText = selectedText
        self.ocrText = ocrText
        self.capturedImagePath = capturedImagePath
        self.capturedAt = capturedAt
        self.level = level
    }

    /// Compact single-line pill label such as `"Safari · GitHub"` or `"Xcode · main.swift"`.
    public var compactDisplayLabel: String {
        let cleanApp = Self.collapseSingleLine(appName)
        guard !cleanApp.isEmpty else { return "" }
        let cleanTitle = Self.collapseSingleLine(windowTitle ?? "")
        guard !cleanTitle.isEmpty, cleanTitle.caseInsensitiveCompare(cleanApp) != .orderedSame else {
            return cleanApp
        }
        let maxTitleChars = 36
        let displayTitle = cleanTitle.count > maxTitleChars
            ? String(cleanTitle.prefix(maxTitleChars - 1)) + "…"
            : cleanTitle
        return "\(cleanApp) · \(displayTitle)"
    }

    /// Pure prompt formatter that adapts to the provider's visual transport while
    /// sanitizing whitespace and strictly obeying `maxChars`.
    public func promptBlock(
        for transport: AIVisualPerceptionTransport,
        maxChars: Int = 3_500
    ) -> String {
        guard level != .none else { return "" }
        let cleanApp = Self.collapseSingleLine(appName)
        guard !cleanApp.isEmpty else { return "" }

        let header = "[Ambient screen context, read-only, active external window]"
        let footer = "[End of ambient screen context]"

        var lines: [String] = ["Active App: \(cleanApp)"]

        if let title = windowTitle.map(Self.collapseSingleLine), !title.isEmpty {
            lines.append("Window Title: \(title)")
        }

        if let url = browserURL.map(Self.collapseSingleLine), !url.isEmpty {
            lines.append("URL: \(url)")
        }

        if let selection = selectedText.map(Self.sanitizeMultiline), !selection.isEmpty {
            lines.append("Selected Text:\n\(selection)")
        }

        let cleanPath = capturedImagePath.map(Self.collapseSingleLine) ?? ""
        let cleanOCR = ocrText.map(Self.sanitizeMultiline) ?? ""

        switch transport {
        case .inlineImage:
            if !cleanPath.isEmpty {
                lines.append("Window Screenshot: Attached inline as an image.")
            } else if !cleanOCR.isEmpty {
                lines.append("Window Text (OCR):\n\(cleanOCR)")
            }

        case .filePathAndOCR:
            if !cleanPath.isEmpty {
                lines.append("Window Screenshot File: \(cleanPath)")
            }
            if !cleanOCR.isEmpty {
                lines.append("Window Text (OCR):\n\(cleanOCR)")
            }

        case .ocrOnly:
            if !cleanOCR.isEmpty {
                lines.append("Window Text (OCR):\n\(cleanOCR)")
            }
        }

        let body = lines.joined(separator: "\n")
        let assembled = "\(header)\n\(body)\n\(footer)"

        let effectiveBudget = max(maxChars, 1)
        if assembled.count <= effectiveBudget {
            return assembled
        }

        let chromeOverhead = header.count + footer.count + 3
        if effectiveBudget <= chromeOverhead {
            return String(assembled.prefix(effectiveBudget))
        }
        let bodyBudget = effectiveBudget - chromeOverhead
        let clippedBody = String(body.prefix(bodyBudget)).trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(header)\n\(clippedBody)…\n\(footer)"
    }

    /// Returns a downgraded L1 copy stripping visual capture path and OCR text.
    public func strippingVisualCapture() -> AmbientScreenContext {
        AmbientScreenContext(
            appName: appName,
            bundleIdentifier: bundleIdentifier,
            windowTitle: windowTitle,
            browserURL: browserURL,
            selectedText: selectedText,
            ocrText: nil,
            capturedImagePath: nil,
            capturedAt: capturedAt,
            level: level == .none ? .none : .lightL1
        )
    }

    private static func collapseSingleLine(_ raw: String) -> String {
        raw.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func sanitizeMultiline(_ raw: String) -> String {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        var cleanedLines: [String] = []
        var consecutiveEmpty = 0
        for rawLine in normalized.components(separatedBy: "\n") {
            let trimmed = rawLine
                .components(separatedBy: .whitespaces)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            if trimmed.isEmpty {
                if !cleanedLines.isEmpty && consecutiveEmpty == 0 {
                    cleanedLines.append("")
                }
                consecutiveEmpty += 1
            } else {
                cleanedLines.append(trimmed)
                consecutiveEmpty = 0
            }
        }
        while cleanedLines.last == "" {
            cleanedLines.removeLast()
        }
        return cleanedLines.joined(separator: "\n")
    }
}

/// Tracks the most recent external macOS app with zero idle polling timers and
/// provides on-demand L1 (metadata/AX) and L2 (ScreenCaptureKit + Vision OCR)
/// perception for the AI Assistant.
@Observable
@MainActor
public final class AmbientPerceptionService {
    public static let shared = AmbientPerceptionService()

    public nonisolated static let maxSelectedTextChars = 4_000
    public nonisolated static let maxOCRChars = 4_000
    public nonisolated static let maxCaptureLongEdge: CGFloat = 1_600

    public nonisolated static var temporaryCaptureDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("purah-perception", isDirectory: true)
    }

    public private(set) var lastExternalApp: NSRunningApplication?
    public private(set) var lastExternalAppName: String?
    public private(set) var lastExternalBundleIdentifier: String?
    public private(set) var lastExternalPID: pid_t?

    public var isBreadcrumbCaptureEnabled: Bool = true
    public let breadcrumbStore: AmbientBreadcrumbStore
    @ObservationIgnored public var allowBreadcrumbCaptureInTests: Bool

    private let workspace: NSWorkspace
    private let workspaceNotificationCenter: NotificationCenter
    private let ownBundleIdentifier: String?
    private let ownPID: pid_t

    @ObservationIgnored private nonisolated(unsafe) var activationObserver: NSObjectProtocol?
    @ObservationIgnored private nonisolated(unsafe) var terminationObserver: NSObjectProtocol?

    private static let knownBrowserBundleIDs: Set<String> = [
        "com.apple.Safari",
        "com.apple.SafariTechnologyPreview",
        "com.google.Chrome",
        "com.google.Chrome.canary",
        "com.google.Chrome.beta",
        "company.thebrowser.Browser",
        "com.brave.Browser",
        "com.microsoft.edgemac",
        "org.mozilla.firefox",
        "com.vivaldi.Vivaldi",
        "com.operasoftware.Opera",
        "app.zen-browser.zen"
    ]

    public init(
        workspace: NSWorkspace = .shared,
        ownBundleIdentifier: String? = Bundle.main.bundleIdentifier,
        ownPID: pid_t = ProcessInfo.processInfo.processIdentifier,
        breadcrumbStore: AmbientBreadcrumbStore = .shared,
        isBreadcrumbCaptureEnabled: Bool = true
    ) {
        self.workspace = workspace
        self.workspaceNotificationCenter = workspace.notificationCenter
        self.ownBundleIdentifier = ownBundleIdentifier
        self.ownPID = ownPID
        self.breadcrumbStore = breadcrumbStore
        self.isBreadcrumbCaptureEnabled = isBreadcrumbCaptureEnabled
        self.allowBreadcrumbCaptureInTests = (breadcrumbStore !== AmbientBreadcrumbStore.shared)

        if let frontmost = workspace.frontmostApplication {
            recordExternalAppIfApplicable(frontmost)
        }

        registerObservers()
    }

    deinit {
        if let activationObserver {
            workspaceNotificationCenter.removeObserver(activationObserver)
        }
        if let terminationObserver {
            NotificationCenter.default.removeObserver(terminationObserver)
        }
    }

    private func registerObservers() {
        activationObserver = workspaceNotificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let app = self.workspace.frontmostApplication else { return }
                self.recordExternalAppIfApplicable(app)
            }
        }

        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.cleanupTemporaryCaptures(olderThan: 0)
        }
    }

    private func isOwnApplication(_ app: NSRunningApplication) -> Bool {
        if app.processIdentifier == ownPID {
            return true
        }
        if let ownBundle = ownBundleIdentifier,
           let appBundle = app.bundleIdentifier,
           ownBundle == appBundle {
            return true
        }
        return false
    }

    @discardableResult
    private func recordExternalAppIfApplicable(_ app: NSRunningApplication) -> Bool {
        guard !isOwnApplication(app), !app.isTerminated else { return false }
        lastExternalApp = app
        lastExternalAppName = app.localizedName ?? app.bundleIdentifier
        lastExternalBundleIdentifier = app.bundleIdentifier
        lastExternalPID = app.processIdentifier

        if isBreadcrumbCaptureEnabled && (!PurahPluginFileStorage.isRunningTests || allowBreadcrumbCaptureInTests) {
            let appName = app.localizedName ?? app.bundleIdentifier ?? "Unknown App"
            // Never scrape AX selected text during background app switches (`allowAXSelection: false`).
            let metadata = Self.captureWindowMetadata(for: app, allowAXSelection: false)
            breadcrumbStore.recordAppSwitch(
                appName: appName,
                bundleIdentifier: app.bundleIdentifier,
                windowTitle: metadata.windowTitle,
                urlString: metadata.browserURL
            )
        }
        return true
    }

    private func resolveTargetExternalApp() -> NSRunningApplication? {
        if let frontmost = workspace.frontmostApplication, recordExternalAppIfApplicable(frontmost) {
            return frontmost
        }
        if let cached = lastExternalApp, !cached.isTerminated {
            return cached
        }
        return nil
    }

    private static func captureWindowMetadata(
        for targetApp: NSRunningApplication,
        allowAXSelection: Bool
    ) -> (windowTitle: String?, browserURL: String?, selectedText: String?) {
        let bundleId = targetApp.bundleIdentifier
        var windowTitle: String?
        var browserURL: String?
        var selectedText: String?

        if AXIsProcessTrusted() {
            let appElement = AXUIElementCreateApplication(targetApp.processIdentifier)

            if let windowElement = Self.focusedOrPrimaryWindow(of: appElement) {
                if let title = Self.copyStringAttribute(kAXTitleAttribute, from: windowElement),
                   !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    windowTitle = title
                }

                if let doc = Self.copyStringAttribute(kAXDocumentAttribute, from: windowElement),
                   Self.looksLikeWebURL(doc) {
                    browserURL = doc
                } else if let bundleId, Self.knownBrowserBundleIDs.contains(bundleId) {
                    browserURL = Self.extractBrowserURLViaAX(from: windowElement)
                }
            }

            if allowAXSelection {
                if let focused = Self.copyElementAttribute(kAXFocusedUIElementAttribute, from: appElement),
                   let selection = Self.copyStringAttribute(kAXSelectedTextAttribute, from: focused) {
                    let trimmed = selection.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        selectedText = String(trimmed.prefix(Self.maxSelectedTextChars))
                    }
                }
            }
        }

        return (windowTitle: windowTitle, browserURL: browserURL, selectedText: selectedText)
    }

    /// Zero screenshots, zero idle CPU. Captures active external app metadata and,
    /// when Accessibility permission is granted, window title, browser URL, and
    /// focused selection via AX attributes (never blocking AppleScript).
    public func captureLightContext(allowAXSelection: Bool = true) -> AmbientScreenContext? {
        guard let targetApp = resolveTargetExternalApp() else {
            return nil
        }

        let appName = targetApp.localizedName ?? targetApp.bundleIdentifier ?? "Unknown App"
        let bundleId = targetApp.bundleIdentifier
        let metadata = Self.captureWindowMetadata(for: targetApp, allowAXSelection: allowAXSelection)

        return AmbientScreenContext(
            appName: appName,
            bundleIdentifier: bundleId,
            windowTitle: metadata.windowTitle,
            browserURL: metadata.browserURL,
            selectedText: metadata.selectedText,
            ocrText: nil,
            capturedImagePath: nil,
            capturedAt: Date(),
            level: .lightL1
        )
    }

    /// On-demand one-shot capture of ONLY the target external app's frontmost window
    /// via `ScreenCaptureKit`, downscaled to <=1600px JPEG in `<TMPDIR>/purah-perception/`
    /// with on-device `Vision` OCR (`zh-Hans`, `zh-Hant`, `en-US`).
    public func captureActiveWindowVisual() async throws -> AmbientScreenContext {
        guard CGPreflightScreenCaptureAccess() else {
            _ = CGRequestScreenCaptureAccess()
            throw AmbientPerceptionError.screenRecordingDenied
        }

        let lightContext = captureLightContext(allowAXSelection: true)
        let targetPID = lastExternalPID
        let ownPID = self.ownPID
        let ownBundle = self.ownBundleIdentifier

        let shareableContent: SCShareableContent
        do {
            shareableContent = try await SCShareableContent.excludingDesktopWindows(
                false,
                onScreenWindowsOnly: true
            )
        } catch {
            throw AmbientPerceptionError.captureFailed(error.localizedDescription)
        }

        let eligibleWindows = shareableContent.windows.filter { window in
            guard window.windowLayer == 0 else { return false }
            guard window.frame.width >= 60, window.frame.height >= 60 else { return false }
            if let owner = window.owningApplication {
                if owner.processID == ownPID { return false }
                if let ownBundle, owner.bundleIdentifier == ownBundle { return false }
            }
            return true
        }

        let targetWindow: SCWindow? = {
            if let targetPID {
                let appWindows = eligibleWindows.filter { $0.owningApplication?.processID == targetPID }
                if let title = lightContext?.windowTitle,
                   !title.isEmpty,
                   let exact = appWindows.first(where: { $0.title == title }) {
                    return exact
                }
                if let firstForApp = appWindows.first {
                    return firstForApp
                }
            }
            return eligibleWindows.first
        }()

        guard let targetWindow else {
            throw AmbientPerceptionError.noActiveExternalWindow
        }

        let filter = SCContentFilter(desktopIndependentWindow: targetWindow)
        let config = SCStreamConfiguration()
        config.showsCursor = false
        config.scalesToFit = true

        let scaleFactor = NSScreen.main?.backingScaleFactor ?? 2.0
        let pixelWidth = max(targetWindow.frame.width * scaleFactor, 1)
        let pixelHeight = max(targetWindow.frame.height * scaleFactor, 1)
        let longEdge = max(pixelWidth, pixelHeight)
        let ratio = longEdge > Self.maxCaptureLongEdge ? (Self.maxCaptureLongEdge / longEdge) : 1.0
        config.width = max(Int((pixelWidth * ratio).rounded()), 1)
        config.height = max(Int((pixelHeight * ratio).rounded()), 1)

        let cgImage: CGImage
        do {
            cgImage = try await SCScreenshotManager.captureImage(
                contentFilter: filter,
                configuration: config
            )
        } catch {
            throw AmbientPerceptionError.captureFailed(error.localizedDescription)
        }

        cleanupTemporaryCaptures()

        let captureDir = Self.temporaryCaptureDirectory
        let outputURL = captureDir.appendingPathComponent("window-\(UUID().uuidString.lowercased()).jpg")
        let maxOCR = Self.maxOCRChars

        let (savedPath, ocrText) = try await Task.detached(priority: .userInitiated) { () throws -> (String, String?) in
            try Self.writeCompressedJPEG(cgImage: cgImage, to: outputURL, maxLongEdge: Self.maxCaptureLongEdge)
            let recognized = Self.recognizeText(in: cgImage, maxChars: maxOCR)
            return (outputURL.path, recognized)
        }.value

        let appName = lightContext?.appName
            ?? targetWindow.owningApplication?.applicationName
            ?? targetWindow.owningApplication?.bundleIdentifier
            ?? "External Window"
        let bundleId = lightContext?.bundleIdentifier
            ?? targetWindow.owningApplication?.bundleIdentifier
        let windowTitle = lightContext?.windowTitle
            ?? ((targetWindow.title?.isEmpty == false) ? targetWindow.title : nil)

        return AmbientScreenContext(
            appName: appName,
            bundleIdentifier: bundleId,
            windowTitle: windowTitle,
            browserURL: lightContext?.browserURL,
            selectedText: lightContext?.selectedText,
            ocrText: ocrText,
            capturedImagePath: savedPath,
            capturedAt: Date(),
            level: .visualL2
        )
    }

    /// Deletes temporary window captures older than `maxAge` seconds (default 1 hour).
    /// Pass `0` on app termination to clean all temporary perception artifacts.
    public nonisolated func cleanupTemporaryCaptures(olderThan maxAge: TimeInterval = 3_600) {
        let fm = FileManager.default
        let dir = Self.temporaryCaptureDirectory
        guard let urls = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        let cutoff = Date().addingTimeInterval(-max(maxAge, 0))
        for url in urls where url.lastPathComponent.hasPrefix("window-") {
            if maxAge <= 0 {
                try? fm.removeItem(at: url)
                continue
            }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                ?? Date.distantPast
            if modified < cutoff {
                try? fm.removeItem(at: url)
            }
        }
    }

    private nonisolated static func writeCompressedJPEG(
        cgImage: CGImage,
        to url: URL,
        maxLongEdge: CGFloat
    ) throws {
        let fm = FileManager.default
        let directory = url.deletingLastPathComponent()
        if !fm.fileExists(atPath: directory.path) {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        let imageToEncode = downscaledImageIfNeeded(cgImage, maxLongEdge: maxLongEdge) ?? cgImage
        guard let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            throw AmbientPerceptionError.captureFailed("Could not create JPEG destination.")
        }

        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.78
        ]
        CGImageDestinationAddImage(destination, imageToEncode, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw AmbientPerceptionError.captureFailed("Could not finalize JPEG capture.")
        }
    }

    private nonisolated static func downscaledImageIfNeeded(
        _ cgImage: CGImage,
        maxLongEdge: CGFloat
    ) -> CGImage? {
        let width = CGFloat(cgImage.width)
        let height = CGFloat(cgImage.height)
        let longEdge = max(width, height)
        guard longEdge > maxLongEdge, longEdge > 0 else { return nil }

        let scale = maxLongEdge / longEdge
        let newWidth = max(Int((width * scale).rounded()), 1)
        let newHeight = max(Int((height * scale).rounded()), 1)

        let colorSpace = cgImage.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil,
            width: newWidth,
            height: newHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else {
            return nil
        }
        context.interpolationQuality = .high
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: newWidth, height: newHeight))
        return context.makeImage()
    }

    /// Performs on-device `Vision` OCR on a local image file when an HTTP endpoint
    /// rejects inline multimodal image payloads.
    public nonisolated static func recognizeTextFromFile(
        atPath path: String,
        maxChars: Int = maxOCRChars
    ) -> String? {
        let expanded = (path as NSString).expandingTildeInPath
        guard !expanded.isEmpty else { return nil }
        let url = URL(fileURLWithPath: expanded)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        return recognizeText(in: cgImage, maxChars: maxChars)
    }

    private nonisolated static func recognizeText(in cgImage: CGImage, maxChars: Int) -> String? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]
        request.usesLanguageCorrection = true

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }

        guard let observations = request.results, !observations.isEmpty else {
            return nil
        }

        var lines: [String] = []
        lines.reserveCapacity(observations.count)
        for observation in observations {
            if let top = observation.topCandidates(1).first?.string {
                let trimmed = top.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    lines.append(trimmed)
                }
            }
        }
        guard !lines.isEmpty else { return nil }
        let joined = lines.joined(separator: "\n")
        if joined.count > maxChars {
            return String(joined.prefix(maxChars))
        }
        return joined
    }

    private static func axElement(from ref: CFTypeRef?) -> AXUIElement? {
        guard let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return (ref as! AXUIElement)
    }

    private static func copyElementAttribute(_ attribute: String, from element: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
            return nil
        }
        return axElement(from: value)
    }

    private static func copyStringAttribute(_ attribute: String, from element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
            return nil
        }
        if let str = value as? String {
            return str
        }
        if let url = value as? URL {
            return url.absoluteString
        }
        return nil
    }

    private static func copyChildren(of element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success,
              let array = value as? [AnyObject] else {
            return []
        }
        return array.compactMap { axElement(from: $0) }
    }

    private static func focusedOrPrimaryWindow(of appElement: AXUIElement) -> AXUIElement? {
        if let focused = copyElementAttribute(kAXFocusedWindowAttribute, from: appElement) {
            return focused
        }
        var windowsRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef) == .success,
           let array = windowsRef as? [AnyObject],
           let first = array.first {
            return axElement(from: first)
        }
        return nil
    }

    private static func extractBrowserURLViaAX(from windowElement: AXUIElement) -> String? {
        var queue: [(element: AXUIElement, depth: Int)] = [(windowElement, 0)]
        var index = 0
        var visited = 0
        let maxDepth = 8
        let maxVisited = 120

        while index < queue.count && visited < maxVisited {
            let current = queue[index]
            index += 1
            visited += 1

            let role = copyStringAttribute(kAXRoleAttribute, from: current.element) ?? ""

            if role == "AXWebArea" {
                if let urlStr = copyStringAttribute(kAXURLAttribute, from: current.element),
                   looksLikeWebURL(urlStr) {
                    return urlStr
                }
            }

            if role == (kAXTextFieldRole as String) || role == (kAXComboBoxRole as String) {
                let desc = (copyStringAttribute(kAXDescriptionAttribute, from: current.element) ?? "").lowercased()
                let domId = (copyStringAttribute("AXDOMIdentifier", from: current.element) ?? "").lowercased()
                let subrole = (copyStringAttribute(kAXSubroleAttribute, from: current.element) ?? "").lowercased()

                let looksLikeAddressBar = desc.contains("address")
                    || desc.contains("url")
                    || desc.contains("search")
                    || domId.contains("url")
                    || domId.contains("address")
                    || subrole == "axsearchfield"

                if looksLikeAddressBar,
                   let rawVal = copyStringAttribute(kAXValueAttribute, from: current.element),
                   let normalized = normalizedBrowserURL(rawVal) {
                    return normalized
                }
            }

            if current.depth < maxDepth {
                for child in copyChildren(of: current.element) {
                    if queue.count >= maxVisited { break }
                    queue.append((child, current.depth + 1))
                }
            }
        }
        return nil
    }

    private static func looksLikeWebURL(_ raw: String) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.hasPrefix("https://") || lower.hasPrefix("http://")
    }

    private static func normalizedBrowserURL(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(" ") else { return nil }
        if looksLikeWebURL(trimmed) {
            return trimmed
        }
        // Safari/Arc often display bare domain+path without scheme in the address field.
        if trimmed.contains("."), let url = URL(string: "https://\(trimmed)"), url.host != nil {
            return "https://\(trimmed)"
        }
        return nil
    }
}
