import Foundation
import Observation
import TMServerAPI

/// What the server knows about the sender of one message: SPF, DKIM and DMARC, the BIMI logo and, for sent mail,
/// who opened it (`mail:extras`).
@MainActor
@Observable
public final class SenderInfoModel {
    public enum State: Equatable, Sendable {
        case loading
        case loaded
        case failed(LoadFailure)
    }

    public let session: AccountSession
    public let messageID: String
    public private(set) var state: State = .loading
    public private(set) var authentication: MessageAuthenticationResult?
    public private(set) var logo: Data?
    public private(set) var tracking: MessageTrackingSummary?

    public init(session: AccountSession, messageID: String) {
        self.session = session
        self.messageID = messageID
    }

    public func load() async {
        state = .loading
        let api = session.services.api.mailExtras
        do {
            authentication = try await api.authentication(messageID: messageID)
        } catch {
            state = .failed(LoadFailure(error))
            return
        }
        // The logo and the opens are extras: a failure leaves them out and does not fail the sheet.
        logo = (try? await api.bimiLogo(messageID: messageID)) ?? nil
        tracking = (try? await api.opens(messageID: messageID)) ?? nil
        state = .loaded
    }
}

/// How the three checks add up, in words a person can act on.
public enum SenderVerdict: Sendable {
    case verified, partial, failed, unknown

    /// How a screen colours the verdict; each app maps it to its own palette.
    public enum Tone: Sendable {
        case good, caution, bad
    }

    public init(_ authentication: MessageAuthentication) {
        let results = [authentication.spf, authentication.dkim, authentication.dmarc].compactMap { $0?.status.uppercased() }
        if results.isEmpty {
            self = .unknown
        } else if results.contains(where: { ["FAIL", "SOFTFAIL", "PERMERROR", "TEMPERROR"].contains($0) }) {
            self = .failed
        } else if results.count == 3, results.allSatisfy({ $0 == "PASS" }) {
            self = .verified
        } else {
            self = .partial
        }
    }

    public var tone: Tone {
        switch self {
        case .verified: .good
        case .partial, .unknown: .caution
        case .failed: .bad
        }
    }
}

// MARK: Unsubscribe

/// Whether a message can be unsubscribed from, and doing it (`POST /api/v1/messages/{id}/unsubscribe`).
@MainActor
@Observable
public final class UnsubscribeModel {
    public enum Availability: Equatable, Sendable {
        case checking
        case unavailable
        /// `count` is how many earlier messages of the sender "Unsubscribe and move to Trash" would move.
        case available(sender: String, count: Int)
    }

    public enum Outcome: Equatable, Sendable {
        case done(trashed: Int)
        /// The sender wants the person to finish on its page.
        case openPage(URL)
        case failed(LoadFailure)
    }

    public let session: AccountSession
    public let messageID: String
    public private(set) var availability: Availability = .checking
    public private(set) var isWorking = false

    public init(session: AccountSession, messageID: String) {
        self.session = session
        self.messageID = messageID
    }

    /// Asks the server without doing anything. An answer that is not "yes" hides the button: most mail has no way
    /// to unsubscribe, and a failed check is not worth a message.
    public func check() async {
        do {
            let result = try await session.services.api.mailExtras.unsubscribe(messageID: messageID, previewOnly: true)
            if result.ok, let preview = result.preview {
                availability = .available(sender: preview.sender, count: preview.count)
            } else {
                availability = .unavailable
            }
        } catch {
            availability = .unavailable
        }
    }

    public func unsubscribe(andTrash: Bool) async -> Outcome {
        isWorking = true
        defer { isWorking = false }
        do {
            let result = try await session.services.api.mailExtras.unsubscribe(
                messageID: messageID, action: andTrash ? .unsubscribeAndTrash : .unsubscribe)
            if result.method == .link, let url = result.url, url.scheme == "https" || url.scheme == "http" {
                return .openPage(url)
            }
            availability = .unavailable
            return .done(trashed: result.trashedCount ?? 0)
        } catch {
            return .failed(LoadFailure(error))
        }
    }
}
