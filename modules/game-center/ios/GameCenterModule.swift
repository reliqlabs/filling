import ExpoModulesCore
import GameKit
import UIKit

private final class GameCenterControllerDelegate: NSObject, GKGameCenterControllerDelegate {
  func gameCenterViewControllerDidFinish(_ gameCenterViewController: GKGameCenterViewController) {
    gameCenterViewController.dismiss(animated: true)
  }
}

public final class GameCenterModule: Module {
  private static let dailyLeaderboardID = "org.reliq.filling.daily.speed.v2"
  private static let resetOffsetSeconds: TimeInterval = 25_200
  private static let dayDurationSeconds: TimeInterval = 86_400
  private static let maxElapsedMilliseconds: Double = 86_400_000

  private let controllerDelegate = GameCenterControllerDelegate()
  private var handlerInstalled = false
  private var initialFlowCompleted = false
  private var authInProgress = false
  private var waitingAuthCallbacks: [(Result<Bool, Error>) -> Void] = []

  public func definition() -> ModuleDefinition {
    Name("GameCenter")
    Events("onAuthenticationChanged")

    AsyncFunction("authenticate") { (promise: Promise) in
      self.authenticateOnMain { result in
        switch result {
        case .success(let authenticated):
          promise.resolve(authenticated)
        case .failure(let error):
          self.rejectPromise(promise, code: "ERR_DAILY_AUTH", error: error)
        }
      }
    }.runOnQueue(.main)

    AsyncFunction("submitDailyTime") { (milliseconds: Double, date: String, promise: Promise) in
      guard let centiseconds = Self.validateCentiseconds(milliseconds: milliseconds) else {
        promise.reject("ERR_DAILY_SCORE", "Completion time must be a positive multiple of 10ms under 24 hours.")
        return
      }
      guard let period = Self.parseDailyPeriod(dateString: date) else {
        promise.reject("ERR_DAILY_SCORE", "Invalid daily challenge date.")
        return
      }
      let now = Date()
      guard now >= period.start && now < period.end else {
        promise.reject("ERR_DAILY_EXPIRED", "Daily challenge expired. Start today's run.")
        return
      }

      let player = GKLocalPlayer.local
      guard player.isAuthenticated else {
        promise.reject("ERR_DAILY_AUTH", "Sign in to Game Center in Settings.")
        return
      }

      GKLeaderboard.loadLeaderboards(IDs: [Self.dailyLeaderboardID]) { leaderboards, error in
        if let error {
          promise.reject("ERR_DAILY_CONFIG", error.localizedDescription)
          return
        }
        guard player.isAuthenticated else {
          promise.reject("ERR_DAILY_AUTH", "Sign in to Game Center in Settings.")
          return
        }
        let nowAfterLoad = Date()
        guard nowAfterLoad >= period.start && nowAfterLoad < period.end else {
          promise.reject("ERR_DAILY_EXPIRED", "Daily challenge expired. Start today's run.")
          return
        }
        guard let board = leaderboards?.first(where: { $0.baseLeaderboardID == Self.dailyLeaderboardID }) ?? leaderboards?.first else {
          promise.reject("ERR_DAILY_CONFIG", "Daily speed run leaderboard is not configured.")
          return
        }
        guard board.type == .recurring else {
          promise.reject("ERR_DAILY_CONFIG", "Daily speed run leaderboard must be recurring.")
          return
        }
        guard let occurrenceStart = board.startDate else {
          promise.reject("ERR_DAILY_CONFIG", "Daily leaderboard occurrence is missing start date.")
          return
        }
        let occurrenceEnd = occurrenceStart.addingTimeInterval(board.duration)
        guard nowAfterLoad >= occurrenceStart && nowAfterLoad < occurrenceEnd else {
          promise.reject("ERR_DAILY_EXPIRED", "Daily challenge expired. Start today's run.")
          return
        }
        guard abs(occurrenceStart.timeIntervalSince(period.start)) < 1.0,
              abs(occurrenceEnd.timeIntervalSince(period.end)) < 1.0 else {
          promise.reject("ERR_DAILY_CONFIG", "Daily leaderboard occurrence does not match the 07:00 UTC period.")
          return
        }

        let context = Int(period.start.timeIntervalSince1970) / 86_400
        board.submitScore(centiseconds, context: context, player: player) { submitError in
          if let submitError {
            promise.reject("ERR_DAILY_SCORE", submitError.localizedDescription)
          } else {
            promise.resolve()
          }
        }
      }
    }

    AsyncFunction("showLeaderboard") { (promise: Promise) in
      self.authenticateOnMain { result in
        switch result {
        case .failure(let error):
          self.rejectPromise(promise, code: "ERR_DAILY_AUTH", error: error)
        case .success(let authenticated):
          guard authenticated, GKLocalPlayer.local.isAuthenticated else {
            promise.reject("ERR_DAILY_AUTH", "Sign in to Game Center in Settings.")
            return
          }
          guard let presenter = self.topViewController() else {
            promise.reject("ERR_DAILY_UI", "No view controller can present Game Center.")
            return
          }
          let controller = GKGameCenterViewController(
            leaderboardID: Self.dailyLeaderboardID,
            playerScope: .global,
            timeScope: .allTime
          )
          controller.gameCenterDelegate = self.controllerDelegate
          presenter.present(controller, animated: true) {
            promise.resolve()
          }
        }
      }
    }.runOnQueue(.main)
  }

