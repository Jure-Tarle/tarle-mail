import Foundation
import TMFeatures

extension LoadFailure {
    /// The sentence the state views show for a failed load.
    var message: String {
        switch self {
        case .offline: String(localized: "There is no connection, and this is not saved on this Mac yet.")
        case .unauthorized: String(localized: "Tarle Mail no longer accepts this sign-in. Sign in again.")
        case .forbidden: String(localized: "Your account is not allowed to do this.")
        case .notFound: String(localized: "This item does not exist any more.")
        case .failed(let reason): reason
        }
    }
}
