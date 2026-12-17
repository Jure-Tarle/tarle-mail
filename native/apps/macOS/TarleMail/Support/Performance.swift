import OSLog

/// Signposts for the budgets of plans/01 M7.4: open Instruments with the os_signpost or Points of Interest template and
/// look for the intervals `Restore` (accounts opened from the cache) and `MessageSwitch` (a message opened in the reader).
enum Performance {
    static let signposter = OSSignposter(subsystem: "com.tarle.mail", category: "performance")

    /// Runs `body` inside a signpost interval named `name`.
    static func interval<T>(
        _ name: StaticString, isolation: isolated (any Actor)? = #isolation, _ body: () async throws -> T
    ) async rethrows -> T {
        let state = signposter.beginInterval(name, id: signposter.makeSignpostID())
        defer { signposter.endInterval(name, state) }
        return try await body()
    }
}
