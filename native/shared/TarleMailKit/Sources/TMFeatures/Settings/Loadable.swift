import Foundation
import Observation
import TMServerAPI

/// One value of the server that a settings screen shows and changes: it loads, keeps the answer of every save, and
/// remembers why the last save failed. The screens of the settings share it so each one has the same states.
@MainActor
@Observable
public final class Loadable<Value> {
    public enum State: Equatable, Sendable {
        case loading
        case loaded
        case failed(LoadFailure)
    }

    public private(set) var state: State = .loading
    public var value: Value?
    public private(set) var saveFailure: LoadFailure?
    public private(set) var isSaving = false
    @ObservationIgnored private let loader: @MainActor () async throws -> Value

    public init(_ loader: @escaping @MainActor () async throws -> Value) {
        self.loader = loader
    }

    public func load() async {
        if value == nil { state = .loading }
        do {
            value = try await loader()
            state = .loaded
        } catch {
            if value == nil { state = .failed(LoadFailure(error)) } else { saveFailure = LoadFailure(error) }
        }
    }

    /// Runs `work` and keeps what it returns as the new value. Returns whether it worked.
    @discardableResult
    public func save(_ work: @MainActor () async throws -> Value) async -> Bool {
        isSaving = true
        saveFailure = nil
        defer { isSaving = false }
        do {
            value = try await work()
            return true
        } catch {
            saveFailure = LoadFailure(error)
            return false
        }
    }

    public func dismissSaveFailure() {
        saveFailure = nil
    }
}

/// What the per-mailbox settings screens need of a mailbox of the profile.
public struct MailboxInfo: Hashable, Sendable {
    public let id: String
    public let address: String
    public let name: String
    public let canManage: Bool

    public init(_ mailbox: MeProfile.Mailbox) {
        id = mailbox.id
        address = mailbox.address
        name = mailbox.displayName ?? mailbox.address
        canManage = mailbox.permission.canManage
    }
}
