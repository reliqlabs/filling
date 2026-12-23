package expo.modules.gamecenter

import android.app.Activity
import android.os.Handler
import android.os.Looper
import com.google.android.gms.common.api.ApiException
import com.google.android.gms.common.api.CommonStatusCodes
import com.google.android.gms.games.PlayGames
import com.google.android.gms.games.leaderboard.LeaderboardVariant
import expo.modules.kotlin.Promise
import expo.modules.kotlin.modules.Module
import expo.modules.kotlin.modules.ModuleDefinition
import java.util.Calendar
import java.util.Date
import java.util.GregorianCalendar
import java.util.Locale
import java.util.TimeZone

private const val RESET_OFFSET_MS = 25_200_000L
private const val DAY_DURATION_MS = 86_400_000L
private const val MAX_ELAPSED_MS = 86_400_000.0
private const val LEADERBOARD_REQUEST_CODE = 9002

class GameCenterModule : Module() {
  private val mainHandler = Handler(Looper.getMainLooper())
  private val authLock = Any()
  private var authInProgress = false
  private val waitingAuthCallbacks = mutableListOf<(AuthOutcome) -> Unit>()
  @Volatile
  private var isDestroyed = false

  private sealed class AuthOutcome {
    data class Success(val authenticated: Boolean) : AuthOutcome()
    data class Failure(val code: String, val message: String, val cause: Throwable?) : AuthOutcome()
  }

  internal data class DailyPeriod(val startMs: Long, val endMs: Long)

