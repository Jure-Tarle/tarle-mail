import Foundation

public enum HTTPError: Error, Equatable, Sendable {
    /// 401: key missing, wrong or revoked.
    case unauthorized
    /// 403: authenticated, but not allowed.
    case forbidden
    case notFound
    /// 429. `retryAfter` is parsed from the `Retry-After` header (seconds or HTTP date).
    case rateLimited(retryAfter: Duration?)
    /// 413.
    case payloadTooLarge
    /// Any other non-2xx status, including 5xx after retries are exhausted.
    case server(status: Int)
    case transport(URLError.Code)
    case decoding(String)
    /// The response body exceeded ``HTTPRequest/maxResponseBytes``.
    case responseTooLarge
    /// A redirect was refused: https to http downgrade or a non-http(s) target.
    case invalidRedirect

    /// `headers` must have lowercased names.
    static func from(status: Int, headers: [String: String], now: Date = .now) -> HTTPError {
        switch status {
        case 401: .unauthorized
        case 403: .forbidden
        case 404: .notFound
        case 413: .payloadTooLarge
        case 429: .rateLimited(retryAfter: headers["retry-after"].flatMap { RetryAfter.parse($0, now: now) })
        default: .server(status: status)
        }
    }
}

enum RetryAfter {
    /// Delta-seconds or an IMF-fixdate HTTP date (RFC 9110 section 10.2.3). Nil when unparseable.
    static func parse(_ value: String, now: Date) -> Duration? {
        let trimmed = value.trimmingCharacters(in: .whitespaces)
        if let seconds = Int(trimmed) {
            return seconds >= 0 ? .seconds(seconds) : nil
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        guard let date = formatter.date(from: trimmed) else { return nil }
        return .seconds(max(0, date.timeIntervalSince(now)))
    }
}
