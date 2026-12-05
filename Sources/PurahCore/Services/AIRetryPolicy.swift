import Foundation

/// Decides whether a failed HTTP request is worth repeating.
///
/// 429 and 5xx are transient by definition. Everything else is a request the
/// server will reject again, and retrying it only hides the real error behind
/// a delay.
public enum AIRetryPolicy {
    public static let maximumAttempts = 3
    public static let baseDelay: TimeInterval = 0.8

    public static func shouldRetry(statusCode: Int, attempt: Int) -> Bool {
        guard attempt < maximumAttempts else { return false }
        return statusCode == 429 || (500...599).contains(statusCode)
    }

    public static func delay(attempt: Int, retryAfter: String? = nil) -> TimeInterval {
        if let retryAfter {
            let trimmed = retryAfter.trimmingCharacters(in: .whitespaces)
            if let seconds = TimeInterval(trimmed), seconds >= 0 {
                return min(seconds, 30)
            }
            // Retry-After also allows an HTTP-date. A date in the past means
            // the server already considers the wait over, so retry at once.
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            if let date = formatter.date(from: trimmed) {
                return min(max(date.timeIntervalSinceNow, 0), 30)
            }
        }
        return baseDelay * pow(2, Double(max(0, attempt - 1)))
    }

    /// A sentence the person can act on. The status code alone ("unexpected
    /// HTTP status code 429") told them nothing about what to do next.
    public static func message(for statusCode: Int) -> String {
        switch statusCode {
        case 401, 403:
            return "The endpoint rejected the API key. Check the key in AI Assistant settings."
        case 404:
            return "The endpoint or model was not found. Check the base URL and model name."
        case 408:
            return "The request timed out before the model answered. Try again."
        case 413:
            return "The request is too large for this model. Start a new chat or remove attachments."
        case 429:
            return "The provider is rate limiting this account. Wait a moment, then try again."
        case 500...599:
            return "The provider had a server error. It is usually temporary."
        default:
            return "The endpoint returned HTTP \(statusCode)."
        }
    }
}
