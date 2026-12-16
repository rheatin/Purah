// Sources/PurahCore/Plugins/PurahJSCapabilityPolicy.swift
import Foundation

public enum PurahJSCapabilityError: LocalizedError, Sendable, Equatable {
    case invalidURL(String)
    case nonHTTPSURL(String)
    case missingDomainAllowlist
    case domainNotAllowed(host: String)
    case redirectDomainNotAllowed(host: String)
    case redirectNonHTTPS(String)
    case tooManyRedirects(maxRedirects: Int)
    case responseTooLarge(maxBytes: Int)
    case disallowedHTTPMethod(String)
    case blockedURLScheme(String)
    case networkFailure(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let raw):
            return "Invalid URL: \(raw)"
        case .nonHTTPSURL(let raw):
            return "purah.http.fetch requires an https:// URL: \(raw)"
        case .missingDomainAllowlist:
            return "Plugin did not declare allowedDomains in manifest.json."
        case .domainNotAllowed(let host):
            return "Domain '\(host)' is not listed in manifest.allowedDomains."
        case .redirectDomainNotAllowed(let host):
            return "Redirect to '\(host)' blocked: domain is not listed in manifest.allowedDomains."
        case .redirectNonHTTPS(let raw):
            return "Redirect to non-HTTPS URL blocked: \(raw)"
        case .tooManyRedirects(let maxRedirects):
            return "Request exceeded maximum redirect limit (\(maxRedirects))."
        case .responseTooLarge(let maxBytes):
            return "HTTP response exceeded the \(maxBytes / 1024) KB safety cap."
        case .disallowedHTTPMethod(let method):
            return "HTTP method '\(method)' is not allowed."
        case .blockedURLScheme(let scheme):
            return "URL scheme '\(scheme)' is not permitted."
        case .networkFailure(let detail):
            return "Network request failed: \(detail)"
        }
    }
}

public struct PurahJSHTTPRequest: Sendable, Equatable {
    public let url: URL
    public let method: String
    public let headers: [String: String]
    public let body: Data?
    public let timeout: TimeInterval

    public init(
        url: URL,
        method: String = "GET",
        headers: [String: String] = [:],
        body: Data? = nil,
        timeout: TimeInterval = PurahJSCapabilityPolicy.defaultHTTPTimeoutSeconds
    ) {
        self.url = url
        self.method = method
        self.headers = headers
        self.body = body
        self.timeout = timeout
    }
}

public struct PurahJSHTTPResponse: Sendable, Equatable {
    public let status: Int
    public let headers: [String: String]
    public let body: Data
    public let finalURL: URL
    public let redirectURLs: [URL]

    public init(
        status: Int,
        headers: [String: String] = [:],
        body: Data = Data(),
        finalURL: URL,
        redirectURLs: [URL] = []
    ) {
        self.status = status
        self.headers = headers
        self.body = body
        self.finalURL = finalURL
        self.redirectURLs = redirectURLs
    }

    public var text: String {
        String(data: body, encoding: .utf8) ?? String(decoding: body, as: UTF8.self)
    }
}

public typealias PurahJSHTTPFetcher = @Sendable (PurahJSHTTPRequest, [String]) async throws -> PurahJSHTTPResponse

/// Fail-closed capability validation for Track 1 JavaScript plugins.
///
/// Centralizes HTTPS domain allowlist matching, redirect validation, URL scheme
/// gating, and local plugin asset path-traversal rejection so runtime code and
/// tests share one single source of truth.
public enum PurahJSCapabilityPolicy {
    public static let maximumHTTPResponseBytes: Int = 512 * 1024
    public static let maximumHTTPRequestBodyBytes: Int = 256 * 1024
    public static let defaultHTTPTimeoutSeconds: TimeInterval = 10.0
    public static let maximumHTTPTimeoutSeconds: TimeInterval = 10.0
    public static let maximumHTTPRedirects: Int = 5
    public static let maximumAssetFileBytes: Int = 4 * 1024 * 1024

    public static let allowedHTTPMethods: Set<String> = [
        "GET", "POST", "PUT", "PATCH", "DELETE", "HEAD"
    ]

    public static let defaultAllowedURLSchemes: Set<String> = [
        "https", "mailto"
    ]

    /// Schemes that are ALWAYS blocked, even if a manifest tries to list them.
    public static let hardBlockedURLSchemes: Set<String> = [
        "file", "javascript", "data", "vbscript", "blob", "about", "applescript", "osascript"
    ]

