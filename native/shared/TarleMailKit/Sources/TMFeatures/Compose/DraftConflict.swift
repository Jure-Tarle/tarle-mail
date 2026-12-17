import Foundation
import TMModel

/// A draft that was saved from another device after this composer last saved or loaded it (plans/01 M5.3, plans/02 I5.3).
/// The composer holds back its own saves and the send until the user chooses.
public struct DraftConflict: Equatable, Sendable {
    /// The version on the server.
    public var other: Draft
    /// When the server stored it.
    public var savedAt: Date

    public init(other: Draft, savedAt: Date) {
        self.other = other
        self.savedAt = savedAt
    }
}

public enum DraftConflictChoice: Sendable {
    /// Keep what is in this composer; the next save replaces the other version.
    case keepMine
    /// Replace this composer's content with the other version.
    case loadTheirs
}