  override fun definition() = ModuleDefinition {
    Name("GameCenter")
    Events("onAuthenticationChanged")

    OnDestroy {
      isDestroyed = true
      synchronized(authLock) {
        waitingAuthCallbacks.clear()
        authInProgress = false
      }
    }

    AsyncFunction("authenticate") { promise: Promise ->
      authenticateInternal { outcome ->
        when (outcome) {
          is AuthOutcome.Success -> promise.resolve(outcome.authenticated)
          is AuthOutcome.Failure -> promise.reject(outcome.code, outcome.message, outcome.cause)
        }
      }
    }

    AsyncFunction("submitDailyTime") { milliseconds: Double, date: String, promise: Promise ->
      val scoreMs = validateScoreMilliseconds(milliseconds)
      if (scoreMs == null) {
        promise.reject(
          "ERR_DAILY_SCORE",
          "Completion time must be a positive multiple of 10ms under 24 hours.",
          null
        )
        return@AsyncFunction
      }
      val period = parseDailyPeriod(date)
      if (period == null) {
        promise.reject("ERR_DAILY_SCORE", "Invalid daily challenge date.", null)
        return@AsyncFunction
      }
      val nowMs = System.currentTimeMillis()
      if (nowMs < period.startMs || nowMs >= period.endMs) {
        promise.reject("ERR_DAILY_EXPIRED", "Daily challenge expired. Start today's run.", null)
        return@AsyncFunction
      }

      val context = appContext.reactContext
      if (context == null || !PlayGamesConfig.isConfigured(context) || !PlayGamesConfig.sdkInitialized) {
        promise.reject("ERR_DAILY_CONFIG", "Google Play Games Services is not configured.", null)
        return@AsyncFunction
      }
      val leaderboardId = PlayGamesConfig.getLeaderboardId(context)
      if (leaderboardId == null) {
        promise.reject("ERR_DAILY_CONFIG", "Daily leaderboard ID is not configured.", null)
        return@AsyncFunction
      }
      val activity = currentUsableActivity()
      if (activity == null) {
        promise.reject("ERR_DAILY_UI", "No active Android activity is available.", null)
        return@AsyncFunction
      }

      PlayGames.getGamesSignInClient(activity).isAuthenticated
        .addOnCompleteListener { authTask ->
          if (isDestroyed) return@addOnCompleteListener
          val authenticated = authTask.isSuccessful && authTask.result?.isAuthenticated == true
          if (!authenticated) {
            promise.reject(
              "ERR_DAILY_AUTH",
              "Sign in to Google Play Games to submit scores.",
              authTask.exception
            )
            return@addOnCompleteListener
          }

          val submitActivity = currentUsableActivity()
          if (submitActivity == null) {
            promise.reject("ERR_DAILY_UI", "No active Android activity is available.", null)
            return@addOnCompleteListener
          }

          val nowBeforeSubmit = System.currentTimeMillis()
          if (nowBeforeSubmit < period.startMs || nowBeforeSubmit >= period.endMs) {
            promise.reject("ERR_DAILY_EXPIRED", "Daily challenge expired. Start today's run.", null)
            return@addOnCompleteListener
          }

          val scoreTag = "filling-daily-v1-$date"
          PlayGames.getLeaderboardsClient(submitActivity)
            .submitScoreImmediate(leaderboardId, scoreMs, scoreTag)
            .addOnCompleteListener { submitTask ->
              if (isDestroyed) return@addOnCompleteListener
              if (submitTask.isSuccessful) {
                promise.resolve(null)
              } else {
                val ex = submitTask.exception
                promise.reject(
                  "ERR_DAILY_SCORE",
                  ex?.localizedMessage ?: "Failed to submit daily score.",
                  ex
                )
              }
            }
        }
    }

    AsyncFunction("showLeaderboard") { promise: Promise ->
      val context = appContext.reactContext
      if (context == null || !PlayGamesConfig.isConfigured(context) || !PlayGamesConfig.sdkInitialized) {
        promise.reject("ERR_DAILY_CONFIG", "Google Play Games Services is not configured.", null)
        return@AsyncFunction
      }
      val leaderboardId = PlayGamesConfig.getLeaderboardId(context)
      if (leaderboardId == null) {
        promise.reject("ERR_DAILY_CONFIG", "Daily leaderboard ID is not configured.", null)
        return@AsyncFunction
      }
      if (currentUsableActivity() == null) {
        promise.reject("ERR_DAILY_UI", "No active Android activity is available.", null)
        return@AsyncFunction
      }

      authenticateInternal { outcome ->
        if (isDestroyed) return@authenticateInternal
        when (outcome) {
          is AuthOutcome.Failure -> {
            promise.reject(outcome.code, outcome.message, outcome.cause)
          }
          is AuthOutcome.Success -> {
            if (!outcome.authenticated) {
              promise.reject(
                "ERR_DAILY_AUTH",
                "Sign in to Google Play Games to view the leaderboard.",
                null
              )
              return@authenticateInternal
            }
            val activity = currentUsableActivity()
            if (activity == null) {
              promise.reject("ERR_DAILY_UI", "No active Android activity is available.", null)
              return@authenticateInternal
            }
            PlayGames.getLeaderboardsClient(activity)
              .getLeaderboardIntent(
                leaderboardId,
                LeaderboardVariant.TIME_SPAN_DAILY,
                LeaderboardVariant.COLLECTION_PUBLIC
              )
              .addOnCompleteListener { intentTask ->
                if (isDestroyed) return@addOnCompleteListener
                val intent = if (intentTask.isSuccessful) intentTask.result else null
                if (intent == null) {
                  val ex = intentTask.exception
                  promise.reject(
                    "ERR_DAILY_UI",
                    ex?.localizedMessage ?: "Failed to load leaderboard UI.",
                    ex
                  )
                  return@addOnCompleteListener
                }
                mainHandler.post {
                  if (isDestroyed) return@post
                  val launchActivity = currentUsableActivity()
                  if (launchActivity == null) {
                    promise.reject("ERR_DAILY_UI", "No active Android activity is available.", null)
                    return@post
                  }
                  try {
                    launchActivity.startActivityForResult(intent, LEADERBOARD_REQUEST_CODE)
                    promise.resolve(null)
                  } catch (e: Exception) {
                    promise.reject(
                      "ERR_DAILY_UI",
                      e.localizedMessage ?: "Failed to present leaderboard UI.",
                      e
                    )
                  }
                }
              }
          }
        }
      }
    }
  }

