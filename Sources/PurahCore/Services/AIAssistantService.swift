// Sources/PurahCore/Services/AIAssistantService.swift
import Foundation
import AppKit
import ApplicationServices
import Darwin
#if canImport(FoundationModels)
import FoundationModels
#endif

// MARK: - Apple Intelligence Status
public enum AppleIntelligenceStatus: Equatable, Sendable {
    case available
    case unavailable(reason: String)

    public var isAvailable: Bool {
        if case .available = self { return true }
        return false
    }
}

// MARK: - AI Assistant Error
public enum AIAssistantError: LocalizedError, Sendable {
    case invalidEndpoint
    case missingApiKey(provider: String)
    case modelUnavailable(String)
    case cliNotFound(executable: String)
    case invalidExecutablePath(String)
    case processExecutionFailed(exitCode: Int32, errorOutput: String)
    case invalidResponse(statusCode: Int)
    case parsingError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint:
            return "Invalid AI API endpoint URL."
        case .missingApiKey(let provider):
            return "Missing API key for \(provider). Add it in AI Assistant settings."
        case .modelUnavailable(let reason):
            return "\(reason) Choose another AI provider in AI Assistant settings."
        case .cliNotFound(let executable):
            return "CLI executable '\(executable)' not found. Choose an installed CLI in AI Assistant settings."
        case .invalidExecutablePath(let path):
            return "CLI executable path '\(path)' is invalid."
        case .processExecutionFailed(let exitCode, let errorOutput):
            return "Process execution failed with exit code \(exitCode): \(errorOutput)"
        case .invalidResponse(let statusCode):
            return AIRetryPolicy.message(for: statusCode)
        case .parsingError(let msg):
            return "Failed to parse AI stream response: \(msg)"
        }
    }
}

// MARK: - AI Assistant Service
@Observable
@MainActor
public final class AIAssistantService {
    public static let shared = AIAssistantService()

    public var isStreaming: Bool = false
    public private(set) var activeStreamCount: Int = 0
    public private(set) var availableCLIs: [AICLIExecutable] = []
    public var lastCapturedSelection: String? = nil
    public var lastCapturedApp: String? = nil
    public private(set) var lastCapturedRunningApp: NSRunningApplication? = nil
    public typealias StreamTransport = @Sendable (
        _ request: AIExecutionRequest,
        _ onCLISessionId: (@Sendable (String) -> Void)?,
        _ onServedModel: (@Sendable (String) -> Void)?,
        _ onChunk: (@Sendable (String) -> Void)?
    ) async throws -> String
    public typealias HTTPDataTransport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    private var lastFocusedAXElement: AXUIElement? = nil
    private let transport: StreamTransport?
    private let httpDataTransport: HTTPDataTransport?

    public init(
        transport: StreamTransport? = nil,
        httpDataTransport: HTTPDataTransport? = nil
    ) {
        self.transport = transport
        self.httpDataTransport = httpDataTransport
        self.availableCLIs = (transport == nil && httpDataTransport == nil) ? detectAvailableCLIs() : []
    }

