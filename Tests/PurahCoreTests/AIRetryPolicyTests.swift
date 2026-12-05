import Foundation
import Testing
@testable import PurahCore

@Suite("AI Retry Policy")
struct AIRetryPolicyTests {

    @Test("Rate limits and server errors retry, client errors do not")
    func testRetryableStatuses() {
        #expect(AIRetryPolicy.shouldRetry(statusCode: 429, attempt: 1))
        #expect(AIRetryPolicy.shouldRetry(statusCode: 500, attempt: 1))
        #expect(AIRetryPolicy.shouldRetry(statusCode: 503, attempt: 2))
        #expect(!AIRetryPolicy.shouldRetry(statusCode: 400, attempt: 1))
        #expect(!AIRetryPolicy.shouldRetry(statusCode: 401, attempt: 1))
        #expect(!AIRetryPolicy.shouldRetry(statusCode: 404, attempt: 1))
    }

    @Test("Retries stop at the attempt ceiling")
    func testAttemptCeiling() {
        #expect(!AIRetryPolicy.shouldRetry(statusCode: 503, attempt: AIRetryPolicy.maximumAttempts))
    }

    @Test("Backoff grows, and Retry-After wins when present")
    func testDelay() {
        #expect(AIRetryPolicy.delay(attempt: 1) < AIRetryPolicy.delay(attempt: 2))
        #expect(AIRetryPolicy.delay(attempt: 1, retryAfter: "7") == 7)
        #expect(AIRetryPolicy.delay(attempt: 1, retryAfter: "9999") == 30)
        #expect(AIRetryPolicy.delay(attempt: 1, retryAfter: "garbage") == AIRetryPolicy.baseDelay)
    }

    @Test("Retry-After also accepts an HTTP date and never waits past the cap")
    func testHTTPDateDelay() {
        let future = Date(timeIntervalSinceNow: 5)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        let header = formatter.string(from: future)
        let delay = AIRetryPolicy.delay(attempt: 1, retryAfter: header)
        #expect(delay > 0)
        #expect(delay <= 30)
    }

    @Test("Every status code maps to an actionable sentence")
    func testMessages() {
        #expect(AIRetryPolicy.message(for: 401).contains("API key"))
        #expect(AIRetryPolicy.message(for: 429).contains("rate limiting"))
        #expect(AIRetryPolicy.message(for: 503).contains("temporary"))
        #expect(AIRetryPolicy.message(for: 418).contains("418"))
    }
}
