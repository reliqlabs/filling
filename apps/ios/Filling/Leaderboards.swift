@MainActor
protocol Leaderboards {
    func signIn() async throws -> Bool
    func submitDaily(elapsedMs: UInt64, date: String) async throws
    func show() async throws
}