  private struct DailyPeriod {
    let start: Date
    let end: Date
  }

  private static func validateCentiseconds(milliseconds: Double) -> Int? {
    guard milliseconds.isFinite,
          milliseconds >= 10,
          milliseconds < maxElapsedMilliseconds,
          milliseconds.truncatingRemainder(dividingBy: 10) == 0 else {
      return nil
    }
    return Int(milliseconds / 10)
  }

  private static func parseDailyPeriod(dateString: String) -> DailyPeriod? {
    let parts = dateString.split(separator: "-", omittingEmptySubsequences: false)
    guard parts.count == 3,
          parts[0].count == 4,
          parts[1].count == 2,
          parts[2].count == 2,
          let year = Int(parts[0]),
          let month = Int(parts[1]),
          let day = Int(parts[2]) else {
      return nil
    }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    var components = DateComponents()
    components.calendar = calendar
    components.timeZone = calendar.timeZone
    components.year = year
    components.month = month
    components.day = day
    components.hour = 0
    components.minute = 0
    components.second = 0
    guard let midnight = calendar.date(from: components),
          calendar.component(.year, from: midnight) == year,
          calendar.component(.month, from: midnight) == month,
          calendar.component(.day, from: midnight) == day else {
      return nil
    }
    let start = midnight.addingTimeInterval(resetOffsetSeconds)
    let end = start.addingTimeInterval(dayDurationSeconds)
    return DailyPeriod(start: start, end: end)
  }

  private func authenticateOnMain(completion: @escaping (Result<Bool, Error>) -> Void) {
    let player = GKLocalPlayer.local
    if !handlerInstalled {
      installAuthenticateHandler()
    }
    if player.isAuthenticated {
      initialFlowCompleted = true
      completion(.success(true))
      return
    }
    if initialFlowCompleted && !authInProgress {
      completion(.success(player.isAuthenticated))
      return
    }
    waitingAuthCallbacks.append(completion)
  }

  private func installAuthenticateHandler() {
    handlerInstalled = true
    authInProgress = true
    let player = GKLocalPlayer.local
    player.authenticateHandler = { [weak self] viewController, error in
      DispatchQueue.main.async {
        guard let self else { return }
        if let viewController {
          self.authInProgress = true
          guard let presenter = self.topViewController() else {
            self.authInProgress = false
            self.initialFlowCompleted = true
            let uiError = NSError(
              domain: "GameCenterModule",
              code: 1,
              userInfo: [NSLocalizedDescriptionKey: "No view controller can present Game Center.", "code": "ERR_DAILY_UI"]
            )
            self.resolveWaitingAuth(with: .failure(uiError))
            return
          }
          if viewController.presentingViewController == nil {
            presenter.present(viewController, animated: true)
          }
          return
        }

        self.authInProgress = false
        self.initialFlowCompleted = true

        var event: [String: Any?] = ["authenticated": player.isAuthenticated]
        if let error {
          event["error"] = error.localizedDescription
        }
        self.sendEvent("onAuthenticationChanged", event)

        if player.isAuthenticated {
          self.resolveWaitingAuth(with: .success(true))
          return
        }
        if let nsError = error as NSError?,
           nsError.domain == GKErrorDomain,
           (nsError.code == GKError.Code.cancelled.rawValue ||
            nsError.code == GKError.Code.notAuthenticated.rawValue) {
          self.resolveWaitingAuth(with: .success(false))
          return
        }
        if let error {
          self.resolveWaitingAuth(with: .failure(error))
        } else {
          self.resolveWaitingAuth(with: .success(false))
        }
      }
    }
  }

  private func resolveWaitingAuth(with result: Result<Bool, Error>) {
    let callbacks = waitingAuthCallbacks
    waitingAuthCallbacks.removeAll()
    for callback in callbacks {
      callback(result)
    }
  }

  private func rejectPromise(_ promise: Promise, code: String, error: Error) {
    let nsError = error as NSError
    let resolvedCode = (nsError.userInfo["code"] as? String) ?? code
    promise.reject(resolvedCode, error.localizedDescription)
  }

  private func topViewController() -> UIViewController? {
    let window = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap { $0.windows }
      .first { $0.isKeyWindow }
    var controller = window?.rootViewController
    while let presented = controller?.presentedViewController {
      controller = presented
    }
    return controller
  }
}