    public static let allowedImageAssetExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "gif", "tiff", "tif", "bmp", "heic", "icns", "pdf"
    ]

    private static let blockedHosts: Set<String> = [
        "localhost",
        "127.0.0.1",
        "0.0.0.0",
        "::1",
        "169.254.169.254",
        "metadata.google.internal"
    ]

    /// Validates a single manifest `allowedDomains` entry (exact host like
    /// `"api.github.com"` or strict single-level/multi-level subdomain wildcard
    /// like `"*.example.com"`). Rejects `"*"`, bare TLDs (`"*.com"`), schemes,
    /// paths, and loopback/metadata hosts.
    public static func isValidDomainPattern(_ rawPattern: String) -> Bool {
        var pattern = rawPattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if pattern.hasSuffix(".") {
            pattern.removeLast()
        }
        guard !pattern.isEmpty,
              !pattern.contains("://"),
              !pattern.contains("/"),
              !pattern.contains("?"),
              !pattern.contains("#"),
              !pattern.contains("@"),
              !pattern.contains(":"),
              !pattern.contains(where: \.isWhitespace) else {
            return false
        }

        let isWildcard = pattern.hasPrefix("*.")
        let domainBody = isWildcard ? String(pattern.dropFirst(2)) : pattern
        guard !domainBody.contains("*"), !blockedHosts.contains(domainBody) else {
            return false
        }

        let labels = domainBody.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return false }
        for label in labels {
            guard !label.isEmpty,
                  label.count <= 63,
                  !label.hasPrefix("-"),
                  !label.hasSuffix("-"),
                  label.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }) else {
                return false
            }
        }
        return true
    }

    public static func normalizedHost(from url: URL) -> String? {
        guard var host = url.host?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !host.isEmpty else {
            return nil
        }
        if host.hasSuffix(".") {
            host.removeLast()
        }
        return host.isEmpty ? nil : host
    }

    public static func isHostAllowed(_ host: String, allowedDomains: [String]) -> Bool {
        var normalized = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized.hasSuffix(".") {
            normalized.removeLast()
        }
        guard !normalized.isEmpty,
              !blockedHosts.contains(normalized),
              !normalized.hasSuffix(".local"),
              !normalized.hasPrefix("127."),
              !normalized.hasPrefix("169.254.") else {
            return false
        }

        for rawPattern in allowedDomains {
            guard isValidDomainPattern(rawPattern) else { continue }
            var pattern = rawPattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if pattern.hasSuffix(".") { pattern.removeLast() }

            if pattern.hasPrefix("*.") {
                let suffix = String(pattern.dropFirst(2))
                if normalized.hasSuffix("." + suffix) && normalized.count > suffix.count + 1 {
                    return true
                }
            } else if normalized == pattern {
                return true
            }
        }
        return false
    }

    public static func validateFetchURL(
        _ rawURL: String,
        allowedDomains: [String]
    ) -> Result<URL, PurahJSCapabilityError> {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let url = URL(string: trimmed) else {
            return .failure(.invalidURL(rawURL))
        }
        guard url.scheme?.lowercased() == "https" else {
            return .failure(.nonHTTPSURL(trimmed))
        }
        guard url.user == nil, url.password == nil, let host = normalizedHost(from: url) else {
            return .failure(.invalidURL(trimmed))
        }
        guard !allowedDomains.isEmpty else {
            return .failure(.missingDomainAllowlist)
        }
        guard isHostAllowed(host, allowedDomains: allowedDomains) else {
            return .failure(.domainNotAllowed(host: host))
        }
        return .success(url)
    }

    public static func validateRedirectURL(
        _ url: URL,
        allowedDomains: [String]
    ) -> Result<URL, PurahJSCapabilityError> {
        guard url.scheme?.lowercased() == "https" else {
            return .failure(.redirectNonHTTPS(url.absoluteString))
        }
        guard url.user == nil, url.password == nil, let host = normalizedHost(from: url) else {
            return .failure(.invalidURL(url.absoluteString))
        }
        guard isHostAllowed(host, allowedDomains: allowedDomains) else {
            return .failure(.redirectDomainNotAllowed(host: host))
        }
        return .success(url)
    }

    public static func validateOpenURL(
        _ rawURL: String,
        allowedURLSchemes: [String] = []
    ) -> Result<URL, PurahJSCapabilityError> {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              !scheme.isEmpty else {
            return .failure(.invalidURL(rawURL))
        }
        if hardBlockedURLSchemes.contains(scheme) {
            return .failure(.blockedURLScheme(scheme))
        }

        var permitted = defaultAllowedURLSchemes
        for declared in allowedURLSchemes {
            let cleaned = declared.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !cleaned.isEmpty,
                  !hardBlockedURLSchemes.contains(cleaned),
                  cleaned.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == ".") }) else {
                continue
            }
            permitted.insert(cleaned)
        }

        guard permitted.contains(scheme) else {
            return .failure(.blockedURLScheme(scheme))
        }

        if scheme == "https" {
            guard let host = normalizedHost(from: url), !host.isEmpty else {
                return .failure(.invalidURL(trimmed))
            }
        } else if scheme == "mailto" {
            let remainder = trimmed.dropFirst("mailto:".count).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !remainder.isEmpty else {
                return .failure(.invalidURL(trimmed))
            }
        }

        return .success(url)
    }

    /// Resolves a relative image asset inside `pluginDirectoryURL`, rejecting
    /// path traversal, absolute paths, symlink escapes, unsafe extensions, and
    /// oversized files.
    public static func resolveSafePluginAssetURL(
        relativePath: String,
        in pluginDirectoryURL: URL,
        maxBytes: Int = maximumAssetFileBytes
    ) -> URL? {
        let trimmed = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.hasPrefix("/"),
              !trimmed.hasPrefix("~"),
              !trimmed.contains("\\"),
              !trimmed.contains("\0"),
              !trimmed.split(separator: "/").contains("..") else {
            return nil
        }

        let canonicalDir = pluginDirectoryURL.standardizedFileURL.resolvingSymlinksInPath()
        let canonicalPrefix = canonicalDir.path.hasSuffix("/") ? canonicalDir.path : canonicalDir.path + "/"
        let candidate = canonicalDir.appendingPathComponent(trimmed, isDirectory: false)
        let resolved = candidate.standardizedFileURL.resolvingSymlinksInPath()

        guard resolved.path.hasPrefix(canonicalPrefix) else {
            return nil
        }

        let ext = resolved.pathExtension.lowercased()
        guard allowedImageAssetExtensions.contains(ext) else {
            return nil
        }

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDir),
              !isDir.boolValue else {
            return nil
        }

        if let size = try? resolved.resourceValues(forKeys: [.fileSizeKey]).fileSize,
           size > maxBytes {
            return nil
        }
        return resolved
    }
}

