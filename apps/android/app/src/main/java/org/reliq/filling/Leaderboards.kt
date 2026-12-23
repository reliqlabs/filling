package org.reliq.filling

import android.app.Activity
import android.app.Application
import android.content.ActivityNotFoundException
import com.google.android.gms.common.api.ApiException
import com.google.android.gms.common.api.CommonStatusCodes
import com.google.android.gms.games.PlayGames
import com.google.android.gms.games.PlayGamesSdk
import com.google.android.gms.games.leaderboard.LeaderboardVariant
import uniffi.filling_native.dailyDate
import java.text.SimpleDateFormat
import java.util.Locale
import java.util.TimeZone

internal interface Leaderboards {
    fun signIn()
    /** [signIn] may show the sign-in screen first. */
    fun submitDaily(elapsedMs: ULong, date: String, signIn: Boolean, done: (String?) -> Unit)
    fun show(done: (String?) -> Unit)
}

class FillingApplication : Application() {
    internal lateinit var games: PlayLeaderboards
    // One game for the whole process, so a closed activity never leaves a second one saving behind it.
    internal val model by lazy {
        val storage = Storage(filesDir)
        GameModel(storage::load, ::now, storage::write, games)
    }

    override fun onCreate() {
        super.onCreate()
        val project = getString(R.string.game_services_project_id).trim()
        val board = getString(R.string.daily_speed_leaderboard_id).trim()
        val configured = project.isNotEmpty() && project.all { it in '0'..'9' } && board.isNotEmpty()
        if (configured) PlayGamesSdk.initialize(this)
        games = PlayLeaderboards(board.takeIf { configured })
    }
}

private const val NOT_CONFIGURED = "Daily leaderboard is not configured for this build."
private const val NO_ACTIVITY = "No active Android activity is available."
private const val EXPIRED = "Daily challenge expired. Start today's run."

internal class PlayLeaderboards(private val id: String?) : Leaderboards {
    var activity: Activity? = null
    private var launched = false
    private var signingIn = false
    private val waiting = mutableListOf<(String?) -> Unit>()

    private fun current() = activity?.takeUnless { it.isFinishing || it.isDestroyed }

    override fun signIn() {
        if (launched || id == null) return
        launched = true
        authenticate()
    }

    private fun authenticate() {
        if (signingIn) return
        val host = current() ?: return finishSignIn(NO_ACTIVITY)
        signingIn = true
        // Play Games v2 signs in automatically. Only a leaderboard request may show a prompt.
        PlayGames.getGamesSignInClient(host).isAuthenticated.addOnCompleteListener { check ->
            if (check.isSuccessful && check.result.isAuthenticated || waiting.isEmpty()) {
                finishSignIn(null)
            } else {
                prompt()
            }
        }
    }

    private fun prompt() {
        val host = current() ?: return finishSignIn(NO_ACTIVITY)
        PlayGames.getGamesSignInClient(host).signIn().addOnCompleteListener { task ->
            val error = task.exception
            val cancelled = (error as? ApiException)?.statusCode in listOf(CommonStatusCodes.CANCELED, 12501)
            finishSignIn(when {
                task.isSuccessful && task.result.isAuthenticated -> null
                error == null || cancelled -> "Sign in to Google Play Games to use the leaderboard."
                else -> error.localizedMessage ?: "Google Play Games sign-in failed."
            })
        }
    }

    private fun finishSignIn(reason: String?) {
        signingIn = false
        val callbacks = waiting.toList()
        waiting.clear()
        callbacks.forEach { it(reason) }
    }

    override fun show(done: (String?) -> Unit) {
        if (id == null) return done(NOT_CONFIGURED)
        waiting.add { reason ->
            if (reason != null) done(reason) else present(id, done)
        }
        authenticate()
    }

    private fun present(id: String, done: (String?) -> Unit) {
        val host = current() ?: return done(NO_ACTIVITY)
        PlayGames.getLeaderboardsClient(host).getLeaderboardIntent(
            id, LeaderboardVariant.TIME_SPAN_DAILY, LeaderboardVariant.COLLECTION_PUBLIC,
        ).addOnCompleteListener { task ->
            if (!task.isSuccessful) {
                done(task.exception?.localizedMessage ?: "Failed to load leaderboard UI.")
                return@addOnCompleteListener
            }
            val foreground = current() ?: return@addOnCompleteListener done(NO_ACTIVITY)
            try {
                foreground.startActivityForResult(task.result, 9002)
                done(null)
            } catch (e: ActivityNotFoundException) {
                done(e.localizedMessage ?: "Failed to present leaderboard UI.")
            } catch (e: SecurityException) {
                done(e.localizedMessage ?: "Failed to present leaderboard UI.")
            }
        }
    }

    override fun submitDaily(elapsedMs: ULong, date: String, signIn: Boolean, done: (String?) -> Unit) {
        if (id == null) return done(NOT_CONFIGURED)
        if (signIn) {
            waiting.add { reason ->
                if (reason != null) done(reason) else submitDaily(elapsedMs, date, signIn = false, done)
            }
            return authenticate()
        }
        if (elapsedMs !in 10uL..<86_400_000uL || elapsedMs % 10uL != 0uL) {
            return done("Completion time must be a positive multiple of 10ms under 24 hours.")
        }
        val format = SimpleDateFormat("yyyy-MM-dd", Locale.ROOT).apply {
            timeZone = TimeZone.getTimeZone("UTC")
            isLenient = false
        }
        if (!date.matches(Regex("[0-9]{4}-[0-9]{2}-[0-9]{2}")) || format.parse(date, java.text.ParsePosition(0)) == null) {
            return done("Invalid daily challenge date.")
        }
        if (date != dailyDate(System.currentTimeMillis())) return done(EXPIRED)
        val host = current() ?: return done(NO_ACTIVITY)
        PlayGames.getGamesSignInClient(host).isAuthenticated.addOnCompleteListener { task ->
            if (!task.isSuccessful || !task.result.isAuthenticated) {
                return@addOnCompleteListener done("Sign in to Google Play Games to submit scores.")
            }
            val foreground = current() ?: return@addOnCompleteListener done(NO_ACTIVITY)
            val client = PlayGames.getLeaderboardsClient(foreground)
            if (date != dailyDate(System.currentTimeMillis())) return@addOnCompleteListener done(EXPIRED)
            client.submitScoreImmediate(id, elapsedMs.toLong(), "filling-daily-v1-$date")
                .addOnCompleteListener { submission ->
                    done(if (submission.isSuccessful) null
                        else submission.exception?.localizedMessage ?: "Failed to submit daily score.")
                }
        }
    }
}