  private fun authenticateInternal(callback: (AuthOutcome) -> Unit) {
    val context = appContext.reactContext
    if (context == null || !PlayGamesConfig.isConfigured(context) || !PlayGamesConfig.sdkInitialized) {
      callback(AuthOutcome.Failure("ERR_DAILY_CONFIG", "Google Play Games Services is not configured.", null))
      return
    }
    val activity = currentUsableActivity()
    if (activity == null) {
      callback(AuthOutcome.Failure("ERR_DAILY_UI", "No active Android activity is available.", null))
      return
    }

    synchronized(authLock) {
      waitingAuthCallbacks.add(callback)
      if (authInProgress) {
        return
      }
      authInProgress = true
    }

    val signInClient = PlayGames.getGamesSignInClient(activity)
    signInClient.isAuthenticated.addOnCompleteListener { checkTask ->
      if (isDestroyed) return@addOnCompleteListener
      if (checkTask.isSuccessful && checkTask.result?.isAuthenticated == true) {
        emitAuthEvent(authenticated = true, error = null)
        finishAuth(AuthOutcome.Success(true))
        return@addOnCompleteListener
      }

      val signInActivity = currentUsableActivity()
      if (signInActivity == null) {
        finishAuth(AuthOutcome.Failure("ERR_DAILY_UI", "No active Android activity is available.", null))
        return@addOnCompleteListener
      }

      PlayGames.getGamesSignInClient(signInActivity).signIn()
        .addOnCompleteListener { signInTask ->
          if (isDestroyed) return@addOnCompleteListener
          if (signInTask.isSuccessful) {
            val authenticated = signInTask.result?.isAuthenticated == true
            emitAuthEvent(authenticated = authenticated, error = null)
            finishAuth(AuthOutcome.Success(authenticated))
            return@addOnCompleteListener
          }

          val ex = signInTask.exception
          emitAuthEvent(authenticated = false, error = ex?.localizedMessage)
          if (isCancellationException(ex)) {
            finishAuth(AuthOutcome.Success(false))
          } else {
            finishAuth(
              AuthOutcome.Failure(
                "ERR_DAILY_AUTH",
                ex?.localizedMessage ?: "Google Play Games sign-in failed.",
                ex
              )
            )
          }
        }
    }
  }

  private fun finishAuth(outcome: AuthOutcome) {
    val callbacks: List<(AuthOutcome) -> Unit>
    synchronized(authLock) {
      authInProgress = false
      callbacks = waitingAuthCallbacks.toList()
      waitingAuthCallbacks.clear()
    }
    for (cb in callbacks) {
      cb(outcome)
    }
  }

  private fun emitAuthEvent(authenticated: Boolean, error: String?) {
    val payload = mutableMapOf<String, Any?>("authenticated" to authenticated)
    if (error != null) {
      payload["error"] = error
    }
    sendEvent("onAuthenticationChanged", payload)
  }

  private fun isCancellationException(ex: Exception?): Boolean {
    if (ex is ApiException) {
      return ex.statusCode == CommonStatusCodes.CANCELED || ex.statusCode == 12501
    }
    return false
  }

  private fun currentUsableActivity(): Activity? {
    val activity = appContext.currentActivity ?: return null
    if (activity.isFinishing || activity.isDestroyed) {
      return null
    }
    return activity
  }

  companion object {
    internal fun validateScoreMilliseconds(milliseconds: Double): Long? {
      if (!milliseconds.isFinite() ||
        milliseconds < 10.0 ||
        milliseconds >= MAX_ELAPSED_MS ||
        milliseconds % 10.0 != 0.0
      ) {
        return null
      }
      return milliseconds.toLong()
    }

    internal fun parseDailyPeriod(dateString: String): DailyPeriod? {
      if (dateString.length != 10 || dateString[4] != '-' || dateString[7] != '-') {
        return null
      }
      val year = parseDigits(dateString, 0, 4) ?: return null
      val month = parseDigits(dateString, 5, 7) ?: return null
      val day = parseDigits(dateString, 8, 10) ?: return null
      if (month !in 1..12 || day !in 1..31) {
        return null
      }
      val calendar = GregorianCalendar(TimeZone.getTimeZone("UTC"), Locale.US).apply {
        setGregorianChange(Date(Long.MIN_VALUE))
        isLenient = false
        clear()
        set(Calendar.YEAR, year)
        set(Calendar.MONTH, month - 1)
        set(Calendar.DAY_OF_MONTH, day)
        set(Calendar.HOUR_OF_DAY, 0)
        set(Calendar.MINUTE, 0)
        set(Calendar.SECOND, 0)
        set(Calendar.MILLISECOND, 0)
      }
      val midnightMs = try {
        calendar.timeInMillis
      } catch (_: IllegalArgumentException) {
        return null
      }
      if (calendar.get(Calendar.YEAR) != year ||
        calendar.get(Calendar.MONTH) != month - 1 ||
        calendar.get(Calendar.DAY_OF_MONTH) != day
      ) {
        return null
      }
      val startMs = midnightMs + RESET_OFFSET_MS
      val endMs = startMs + DAY_DURATION_MS
      return DailyPeriod(startMs = startMs, endMs = endMs)
    }

    private fun parseDigits(text: String, start: Int, end: Int): Int? {
      var value = 0
      for (i in start until end) {
        val ch = text[i]
        if (ch < '0' || ch > '9') return null
        value = value * 10 + (ch - '0')
      }
      return value
    }
  }
}