    // MARK: - Apple Intelligence Availability
    public func checkAppleIntelligenceStatus() -> AppleIntelligenceStatus {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return .available
            case .unavailable(let reason):
                switch reason {
                case .appleIntelligenceNotEnabled:
                    return .unavailable(reason: "Apple Intelligence is not enabled in macOS System Settings.")
                case .modelNotReady:
                    return .unavailable(reason: "On-device model weights are still downloading or preparing.")
                case .deviceNotEligible:
                    return .unavailable(reason: "This Mac hardware or region is not eligible for Apple Intelligence.")
                @unknown default:
                    return .unavailable(reason: "Apple Intelligence is currently unavailable on this Mac.")
                }
            @unknown default:
                return .unavailable(reason: "Apple Intelligence is currently unavailable on this Mac.")
            }
        } else {
            return .unavailable(reason: "Apple Intelligence requires macOS 26+ with Apple Intelligence enabled.")
        }
        #else
        return .unavailable(reason: "Apple Intelligence requires macOS 26+ with Apple Intelligence enabled.")
        #endif
    }

    // MARK: - Language Detection Badge
    public func detectLanguageBadge(for text: String, roleId: String = "translate", targetLanguage: AITargetLanguage? = nil) -> String {
        if let target = targetLanguage, target != .auto {
            return target.badgeLabel(sourceText: text, roleId: roleId)
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return "ai.lang.autoToZh".localized
        }
        let hasChinese = AITargetLanguage.isPrimarilyChinese(trimmed)
        if roleId == "translate" {
            return hasChinese ? "ai.lang.zhToEn".localized : "ai.lang.enToZh".localized
        } else if roleId == "polish" || roleId == "grammar" {
            return "ai.lang.keepOriginal".localized
        } else {
            return hasChinese ? "ai.lang.zh".localized : "ai.lang.en".localized
        }
    }

    public func detectLanguageBadge(for text: String, roleId: String = "translate", targetLanguage: String?) -> String {
        let parsed = targetLanguage.flatMap { AITargetLanguage(rawValue: $0) }
        return detectLanguageBadge(for: text, roleId: roleId, targetLanguage: parsed)
    }

    // MARK: - Context Capture

    /// `AXUIElementCopyAttributeValue` hands back an untyped `CFTypeRef`. A
    /// malformed reply from the target process would trap on a forced cast, so
    /// verify the CoreFoundation type before bridging.
    private static func axElement(from ref: CFTypeRef?) -> AXUIElement? {
        guard let ref, CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return (ref as! AXUIElement)
    }

    public func captureFrontmostSelection(allowPasteboardFallback: Bool = false) -> (text: String, sourceApp: String?)? {
        if let frontmost = NSWorkspace.shared.frontmostApplication,
           frontmost.bundleIdentifier != Bundle.main.bundleIdentifier {
            self.lastCapturedRunningApp = frontmost
        }

        let systemWide = AXUIElementCreateSystemWide()
        var appRef: CFTypeRef?
        let appResult = AXUIElementCopyAttributeValue(systemWide, kAXFocusedApplicationAttribute as CFString, &appRef)

        var sourceAppName: String?
        var focusedUIElement: AXUIElement?

        if appResult == .success, let appElement = Self.axElement(from: appRef) {
            var titleRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(appElement, kAXTitleAttribute as CFString, &titleRef) == .success,
               let title = titleRef as? String, !title.isEmpty {
                sourceAppName = title
            }

            var focusedElemRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focusedElemRef) == .success,
               let focusedElem = Self.axElement(from: focusedElemRef) {
                focusedUIElement = focusedElem
            }
        }

        if let elem = focusedUIElement {
            var selectedTextRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(elem, kAXSelectedTextAttribute as CFString, &selectedTextRef) == .success,
               let selectedText = selectedTextRef as? String,
               !selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                self.lastFocusedAXElement = elem
                self.lastCapturedSelection = selectedText
                self.lastCapturedApp = sourceAppName
                return (selectedText, sourceAppName)
            }
        }

        if allowPasteboardFallback {
            if let pbString = NSPasteboard.general.string(forType: .string),
               !pbString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               pbString.count <= 20_000 {
                self.lastCapturedSelection = pbString
                self.lastCapturedApp = sourceAppName
                return (pbString, sourceAppName)
            }
        }

        return nil
    }

    // MARK: - Replace Selection In Target App
    /// - Parameter pasteboard: the clipboard the ⌘V fallback pastes from. It is
    ///   a parameter so tests can hand over a scratch pasteboard instead of
    ///   overwriting whatever the person was carrying around in their clipboard.
    public func replaceSelectionInTargetApp(with replacementText: String, pasteboard: NSPasteboard = .general) {
        guard !replacementText.isEmpty else { return }
        pasteboard.clearContents()
        pasteboard.setString(replacementText, forType: .string)

        if let elem = lastFocusedAXElement {
            let axStatus = AXUIElementSetAttributeValue(elem, kAXSelectedTextAttribute as CFString, replacementText as CFTypeRef)
            if axStatus == .success {
                return
            }
        }

        if let targetApp = lastCapturedRunningApp {
            targetApp.activate()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
                let src = CGEventSource(stateID: .combinedSessionState)
                let vKeyCode: CGKeyCode = 0x09
                let keyDown = CGEvent(keyboardEventSource: src, virtualKey: vKeyCode, keyDown: true)
                keyDown?.flags = .maskCommand
                let keyUp = CGEvent(keyboardEventSource: src, virtualKey: vKeyCode, keyDown: false)
                keyUp?.flags = .maskCommand

                keyDown?.post(tap: .cghidEventTap)
                keyUp?.post(tap: .cghidEventTap)
            }
        }
    }

    // MARK: - CLI Detection
    public func detectAvailableCLIs() -> [AICLIExecutable] {
        let detected = AICLIExecutable.allCases.filter { resolveCLIPath(for: $0) != nil }
        self.availableCLIs = detected
        return detected
    }

    /// Where a CLI is looked for when only its name is known.
    ///
    /// One list, used both to resolve a known CLI and to turn a stored bare
    /// name into a real path (the removed Ollama preset's migration). Two
    /// copies would drift, and only one of them would keep working.
    public nonisolated static let cliSearchDirectories: [String] = [
        "\(NSHomeDirectory())/.local/bin",
        "/opt/homebrew/bin",
        "/usr/local/bin",
        "\(NSHomeDirectory())/.npm-global/bin",
        "\(NSHomeDirectory())/.cargo/bin",
        "\(NSHomeDirectory())/.optimus/bin",
        "/usr/bin"
    ]

    /// The absolute path of an executable found in the usual places.
    ///
    /// A bare name only: a string containing `/` is the caller's own path and
    /// is not rewritten behind their back.
    public nonisolated static func locateExecutable(named name: String) -> String? {
        guard !name.isEmpty, !name.contains("/") else { return nil }
        for dir in cliSearchDirectories {
            let path = (dir as NSString).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }

    public nonisolated static func resolveCLIPathStatic(
        for executable: AICLIExecutable,
        customPath: String? = nil
    ) -> String? {
        if let custom = customPath?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            let expanded = (custom as NSString).expandingTildeInPath
            if FileManager.default.isExecutableFile(atPath: expanded) {
                return expanded
            }
            if executable == .custom {
                return nil
            }
        }
        if executable == .custom {
            return nil
        }
        let namesToTry: [String] = [executable.executableName]
        let candidateDirs = Self.cliSearchDirectories
        let fm = FileManager.default
        for dir in candidateDirs {
            for name in namesToTry {
                let path = (dir as NSString).appendingPathComponent(name)
                if fm.isExecutableFile(atPath: path) {
                    return path
                }
            }
        }
        if executable == .pi {
            let cellarPi = "/opt/homebrew/Cellar/pi"
            if let versions = try? fm.contentsOfDirectory(atPath: cellarPi) {
                for version in versions.sorted().reversed() {
                    let binaryPath = "\(cellarPi)/\(version)/bin/pi"
                    if fm.isExecutableFile(atPath: binaryPath) {
                        return binaryPath
                    }
                }
            }
        }
        return nil
    }

    public func resolveCLIPath(for executable: AICLIExecutable, customPath: String? = nil) -> String? {
        Self.resolveCLIPathStatic(for: executable, customPath: customPath)
    }

    public nonisolated static func parseArgumentsTemplate(
        template: String,
        prompt: String,
        session: String? = nil,
        model: String? = nil
    ) -> [String] {
        let trimmed = template.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [prompt] }

        var tokens: [String] = []
        var currentToken = ""
        var inSingleQuote = false
        var inDoubleQuote = false
        var isEscaped = false

        for char in trimmed {
            if isEscaped {
                currentToken.append(char)
                isEscaped = false
            } else if char == "\\" {
                isEscaped = true
            } else if char == "'" && !inDoubleQuote {
                inSingleQuote.toggle()
            } else if char == "\"" && !inSingleQuote {
                inDoubleQuote.toggle()
            } else if char.isWhitespace && !inSingleQuote && !inDoubleQuote {
                if !currentToken.isEmpty {
                    tokens.append(currentToken)
                    currentToken = ""
                }
            } else {
                currentToken.append(char)
            }
        }
        if !currentToken.isEmpty {
            tokens.append(currentToken)
        }

        var replacedAny = false
        var args: [String] = []
        for token in tokens {
            let tokenWithSession = token
                .replacingOccurrences(of: "{session}", with: session ?? "")
                .replacingOccurrences(of: "{model}", with: model ?? "")
            if tokenWithSession.contains("{prompt}") {
                args.append(tokenWithSession.replacingOccurrences(of: "{prompt}", with: prompt))
                replacedAny = true
            } else {
                args.append(tokenWithSession)
            }
        }
        if !replacedAny {
            args.append(prompt)
        }
        return args
    }

    public nonisolated func parseArgumentsTemplate(template: String, prompt: String) -> [String] {
        Self.parseArgumentsTemplate(template: template, prompt: prompt)
    }

    // MARK: - Attachment Ingestion
    public func makeAttachment(from url: URL) -> AIAttachmentItem? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return nil }
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              let fileSize = attrs[.size] as? Int else {
            return nil
        }
        guard fileSize <= AIAttachmentBudget.maxTotalBytes else { return nil }

        let ext = url.pathExtension.lowercased()
        let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "svg", "bmp"]
        let codeExtensions: Set<String> = [
            "swift", "py", "js", "ts", "jsx", "tsx", "c", "cpp", "h", "hpp",
            "m", "mm", "rs", "go", "java", "kt", "rb", "php", "sh", "bash",
            "zsh", "lua", "sql", "html", "css", "json", "yaml", "yml", "toml", "xml"
        ]
        let textExtensions: Set<String> = ["txt", "md", "markdown", "rtf", "log", "csv", "tsv"]

        let kind: AIAttachmentItem.Kind
        if imageExtensions.contains(ext) {
            kind = .image
        } else if codeExtensions.contains(ext) {
            kind = .code
        } else if textExtensions.contains(ext) {
            kind = .text
        } else {
            kind = .file
        }

        var textPreview: String? = nil
        if kind == .code || kind == .text {
            if let string = try? String(contentsOf: url, encoding: .utf8) {
                textPreview = String(string.prefix(AIAttachmentBudget.maxTextSnippetChars))
            }
        }

        return AIAttachmentItem(
            name: url.path,
            kind: kind,
            filePath: url.path,
            textPreview: textPreview,
            byteSize: fileSize
        )
    }

    // MARK: - Endpoint URL Resolution
    /// The model name a streaming event reports, if it reports one.
    ///
    /// Two shapes, because the providers disagree: OpenAI-compatible servers put
    /// a top-level `model` on every chunk, while Anthropic names it once, nested
    /// inside `message_start.message.model`.
    ///
    /// What the server says wins over what was requested. A proxy, a router, or
    /// this code's own auto-heal can all pick a different model than the one
    /// asked for, and the answer's attribution is the only place that shows it.
    public nonisolated static func servedModelName(in event: [String: Any]) -> String? {
        if let message = event["message"] as? [String: Any],
           let nested = message["model"] as? String,
           !nested.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return nested
        }
        if let reported = event["model"] as? String,
           !reported.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return reported
        }
        return nil
    }

    public nonisolated static func resolveOpenAIChatCompletionsURL(baseURL: String?, provider: AIProviderKind) -> URL? {
        var trimmed = (baseURL ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            trimmed = provider == .httpOllama ? "http://localhost:11434" : "https://api.openai.com/v1"
        }
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }

        if trimmed.hasSuffix("/chat/completions") {
            return URL(string: trimmed)
        } else if trimmed.hasSuffix("/v1") || trimmed.hasSuffix("/v1beta/openai") || trimmed.hasSuffix("/v4") || trimmed.hasSuffix("/v3") {
            return URL(string: "\(trimmed)/chat/completions")
        } else {
            return URL(string: "\(trimmed)/v1/chat/completions")
        }
    }

    public nonisolated static func resolveAnthropicMessagesURL(baseURL: String?) -> URL? {
        var trimmed = (baseURL ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            trimmed = "https://api.anthropic.com/v1/messages"
        }
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }

        if trimmed.hasSuffix("/messages") {
            return URL(string: trimmed)
        } else if trimmed.hasSuffix("/v1") {
            return URL(string: "\(trimmed)/messages")
        } else {
            return URL(string: "\(trimmed)/v1/messages")
        }
    }

    // MARK: - Multi-Provider Streaming

    /// Attribution for answers that never left the machine's own model.
    ///
    /// Used for the on-device path *and* for the two silent fallbacks into it
    /// (no API key, no CLI installed). Without it those replies would be
    /// labelled with the provider that was requested, which is exactly the
    /// wrong information — the whole point of showing a model is noticing when
    /// it is not the one you picked.
    public static let appleOnDeviceModelName = "Apple Intelligence (on-device)"

    /// True when the provider/endpoint pair requires a non-empty API key before opening a stream.
    /// Loopback OpenAI-compatible endpoints (local Ollama, LM Studio, mlx-lm, vLLM) run keyless.
    public nonisolated static func requiresAPIKey(provider: AIProviderKind, endpoint: String?) -> Bool {
        switch provider {
        case .httpOpenAI:
            return !AIProviderCapabilities.isLoopbackURL(endpoint)
        case .httpAnthropic:
            return true
        case .appleIntelligence, .localCLI, .httpOllama:
            return false
        }
    }

    private func beginStreamScope() {
        activeStreamCount += 1
        isStreaming = activeStreamCount > 0
    }

    private func endStreamScope() {
        activeStreamCount = max(0, activeStreamCount - 1)
        isStreaming = activeStreamCount > 0
    }

    /// Primary narrow execution interface taking one resolved `AIExecutionRequest`.
    @discardableResult
    public func streamChat(
        _ request: AIExecutionRequest,
        onCLISessionId: (@Sendable (String) -> Void)? = nil,
        onServedModel: (@Sendable (String) -> Void)? = nil,
        onChunk: (@Sendable (String) -> Void)? = nil
    ) async throws -> String {
        if let transport {
            beginStreamScope()
            defer { endStreamScope() }
            return try await transport(request, onCLISessionId, onServedModel, onChunk)
        }
        return try await streamChat(
            messages: request.messages,
            provider: request.settings.provider,
            cliExecutable: request.settings.cli,
            customCLIPath: request.settings.customCLIPath,
            customCLIArguments: request.settings.customCLIArguments,
            customCLIArgumentsAreInferred: request.settings.customCLIArgumentsAreInferred,
            discoveredCLIContract: request.settings.discoveredCLIContract,
            apiKey: request.settings.apiKey,
            endpoint: request.settings.endpoint,
            model: request.settings.model,
            maxTokens: request.settings.maxTokens,
            targetLanguage: request.targetLanguage,
            systemPromptOverride: request.systemPromptOverride,
            skillDirectories: request.skillDirectories,
            mcpConfigPath: request.mcpConfigPath,
            resumeCLISessionId: request.resumeCLISessionId,
            toolSession: request.toolSession,
            onCLISessionId: onCLISessionId,
            onServedModel: onServedModel,
            onChunk: onChunk
        )
    }

    @discardableResult
    public func streamChat(
        messages: [AIChatMessage],
        provider: AIProviderKind,
        cliExecutable: AICLIExecutable = .claude,
        customCLIPath: String? = nil,
        customCLIArguments: String? = nil,
        customCLIArgumentsAreInferred: Bool = false,
        discoveredCLIContract: CLIDiscoveredContract? = nil,
        apiKey: String? = nil,
        endpoint: String? = nil,
        model: String? = nil,
        maxTokens: Int? = nil,
        targetLanguage: String = "Auto (Chinese <-> English)",
        systemPromptOverride: String? = nil,
        skillDirectories: [String] = [],
        mcpConfigPath: String? = nil,
        resumeCLISessionId: String? = nil,
        toolSession: AIToolExecutionSession? = nil,
        onCLISessionId: (@Sendable (String) -> Void)? = nil,
        onServedModel: (@Sendable (String) -> Void)? = nil,
        onChunk: (@Sendable (String) -> Void)? = nil
    ) async throws -> String {
        if let transport {
            let settings = AISettingsSnapshot(
                provider: provider,
                cli: cliExecutable,
                customCLIPath: customCLIPath,
                customCLIArguments: customCLIArguments,
                customCLIArgumentsAreInferred: customCLIArgumentsAreInferred,
                discoveredCLIContract: discoveredCLIContract,
                apiKey: apiKey,
                endpoint: endpoint,
                model: model,
                maxTokens: maxTokens
            )
            let req = AIExecutionRequest(
                messages: messages,
                settings: settings,
                targetLanguage: targetLanguage,
                systemPromptOverride: systemPromptOverride,
                skillDirectories: skillDirectories,
                mcpConfigPath: mcpConfigPath,
                resumeCLISessionId: resumeCLISessionId,
                toolSession: toolSession
            )
            beginStreamScope()
            defer { endStreamScope() }
            return try await transport(req, onCLISessionId, onServedModel, onChunk)
        }
        beginStreamScope()
        defer { endStreamScope() }

        DiagnosticLogger.shared.info("AI", "Request started: provider=\(provider.displayName), model=\(model ?? "default")")
        // Providers that take the whole history (HTTP) fail at the endpoint
        // once a long chat crosses the model's window. Trim here, where every
        // provider goes through, so the newest turn and the system prompt
        // always survive.
        let systemPrompt = systemPromptOverride
            ?? messages.last?.systemPromptOverride
            ?? messages.last?.quickAction?.buildSystemPrompt(targetLanguage: targetLanguage)
        let clearedMessages = AIContextBudget.clearingStaleToolOutputs(in: messages)
        let messages = AIContextBudget.fitting(
            clearedMessages,
            systemPrompt: systemPrompt,
            provider: provider
        )
        do {
            let result: String
            switch provider {
            case .appleIntelligence:
                #if canImport(FoundationModels)
                if #available(macOS 26.0, *),
                   !PurahWorkspaceStore.isTestingEnvironment,
                   SystemLanguageModel.default.availability == .available {
                    result = try await streamNativeAppleIntelligence(
                        messages: messages,
                        targetLanguage: targetLanguage,
                        systemPromptOverride: systemPromptOverride,
                        onChunk: onChunk
                    )
                    // The on-device model has no request-time identifier; the
                    // platform names it once.
                    onServedModel?(Self.appleOnDeviceModelName)
                } else if PurahWorkspaceStore.isTestingEnvironment {
                    result = try await streamSimulatedAppleIntelligence(
                        messages: messages,
                        targetLanguage: targetLanguage,
                        systemPromptOverride: systemPromptOverride,
                        onChunk: onChunk
                    )
                } else {
                    throw AIAssistantError.modelUnavailable(
                        "Apple Intelligence is unavailable on this Mac."
                    )
                }
                #else
                if PurahWorkspaceStore.isTestingEnvironment {
                    result = try await streamSimulatedAppleIntelligence(
                        messages: messages,
                        targetLanguage: targetLanguage,
                        systemPromptOverride: systemPromptOverride,
                        onChunk: onChunk
                    )
                } else {
                    throw AIAssistantError.modelUnavailable(
                        "Apple Intelligence requires macOS 26 or later with Apple Intelligence enabled."
                    )
                }
                #endif

            case .httpOpenAI, .httpOllama:
                let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
                let missingRequiredKey = Self.requiresAPIKey(provider: provider, endpoint: endpoint)
                    && (key == nil || key?.isEmpty == true)
                if missingRequiredKey && httpDataTransport == nil {
                    if PurahWorkspaceStore.isTestingEnvironment {
                        result = try await streamSimulatedAppleIntelligence(
                            messages: messages,
                            targetLanguage: targetLanguage,
                            systemPromptOverride: systemPromptOverride,
                            onChunk: onChunk
                        )
                    } else {
                        throw AIAssistantError.missingApiKey(provider: provider.displayName)
                    }
                } else {
                    result = try await streamOpenAICompatible(
                        messages: messages,
                        provider: provider,
                        apiKey: key,
                        endpoint: endpoint,
                        model: model,
                        maxTokens: maxTokens,
                        targetLanguage: targetLanguage,
                        systemPromptOverride: systemPromptOverride,
                        toolSession: toolSession,
                        onServedModel: onServedModel,
                        onChunk: onChunk
                    )
                }

            case .httpAnthropic:
                let key = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
                if (key == nil || key?.isEmpty == true) && httpDataTransport == nil {
                    if PurahWorkspaceStore.isTestingEnvironment {
                        result = try await streamSimulatedAppleIntelligence(
                            messages: messages,
                            targetLanguage: targetLanguage,
                            systemPromptOverride: systemPromptOverride,
                            onChunk: onChunk
                        )
                    } else {
                        throw AIAssistantError.missingApiKey(provider: provider.displayName)
                    }
                } else {
                    result = try await streamAnthropic(
                        messages: messages,
                        apiKey: key ?? "",
                        endpoint: endpoint,
                        model: model,
                        maxTokens: maxTokens,
                        targetLanguage: targetLanguage,
                        systemPromptOverride: systemPromptOverride,
                        toolSession: toolSession,
                        onServedModel: onServedModel,
                        onChunk: onChunk
                    )
                }

            case .localCLI:
                if let cliPath = resolveCLIPath(for: cliExecutable, customPath: customCLIPath) {
                    result = try await streamLocalCLI(
                        cliPath: cliPath,
                        executable: cliExecutable,
                        customCLIArguments: customCLIArguments,
                        customCLIArgumentsAreInferred: customCLIArgumentsAreInferred,
                        discoveredContract: discoveredCLIContract,
                        messages: messages,
                        model: model,
                        targetLanguage: targetLanguage,
                        systemPromptOverride: systemPromptOverride,
                        skillDirectories: skillDirectories,
                        mcpConfigPath: mcpConfigPath,
                        resumeSessionId: resumeCLISessionId,
                        onSessionID: onCLISessionId,
                        onChunk: onChunk
                    )
                    // A CLI agent spawns whatever model its own configuration
                    // names; the host never learns which, so it does not invent one.
                    onServedModel?(cliExecutable.displayName)
                } else if PurahWorkspaceStore.isTestingEnvironment {
                    result = try await streamSimulatedAppleIntelligence(
                        messages: messages,
                        targetLanguage: targetLanguage,
                        systemPromptOverride: systemPromptOverride,
                        onChunk: onChunk
                    )
                } else {
                    throw AIAssistantError.cliNotFound(executable: cliExecutable.displayName)
                }
            }
            DiagnosticLogger.shared.info("AI", "Request completed: provider=\(provider.displayName), chars=\(result.count)")
            return result
        } catch {
            DiagnosticLogger.shared.error("AI", "Request failed: provider=\(provider.displayName), error=\(error.localizedDescription)")
            throw error
        }
    }

    private struct OpenAIToolCallAccumulator: Sendable {
        var index: Int
        var id: String = ""
        var name: String = ""
        var arguments: String = ""
    }

    /// True when an OpenAI-compatible server returns HTTP 400 indicating `tools` / function-calling
    /// is unsupported by the model or gateway, as opposed to an auth or context-window failure.
    public nonisolated static func isToolsUnsupportedErrorBody(_ body: String) -> Bool {
        let lower = body.lowercased()
        guard !lower.isEmpty else { return false }
        if lower.contains("invalid_api_key") || lower.contains("context_length") || lower.contains("maximum context") {
            return false
        }
        let mentionsTools = lower.contains("tool") || lower.contains("function")
        let mentionsUnsupported = lower.contains("not support")
            || lower.contains("unsupported")
            || lower.contains("does not support")
            || lower.contains("unknown field")
            || lower.contains("unrecognized")
            || lower.contains("not implemented")
            || lower.contains("not allowed")
        return mentionsTools && mentionsUnsupported
    }

    private nonisolated static func mergeOpenAIToolCalls(
        from rawToolCalls: [[String: Any]],
        into table: inout [Int: OpenAIToolCallAccumulator]
    ) {
        for (pos, rawTC) in rawToolCalls.enumerated() {
            let idx = (rawTC["index"] as? Int) ?? pos
            var acc = table[idx] ?? OpenAIToolCallAccumulator(index: idx)
            if let callId = rawTC["id"] as? String, !callId.isEmpty {
                acc.id = callId
            }
            if let fn = rawTC["function"] as? [String: Any] {
                if let namePart = fn["name"] as? String, !namePart.isEmpty {
                    if acc.name.isEmpty {
                        acc.name = namePart
                    } else if acc.name != namePart {
                        acc.name.append(namePart)
                    }
                }
                if let argPart = fn["arguments"] as? String {
                    acc.arguments.append(argPart)
                } else if let argDict = fn["arguments"] as? [String: Any],
                          JSONSerialization.isValidJSONObject(argDict),
                          let data = try? JSONSerialization.data(withJSONObject: argDict),
                          let serialized = String(data: data, encoding: .utf8) {
                    acc.arguments = serialized
                }
            }
            table[idx] = acc
        }
    }

    private nonisolated static func wireText(for message: AIChatMessage, expandedText: String) -> String {
        guard message.role == .assistant, !message.toolSteps.isEmpty else {
            return expandedText
        }
        let stepLines = message.toolSteps.map { step -> String in
            let argsPart = step.argumentsSummary.isEmpty ? "" : "(\(step.argumentsSummary))"
            return "- \(step.qualifiedName)\(argsPart): \(step.resultPreview)"
        }
        let traceBlock = "[Tool steps]\n" + stepLines.joined(separator: "\n")
        if expandedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return traceBlock
        }
        return expandedText + "\n\n" + traceBlock
    }

    private func streamOpenAICompatible(
        messages: [AIChatMessage],
        provider: AIProviderKind,
        apiKey: String?,
        endpoint: String?,
        model: String?,
        maxTokens: Int? = nil,
        targetLanguage: String,
        systemPromptOverride: String? = nil,
        toolSession: AIToolExecutionSession? = nil,
        onServedModel: (@Sendable (String) -> Void)? = nil,
        onChunk: (@Sendable (String) -> Void)?
    ) async throws -> String {
        guard let url = Self.resolveOpenAIChatCompletionsURL(baseURL: endpoint, provider: provider) else {
            throw AIAssistantError.invalidEndpoint
        }

        var selectedModel = model?.isEmpty == false ? model! : (provider == .httpOllama ? "llama3.2" : "gpt-4o-mini")

        let effectiveSystemPrompt = systemPromptOverride ?? messages.last?.systemPromptOverride ?? messages.last?.quickAction?.buildSystemPrompt(targetLanguage: targetLanguage)

        func buildWireMessages(acceptsImages: Bool) -> (payload: [[String: Any]], sentInlineImages: Bool) {
            var built: [[String: Any]] = []
            var sentImages = false
            if let systemPrompt = effectiveSystemPrompt, !systemPrompt.isEmpty {
                built.append([
                    "role": "system",
                    "content": systemPrompt
                ])
            }
            for msg in messages {
                if msg.isChapterBoundary || msg.role == .system { continue }
                let expansion = AIAttachmentEncoder.expand(msg, modelAcceptsImages: acceptsImages)
                var expandedText = expansion.text
                if !acceptsImages {
                    expandedText = expandedText.replacingOccurrences(
                        of: "Window Screenshot: Attached inline as an image.",
                        with: "Window Screenshot: Transcribed locally via OCR."
                    )
                }
                let wireContent = Self.wireText(for: msg, expandedText: expandedText)
                let trimmedContent = wireContent.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmedContent.isEmpty || (msg.role == .assistant && msg.isError) {
                    continue
                }
                if provider == .httpOllama {
                    var entry: [String: Any] = ["role": msg.role.rawValue, "content": wireContent]
                    if !expansion.images.isEmpty {
                        entry["images"] = expansion.images.map(\.base64)
                        sentImages = true
                    }
                    built.append(entry)
                } else if expansion.images.isEmpty {
                    built.append([
                        "role": msg.role.rawValue,
                        "content": wireContent
                    ])
                } else {
                    var parts: [[String: Any]] = [["type": "text", "text": wireContent]]
                    for image in expansion.images {
                        parts.append([
                            "type": "image_url",
                            "image_url": ["url": "data:\(image.mediaType);base64,\(image.base64)"]
                        ])
                    }
                    sentImages = true
                    built.append(["role": msg.role.rawValue, "content": parts])
                }
            }
            return (built, sentImages)
        }

        let initialWire = buildWireMessages(acceptsImages: provider.acceptsImages(model: selectedModel))
        var formattedMessages = initialWire.payload
        var sentInlineImages = initialWire.sentInlineImages

        let maxToolRounds = toolSession?.maxRounds ?? AIToolExecutionSession.defaultMaxRounds
        var toolsEnabled = (toolSession?.tools.isEmpty == false)
        let serializedTools: [[String: Any]] = toolSession?.tools.map { $0.toOpenAIToolObject() } ?? []

        var fullAccumulated = ""
        var servedModel: String?

        for round in 0...maxToolRounds {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            if let apiKey = apiKey, !apiKey.isEmpty {
                request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            }

            var bodyPayload: [String: Any] = [
                "model": selectedModel,
                "messages": formattedMessages,
                "stream": true
            ]
            if let maxTokens, maxTokens > 0 {
                bodyPayload["max_tokens"] = maxTokens
            }
            let sendingToolsThisRound = toolsEnabled && round < maxToolRounds && !serializedTools.isEmpty
            if sendingToolsThisRound {
                bodyPayload["tools"] = serializedTools
            }

            request.httpBody = try JSONSerialization.data(withJSONObject: bodyPayload, options: [.sortedKeys])

            func recoverableStatuses(allowToolsFallback: Bool, allowImageFallback: Bool) -> Set<Int> {
                var statuses: Set<Int> = []
                if allowToolsFallback { statuses.insert(400) }
                if allowImageFallback {
                    statuses.insert(400)
                    statuses.insert(422)
                }
                return statuses
            }

            var streamOutcome = try await openHTTPStream(
                request,
                allow404: round == 0,
                capturedErrorStatuses: round == 0
                    ? recoverableStatuses(allowToolsFallback: sendingToolsThisRound, allowImageFallback: sentInlineImages)
                    : []
            )

            // Only a model that the server does not know is healed, which OpenAI reports as 404.
            if streamOutcome.statusCode == 404 && round == 0 {
                let discoveredModels = try? await fetchAvailableModels(provider: provider, baseURL: endpoint ?? "", apiKey: apiKey ?? "")
                if let fallbackModel = discoveredModels?.first, fallbackModel != selectedModel {
                    DiagnosticLogger.shared.info("AI", "Auto-healing model error 404 from '\(selectedModel)' to '\(fallbackModel)'")
                    selectedModel = fallbackModel
                    bodyPayload["model"] = fallbackModel
                    request.httpBody = try JSONSerialization.data(withJSONObject: bodyPayload)
                    streamOutcome = try await openHTTPStream(
                        request,
                        allow404: false,
                        capturedErrorStatuses: recoverableStatuses(
                            allowToolsFallback: sendingToolsThisRound,
                            allowImageFallback: sentInlineImages
                        )
                    )
                }
            }

            if streamOutcome.statusCode == 400
                && sendingToolsThisRound
                && round == 0
                && Self.isToolsUnsupportedErrorBody(streamOutcome.errorBody ?? "") {
                DiagnosticLogger.shared.info("AI", "Endpoint rejected 'tools' with HTTP 400; falling back without tools")
                toolsEnabled = false
                bodyPayload.removeValue(forKey: "tools")
                request.httpBody = try JSONSerialization.data(withJSONObject: bodyPayload, options: [.sortedKeys])
                streamOutcome = try await openHTTPStream(
                    request,
                    allow404: false,
                    capturedErrorStatuses: recoverableStatuses(
                        allowToolsFallback: false,
                        allowImageFallback: sentInlineImages
                    )
                )
            }

            if (streamOutcome.statusCode == 400 || streamOutcome.statusCode == 422)
                && sentInlineImages
                && round == 0 {
                DiagnosticLogger.shared.info(
                    "AI",
                    "Endpoint rejected multimodal payload with HTTP \(streamOutcome.statusCode); retrying once with local Vision OCR text"
                )
                let fallbackWire = buildWireMessages(acceptsImages: false)
                formattedMessages = fallbackWire.payload
                sentInlineImages = false
                bodyPayload["messages"] = formattedMessages
                request.httpBody = try JSONSerialization.data(withJSONObject: bodyPayload, options: [.sortedKeys])
                let canStillFallbackTools = toolsEnabled && sendingToolsThisRound
                streamOutcome = try await openHTTPStream(
                    request,
                    allow404: false,
                    capturedErrorStatuses: recoverableStatuses(
                        allowToolsFallback: canStillFallbackTools,
                        allowImageFallback: false
                    )
                )
                if streamOutcome.statusCode == 400
                    && canStillFallbackTools
                    && Self.isToolsUnsupportedErrorBody(streamOutcome.errorBody ?? "") {
                    DiagnosticLogger.shared.info("AI", "Endpoint rejected 'tools' with HTTP 400 after OCR fallback; falling back without tools")
                    toolsEnabled = false
                    bodyPayload.removeValue(forKey: "tools")
                    request.httpBody = try JSONSerialization.data(withJSONObject: bodyPayload, options: [.sortedKeys])
                    streamOutcome = try await openHTTPStream(
                        request,
                        allow404: false,
                        capturedErrorStatuses: []
                    )
                }
            }

            if streamOutcome.statusCode >= 400 {
                throw AIAssistantError.invalidResponse(statusCode: streamOutcome.statusCode)
            }
            guard let lineStream = streamOutcome.lines else {
                throw AIAssistantError.invalidResponse(statusCode: streamOutcome.statusCode)
            }

            var roundVisibleContent = ""
            var roundEmittedAnyText = false
            var rawJSONFallbackBuffer = ""
            var toolCallsByIndex: [Int: OpenAIToolCallAccumulator] = [:]

            func emitRoundChunk(_ chunkText: String) {
                guard !chunkText.isEmpty else { return }
                if !roundEmittedAnyText,
                   !fullAccumulated.isEmpty,
                   !fullAccumulated.hasSuffix("\n"),
                   !chunkText.hasPrefix("\n") {
                    fullAccumulated.append("\n\n")
                    onChunk?("\n\n")
                }
                roundEmittedAnyText = true
                fullAccumulated.append(chunkText)
                onChunk?(chunkText)
            }

            for try await line in lineStream {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.hasPrefix("data:") else {
                    if !trimmed.isEmpty {
                        rawJSONFallbackBuffer.append(line + "\n")
                    }
                    continue
                }
                let payload = trimmed.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines)
                if payload == "[DONE]" { break }

                guard let data = payload.data(using: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    continue
                }
                if servedModel == nil,
                   let reported = Self.servedModelName(in: json) {
                    servedModel = reported
                }
                guard let choices = json["choices"] as? [[String: Any]],
                      let firstChoice = choices.first else {
                    continue
                }

                let delta = (firstChoice["delta"] as? [String: Any]) ?? (firstChoice["message"] as? [String: Any]) ?? [:]

                if let rawToolCalls = delta["tool_calls"] as? [[String: Any]] {
                    Self.mergeOpenAIToolCalls(from: rawToolCalls, into: &toolCallsByIndex)
                }

                var chunkText = ""
                let reasoning = (delta["reasoning_content"] as? String) ?? (delta["reasoning"] as? String)
                if let reasoning = reasoning, !reasoning.isEmpty {
                    chunkText.append("<think>\(reasoning)</think>")
                }
                if let content = delta["content"] as? String, !content.isEmpty {
                    roundVisibleContent.append(content)
                    chunkText.append(content)
                }

                emitRoundChunk(chunkText)
            }

            // Fallback for non-SSE JSON responses (e.g. servers returning standard choices array instead of event stream)
            if !roundEmittedAnyText && toolCallsByIndex.isEmpty, !rawJSONFallbackBuffer.isEmpty {
                if let data = rawJSONFallbackBuffer.data(using: .utf8),
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    if servedModel == nil,
                       let reported = Self.servedModelName(in: json) {
                        servedModel = reported
                    }
                    if let choices = json["choices"] as? [[String: Any]],
                       let firstChoice = choices.first {
                        var fallbackText = ""
                        if let message = firstChoice["message"] as? [String: Any] {
                            if let rawToolCalls = message["tool_calls"] as? [[String: Any]] {
                                Self.mergeOpenAIToolCalls(from: rawToolCalls, into: &toolCallsByIndex)
                            }
                            let reasoning = (message["reasoning_content"] as? String) ?? (message["reasoning"] as? String)
                            if let reasoning = reasoning, !reasoning.isEmpty {
                                fallbackText.append("<think>\(reasoning)</think>")
                            }
                            if let content = message["content"] as? String, !content.isEmpty {
                                roundVisibleContent.append(content)
                                fallbackText.append(content)
                            }
                        } else if let text = firstChoice["text"] as? String, !text.isEmpty {
                            roundVisibleContent.append(text)
                            fallbackText.append(text)
                        }

                        emitRoundChunk(fallbackText)
                    }
                }
            }

            let resolvedToolCalls: [OpenAIToolCallAccumulator] = toolCallsByIndex.values
                .sorted { $0.index < $1.index }
                .compactMap { tc in
                    let cleanName = tc.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !cleanName.isEmpty else { return nil }
                    var copy = tc
                    copy.name = cleanName
                    if copy.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        copy.id = "call_\(round)_\(copy.index)"
                    }
                    return copy
                }

            if !resolvedToolCalls.isEmpty,
               round < maxToolRounds,
               toolsEnabled,
               let toolSession {
                var assistantTurn: [String: Any] = [
                    "role": "assistant",
                    "tool_calls": resolvedToolCalls.map { tc in
                        [
                            "id": tc.id,
                            "type": "function",
                            "function": [
                                "name": tc.name,
                                "arguments": tc.arguments.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "{}" : tc.arguments
                            ] as [String: Any]
                        ] as [String: Any]
                    }
                ]
                if roundVisibleContent.isEmpty {
                    assistantTurn["content"] = provider == .httpOllama ? "" : NSNull()
                } else {
                    assistantTurn["content"] = roundVisibleContent
                }
                formattedMessages.append(assistantTurn)

                for tc in resolvedToolCalls {
                    let argsJSON = tc.arguments.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "{}" : tc.arguments
                    let outcome = await toolSession.execute(
                        AIToolCallRequest(
                            callId: tc.id,
                            qualifiedName: tc.name,
                            argumentsJSON: argsJSON
                        )
                    )
                    formattedMessages.append([
                        "role": "tool",
                        "tool_call_id": tc.id,
                        "content": outcome.content
                    ])
                }
                continue
            }

            break
        }

        // A server that reports nothing gets the string that was requested —
        // the best available answer, and the one the user chose.
        onServedModel?(servedModel ?? selectedModel)

        return fullAccumulated
    }

    private struct AnthropicToolBlockAccumulator: Sendable {
        var index: Int
        var id: String
        var name: String
        var initialInputJSON: String?
        var partialJSON: String = ""
    }

    /// Extracts one streamable text or thinking delta from a parsed Anthropic SSE JSON event.
    /// Extended thinking deltas (`thinking_delta`) are wrapped in `<think>…</think>` so
    /// `AIThinkAndChoicesParser` renders them identically to OpenAI/DeepSeek reasoning streams.
    public nonisolated static func parseAnthropicSSEEvent(_ json: [String: Any]) -> String? {
        guard let type = json["type"] as? String,
              type == "content_block_delta",
              let delta = json["delta"] as? [String: Any] else {
            return nil
        }
        if (delta["type"] as? String) == "thinking_delta",
           let thinking = delta["thinking"] as? String,
           !thinking.isEmpty {
            return "<think>\(thinking)</think>"
        }
        if let text = delta["text"] as? String, !text.isEmpty {
            return text
        }
        return nil
    }

    private func streamAnthropic(
        messages: [AIChatMessage],
        apiKey: String,
        endpoint: String?,
        model: String?,
        maxTokens: Int? = nil,
        targetLanguage: String,
        systemPromptOverride: String? = nil,
        toolSession: AIToolExecutionSession? = nil,
        onServedModel: (@Sendable (String) -> Void)? = nil,
        onChunk: (@Sendable (String) -> Void)?
    ) async throws -> String {
        guard let url = Self.resolveAnthropicMessagesURL(baseURL: endpoint) else {
            throw AIAssistantError.invalidEndpoint
        }

        let selectedModel = model?.isEmpty == false ? model! : "claude-3-5-sonnet-20241022"

        var systemPrompt: String? = systemPromptOverride ?? messages.last?.systemPromptOverride
        if systemPrompt == nil, let action = messages.last?.quickAction {
            systemPrompt = action.buildSystemPrompt(targetLanguage: targetLanguage)
        }

        var formattedMessages: [[String: Any]] = []
        let acceptsImages = AIProviderKind.httpAnthropic.acceptsImages()
        for msg in messages where msg.role != .system && !msg.isChapterBoundary {
            let expansion = AIAttachmentEncoder.expand(msg, modelAcceptsImages: acceptsImages)
            let wireContent = Self.wireText(for: msg, expandedText: expansion.text)
            let trimmedContent = wireContent.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedContent.isEmpty || (msg.role == .assistant && msg.isError) {
                continue
            }
            let role = msg.role == .assistant ? "assistant" : "user"
            if expansion.images.isEmpty {
                formattedMessages.append(["role": role, "content": wireContent])
            } else {
                var parts: [[String: Any]] = [["type": "text", "text": wireContent]]
                for image in expansion.images {
                    parts.append([
                        "type": "image",
                        "source": [
                            "type": "base64",
                            "media_type": image.mediaType,
                            "data": image.base64,
                        ],
                    ])
                }
                formattedMessages.append(["role": role, "content": parts])
            }
        }

        let resolvedMaxTokens = (maxTokens ?? AIHTTPProviderProfile.defaultAnthropicMaxTokens) > 0
            ? (maxTokens ?? AIHTTPProviderProfile.defaultAnthropicMaxTokens)
            : AIHTTPProviderProfile.defaultAnthropicMaxTokens
        let maxToolRounds = toolSession?.maxRounds ?? AIToolExecutionSession.defaultMaxRounds
        var anthropicTools: [[String: Any]] = toolSession?.tools.map { $0.toAnthropicToolObject() } ?? []
        if !anthropicTools.isEmpty {
            var lastTool = anthropicTools[anthropicTools.count - 1]
            lastTool["cache_control"] = ["type": "ephemeral"]
            anthropicTools[anthropicTools.count - 1] = lastTool
        }

        var fullAccumulated = ""
        var servedModel: String?

        for round in 0...maxToolRounds {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")

            var bodyPayload: [String: Any] = [
                "model": selectedModel,
                "max_tokens": resolvedMaxTokens,
                "stream": true,
                "messages": formattedMessages
            ]
            if let systemPrompt = systemPrompt, !systemPrompt.isEmpty {
                bodyPayload["system"] = [
                    [
                        "type": "text",
                        "text": systemPrompt,
                        "cache_control": ["type": "ephemeral"]
                    ] as [String: Any]
                ]
            }
            if !anthropicTools.isEmpty {
                bodyPayload["tools"] = anthropicTools
            }

            request.httpBody = try JSONSerialization.data(withJSONObject: bodyPayload, options: [.sortedKeys])

            let streamOutcome = try await openHTTPStream(request, allow404: false, capturedErrorStatuses: [])
            if streamOutcome.statusCode >= 400 {
                throw AIAssistantError.invalidResponse(statusCode: streamOutcome.statusCode)
            }
            guard let lineStream = streamOutcome.lines else {
                throw AIAssistantError.invalidResponse(statusCode: streamOutcome.statusCode)
            }

            var roundVisibleText = ""
            var roundEmittedAnyText = false
            var stopReason: String? = nil
            var toolBlocksByIndex: [Int: AnthropicToolBlockAccumulator] = [:]

            for try await line in lineStream {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.hasPrefix("data:") else { continue }
                let payload = trimmed.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines)

                guard let data = payload.data(using: .utf8),
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    continue
                }

                // Anthropic reports the model once, in `message_start`.
                if servedModel == nil,
                   let reported = Self.servedModelName(in: json) {
                    servedModel = reported
                }

                let eventType = json["type"] as? String
                if eventType == "content_block_start",
                   let idx = json["index"] as? Int,
                   let block = json["content_block"] as? [String: Any] {
                    if (block["type"] as? String) == "tool_use" {
                        let id = (block["id"] as? String) ?? "toolu_\(round)_\(idx)"
                        let name = (block["name"] as? String) ?? ""
                        var initialJSON: String? = nil
                        if let inputDict = block["input"] as? [String: Any],
                           !inputDict.isEmpty,
                           JSONSerialization.isValidJSONObject(inputDict),
                           let d = try? JSONSerialization.data(withJSONObject: inputDict),
                           let s = String(data: d, encoding: .utf8) {
                            initialJSON = s
                        }
                        toolBlocksByIndex[idx] = AnthropicToolBlockAccumulator(
                            index: idx,
                            id: id,
                            name: name,
                            initialInputJSON: initialJSON
                        )
                    }
                } else if eventType == "content_block_delta",
                          let delta = json["delta"] as? [String: Any],
                          (delta["type"] as? String) == "input_json_delta",
                          let idx = json["index"] as? Int,
                          let partial = delta["partial_json"] as? String {
                    toolBlocksByIndex[idx]?.partialJSON.append(partial)
                } else if eventType == "message_delta",
                          let delta = json["delta"] as? [String: Any],
                          let sr = delta["stop_reason"] as? String {
                    stopReason = sr
                }

                if let chunk = Self.parseAnthropicSSEEvent(json) {
                    if let delta = json["delta"] as? [String: Any],
                       (delta["type"] as? String) != "thinking_delta",
                       let rawText = delta["text"] as? String {
                        roundVisibleText.append(rawText)
                    }
                    if !roundEmittedAnyText,
                       !fullAccumulated.isEmpty,
                       !fullAccumulated.hasSuffix("\n"),
                       !chunk.hasPrefix("\n") {
                        fullAccumulated.append("\n\n")
                        onChunk?("\n\n")
                    }
                    roundEmittedAnyText = true
                    fullAccumulated.append(chunk)
                    onChunk?(chunk)
                }
            }

            let resolvedToolUses = toolBlocksByIndex.values
                .sorted { $0.index < $1.index }
                .filter { !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

            if !resolvedToolUses.isEmpty,
               (stopReason == nil || stopReason == "tool_use"),
               round < maxToolRounds,
               let toolSession {
                var assistantBlocks: [[String: Any]] = []
                if !roundVisibleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    assistantBlocks.append([
                        "type": "text",
                        "text": roundVisibleText
                    ])
                }
                for tb in resolvedToolUses {
                    let rawArgs = !tb.partialJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? tb.partialJSON
                        : (tb.initialInputJSON ?? "{}")
                    let parsedInput = (rawArgs.data(using: .utf8)
                        .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
                    assistantBlocks.append([
                        "type": "tool_use",
                        "id": tb.id,
                        "name": tb.name,
                        "input": parsedInput
                    ])
                }
                formattedMessages.append([
                    "role": "assistant",
                    "content": assistantBlocks
                ])

                var userResultBlocks: [[String: Any]] = []
                for tb in resolvedToolUses {
                    let rawArgs = !tb.partialJSON.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? tb.partialJSON
                        : (tb.initialInputJSON ?? "{}")
                    let outcome = await toolSession.execute(
                        AIToolCallRequest(
                            callId: tb.id,
                            qualifiedName: tb.name,
                            argumentsJSON: rawArgs
                        )
                    )
                    var resultBlock: [String: Any] = [
                        "type": "tool_result",
                        "tool_use_id": tb.id,
                        "content": outcome.content
                    ]
                    if outcome.isError {
                        resultBlock["is_error"] = true
                    }
                    userResultBlocks.append(resultBlock)
                }
                formattedMessages.append([
                    "role": "user",
                    "content": userResultBlocks
                ])
                continue
            }

            break
        }

        onServedModel?(servedModel ?? selectedModel)

        return fullAccumulated
    }

    private struct HTTPStreamOutcome {
        let statusCode: Int
        let lines: AsyncThrowingStream<String, Error>?
        let errorBody: String?
    }

    private func openHTTPStream(
        _ request: URLRequest,
        allow404: Bool = false,
        capturedErrorStatuses: Set<Int> = []
    ) async throws -> HTTPStreamOutcome {
        var attempt = 0
        while true {
            attempt += 1
            if let httpDataTransport {
                let (data, http) = try await httpDataTransport(request)
                if http.statusCode >= 400 {
                    if allow404 && http.statusCode == 404 {
                        return HTTPStreamOutcome(statusCode: 404, lines: nil, errorBody: nil)
                    }
                    if capturedErrorStatuses.contains(http.statusCode) {
                        let body = String(data: data.prefix(4_096), encoding: .utf8) ?? ""
                        return HTTPStreamOutcome(statusCode: http.statusCode, lines: nil, errorBody: body)
                    }
                    guard AIRetryPolicy.shouldRetry(statusCode: http.statusCode, attempt: attempt) else {
                        throw AIAssistantError.invalidResponse(statusCode: http.statusCode)
                    }
                    let delay = AIRetryPolicy.delay(
                        attempt: attempt,
                        retryAfter: http.value(forHTTPHeaderField: "Retry-After")
                    )
                    DiagnosticLogger.shared.warn("AI", "Retrying HTTP \(http.statusCode) in \(delay)s")
                    try await Task.sleep(for: .seconds(delay))
                    continue
                }

                let rawText = String(data: data, encoding: .utf8) ?? ""
                let splitLines = rawText.components(separatedBy: "\n")
                let stream = AsyncThrowingStream<String, Error> { continuation in
                    for line in splitLines {
                        continuation.yield(line)
                    }
                    continuation.finish()
                }
                return HTTPStreamOutcome(statusCode: http.statusCode, lines: stream, errorBody: nil)
            }

            let (bytes, response) = try await URLSession.shared.bytes(for: request)
            guard let http = response as? HTTPURLResponse else {
                let stream = Self.wrapAsyncBytesLines(bytes)
                return HTTPStreamOutcome(statusCode: 200, lines: stream, errorBody: nil)
            }
            if http.statusCode >= 400 {
                if allow404 && http.statusCode == 404 {
                    return HTTPStreamOutcome(statusCode: 404, lines: nil, errorBody: nil)
                }
                if capturedErrorStatuses.contains(http.statusCode) {
                    var errorBytes = Data()
                    for try await b in bytes {
                        errorBytes.append(b)
                        if errorBytes.count >= 4_096 { break }
                    }
                    let body = String(data: errorBytes, encoding: .utf8) ?? ""
                    return HTTPStreamOutcome(statusCode: http.statusCode, lines: nil, errorBody: body)
                }
                guard AIRetryPolicy.shouldRetry(statusCode: http.statusCode, attempt: attempt) else {
                    throw AIAssistantError.invalidResponse(statusCode: http.statusCode)
                }
                let delay = AIRetryPolicy.delay(
                    attempt: attempt,
                    retryAfter: http.value(forHTTPHeaderField: "Retry-After")
                )
                DiagnosticLogger.shared.warn("AI", "Retrying HTTP \(http.statusCode) in \(delay)s")
                try await Task.sleep(for: .seconds(delay))
                continue
            }

            let stream = Self.wrapAsyncBytesLines(bytes)
            return HTTPStreamOutcome(statusCode: http.statusCode, lines: stream, errorBody: nil)
        }
    }

    private nonisolated static func wrapAsyncBytesLines(_ bytes: URLSession.AsyncBytes) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await line in bytes.lines {
                        if Task.isCancelled { break }
                        continuation.yield(line)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    // MARK: - Local CLI Process Stream
    private func streamLocalCLI(
        cliPath: String,
        executable: AICLIExecutable,
        customCLIArguments: String?,
        customCLIArgumentsAreInferred: Bool,
        discoveredContract: CLIDiscoveredContract? = nil,
        messages: [AIChatMessage],
        model: String?,
        targetLanguage: String,
        systemPromptOverride: String?,
        skillDirectories: [String] = [],
        mcpConfigPath: String? = nil,
        resumeSessionId: String? = nil,
        onSessionID: (@Sendable (String) -> Void)? = nil,
        onChunk: (@Sendable (String) -> Void)?
    ) async throws -> String {
        let lastMsg = messages.last
        let attachedFilePaths = Self.extractCLIAttachedFilePaths(from: lastMsg)
        // A CLI agent cannot receive image bytes on stdin, so attachments arrive
        // as text: file contents inline, images named rather than silently dropped.
        let inputText = lastMsg.map { AIAttachmentEncoder.expand($0, modelAcceptsImages: false).text } ?? ""
        // A CLI turn is a process that knows nothing about the last one, so the
        // turns before it have to travel with the prompt. Without this a
        // follow-up reached the agent as a bare instruction — "make it shorter"
        // with no idea what "it" was — because only the previous answer used to
        // be folded in by hand. It is still a lossy copy of the CLI's own record
        // (no tool calls, no compaction), which is why resuming is preferred.
        let transcript = Self.cliTranscript(messages.dropLast())
        let withHistory = transcript.isEmpty
            ? inputText
            : "Conversation so far:\n\(transcript)\n\nUser Input:\n\(inputText)"
        let resumeID = resumeSessionId.flatMap { $0.isEmpty ? nil : $0 }
        let hasCustomTemplate = Self.hasCustomCLITemplate(
            customCLIArguments,
            executable: executable,
            cliPath: cliPath,
            customCLIArgumentsAreInferred: customCLIArgumentsAreInferred
        )
        let sessionIDSource = Self.cliSessionIDSource(
            executable: executable,
            cliPath: cliPath,
            customCLIArguments: customCLIArguments,
            customCLIArgumentsAreInferred: customCLIArgumentsAreInferred,
            discoveredContract: discoveredContract
        )
        let resolvedExecutable = Self.resolvedCLIExecutable(
            executable: executable,
            cliPath: cliPath,
            templateIsInferred: customCLIArgumentsAreInferred
        )

        let effectiveSystemPrompt = systemPromptOverride ?? lastMsg?.systemPromptOverride ?? lastMsg?.quickAction?.buildSystemPrompt(targetLanguage: targetLanguage)

        func arguments(for body: String, resuming: String?) -> [String] {
            var text = body
            if let sys = effectiveSystemPrompt, !sys.isEmpty {
                text = "\(sys)\n\nUser Input:\n\(text)"
            }
            return Self.resolveCLIArguments(
                executable: executable,
                cliPath: cliPath,
                customCLIArguments: customCLIArguments,
                customCLIArgumentsAreInferred: customCLIArgumentsAreInferred,
                discoveredContract: discoveredContract,
                promptText: text,
                model: model,
                additionalDirectories: skillDirectories,
                permissionSettingsPath: Self.permissionSettingsPath(for: resolvedExecutable),
                mcpConfigPath: mcpConfigPath,
                attachedFilePaths: attachedFilePaths,
                resumeSessionId: resuming
            )
        }

        func launch(_ args: [String]) async throws -> String {
            let isNDJSON: Bool
            let decodeStreamEvents: Bool
            if !hasCustomTemplate, let contract = discoveredContract {
                isNDJSON = (contract.streamProtocol == .opencodeNDJSON)
                decodeStreamEvents = (contract.streamProtocol == .claudeStreamJSON || contract.streamProtocol == .codexJSONLines)
            } else {
                let isOpenCodeFamily = Self.isOpenCodeFamily(cliPath: cliPath)
                isNDJSON = isOpenCodeFamily
                    || (hasCustomTemplate && (args.contains("json") || args.contains("--format")))
                decodeStreamEvents = hasCustomTemplate
                    ? args.contains("stream-json")
                    : (sessionIDSource == .claudeStreamJSON || sessionIDSource == .codexJSONLines)
            }

            // When a run hangs, the first question is always "what did we
            // actually pass?". Answering that from a diagnostics report beats
            // asking the user to read their settings back to us.
            DiagnosticLogger.shared.info(
                "AI",
                "CLI launch: \(cliPath) \(Self.describeArguments(args)) (ndjson=\(isNDJSON), skillDirs=\(skillDirectories.count))"
            )

            return try await executeCLIProcess(
                executablePath: cliPath,
                arguments: args,
                isNDJSON: isNDJSON,
                decodeStreamEvents: decodeStreamEvents,
                onSessionID: onSessionID,
                onChunk: onChunk
            )
        }

        if sessionIDSource == .callerSupplied {
            // A caller-supplied id that already exists means the CLI holds the
            // turns; only the first turn (and a fallback after a dead session)
            // needs the transcript replayed.
            let isContinuation = resumeID != nil
            let sessionID = Self.callerSuppliedSessionID(existing: resumeID)
            onSessionID?(sessionID)
            do {
                return try await launch(arguments(for: isContinuation ? inputText : withHistory, resuming: sessionID))
            } catch {
                if error is CancellationError { throw error }
                let replacementID = Self.callerSuppliedSessionID(existing: nil)
                onSessionID?(replacementID)
                DiagnosticLogger.shared.warn(
                    "AI",
                    "Caller-supplied session \(sessionID) failed; starting \(replacementID)"
                )
                return try await launch(arguments(for: withHistory, resuming: replacementID))
            }
        }

        guard let resumeID else {
            return try await launch(arguments(for: withHistory, resuming: nil))
        }

        do {
            // The CLI already holds the turns before this one.
            return try await launch(arguments(for: inputText, resuming: resumeID))
        } catch {
            if error is CancellationError { throw error }
            // The CLI's record can expire or be deleted independently of ours
            // (a cleaned ~/.claude, a different machine). Replaying the
            // transcript is lossy, but it is the only other copy, and a dead
            // session id must not leave the drawer with no answer at all.
            DiagnosticLogger.shared.warn(
                "AI",
                "Resume failed for session \(resumeID); replaying the transcript instead"
            )
            return try await launch(arguments(for: withHistory, resuming: nil))
        }
    }

    nonisolated static func callerSuppliedSessionID(existing: String?) -> String {
        if let existing, !existing.isEmpty {
            return existing
        }
        return UUID().uuidString.lowercased()
    }

    /// The turns before the current one, flattened for a CLI that starts fresh
    /// every time.
    ///
    /// Newest turns win when the budget runs out: a long chat would otherwise
    /// send the whole conversation on every turn, and the agent only needs
    /// enough of it to know what "it" refers to.
    public nonisolated static func cliTranscript(
        _ messages: ArraySlice<AIChatMessage>,
        budget: Int = 16_000
    ) -> String {
        var turns: [String] = []
        var used = 0
        for message in messages.reversed() where message.role != .system {
            let text = AIAttachmentEncoder.expand(message, modelAcceptsImages: false).text
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let turn = (message.role == .user ? "User: " : "Assistant: ") + text
            guard used + turn.count <= budget else { break }
            used += turn.count
            turns.append(turn)
        }
        return turns.reversed().joined(separator: "\n\n")
    }

    nonisolated static func isOpenCodeFamily(cliPath: String) -> Bool {
        let filename = (cliPath as NSString).lastPathComponent.lowercased()
        let normalized = filename.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return normalized.hasPrefix("opencode") || normalized.hasPrefix("optimus")
    }

    /// A custom binary whose name identifies a built-in family still uses that
    /// family's real convention (including JSON output and resume support).
    nonisolated static func resolvedCLIExecutable(
        executable: AICLIExecutable,
        cliPath: String,
        templateIsInferred: Bool
    ) -> AICLIExecutable {
        guard templateIsInferred, executable == .custom else { return executable }
        return CLITemplateProbe.knownFamily(for: cliPath)?.executable ?? .custom
    }

    /// Template inference writes its result into the same preference a person
    /// edits by hand. Provenance is the only way to tell an inferred template
    /// from an identical hand-typed one and preserve Codex/Pi/Claude sessions.
    nonisolated static func hasCustomCLITemplate(
        _ customCLIArguments: String?,
        executable: AICLIExecutable,
        cliPath: String,
        customCLIArgumentsAreInferred: Bool
    ) -> Bool {
        guard let template = customCLIArguments?.trimmingCharacters(in: .whitespacesAndNewlines),
              !template.isEmpty,
              template != "{prompt}" else {
            return false
        }
        return !customCLIArgumentsAreInferred
    }

    nonisolated static func extractCLIAttachedFilePaths(from message: AIChatMessage?) -> [String] {
        guard let message else { return [] }
        var paths: [String] = []
        var seen = Set<String>()
        for attachment in message.attachments {
            guard let raw = attachment.filePath?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else { continue }
            let expanded = (raw as NSString).expandingTildeInPath
            if seen.insert(expanded).inserted {
                paths.append(expanded)
            }
        }
        let screenshotPrefix = "Window Screenshot File: "
        for line in message.content.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix(screenshotPrefix) else { continue }
            let rawPath = String(trimmed.dropFirst(screenshotPrefix.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawPath.isEmpty else { continue }
            let expanded = (rawPath as NSString).expandingTildeInPath
            if seen.insert(expanded).inserted {
                paths.append(expanded)
            }
        }
        return paths
    }

    nonisolated static func cliSessionIDSource(
        executable: AICLIExecutable,
        cliPath: String,
        customCLIArguments: String?,
        customCLIArgumentsAreInferred: Bool,
        discoveredContract: CLIDiscoveredContract? = nil
    ) -> SessionIDSource {
        guard !hasCustomCLITemplate(
            customCLIArguments,
            executable: executable,
            cliPath: cliPath,
            customCLIArgumentsAreInferred: customCLIArgumentsAreInferred
        ) else {
            return .none
        }
        if let contract = discoveredContract {
            return contract.sessionIDSource
        }
        return resolvedCLIExecutable(
            executable: executable,
            cliPath: cliPath,
            templateIsInferred: customCLIArgumentsAreInferred
        )
            .convention.sessionIDSource
    }

    /// Stable identity key for CLI session ownership so switching CLIs (e.g.
    /// Claude -> Codex, or custom binary A -> custom binary B) never resumes a
    /// foreign CLI session ID.
    public nonisolated static func cliSessionOwnerId(
        executable: AICLIExecutable,
        cliPath: String?
    ) -> String {
        guard executable == .custom else {
            return executable.rawValue
        }
        let trimmed = cliPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return executable.rawValue }
        let normalized = (trimmed as NSString).expandingTildeInPath
        return "custom:\(normalized)"
    }

    public nonisolated static func resolveCLIArguments(
        executable: AICLIExecutable,
        cliPath: String,
        customCLIArguments: String? = nil,
        customCLIArgumentsAreInferred: Bool = false,
        discoveredContract: CLIDiscoveredContract? = nil,
        promptText: String,
        model: String? = nil,
        additionalDirectories: [String] = [],
        permissionSettingsPath: String? = nil,
        mcpConfigPath: String? = nil,
        attachedFilePaths: [String] = [],
        resumeSessionId: String? = nil
    ) -> [String] {
        var args: [String] = []
        let trimmedCustomArgs = customCLIArguments?.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedModel: String? = {
            guard let raw = model?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty,
                  raw.lowercased() != "default" else {
                return nil
            }
            return raw
        }()
        let hasCustomTemplate = hasCustomCLITemplate(
            customCLIArguments,
            executable: executable,
            cliPath: cliPath,
            customCLIArgumentsAreInferred: customCLIArgumentsAreInferred
        )
        let resolvedExecutable = resolvedCLIExecutable(
            executable: executable,
            cliPath: cliPath,
            templateIsInferred: customCLIArgumentsAreInferred
        )
        // A hand-written template means the user already decided how the CLI
        // should be invoked; adding settings they did not ask for would be us
        // overriding that.
        let canRoutePermissions = !hasCustomTemplate

        if !hasCustomTemplate, let contract = discoveredContract {
            let template = (resumeSessionId?.isEmpty == false ? contract.resumedTemplate : nil)
                ?? contract.freshTemplate
            args = parseArgumentsTemplate(
                template: template,
                prompt: promptText,
                session: resumeSessionId,
                model: trimmedModel
            )

            func insertionIndex() -> Int {
                if let sub = contract.subcommand, args.first == sub {
                    if args.count >= 2 && args[1] == "resume" {
                        return min(3, args.count)
                    }
                    return 1
                }
                return 0
            }

            if let fileFlag = contract.fileAttachmentFlag, !attachedFilePaths.isEmpty {
                for filePath in attachedFilePaths.reversed() where !args.contains(filePath) {
                    args.insert(contentsOf: [fileFlag, filePath], at: insertionIndex())
                }
            }

            if let mcpFlag = contract.mcpConfigFlag,
               let mcpConfigPath,
               !mcpConfigPath.isEmpty,
               !args.contains(mcpFlag) {
                args.insert(contentsOf: [mcpFlag, mcpConfigPath], at: insertionIndex())
            }

            if let mFlag = contract.modelFlag,
               let trimmedModel,
               !args.contains("--model"),
               !args.contains("-m") {
                args.insert(contentsOf: [mFlag, trimmedModel], at: insertionIndex())
            }
        } else if resolvedExecutable == .custom || hasCustomTemplate {
            let template: String
            if hasCustomTemplate {
                template = trimmedCustomArgs!
            } else if let inferred = trimmedCustomArgs, !inferred.isEmpty {
                template = inferred
            } else {
                template = "{prompt}"
            }
            args = parseArgumentsTemplate(
                template: template,
                prompt: promptText,
                session: resumeSessionId,
                model: trimmedModel
            )
        } else {
            args = resolvedExecutable.convention.arguments(prompt: promptText, session: resumeSessionId)
        }

        // Pass `--model` for known CLI conventions when a model is configured
        // and the caller did not already include a model flag.
        if !hasCustomTemplate,
           discoveredContract == nil,
           resolvedExecutable != .custom,
           let trimmedModel,
           !args.contains("--model"),
           !args.contains("-m") {
            if resolvedExecutable == .codex, args.first == "exec" {
                args.insert(contentsOf: ["--model", trimmedModel], at: 1)
            } else {
                args.insert(contentsOf: ["--model", trimmedModel], at: 0)
            }
        }

        let filename = (cliPath as NSString).lastPathComponent.lowercased()
        // `-nt` disables tools. It was there to keep a chat-shaped CLI from
        // reaching for the shell on its own, but a skill is only worth
        // invoking when the agent can act, so supplying a skill directory
        // means the run is expected to have tools.
        let wantsTools = !additionalDirectories.isEmpty
        let isPi = resolvedExecutable == .pi || filename == "pi" || cliPath.contains("/pi/") || cliPath.hasSuffix("/pi")
        if isPi {
            if !wantsTools, !args.contains("-nt"), !args.contains("--no-tools"), !args.contains("--tools") {
                args.insert("-nt", at: 0)
            }
            if !args.contains("-p") && !args.contains("--print") {
                args.insert("-p", at: 0)
            }
            // Pi only discovers skills under `~/.pi/agent/skills` and project
            // directories. A skill Purah found in `~/.claude/skills` (or a
            // custom directory) is not loaded there, so "invoke that skill"
            // would send the agent looking for something it never had. Point
            // it at the exact directory instead of relying on discovery.
            if !hasCustomTemplate, !additionalDirectories.isEmpty,
               !args.contains("--skill"), !args.contains("-ns"), !args.contains("--no-skills") {
                args.insert(contentsOf: additionalDirectories.flatMap { ["--skill", $0] }, at: 0)
            }
        }

        let isOpenCodeFamily = Self.isOpenCodeFamily(cliPath: cliPath)
        if isOpenCodeFamily, discoveredContract == nil {
            if !hasCustomTemplate {
                if args.first != "run" {
                    args = ["run", "--thinking", "--format", "json"] + args
                }
            }
        }

        // Skill directories are read with no prompt in `claude` (its permission
        // docs treat added directories like the working directory), which is
        // exactly the access a skill's companion files need. Codex is
        // deliberately not given the same flag: there `--add-dir` means
        // *writable*, and reading is already allowed by its sandbox.
        if resolvedExecutable == .claude, !additionalDirectories.isEmpty, !hasCustomTemplate {
            args.insert(contentsOf: additionalDirectories.flatMap { ["--add-dir", $0] }, at: 0)
        }

        // Route the agent's own permission prompts to Purah. The CLI is put in
        // `manual` so nothing is auto-approved on the user's behalf, and the
        // hook in the settings file is what turns each gate into a banner.
        if resolvedExecutable == .claude, canRoutePermissions, let permissionSettingsPath {
            args.insert(contentsOf: ["--settings", permissionSettingsPath, "--permission-mode", "manual"], at: 0)
        }

        if resolvedExecutable == .claude, canRoutePermissions, let mcpConfigPath, !args.contains("--mcp-config") {
            args.insert(contentsOf: ["--mcp-config", mcpConfigPath], at: 0)
        }

        return args
    }

    // MARK: - MCP Server Routing

    /// Writes the `--mcp-config` file for the enabled servers, or nil when
    /// there are none. The MCP panel used to save entries that no run ever
    /// read; this is what makes them mean something.
    public nonisolated static func mcpConfigPath(servers: [AIMCPServerConfig]) -> String? {
        let enabled = servers.filter { $0.isEnabled && !$0.command.isEmpty }
        guard !enabled.isEmpty else { return nil }

        var payload: [String: Any] = [:]
        for server in enabled {
            var entry: [String: Any] = [
                "command": server.command,
                "args": server.arguments
                    .split(separator: " ")
                    .map(String.init)
            ]
            if let data = server.envJSON.data(using: .utf8),
               let env = try? JSONSerialization.jsonObject(with: data) as? [String: String],
               !env.isEmpty {
                entry["env"] = env
            }
            payload[server.name] = entry
        }

        let document: [String: Any] = ["mcpServers": payload]
        guard let data = try? JSONSerialization.data(withJSONObject: document, options: [.prettyPrinted]) else {
            return nil
        }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-ai-mcp", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        let url = directory.appendingPathComponent("servers.json")
        do {
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return url.path
        } catch {
            return nil
        }
    }

    // MARK: - Permission Routing

    /// Writes the hook settings the CLI needs to reach `AIPermissionBridge`.
    ///
    /// Returns nil when the bridge is not listening, and that is deliberate:
    /// the hook is configured with `onFailure: "block"`, so pointing it at a
    /// dead port would turn every gated call into a denial. Without the file
    /// the CLI keeps its stock behaviour and simply refuses the gated call.
    public nonisolated static func permissionSettingsPath(for executable: AICLIExecutable) -> String? {
        guard executable == .claude else { return nil }

        let bridge = AIPermissionBridge.shared
        // Mount starts the listener asynchronously. A brief settle is enough
        // because the first send is always a user action later than that; if
        // it still is not up we return nil rather than hand the CLI a dead
        // endpoint it would fail closed against.
        if !bridge.isListening {
            bridge.waitUntilListening(timeout: 0.5)
        }
        guard bridge.isListening, let port = bridge.port else { return nil }

        let settings: [String: Any] = [
            "hooks": [
                "PermissionRequest": [[
                    "matcher": "*",
                    "hooks": [[
                        "type": "http",
                        "url": "http://127.0.0.1:\(port)\(bridge.permissionPath)",
                        // Fail closed: a timeout must deny, never approve.
                        "timeout": 30,
                        "onFailure": "block"
                    ]]
                ]]
            ]
        ]

        guard let data = try? JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted]) else {
            return nil
        }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("purah-ai-permissions", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let url = directory.appendingPathComponent("claude-hooks-\(port).json")
        do {
            try data.write(to: url, options: .atomic)
            return url.path
        } catch {
            return nil
        }
    }

    // MARK: - Precompiled Regular Expressions
    nonisolated private static let oscRegex = try? NSRegularExpression(pattern: "\u{001B}\\][^\u{0007}\u{001B}]*(?:\u{0007}|\u{001B}\\\\)")
    nonisolated private static let csiRegex = try? NSRegularExpression(pattern: "\u{001B}\\[[0-9:;<=>?]*[ -/]*[@-~]")
    nonisolated private static let genericEscRegex = try? NSRegularExpression(pattern: "\u{001B}[@-Z\\\\-_]")
    nonisolated private static let strayRegex = try? NSRegularExpression(pattern: "\\[(?:\\?|>)[0-9;]*[a-zA-Z$]")
    nonisolated private static let localPathRegex = try? NSRegularExpression(pattern: #"(?:~|/Users/|/tmp/|/var/|/opt/|/etc/)[^\s"'`<>|;,\)\]]+"#)

    // MARK: - ANSI Escape Stripping & NDJSON Stream Parsing
    public nonisolated static func stripANSIEscapeSequences(_ input: String) -> String {
        guard !input.isEmpty else { return "" }
        var result = input

        if let oscRegex {
            result = oscRegex.stringByReplacingMatches(in: result, range: NSRange(location: 0, length: result.utf16.count), withTemplate: "")
        }
        if let csiRegex {
            result = csiRegex.stringByReplacingMatches(in: result, range: NSRange(location: 0, length: result.utf16.count), withTemplate: "")
        }
        if let genericEscRegex {
            result = genericEscRegex.stringByReplacingMatches(in: result, range: NSRange(location: 0, length: result.utf16.count), withTemplate: "")
        }
        if let strayRegex {
            result = strayRegex.stringByReplacingMatches(in: result, range: NSRange(location: 0, length: result.utf16.count), withTemplate: "")
        }

        result = result.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "")
        return result
    }

    public nonisolated static func parseNDJSONLine(_ line: String) -> String? {
        let stripped = stripANSIEscapeSequences(line)
        let trimmed = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Attempt JSON deserialization
        if trimmed.hasPrefix("{") && trimmed.hasSuffix("}"),
           let data = trimmed.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            guard let type = json["type"] as? String else {
                return nil
            }

            if type == "reasoning" {
                let part = json["part"] as? [String: Any]
                let text = (part?["text"] as? String) ?? (json["text"] as? String)
                if let text = text, !text.isEmpty {
                    return "<think>\(text)</think>"
                }
                return nil
            } else if type == "text" {
                let part = json["part"] as? [String: Any]
                let text = (part?["text"] as? String) ?? (json["text"] as? String)
                if let text = text, !text.isEmpty {
                    return text
                }
                return nil
            } else {
                // Ignore non-text lifecycle events ("step_start", "step_finish", "tool_use", etc.)
                return nil
            }
        }

        // Non-JSON line: convert "Thinking: ..." lines if present into <think>...</think>
        if trimmed.hasPrefix("Thinking: ") {
            let thought = trimmed.dropFirst("Thinking: ".count).trimmingCharacters(in: .whitespaces)
            return "<think>\(thought)</think>\n"
        } else if trimmed.hasPrefix("Thinking:") {
            let thought = trimmed.dropFirst("Thinking:".count).trimmingCharacters(in: .whitespaces)
            return "<think>\(thought)</think>\n"
        }

        return stripped.hasSuffix("\n") ? stripped : stripped + "\n"
    }

    public nonisolated static func parseNDJSONStream(_ stream: String) -> String {
        let lines = stream.components(separatedBy: .newlines)
        var result = ""
        for line in lines {
            if let parsed = parseNDJSONLine(line) {
                result.append(parsed)
            }
        }
        return result
    }

    private final class SafeBox<Value>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Value

        init(_ initial: Value) {
            self.stored = initial
        }

        func set(_ newValue: Value) {
            lock.lock()
            stored = newValue
            lock.unlock()
        }

        var value: Value {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
    }

    /// `Process` is not `Sendable`, but an escalation timer only needs to ask
    /// "is this still running", which is thread-safe on `Process` itself.
    private final class ProcessEscalation: @unchecked Sendable {
        let process: Process
        init(_ process: Process) { self.process = process }
    }

    /// Two independent deadlines, because one is not enough to call a run hung.
    ///
    /// Silence is the honest signal: a CLI that has printed nothing for
    /// `idleTimeout` is either waiting on input that will never arrive (a
    /// permission prompt with no terminal to answer it) or on a request that
    /// will never come back. The ceiling exists for the case silence cannot
    /// see — a runaway agent that keeps emitting progress forever while never
    /// finishing.
    private nonisolated static let cliIdleTimeout: TimeInterval = 180
    /// Silence *after* the first byte. Longer than the idle window because a
    /// run that has started may legitimately sit inside one slow tool call,
    /// but not indefinitely.
    private nonisolated static let cliSilenceTimeout: TimeInterval = 300
    private nonisolated static let cliHardCeiling: TimeInterval = 1_800
    private nonisolated static let cliWatchdogInterval: TimeInterval = 5
    private nonisolated static let cliKillEscalationDelay: TimeInterval = 5

    /// Test-only override so the watchdog can be exercised against a real
    /// hanging process without waiting out production deadlines. The AI test
    /// suite is `.serialized` and resets this in `defer`.
    nonisolated(unsafe) static var cliTimeoutsForTesting: (idle: TimeInterval, silence: TimeInterval, poll: TimeInterval)?

    /// The watchdog's whole decision, kept pure so it can be tested without
    /// waiting out a real timeout.
    nonisolated static func cliTimeoutReason(
        hasEmittedOutput: Bool,
        idleFor idle: TimeInterval,
        totalElapsed total: TimeInterval,
        idleTimeout: TimeInterval = cliIdleTimeout,
        silenceTimeout: TimeInterval = cliSilenceTimeout,
        hardCeiling: TimeInterval = cliHardCeiling
    ) -> String? {
        // Silence before the first byte is a different failure from silence
        // after it: nothing ever started, so the invocation itself is wrong
        // (no TTY for a prompt, dead endpoint, bad flags).
        if !hasEmittedOutput {
            guard total >= idleTimeout else { return nil }
            return "the CLI produced no output for \(Int(idleTimeout))s"
        }
        if idle >= silenceTimeout { return "the CLI went silent for \(Int(silenceTimeout))s" }
        if total >= hardCeiling { return "the run exceeded \(Int(hardCeiling / 60)) minutes" }
        return nil
    }

    /// SIGTERM, then SIGKILL if the CLI ignores it. A hung Node CLI that traps
    /// TERM would otherwise keep running after the user already pressed Stop.
    private nonisolated static func terminate(_ process: Process, escalating: Bool) {
        process.terminate()
        guard escalating, process.isRunning else { return }
        let box = ProcessEscalation(process)
        DispatchQueue.global().asyncAfter(deadline: .now() + cliKillEscalationDelay) {
            guard box.process.isRunning else { return }
            kill(box.process.processIdentifier, SIGKILL)
        }
    }

    /// `readDataToEndOfFile` waits for every writer to close. A CLI that
    /// backgrounded a child leaves that child holding this pipe open after the
    /// CLI itself is gone, so there is no EOF to wait for: the call never
    /// returns, the continuation never resumes, and `isStreaming` stays true
    /// for the rest of the session. Drain what is already buffered, with a
    /// deadline, the same way ScriptRunwayService's shell runner does.
    private nonisolated static func drainRemaining(_ handle: FileHandle) -> Data {
        let fd = handle.fileDescriptor
        _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
        var collected = Data()
        let deadline = Date().addingTimeInterval(1)
        var buffer = [UInt8](repeating: 0, count: 8192)
        while Date() < deadline {
            let count = read(fd, &buffer, buffer.count)
            if count > 0 {
                collected.append(contentsOf: buffer[0..<count])
            } else if count == 0 || (errno != EAGAIN && errno != EWOULDBLOCK) {
                break
            } else {
                usleep(10_000)
            }
        }
        return collected
    }

    /// Argument shapes for the diagnostic log: flags survive, long values are
    /// replaced by their length. Prompts and chat history routinely exceed the
    /// whole log, and a diagnostics report gets pasted into issues.
    ///
    /// A length cap alone only caught the credentials people were lucky enough
    /// to pass as a long prompt. `--api-key sk-…` is short and went in verbatim,
    /// so the value of a credential-shaped flag is redacted instead — and a
    /// numeric one is kept, because `--max-tokens 4096` is diagnostics, not a
    /// secret.
    nonisolated static func describeArguments(_ arguments: [String]) -> String {
        var redactNext = false
        return arguments.map { arg -> String in
            if redactNext {
                redactNext = false
                return arg.allSatisfy(\.isNumber) ? arg : "<redacted>"
            }
            let lowered = arg.lowercased()
            if let equals = arg.firstIndex(of: "="), arg.hasPrefix("-") {
                return looksLikeCredentialFlag(String(arg[..<equals]))
                    ? "\(arg[..<equals])=<redacted>"
                    : truncatedArgument(arg)
            }
            if arg.hasPrefix("-") {
                redactNext = looksLikeCredentialFlag(lowered)
                return truncatedArgument(arg)
            }
            return looksLikeCredentialFlag(lowered) ? "<redacted>" : truncatedArgument(arg)
        }.joined(separator: " ")
    }

    private nonisolated static func truncatedArgument(_ arg: String) -> String {
        arg.count > 80 ? "<\(arg.count) chars>" : arg
    }

    nonisolated static func looksLikeCredentialFlag(_ text: String) -> Bool {
        let lowered = text.lowercased()
        let fragments = ["key", "token", "secret", "password", "credential", "authorization", "bearer"]
        return fragments.contains { lowered.contains($0) }
            || lowered.hasPrefix("sk-")
    }

    private final class SafeTextBuffer: @unchecked Sendable {
        private let lock = NSLock()
        private var text = ""

        func append(_ string: String) {
            lock.lock()
            text.append(string)
            lock.unlock()
        }

        func extractLines() -> [String] {
            lock.lock()
            defer { lock.unlock() }
            var lines: [String] = []
            while let newlineRange = text.range(of: "\n") {
                let line = String(text[..<newlineRange.lowerBound])
                text.removeSubrange(..<newlineRange.upperBound)
                lines.append(line)
            }
            return lines
        }

        func flushRemaining() -> String {
            lock.lock()
            defer { lock.unlock() }
            let remaining = text
            text = ""
            return remaining
        }

        func value() -> String {
            lock.lock()
            defer { lock.unlock() }
            return text
        }
    }

    private final class SafeProcessBox: @unchecked Sendable {
        private let lock = NSLock()
        private var process: Process?
        private var _isCancelled = false

        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return _isCancelled
        }

        func set(_ process: Process) {
            lock.lock()
            defer { lock.unlock() }
            self.process = process
            if _isCancelled && process.isRunning {
                process.terminate()
            }
        }

        func terminate() {
            lock.lock()
            defer { lock.unlock() }
            _isCancelled = true
            if let process = process, process.isRunning {
                process.terminate()
            }
        }
    }

    private func executeCLIProcess(
        executablePath: String,
        arguments: [String],
        isNDJSON: Bool = false,
        decodeStreamEvents: Bool = false,
        onSessionID: (@Sendable (String) -> Void)? = nil,
        onChunk: (@Sendable (String) -> Void)?
    ) async throws -> String {
        // Foundation's Process.run raises an Objective-C exception for U+0000
        // in executable paths, arguments, or the environment. Swift cannot
        // catch that exception, so sanitize before any launch.
        guard let executablePath = ProcessLaunchSanitizer.executablePath(executablePath) else {
            throw AIAssistantError.invalidExecutablePath(executablePath)
        }
        let arguments = ProcessLaunchSanitizer.argumentList(arguments)

        let processBox = SafeProcessBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    if processBox.isCancelled {
                        continuation.resume(throwing: CancellationError())
                        return
                    }

                    let process = Process()
                    processBox.set(process)
                    process.executableURL = URL(fileURLWithPath: executablePath)
                    process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
                    process.arguments = arguments

                    var env = ProcessInfo.processInfo.environment
                    env["TERM"] = "dumb"
                    env["NO_COLOR"] = "1"
                    env["CI"] = "1"
                    process.environment = ProcessLaunchSanitizer.environment(env)

                let stdinPipe = Pipe()
                process.standardInput = stdinPipe
                try? stdinPipe.fileHandleForWriting.close()

                let outputPipe = Pipe()
                let errorPipe = Pipe()
                process.standardOutput = outputPipe
                process.standardError = errorPipe

                let buffer = SafeTextBuffer()
                let lineBuffer = SafeTextBuffer()
                let errorBuffer = SafeTextBuffer()
                let bytesEmitted = SafeBox(false)
                let lastOutputAt = SafeBox(Date())
                let timeoutReason = SafeBox<String?>(nil)
                let startedAt = Date()

                // The previous watchdog asked one question, once, at 180s: "has
                // this emitted nothing?" A CLI that prints a warning and then
                // waits forever on a prompt nobody can answer answered "no" and
                // was left running until the user quit the app. Polling keeps
                // the run bounded no matter where it stalls.
                let timeouts = Self.cliTimeoutsForTesting
                let pollInterval = timeouts?.poll ?? Self.cliWatchdogInterval
                let watchdog = DispatchSource.makeTimerSource(queue: DispatchQueue.global())
                watchdog.schedule(
                    deadline: .now() + pollInterval,
                    repeating: pollInterval
                )
                watchdog.setEventHandler {
                    guard process.isRunning, timeoutReason.value == nil else { return }
                    let now = Date()
                    let reason = Self.cliTimeoutReason(
                        hasEmittedOutput: bytesEmitted.value,
                        idleFor: now.timeIntervalSince(lastOutputAt.value),
                        totalElapsed: now.timeIntervalSince(startedAt),
                        idleTimeout: timeouts?.idle ?? Self.cliIdleTimeout,
                        silenceTimeout: timeouts?.silence ?? Self.cliSilenceTimeout
                    )
                    guard let reason else { return }
                    timeoutReason.set(reason)
                    DiagnosticLogger.shared.warn("AI", "Terminating CLI: \(reason)")
                    Self.terminate(process, escalating: true)
                }
                watchdog.resume()

                defer {
                    watchdog.cancel()
                    outputPipe.fileHandleForReading.readabilityHandler = nil
                    errorPipe.fileHandleForReading.readabilityHandler = nil
                    try? outputPipe.fileHandleForReading.close()
                    try? errorPipe.fileHandleForReading.close()
                    try? stdinPipe.fileHandleForWriting.close()
                    try? stdinPipe.fileHandleForReading.close()
                }

                let emitStreamLine: @Sendable (String) -> Void = { line in
                    switch AICLIStreamDecoder.decode(line: line) {
                    case .session(let id): onSessionID?(id)
                    case .text(let chunk):
                        buffer.append(chunk)
                        onChunk?(chunk)
                    case .finished, .none:
                        break
                    }
                }

                let processChunk: @Sendable (String) -> Void = { text in
                    if decodeStreamEvents {
                        lineBuffer.append(text)
                        for line in lineBuffer.extractLines() {
                            emitStreamLine(line)
                        }
                    } else if isNDJSON {
                        lineBuffer.append(text)
                        let lines = lineBuffer.extractLines()

                        for line in lines {
                            if let sid = AICLIStreamDecoder.extractOpenCodeSessionID(from: line) {
                                onSessionID?(sid)
                            }
                            if let parsed = Self.parseNDJSONLine(line) {
                                buffer.append(parsed)
                                onChunk?(parsed)
                            }
                        }
                    } else {
                        let cleaned = Self.stripANSIEscapeSequences(text)
                        if !cleaned.isEmpty {
                            buffer.append(cleaned)
                            onChunk?(cleaned)
                        }
                    }
                }

                outputPipe.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    guard !data.isEmpty else { return }
                    bytesEmitted.set(true)
                    lastOutputAt.set(Date())
                    guard let text = String(data: data, encoding: .utf8) else { return }
                    processChunk(text)
                }

                errorPipe.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    guard !data.isEmpty else { return }
                    bytesEmitted.set(true)
                    lastOutputAt.set(Date())
                    guard let text = String(data: data, encoding: .utf8) else { return }
                    errorBuffer.append(text)
                }

                do {
                    try process.run()
                    try? stdinPipe.fileHandleForWriting.close()
                    process.waitUntilExit()
                    outputPipe.fileHandleForReading.readabilityHandler = nil
                    errorPipe.fileHandleForReading.readabilityHandler = nil

                    let remainingData = Self.drainRemaining(outputPipe.fileHandleForReading)
                    if !remainingData.isEmpty, let remainingText = String(data: remainingData, encoding: .utf8) {
                        bytesEmitted.set(true)
                        processChunk(remainingText)
                    }

                    let remainingErrData = Self.drainRemaining(errorPipe.fileHandleForReading)
                    if !remainingErrData.isEmpty, let remainingErrText = String(data: remainingErrData, encoding: .utf8) {
                        bytesEmitted.set(true)
                        errorBuffer.append(remainingErrText)
                    }

                    if decodeStreamEvents {
                        let leftover = lineBuffer.flushRemaining()
                        if !leftover.isEmpty {
                            emitStreamLine(leftover)
                        }
                    } else if isNDJSON {
                        let leftover = lineBuffer.flushRemaining()
                        if !leftover.isEmpty {
                            if let sid = AICLIStreamDecoder.extractOpenCodeSessionID(from: leftover) {
                                onSessionID?(sid)
                            }
                            if let parsed = Self.parseNDJSONLine(leftover) {
                                buffer.append(parsed)
                                onChunk?(parsed)
                            }
                        }
                    }

                    if processBox.isCancelled {
                        continuation.resume(throwing: CancellationError())
                        return
                    }

                    if process.terminationStatus == 0 {
                        let result = buffer.value()
                        continuation.resume(returning: result)
                    } else {
                        let result = buffer.value()
                        if let reason = timeoutReason.value {
                            // Partial output from a killed process is a
                            // truncated answer, not an answer: surfacing it
                            // would present a half-finished response as done.
                            var message = "Stopped because \(reason).\n\nMost likely causes: the CLI is waiting for input it cannot receive (a permission or trust prompt with no terminal attached), or the provider never answered. Running the same command in a terminal shows which."
                            let errText = Self.stripANSIEscapeSequences(errorBuffer.value())
                            if !errText.isEmpty {
                                message += "\n\nThe CLI last reported:\n\(errText)"
                            }
                            continuation.resume(throwing: AIAssistantError.processExecutionFailed(
                                exitCode: process.terminationStatus,
                                errorOutput: message
                            ))
                        } else {
                            let errText = errorBuffer.value()
                            let fallbackMsg = errText.isEmpty ? "Unknown error" : errText
                            var message = Self.stripANSIEscapeSequences(fallbackMsg)
                            if !result.isEmpty {
                                // A CLI that emits output and then exits non-zero
                                // has failed mid-answer. Say so, and keep what it
                                // produced so the user is not left with nothing.
                                message += "\n\nPartial output before failure:\n\(result)"
                            }
                            continuation.resume(throwing: AIAssistantError.processExecutionFailed(
                                exitCode: process.terminationStatus,
                                errorOutput: message
                            ))
                        }
                    }
                } catch {
                    if processBox.isCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else {
                        continuation.resume(throwing: error)
                    }
                }
            }
        }
        } onCancel: {
            processBox.terminate()
        }
    }

    // MARK: - Native Apple Intelligence Stream

    /// Builds a multi-turn prompt for Apple Intelligence's on-device `LanguageModelSession`
    /// so follow-up questions preserve prior conversation context instead of dropping
    /// everything before `lastUserMsg`. Error bubbles and system messages are excluded,
    /// and newest prior turns win when the character budget is reached.
    public nonisolated static func appleIntelligencePrompt(
        messages: [AIChatMessage],
        budget: Int = 10_000
    ) -> String {
        guard let lastUserIndex = messages.lastIndex(where: { $0.role == .user }) else {
            return messages.last?.content.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }
        let currentPrompt = AIAttachmentEncoder.expand(messages[lastUserIndex], modelAcceptsImages: false)
            .text
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let priorSlice = messages[..<lastUserIndex]
        guard !priorSlice.isEmpty else { return currentPrompt }

        let historyBudget = max(budget - currentPrompt.count - 96, 0)
        guard historyBudget > 0 else { return currentPrompt }

        var turns: [String] = []
        var used = 0
        for message in priorSlice.reversed() where message.role != .system {
            if message.role == .assistant && message.isError { continue }
            let text = AIAttachmentEncoder.expand(message, modelAcceptsImages: false)
                .text
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let turn = (message.role == .user ? "User: " : "Assistant: ") + text
            guard used + turn.count <= historyBudget else { break }
            used += turn.count + 2
            turns.append(turn)
        }
        guard !turns.isEmpty else { return currentPrompt }
        let transcript = turns.reversed().joined(separator: "\n\n")
        return "Conversation history:\n\(transcript)\n\nCurrent user message:\n\(currentPrompt)"
    }

    #if canImport(FoundationModels)
    @available(macOS 26.0, *)
    private func streamNativeAppleIntelligence(
        messages: [AIChatMessage],
        targetLanguage: String,
        systemPromptOverride: String?,
        onChunk: (@Sendable (String) -> Void)?
    ) async throws -> String {
        let lastUserMsg = messages.last(where: { $0.role == .user })
        let effectiveSystemPrompt = systemPromptOverride ?? lastUserMsg?.systemPromptOverride ?? lastUserMsg?.quickAction?.buildSystemPrompt(targetLanguage: targetLanguage)
        let prompt = Self.appleIntelligencePrompt(messages: messages)

        let session = LanguageModelSession(instructions: effectiveSystemPrompt)
        let stream = session.streamResponse(to: prompt)
        var accumulated = ""
        for try await snapshot in stream {
            let current = snapshot.content
            if current.hasPrefix(accumulated) {
                let delta = String(current.dropFirst(accumulated.count))
                accumulated = current
                if !delta.isEmpty {
                    onChunk?(delta)
                }
            } else {
                accumulated = current
                onChunk?(current)
            }
        }
        return accumulated
    }
    #endif

    // MARK: - Apple Intelligence Simulated Synthesis
    private func streamSimulatedAppleIntelligence(
        messages: [AIChatMessage],
        targetLanguage: String,
        systemPromptOverride: String? = nil,
        onChunk: (@Sendable (String) -> Void)?
    ) async throws -> String {
        let lastUserMsg = messages.last(where: { $0.role == .user })
        let action = lastUserMsg?.quickAction
        let inputContent = lastUserMsg?.content.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let originalSelection = (lastUserMsg?.originalSelection ?? inputContent).trimmingCharacters(in: .whitespacesAndNewlines)

        let synthesized: String
        if let action = action {
            switch action {
            case .translate:
                synthesized = "Translated: \(originalSelection.isEmpty ? "No text provided" : originalSelection)"

            case .polish:
                synthesized = "Polished: \(originalSelection.isEmpty ? "No text provided" : originalSelection)"

            case .fixGrammar:
                synthesized = originalSelection.isEmpty ? "No text provided" : originalSelection

            case .explainCode:
                synthesized = """
                <think>
                Analyzing syntax, structural semantics, and algorithmic complexity of the code.
                </think>
                ### Architectural Overview
                The provided code establishes clean modular boundaries and adheres to platform ergonomics.

                ### Key Mechanics
                1. **Encapsulation**: State is scoped with clear immutability guarantees.
                2. **Execution Flow**: Asynchronous pipeline ensures responsive interaction.
                3. **Resilience**: Defensive boundaries protect against edge-case failures.

                ```choices
                Refactor for performance
                Add unit tests
                Explain edge cases
                ```
                """

            case .summarize:
                synthesized = """
                <think>
                Synthesizing core takeaways, filtering noise, and generating executive summary.
                </think>
                ### Executive Summary
                - **Core Theme**: High-density operational synthesis of provided context.
                - **Primary Signal**: Key workflows remain uninterrupted and ergonomic.
                - **Action Items**: Review generated findings and proceed with next steps.

                ```choices
                Highlight action items
                Deep-dive core concepts
                Condense to single sentence
                ```
                """

            case .ask:
                synthesized = """
                <think>
                Formulating structured assistance for the user query.
                </think>
                Purah AI is ready along your screen bezel. You can quickly summarize, translate, polish text, or inspect code with single-tap quick actions.

                ```choices
                Tell me more
                Give practical examples
                Summarize key takeaways
                ```
                """
            }
        } else if let roleTitle = lastUserMsg?.roleTitle {
            synthesized = "Completed \(roleTitle): \(originalSelection.isEmpty ? "No text provided" : originalSelection)"
        } else {
            synthesized = """
            <think>
            Formulating structured assistance for the user query.
            </think>
            Purah AI is ready along your screen bezel. You can quickly summarize, translate, polish text, or inspect code with single-tap quick actions.

            ```choices
            Tell me more
            Give practical examples
            Summarize key takeaways
            ```
            """
        }

        guard let onChunk = onChunk else {
            return synthesized
        }

        let words = synthesized.components(separatedBy: " ")
        for (index, word) in words.enumerated() {
            let token = index == words.count - 1 ? word : word + " "
            onChunk(token)
            try await Task.sleep(nanoseconds: 2_000_000) // 2ms per token
        }

        return synthesized
    }

    // MARK: - Model Discovery
    public func fetchAvailableModels(provider: AIProviderKind, baseURL: String, apiKey: String) async throws -> [String] {
        switch provider {
        case .appleIntelligence:
            return ["apple-intelligence-on-device"]

        case .localCLI:
            return ["default"]

        case .httpOpenAI:
            let trimmedBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedBase = trimmedBase.isEmpty ? "https://api.openai.com/v1" : trimmedBase.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let urlString = normalizedBase.hasSuffix("/models") ? normalizedBase : "\(normalizedBase)/models"
            guard let url = URL(string: urlString) else {
                throw AIAssistantError.invalidEndpoint
            }

            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.timeoutInterval = 10.0
            let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty {
                request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            }

            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
                throw AIAssistantError.invalidResponse(statusCode: http.statusCode)
            }

            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let list = json["data"] as? [[String: Any]] else {
                throw AIAssistantError.parsingError("Unable to parse OpenAI models array.")
            }

            let ids = list.compactMap { $0["id"] as? String }.filter { !$0.isEmpty }
            return Array(Set(ids)).sorted()

        case .httpOllama:
            let trimmedBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedBase = trimmedBase.isEmpty ? "http://localhost:11434" : trimmedBase.trimmingCharacters(in: CharacterSet(charactersIn: "/"))

            // First attempt Ollama native: /api/tags
            let tagsUrlString = "\(normalizedBase)/api/tags"
            if let tagsUrl = URL(string: tagsUrlString) {
                var request = URLRequest(url: tagsUrl)
                request.httpMethod = "GET"
                request.timeoutInterval = 8.0
                if let (data, response) = try? await URLSession.shared.data(for: request),
                   let http = response as? HTTPURLResponse, http.statusCode < 400,
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let models = json["models"] as? [[String: Any]] {
                    let names = models.compactMap { $0["name"] as? String }.filter { !$0.isEmpty }
                    if !names.isEmpty {
                        return Array(Set(names)).sorted()
                    }
                }
            }

            // Fallback: /v1/models (OpenAI compatibility endpoint)
            let v1UrlString = normalizedBase.hasSuffix("/models") ? normalizedBase : "\(normalizedBase)/v1/models"
            if let v1Url = URL(string: v1UrlString) {
                var request = URLRequest(url: v1Url)
                request.httpMethod = "GET"
                request.timeoutInterval = 8.0
                if let (data, response) = try? await URLSession.shared.data(for: request),
                   let http = response as? HTTPURLResponse, http.statusCode < 400,
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let list = json["data"] as? [[String: Any]] {
                    let ids = list.compactMap { $0["id"] as? String }.filter { !$0.isEmpty }
                    if !ids.isEmpty {
                        return Array(Set(ids)).sorted()
                    }
                }
            }

            return ["llama3.2", "llama3.1", "qwen2.5-coder", "deepseek-r1", "mistral", "phi3"]

        case .httpAnthropic:
            let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let fallbackClaudeModels = [
                "claude-sonnet-4-20250514",
                "claude-3-7-sonnet-latest",
                "claude-3-5-sonnet-latest",
                "claude-3-5-haiku-latest",
                "claude-3-opus-latest"
            ]

            let modelsURLString: String = {
                var trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    return "https://api.anthropic.com/v1/models"
                }
                while trimmed.hasSuffix("/") { trimmed.removeLast() }
                if trimmed.hasSuffix("/models") { return trimmed }
                if trimmed.hasSuffix("/messages") {
                    return String(trimmed.dropLast("/messages".count)) + "/models"
                }
                if trimmed.hasSuffix("/v1") { return "\(trimmed)/models" }
                return "\(trimmed)/v1/models"
            }()

            guard !key.isEmpty, let url = URL(string: modelsURLString) else {
                return fallbackClaudeModels
            }

            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.timeoutInterval = 10.0
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")

            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse, http.statusCode < 400,
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let list = json["data"] as? [[String: Any]] {
                    let ids = list.compactMap { $0["id"] as? String }.filter { !$0.isEmpty }
                    if !ids.isEmpty {
                        return Array(Set(ids)).sorted()
                    }
                }
            } catch {
                // Return default list if endpoint unavailable
            }

            return fallbackClaudeModels
        }
    }

    // MARK: - Built-in Local Skills & File Access
    public nonisolated static func extractReferencedLocalPaths(in text: String) -> [String] {
        guard let regex = localPathRegex else {
            return []
        }

        let nsPrompt = text as NSString
        let matches = regex.matches(in: text, options: [], range: NSRange(location: 0, length: nsPrompt.length))
        var paths: [String] = []
        var seen = Set<String>()

        for match in matches {
            let rawPath = nsPrompt.substring(with: match.range)
            var expandedPath = (rawPath as NSString).expandingTildeInPath

            var isDir: ObjCBool = false
            if !FileManager.default.fileExists(atPath: expandedPath, isDirectory: &isDir) {
                let trimmed = rawPath.trimmingCharacters(in: CharacterSet(charactersIn: ".,:;?!"))
                let exp = (trimmed as NSString).expandingTildeInPath
                if FileManager.default.fileExists(atPath: exp, isDirectory: &isDir) {
                    expandedPath = exp
                } else {
                    continue
                }
            }

            if !seen.contains(expandedPath) {
                seen.insert(expandedPath)
                paths.append(expandedPath)
            }
        }
        return paths
    }

    /// Which delivery mode fits the CLI that will actually run.
    ///
    /// "Native" is only honest for a CLI that will genuinely load the skill by
    /// name. Purah discovers skills in `~/.agents/skills`, `~/.claude/skills`,
    /// `~/Library/Application Support/Purah/Skills` and the user's custom
    /// directories; `claude` scans `~/.claude/skills`, and `pi` scans
    /// `~/.pi/agent/skills` and project dirs. Telling `pi` to "invoke the
    /// `foo` skill" for a skill living anywhere else asks for something it
    /// never loaded — it hunts for files, fails, and can keep going. So `pi`
    /// gets the native command *and* an explicit `--skill <dir>` (see
    /// `resolveCLIArguments`), which removes the guesswork.
    ///
    /// Codex, Ollama and custom binaries have no skill system to address, so
    /// the body is inlined: that always works, and a wrong guess here is
    /// invisible to the user — the agent simply answers without the skill.
    public nonisolated static func skillDelivery(
        for provider: AIProviderKind,
        cli: AICLIExecutable
    ) -> AISkillDelivery {
        guard provider == .localCLI else { return .inlineBody }
        switch cli {
        case .claude, .pi:
            return .nativeCommand
        case .codex, .custom:
            return .inlineBody
        }
    }

    /// Skill directories the resolved skill needs access to, so a CLI agent can
    /// open the companion files the instructions refer to.
    public nonisolated static func skillDirectories(
        activeSkill: AILocalSkill?,
        prompt: String,
        availableSkills: [AILocalSkill]
    ) -> [String] {
        var directories: [String] = []
        var skill = activeSkill
        if skill == nil, !availableSkills.isEmpty {
            skill = extractSlashSkillCommand(from: prompt, availableSkills: availableSkills).skill
        }
        if let path = skill?.directoryPath, !path.isEmpty {
            directories.append(path)
        }
        return directories
    }

    public nonisolated static func isPathPermitted(_ path: String, allowedPaths: Set<String>?) -> Bool {
        guard let allowedPaths else { return true }
        let target = URL(fileURLWithPath: path)
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .path
        for allowed in allowedPaths {
            // An empty/whitespace root would canonicalize to the working
            // directory and silently authorize everything under it.
            let trimmed = allowed.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let root = URL(fileURLWithPath: trimmed)
                .resolvingSymlinksInPath()
                .standardizedFileURL
                .path
            if target == root || target.hasPrefix(root + "/") { return true }
        }
        return false
    }

    public nonisolated static func extractSlashSkillCommand(
        from prompt: String,
        availableSkills: [AILocalSkill]
    ) -> (skill: AILocalSkill?, strippedPrompt: String) {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else {
            return (nil, prompt)
        }

        let textAfterSlash = trimmed.dropFirst()
        let token = textAfterSlash.prefix { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        let commandToken = String(token)
        guard !commandToken.isEmpty else {
            return (nil, prompt)
        }

        if let matched = availableSkills.first(where: {
            $0.isEnabled && (
                $0.trigger.caseInsensitiveCompare(commandToken) == .orderedSame ||
                $0.trigger.replacingOccurrences(of: "-", with: "_").caseInsensitiveCompare(commandToken) == .orderedSame ||
                $0.trigger.replacingOccurrences(of: "_", with: "-").caseInsensitiveCompare(commandToken) == .orderedSame ||
                $0.id.caseInsensitiveCompare(commandToken) == .orderedSame ||
                $0.name.caseInsensitiveCompare(commandToken) == .orderedSame
            )
        }) {
            let afterToken = textAfterSlash.dropFirst(commandToken.count)
            let stripped = afterToken.trimmingCharacters(in: .whitespacesAndNewlines)
            return (matched, stripped)
        }

        return (nil, prompt)
    }

    public nonisolated static func enrichPromptWithLocalSkills(
        _ prompt: String,
        skills: AIBuiltInSkillConfig,
        allowedPaths: Set<String>? = nil,
        activeSkill: AILocalSkill? = nil,
        referencedSkills: [AILocalSkill] = [],
        availableSkills: [AILocalSkill] = [],
        skillDelivery: AISkillDelivery = .inlineBody
    ) -> (enrichedPrompt: String, attachedFilesSummary: [String]) {
        var resolvedSkill: AILocalSkill? = activeSkill
        var userPrompt = prompt

        // 1. Support extracting /skill-name from the prompt if present at the start
        if skills.enableLocalSkills {
            let candidateSkills = availableSkills.isEmpty ? referencedSkills : availableSkills
            if resolvedSkill == nil && !candidateSkills.isEmpty {
                let extraction = extractSlashSkillCommand(from: userPrompt, availableSkills: candidateSkills)
                if let extracted = extraction.skill {
                    resolvedSkill = extracted
                    userPrompt = extraction.strippedPrompt
                }
            } else if let skill = resolvedSkill {
                let trimmed = userPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                let triggerToken = "/" + skill.trigger
                let idToken = "/" + skill.id
                if trimmed.hasPrefix(triggerToken) {
                    let afterToken = trimmed.dropFirst(triggerToken.count)
                    userPrompt = afterToken.trimmingCharacters(in: .whitespacesAndNewlines)
                } else if trimmed.hasPrefix(idToken) {
                    let afterToken = trimmed.dropFirst(idToken.count)
                    userPrompt = afterToken.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }

        // 2. Built-in file read and directory list skills
        var enrichedPrompt = userPrompt
        var attachedFilesSummary: [String] = []

        if skills.enableFileReadSkill || skills.enableDirectoryListSkill {
            let referencedPaths = extractReferencedLocalPaths(in: userPrompt)
            for expandedPath in referencedPaths {
                // Permission guard if allowedPaths is provided
                guard isPathPermitted(expandedPath, allowedPaths: allowedPaths) else {
                    continue
                }

                var isDir: ObjCBool = false
                FileManager.default.fileExists(atPath: expandedPath, isDirectory: &isDir)

                if !isDir.boolValue && skills.enableFileReadSkill {
                    let url = URL(fileURLWithPath: expandedPath)
                    let attrs = try? FileManager.default.attributesOfItem(atPath: expandedPath)
                    let fileSize = (attrs?[.size] as? Int64) ?? 0
                    let sizeStr = ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)

                    var sampleContent = ""
                    if let handle = try? FileHandle(forReadingFrom: url) {
                        defer { try? handle.close() }
                        // `String(decoding:)` never fails, so a PNG used to arrive as 16 KB of
                        // replacement characters. Only real UTF-8 is inlined; images are
                        // attached as images by the caller instead.
                        if let data = try? handle.read(upToCount: 65_536),
                           let decoded = String(data: data, encoding: .utf8) {
                            sampleContent = String(decoded.prefix(16_000))
                        }
                    }

                    if !sampleContent.isEmpty {
                        enrichedPrompt += "\n\n[Attached Local File: '\(expandedPath)' (Size: \(sizeStr)) — Content / Sample]:\n```\n\(sampleContent)\n```"
                        attachedFilesSummary.append((expandedPath as NSString).lastPathComponent)
                    }
                } else if isDir.boolValue && skills.enableDirectoryListSkill {
                    if let entries = try? FileManager.default.contentsOfDirectory(atPath: expandedPath) {
                        let sortedEntries = entries.sorted()
                        let limitedEntries = Array(sortedEntries.prefix(60))
                        enrichedPrompt += "\n\n[Built-in Skill: Directory Listing of '\(expandedPath)']:\n\(limitedEntries.joined(separator: "\n"))"
                    }
                }
            }
        }

        // 3. Prepend active and referenced local skill instructions
        if skills.enableLocalSkills || activeSkill != nil {
            var skillsToAttach: [AILocalSkill] = []
            if let resolvedSkill, (resolvedSkill.isEnabled || activeSkill != nil) {
                skillsToAttach.append(resolvedSkill)
            }
            for ref in referencedSkills where ref.isEnabled && !skillsToAttach.contains(where: { $0.id == ref.id }) {
                skillsToAttach.append(ref)
            }

            var skillBlocks: [String] = []
            for skill in skillsToAttach {
                let trimmedTemplate = skill.promptTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
                let body = !trimmedTemplate.isEmpty ? trimmedTemplate : skill.description
                guard !body.isEmpty else { continue }

                switch skillDelivery {
                case .nativeCommand:
                    // A local agent CLI already owns skill resolution and the
                    // filesystem access that comes with it. Re-reading the
                    // instructions here would load the same skill twice — once
                    // as a system skill, once as this prompt block — and the
                    // prompt copy has no tool grants behind it.
                    skillBlocks.append(
                        """
                        [Skill Invocation]
                        Invoke the `\(skill.trigger)` skill before answering. \
                        Its directory is `\(skill.directoryPath)`.
                        """
                    )
                case .inlineBody:
                    var block = "[Local Skill: \(skill.name)]"
                    if !skill.directoryPath.isEmpty {
                        block += "\nSkill directory: \(skill.directoryPath)"
                    }
                    if !skill.bundledResourceNames.isEmpty {
                        block += "\nBundled files in that directory: \(skill.bundledResourceNames.joined(separator: ", "))"
                    }

                    // Skills are prose and can run to tens of KB; a long skill
                    // plus a long history is the quickest way to blow the
                    // context window. Truncation is explicit so the model knows
                    // the instruction set is incomplete rather than assuming
                    // it read everything.
                    let isTruncated = body.count > AIAttachmentBudget.maxSkillBodyChars
                    if isTruncated {
                        block += "\n" + String(body.prefix(AIAttachmentBudget.maxSkillBodyChars))
                        block += "\n[Skill instructions truncated at \(AIAttachmentBudget.maxSkillBodyChars) characters]"
                    } else {
                        block += "\n" + body
                    }
                    block += "\n[End of Skill: \(skill.name)]"
                    skillBlocks.append(block)
                }
            }

            if !skillBlocks.isEmpty {
                let header = skillBlocks.joined(separator: "\n\n")
                let trimmed = enrichedPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    enrichedPrompt = header + "\n\nUser: Please execute the skill above and generate the result."
                } else {
                    enrichedPrompt = header + "\n\n" + enrichedPrompt
                }
            }
        }

        return (enrichedPrompt, attachedFilesSummary)
    }
}
