import GameKit
import UIKit

@MainActor
final class GameCenter: NSObject, Leaderboards {
    private let boardID = "org.reliq.filling.daily.speed.v2"
    private var installed = false
    private var signingIn = false
    private var waiting: [CheckedContinuation<Bool, Error>] = []
    private var unshown: UIViewController?

    private enum Failure: String, LocalizedError {
        case invalidTime = "Completion time must be a positive multiple of 10ms under 24 hours."
        case invalidDate = "Invalid daily challenge date."
        case expired = "Daily challenge expired. Start today's run."
        case signedOut = "Sign in to Game Center in Settings."
        case notConfigured = "Daily speed run leaderboard is not configured."
        case notRecurring = "Daily speed run leaderboard must be recurring."
        case missingStart = "Daily leaderboard occurrence is missing start date."
        case wrongPeriod = "Daily leaderboard occurrence does not match the 07:00 UTC period."
        case noPresenter = "No view controller can present Game Center."

        var errorDescription: String? { rawValue }
    }

    func signIn() async throws -> Bool {
        let player = GKLocalPlayer.local
        if !installed {
            installed = true
            signingIn = true
            player.authenticateHandler = { [weak self] controller, error in
                DispatchQueue.main.async { self?.authenticate(controller, error: error) }
            }
        }
        if player.isAuthenticated { return true }
        if let unshown { authenticate(unshown, error: nil) }
        guard signingIn else { return false }
        return try await withCheckedThrowingContinuation { waiting.append($0) }
    }

    private func authenticate(_ controller: UIViewController?, error: Error?) {
        if let controller {
            signingIn = true
            // GameKit hands the sign-in screen over once, so keep it for the next attempt.
            unshown = controller
            guard let presenter else { return finish(.failure(Failure.noPresenter)) }
            unshown = nil
            if controller.presentingViewController == nil {
                presenter.present(controller, animated: true)
            }
        } else if GKLocalPlayer.local.isAuthenticated {
            finish(.success(true))
        } else if let error = error as NSError?,
                  error.domain != GKErrorDomain || ![GKError.Code.cancelled.rawValue,
                                                    GKError.Code.notAuthenticated.rawValue].contains(error.code) {
            finish(.failure(error))
        } else {
            finish(.success(false))
        }
    }

    private func finish(_ result: Result<Bool, Error>) {
        signingIn = false
        for continuation in waiting { continuation.resume(with: result) }
        waiting.removeAll()
    }

    private var presenter: UIViewController? {
        let scene = UIApplication.shared.connectedScenes.first { $0.activationState == .foregroundActive } as? UIWindowScene
        var top = scene?.keyWindow?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    func show() async throws {
        guard try await signIn(), GKLocalPlayer.local.isAuthenticated else { throw Failure.signedOut }
        guard let presenter else { throw Failure.noPresenter }
        if #available(iOS 26, *) {
            let point = GKAccessPoint.shared
            point.parentWindow = presenter.view.window
            point.trigger(leaderboardID: boardID, playerScope: .global, timeScope: .allTime, handler: nil)
        } else {
            let controller = GKGameCenterViewController(leaderboardID: boardID, playerScope: .global, timeScope: .allTime)
            controller.gameCenterDelegate = self
            presenter.present(controller, animated: true)
        }
    }

    func submitDaily(elapsedMs: UInt64, date: String) async throws {
        guard elapsedMs >= 10, elapsedMs < 86_400_000, elapsedMs % 10 == 0 else { throw Failure.invalidTime }
        let period = try Self.period(date)
        guard period.contains(Date()) else { throw Failure.expired }
        let player = GKLocalPlayer.local
        guard player.isAuthenticated else { throw Failure.signedOut }
        let boards = try await GKLeaderboard.loadLeaderboards(IDs: [boardID])
        guard player.isAuthenticated else { throw Failure.signedOut }
        guard period.contains(Date()) else { throw Failure.expired }
        guard let board = boards.first(where: { $0.baseLeaderboardID == boardID }) else { throw Failure.notConfigured }
        guard board.type == .recurring else { throw Failure.notRecurring }
        guard let start = board.startDate else { throw Failure.missingStart }
        let end = start.addingTimeInterval(board.duration)
        let now = Date()
        guard now >= start, now < end, period.contains(now) else { throw Failure.expired }
        guard abs(start.timeIntervalSince(period.lowerBound)) < 1,
              abs(end.timeIntervalSince(period.upperBound)) < 1 else { throw Failure.wrongPeriod }
        let day = Int(period.lowerBound.timeIntervalSince1970) / 86_400
        try await board.submitScore(Int(elapsedMs / 10), context: day, player: player)
    }

    private static func period(_ date: String) throws -> Range<Date> {
        let parts = date.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.map(\.count) == [4, 2, 2], let year = Int(parts[0]),
              let month = Int(parts[1]), let day = Int(parts[2]) else { throw Failure.invalidDate }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let components = DateComponents(year: year, month: month, day: day, hour: 7)
        guard components.isValidDate(in: calendar), let start = calendar.date(from: components) else {
            throw Failure.invalidDate
        }
        return start..<start.addingTimeInterval(86_400)
    }
}

@available(iOS, deprecated: 26)
extension GameCenter: @MainActor GKGameCenterControllerDelegate {
    func gameCenterViewControllerDidFinish(_ gameCenterViewController: GKGameCenterViewController) {
        gameCenterViewController.dismiss(animated: true)
    }
}