/// Executes allowlisted HTTPS requests for Track 1 JS plugins off `@MainActor`,
/// enforcing initial domain checks, redirect domain checks, timeout caps, and
/// the 512 KB response size cap for both live URLSession calls and injected mocks.
public enum PurahJSHTTPExecutor {
    public static func execute(
        rawURL: String,
        method: String = "GET",
        headers: [String: String] = [:],
        body: String? = nil,
        timeoutSeconds: TimeInterval? = nil,
        allowedDomains: [String],
        fetcher: PurahJSHTTPFetcher? = nil
    ) async throws -> PurahJSHTTPResponse {
        let url: URL
        switch PurahJSCapabilityPolicy.validateFetchURL(rawURL, allowedDomains: allowedDomains) {
        case .success(let validated):
            url = validated
        case .failure(let error):
            throw error
        }

        let normalizedMethod = method.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let resolvedMethod = normalizedMethod.isEmpty ? "GET" : normalizedMethod
        guard PurahJSCapabilityPolicy.allowedHTTPMethods.contains(resolvedMethod) else {
            throw PurahJSCapabilityError.disallowedHTTPMethod(resolvedMethod)
        }

        let bodyData: Data?
        if let body {
            let encoded = Data(body.utf8)
            guard encoded.count <= PurahJSCapabilityPolicy.maximumHTTPRequestBodyBytes else {
                throw PurahJSCapabilityError.networkFailure("Request body exceeds maximum allowed size.")
            }
            bodyData = encoded
        } else {
            bodyData = nil
        }

        let clampedTimeout: TimeInterval
        if let requested = timeoutSeconds, requested.isFinite, requested > 0 {
            clampedTimeout = min(max(requested, 0.5), PurahJSCapabilityPolicy.maximumHTTPTimeoutSeconds)
        } else {
            clampedTimeout = PurahJSCapabilityPolicy.defaultHTTPTimeoutSeconds
        }

        let request = PurahJSHTTPRequest(
            url: url,
            method: resolvedMethod,
            headers: headers,
            body: bodyData,
            timeout: clampedTimeout
        )

        let activeFetcher = fetcher ?? defaultURLSessionFetcher
        let response = try await activeFetcher(request, allowedDomains)

        if response.redirectURLs.count > PurahJSCapabilityPolicy.maximumHTTPRedirects {
            throw PurahJSCapabilityError.tooManyRedirects(maxRedirects: PurahJSCapabilityPolicy.maximumHTTPRedirects)
        }
        for hop in response.redirectURLs {
            if case .failure(let err) = PurahJSCapabilityPolicy.validateRedirectURL(hop, allowedDomains: allowedDomains) {
                throw err
            }
        }
        if case .failure(let err) = PurahJSCapabilityPolicy.validateRedirectURL(response.finalURL, allowedDomains: allowedDomains) {
            throw err
        }
        if response.body.count > PurahJSCapabilityPolicy.maximumHTTPResponseBytes {
            throw PurahJSCapabilityError.responseTooLarge(maxBytes: PurahJSCapabilityPolicy.maximumHTTPResponseBytes)
        }

        return response
    }

