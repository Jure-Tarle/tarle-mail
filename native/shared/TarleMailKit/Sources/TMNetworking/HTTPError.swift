import Foundation

public enum HTTPError: Error, Equatable, Sendable {
    /// 401: key missing, wrong or revoked. `body` is capped like ``client(status:body:)``.
    case unauthorized(body: Data)
    /// 403: authenticated, but not allowed. `body` is capped like ``client(status:body:)``.
    case forbidden(body: Data)
    /// 404. `body` is capped like ``client(status:body:)``.
    case notFound(body: Data)
    /// 429. `retryAfter` is parsed from the `Retry-After` header (seconds or HTTP date).
    case rateLimited(retryAfter: Duration?)
    /// 413.
    case payloadTooLarge
    /// Other 4xx (400, 409, 422, ...). `body` holds up to ``HTTPError/maxErrorBodyBytes`` of the response
    /// (JMAP problem details, validation errors).
    case client(status: Int, body: Data)
    /// 5xx (and unexpected non-2xx such as an unfollowed 3xx), including 5xx after retries are exhausted.
    /// `body` is capped like ``client(status:body:)``.
    case server(status: Int, body: Data)
    case transport(URLError.Code)
    case decoding(String)
    /// The response body exceeded ``HTTPRequest/maxResponseBytes``.
    case responseTooLarge
    /// A redirect was refused: https to http downgrade or a non-http(s) target.
    case invalidRedirect
    /// A credential was about to be sent over a non-https URL (loopback hosts are exempt in debug builds).
    case insecureTransport

    public static let maxErrorBodyBytes = 64 * 1024

    /// `headers` must have lowercased names.
    static func from(status: Int, headers: [String: String], body: Data = Data(), now: Date = .now) -> HTTPError {
        switch status {
        case 401: .unauthorized(body: body)
        case 403: .forbidden(body: body)
        case 404: .notFound(body: body)
        case 413: .payloadTooLarge
        case 429: .rateLimited(retryAfter: headers["retry-after"].flatMap { RetryAfter.parse($0, now: now) })
        case 400..<500: .client(status: status, body: body)
        default: .server(status: status, body: body)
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
