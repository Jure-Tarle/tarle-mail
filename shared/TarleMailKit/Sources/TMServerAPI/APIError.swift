import Foundation
import TMNetworking

/// Failure of a `/api/v1` call. 401, 403 and 404 carry no server text: ``HTTPClient`` drops those bodies.
public enum APIError: Error, Equatable, Sendable {
    /// 401: key missing, wrong or revoked.
    case unauthorized
    /// 403: the key lacks the scope, or the account may not do this.
    case forbidden
    /// 404: unknown id, no access, or outside the key's mailboxes.
    case notFound
    /// 400 with the server's `{ "error" }` text (validation problems are joined into one line).
    case badRequest(message: String?)
    /// 409, for example `This message is not scheduled`, or `MIGRATION_REQUIRED` in `code`.
    case conflict(message: String?, code: String?)
    /// Everything else: 413, 429, 5xx, other 4xx, transport and decoding failures.
    case other(HTTPError)

    public var serverMessage: String? {
        switch self {
        case .badRequest(let message), .conflict(let message, _): message
        case .other(.client(_, let body)), .other(.server(_, let body)): ServerErrorBody.message(in: body)
        default: nil
        }
    }

    static func map(_ error: HTTPError) -> APIError {
        switch error {
        case .unauthorized: .unauthorized
        case .forbidden: .forbidden
        case .notFound: .notFound
        case .client(400, let body): .badRequest(message: ServerErrorBody.message(in: body))
        case .client(409, let body): .conflict(message: ServerErrorBody.message(in: body), code: ServerErrorBody.code(in: body))
        default: .other(error)
        }
    }
}

/// `{ "error": "text" }`, or `{ "error": { formErrors, fieldErrors } }` from a zod `flatten()`.
enum ServerErrorBody {
    private struct Envelope: Decodable {
        let error: Detail?
        let code: String?
    }

    private enum Detail: Decodable {
        case text(String)
        case validation(formErrors: [String], fieldErrors: [String: [String]])

        private enum Keys: String, CodingKey { case formErrors, fieldErrors }

        init(from decoder: any Decoder) throws {
            if let text = try? decoder.singleValueContainer().decode(String.self) {
                self = .text(text)
                return
            }
            let container = try decoder.container(keyedBy: Keys.self)
            self = .validation(
                formErrors: try container.decodeIfPresent([String].self, forKey: .formErrors) ?? [],
                fieldErrors: try container.decodeIfPresent([String: [String]].self, forKey: .fieldErrors) ?? [:]
            )
        }

        var text: String {
            switch self {
            case .text(let text): text
            case .validation(let formErrors, let fieldErrors):
                (formErrors + fieldErrors.sorted { $0.key < $1.key }.flatMap { field, messages in messages.map { "\(field): \($0)" } })
                    .joined(separator: "; ")
            }
        }
    }

    static func message(in body: Data) -> String? {
        guard let text = (try? JSONDecoder().decode(Envelope.self, from: body))?.error?.text, !text.isEmpty else { return nil }
        return text
    }

    static func code(in body: Data) -> String? {
        (try? JSONDecoder().decode(Envelope.self, from: body))?.code
    }
}
