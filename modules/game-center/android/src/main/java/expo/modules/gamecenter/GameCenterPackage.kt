package expo.modules.gamecenter

import android.app.Application
import android.content.Context
import com.google.android.gms.games.PlayGamesSdk
import expo.modules.core.interfaces.ApplicationLifecycleListener
import expo.modules.core.interfaces.Package

internal object PlayGamesConfig {
  @Volatile
  var sdkInitialized: Boolean = false
    private set

  fun getProjectId(context: Context): String? {
    val id = getStringResource(context, "game_services_project_id") ?: return null
    return if (id.isNotEmpty() && id.all { it.isDigit() }) id else null
  }

  fun getLeaderboardId(context: Context): String? {
    val id = getStringResource(context, "daily_speed_leaderboard_id") ?: return null
    return id.ifEmpty { null }
  }

  fun isConfigured(context: Context): Boolean {
    return getProjectId(context) != null && getLeaderboardId(context) != null
  }

  fun initializeIfConfigured(application: Application) {
    if (getProjectId(application) != null && getLeaderboardId(application) != null) {
      PlayGamesSdk.initialize(application)
      sdkInitialized = true
    } else {
      sdkInitialized = false
    }
  }

  private fun getStringResource(context: Context, name: String): String? {
    val resId = context.resources.getIdentifier(name, "string", context.packageName)
    if (resId == 0) {
      return null
    }
    return try {
      context.resources.getString(resId).trim()
    } catch (_: Exception) {
      null
    }
  }
}

class GameCenterPackage : Package {
  override fun createApplicationLifecycleListeners(context: Context): List<ApplicationLifecycleListener> {
    return listOf(object : ApplicationLifecycleListener {
      override fun onCreate(application: Application) {
        PlayGamesConfig.initializeIfConfigured(application)
      }
    })
  }
}
