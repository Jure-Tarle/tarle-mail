import Foundation
import Testing
@testable import TMModel

struct EmailSummaryTests {
    private func summary(_ keywords: Set<Keyword>) -> EmailSummary {
        EmailSummary(id: "e1", threadId: "t1", mailboxIds: ["mb1~inbox"], keywords: keywords, receivedAt: Date(timeIntervalSince1970: 0))
    }

    @Test func unreadMeansNoSeenKeyword() {
        #expect(summary([]).isUnread)
        #expect(summary([.flagged]).isUnread)
        #expect(!summary([.seen]).isUnread)
    }

    @Test func flaggedMeansTheFlaggedKeyword() {
        #expect(summary([.flagged]).isFlagged)
        #expect(!summary([.seen]).isFlagged)
    }
}