    public static let defaultURLSessionFetcher: PurahJSHTTPFetcher = { request, allowedDomains in
        let redirectDelegate = PurahJSRedirectGuardDelegate(allowedDomains: allowedDomains)
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = request.timeout
        config.timeoutIntervalForResource = request.timeout
        config.httpCookieAcceptPolicy = .never
        config.httpShouldSetCookies = false
        config.urlCache = nil

        let session = URLSession(configuration: config, delegate: redirectDelegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var urlRequest = URLRequest(url: request.url)
        urlRequest.httpMethod = request.method
        urlRequest.timeoutInterval = request.timeout
        urlRequest.httpBody = request.body
        for (key, value) in request.headers {
            urlRequest.setValue(value, forHTTPHeaderField: key)
        }
        if urlRequest.value(forHTTPHeaderField: "User-Agent") == nil {
            urlRequest.setValue("Purah-JSPlugin/1", forHTTPHeaderField: "User-Agent")
        }

        do {
            let (bytes, rawResponse) = try await session.bytes(for: urlRequest, delegate: redirectDelegate)
            if let blockedError = redirectDelegate.blockedError {
                throw blockedError
            }
            guard let httpResponse = rawResponse as? HTTPURLResponse else {
                throw PurahJSCapabilityError.networkFailure("Unexpected non-HTTP response.")
            }

            let maxBytes = PurahJSCapabilityPolicy.maximumHTTPResponseBytes
            if httpResponse.expectedContentLength > Int64(maxBytes) {
                throw PurahJSCapabilityError.responseTooLarge(maxBytes: maxBytes)
            }

            var data = Data()
            if httpResponse.expectedContentLength > 0 {
                data.reserveCapacity(min(Int(httpResponse.expectedContentLength), maxBytes))
            }
            for try await byte in bytes {
                try Task.checkCancellation()
                data.append(byte)
                if data.count > maxBytes {
                    throw PurahJSCapabilityError.responseTooLarge(maxBytes: maxBytes)
                }
            }

            var responseHeaders: [String: String] = [:]
            for (k, v) in httpResponse.allHeaderFields {
                responseHeaders[String(describing: k).lowercased()] = String(describing: v)
            }
            return PurahJSHTTPResponse(
                status: httpResponse.statusCode,
                headers: responseHeaders,
                body: data,
                finalURL: httpResponse.url ?? request.url,
                redirectURLs: redirectDelegate.redirectURLs
            )
        } catch let capError as PurahJSCapabilityError {
            throw capError
        } catch {
            if let blockedError = redirectDelegate.blockedError {
                throw blockedError
            }
            throw PurahJSCapabilityError.networkFailure(error.localizedDescription)
        }
    }
}

private final class PurahJSRedirectGuardDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let allowedDomains: [String]
    private let lock = NSLock()
    private var _redirectURLs: [URL] = []
    private var _blockedError: PurahJSCapabilityError?

    init(allowedDomains: [String]) {
        self.allowedDomains = allowedDomains
    }

    var redirectURLs: [URL] {
        lock.lock(); defer { lock.unlock() }
        return _redirectURLs
    }

    var blockedError: PurahJSCapabilityError? {
        lock.lock(); defer { lock.unlock() }
        return _blockedError
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        guard let nextURL = request.url else {
            lock.lock()
            _blockedError = .invalidURL("")
            lock.unlock()
            task.cancel()
            completionHandler(nil)
            return
        }

        lock.lock()
        let count = _redirectURLs.count + 1
        if count > PurahJSCapabilityPolicy.maximumHTTPRedirects {
            _blockedError = .tooManyRedirects(maxRedirects: PurahJSCapabilityPolicy.maximumHTTPRedirects)
            lock.unlock()
            task.cancel()
            completionHandler(nil)
            return
        }
        lock.unlock()

        switch PurahJSCapabilityPolicy.validateRedirectURL(nextURL, allowedDomains: allowedDomains) {
        case .success(let validURL):
            lock.lock()
            _redirectURLs.append(validURL)
            lock.unlock()
            completionHandler(request)
        case .failure(let error):
            lock.lock()
            _blockedError = error
            lock.unlock()
            task.cancel()
            completionHandler(nil)
        }
    }
}
