import Foundation
import TMNetworking

/// One part of an upload as a transport sees it: where it goes and which headers it needs. The credential is not
/// part of it; the transport adds the `Authorization` header itself.
public struct DrivePartTransfer: Hashable, Sendable {
    public var uploadID: String
    /// 1-based, as the server counts.
    public var part: Int
    public var url: URL
    public var headers: [String: String]

    public init(uploadID: String, part: Int, url: URL, headers: [String: String]) {
        self.uploadID = uploadID
        self.part = part
        self.url = url
        self.headers = headers
    }

    /// Names the part across launches: the same part of the same upload always has the same key, so a transport that
    /// outlives the process (a background `URLSession`) can find the transfer it started before.
    public var key: String { "\(uploadID)#\(part)" }
}

/// How the bytes of one part reach the server. ``DriveUploader`` decides which parts are missing and in which order;
/// the transport only sends one part and returns when the server has taken it. The default sends in-process through
/// the API client. The app supplies one that hands the part to a background `URLSession`, so the system keeps sending
/// while the app is suspended.
///
/// Errors are ``APIError`` (or `CancellationError`), the same as ``DriveAPI/uploadPart(uploadID:part:data:)``.
public protocol DriveUploadTransport: Sendable {
    func send(_ data: Data, as transfer: DrivePartTransfer) async throws
}

/// Sends the part through the API client, in the process (the behaviour before transports existed).
public struct DirectDriveUploadTransport: DriveUploadTransport {
    let api: DriveAPI

    public init(api: DriveAPI) {
        self.api = api
    }

    public func send(_ data: Data, as transfer: DrivePartTransfer) async throws {
        try await api.uploadPart(uploadID: transfer.uploadID, part: transfer.part, data: data)
    }
}

extension DriveAPI {
    /// The request of ``uploadPart(uploadID:part:data:)`` without body and credential, for a transport of its own.
    public func partTransfer(uploadID: String, part: Int) -> DrivePartTransfer {
        var url = ["api", "v1", "drive", "upload", uploadID].reduce(client.baseURL) { $0.appending(component: $1) }
        url.append(queryItems: [URLQueryItem(name: "part", value: String(part))])
        return DrivePartTransfer(
            uploadID: uploadID, part: part, url: url,
            headers: ["Content-Type": "application/octet-stream", "Accept": "application/json"])
    }
}

extension APIError {
    /// The error for a part the server answered with a status other than 2xx, for transports that see the raw
    /// response (a background session). Maps like the API client does for every other call.
    public static func partFailure(status: Int, body: Data) -> APIError {
        let body = Data(body.prefix(HTTPError.maxErrorBodyBytes))
        let error: HTTPError = switch status {
        case 401: .unauthorized(body: body)
        case 403: .forbidden(body: body)
        case 404: .notFound(body: body)
        case 413: .payloadTooLarge
        case 429: .rateLimited(retryAfter: nil)
        case 400..<500: .client(status: status, body: body)
        default: .server(status: status, body: body)
        }
        return map(error)
    }
}
